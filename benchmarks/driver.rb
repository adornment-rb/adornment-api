# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"

# What the drivers (compare.rb, before_after.rb) share. A driver measures two sides with the
# workers, each measurement in a process of its own, and reports medians. The workers run with YJIT
# when the driver does (`ruby --yjit benchmarks/compare.rb`).
module Driver
  extend self

  GEMS = %w[rack roda adornment-core adornment-model adornment-api].freeze

  # @return [Integer] a number of runs, from the environment
  def runs(name, default)
    number = Integer(ENV.fetch(name, default), exception: false)
    number&.positive? ? number : raise(ArgumentError, "#{name} must be a positive integer")
  end

  # Measures the sides in turn, so that a busy moment of the machine falls on both.
  # @yieldparam side [String]
  # @yieldreturn [Hash]
  # @return [Hash{String => Array<Hash>}] the results of each side
  def rounds(count, sides)
    results = sides.to_h { |side| [side, []] }
    count.times { sides.each { |side| results[side] << yield(side) } }
    results
  end

  # @param worker [String] the path of a worker script
  # @return [Hash] what it printed
  def measure(worker, env = {})
    output, errors, status = Open3.capture3(env, RbConfig.ruby, *("--yjit" if yjit?), worker)
    raise "#{worker} failed (#{status}):\n#{errors}\n#{output}" unless status.success?

    JSON.parse(output.lines.last)
  end

  # @param results [Array<Hash>]
  # @return [Hash] the median of each number
  def medians(results) = results.first.to_h { |key, _| [key, median(results.map { |result| result[key] })] }

  def median(values)
    sorted = values.sort
    middle = sorted.size / 2
    sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
  end

  # How far `to` is from `from`. Medians of a few runs do not tell less than 3 % apart.
  def change(from, to)
    percent = (to - from) * 100.0 / from
    percent.abs < 3 ? "~same" : format("%+.0f%%", percent)
  end

  # What was measured: the gems of each side, the machine and how busy it was.
  def heading(title, results)
    sides = results.map { |side, (first)| "- #{side}: #{first.slice(*GEMS).map { |gem, version| "#{gem} #{version}" }.join(', ')}" }
    <<~TEXT.chomp
      # #{title}

      #{results.values.first.first['ruby']}
      Measured #{Time.now.utc.strftime('%Y-%m-%d %H:%M UTC')} on #{cpu}, load averages #{`uptime`[/averages?: (.*)/, 1]}

      #{sides.join("\n")}
    TEXT
  end

  # @param results [Hash{String => Array<Hash>}] what requests.rb printed, by side
  def requests_table(results)
    left, right = results.keys
    rows = shared_cases(results).map do |name|
      from, to = results.each_value.map { |side| medians(side.map { |result| result["results"][name] }) }
      [name, from["ips"].round, to["ips"].round, change(from["ips"], to["ips"]), from["allocations"], to["allocations"]]
    end
    table(["request", "#{left}, req/s", "#{right}, req/s", "change", "#{left}, objects/req", "#{right}, objects/req"], rows)
  end

  # @return [Array<String>] the cases the two sides did not answer alike
  def different_answers(results)
    shared_cases(results).reject { |name| results.values.flatten.map { |result| result["checks"][name] }.uniq.one? }
  end

  def table(header, rows) = [header, header.map { "---" }, *rows].map { |cells| "| #{cells.join(' | ')} |" }.join("\n")

  # Prints the report and keeps it in RESULTS (benchmarks/results without it).
  def report(name, *sections)
    text = "#{sections.join("\n\n")}\n"
    folder = File.expand_path(ENV.fetch("RESULTS", File.join(__dir__, "results")))
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, "#{RUBY_VERSION}-#{yjit? ? 'yjit' : 'interpreter'}-#{name}.md"), text)
    puts text
  end

  private

  def yjit? = defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?

  # A case one side does not have yet is left out.
  def shared_cases(results) = results.values.map { |side| side.first["results"].keys }.reduce(:&)

  def cpu
    return File.read("/proc/cpuinfo")[/^model name\s*:\s*(.+)$/, 1] || RUBY_PLATFORM if File.readable?("/proc/cpuinfo")

    `sysctl -n machdep.cpu.brand_string`.strip
  end
end
