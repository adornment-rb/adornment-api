# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"

# Process control and statistics shared by benchmark drivers. Workers keep their own workloads.
module BenchmarkSupport
  extend self

  # Machine details are optional; unavailable probes should not obscure benchmark results.
  def command_output(*command)
    output, _error, status = Open3.capture3(*command)
    status.success? && !output.strip.empty? ? output.strip : nil
  rescue SystemCallError
    nil
  end

  def cpu_name
    command_output("sysctl", "-n", "machdep.cpu.brand_string") ||
      (File.read("/proc/cpuinfo")[/^model name\s*:\s*(.+)$/, 1] if File.readable?("/proc/cpuinfo"))
  end

  def load_average = command_output("uptime")&.match(/load averages?: (.*)/)&.[](1)

  def positive_integer(name, default)
    value = Integer(ENV.fetch(name, default.to_s))
    raise ArgumentError, "#{name} must be a positive integer" unless value.positive?

    value
  rescue ArgumentError
    raise ArgumentError, "#{name} must be a positive integer"
  end

  def median(values)
    raise ArgumentError, "cannot take the median of an empty sample" if values.empty?

    sorted = values.sort
    middle = sorted.size / 2
    sorted.size.odd? ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2.0
  end

  def yjit_enabled? = (defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?) || false

  def jit_modes
    mode = ENV.fetch("JIT", "both")
    raise ArgumentError, "JIT must be off, on, or both" unless %w[off on both].include?(mode)
    return [false] if mode == "off"

    available = system(RbConfig.ruby, "--yjit", "-e", "exit(RubyVM::YJIT.enabled? ? 0 : 1)",
                       out: File::NULL, err: File::NULL)
    raise ArgumentError, "YJIT is unavailable for this Ruby" if mode == "on" && !available

    return [true] if mode == "on"

    available ? [false, true] : [false]
  end

  def ruby_output(script, env: {}, yjit: yjit_enabled?, disable_gems: false, chdir: nil)
    command = [RbConfig.ruby, yjit ? "--yjit" : "--disable-yjit"]
    command << "--disable-gems" if disable_gems
    command << script
    options = chdir ? { chdir: chdir } : {}
    output, error, status = Open3.capture3(env, *command, **options)
    raise "#{script} failed (exit #{status.exitstatus}):\n#{error}\n#{output}" unless status.success?

    output
  end

  def json_result(script, **)
    JSON.parse(ruby_output(script, **).lines.last || "")
  rescue JSON::ParserError => e
    raise "#{script} did not return a JSON result: #{e.message}"
  end
end
