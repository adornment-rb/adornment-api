# frozen_string_literal: true

# Compares adornment-api's request app (benchmarks/apps.rb) with its hand-written Roda version
# (benchmarks/roda_app.rb) in separate, interleaved processes. Checks response digests before
# reporting median throughput and request allocations.
#
#   ruby benchmarks/compare.rb
#   RUBYOPT=--yjit ruby benchmarks/compare.rb
#   REQUEST_RUNS=5 TIME=3 RESULTS=/tmp/api-benchmarks ruby benchmarks/compare.rb
#
# Use before_after.rb to compare two revisions (boot and requests). Reports go to RESULTS
# (default benchmarks/results), as Markdown and JSON.
require_relative "../../benchmarks/support"
extend BenchmarkSupport

require "fileutils"

HERE = __dir__
REQUEST_RUNS = positive_integer("REQUEST_RUNS", 3)
IMPLS = %w[new roda].freeze
NAMES = { "new" => "adornment-api", "roda" => "Roda (hand-written)" }.freeze

def worker(script, env)
  json_result(File.join(HERE, script), env: env)
end

def change(base, candidate)
  pct = (candidate - base) / base.to_f * 100
  verdict = if pct.abs < 3 then "(~same)"
            elsif pct.positive? then "faster"
            else "slower"
            end
  format("%<pct>+.0f%% %<verdict>s", pct: pct, verdict: verdict)
end

runs = Hash.new { |h, k| h[k] = [] }
REQUEST_RUNS.times { IMPLS.each { |impl| runs[impl] << worker("requests.rb", { "IMPL" => impl }) } }
runtime = runs["new"].first.slice("ruby", "yjit", "rack")
runtime["roda"] = runs["roda"].first["roda"]
checks = IMPLS.map { |impl| runs[impl].map { |r| r["checks"] }.uniq }
raise "request responses differ between the implementations: #{checks.inspect}" unless checks.flatten.uniq.size == 1

report = ["## Requests (median of #{REQUEST_RUNS} processes per cell; each a benchmark-ips run)\n",
          "| case | new req/s | roda req/s | change | new alloc/req | roda alloc/req |",
          "|---|---|---|---|---|---|"]
data = {}
runs["new"].first["results"].each_key do |name|
  new, roda = IMPLS.map { |impl| runs[impl].map { |r| r["results"][name] } }
  new_ips, roda_ips = [new, roda].map { |rs| median(rs.map { |r| r["ips"] }) }
  new_alloc, roda_alloc = [new, roda].map { |rs| median(rs.map { |r| r["allocations"] }) }
  data[name] = { new_ips: new_ips, roda_ips: roda_ips, new_alloc: new_alloc, roda_alloc: roda_alloc,
                 new_error_pct: median(new.map { |r| r["error"] / r["ips"] * 100 }).round(1),
                 roda_error_pct: median(roda.map { |r| r["error"] / r["ips"] * 100 }).round(1) }
  report << "| #{name} | #{new_ips.round} | #{roda_ips.round} | #{change(new_ips, roda_ips)} | #{new_alloc} | #{roda_alloc} |"
end

header = "# #{runtime['ruby']}, YJIT #{runtime['yjit'] ? 'on' : 'off'}, Rack #{runtime['rack']}, Roda #{runtime['roda']}\n\n" \
         "new = #{NAMES.fetch('new')}, roda = #{NAMES.fetch('roda')}; change = roda against new. " \
         "Measured #{Time.now.utc.strftime('%Y-%m-%d %H:%M UTC')} on #{cpu_name || RUBY_PLATFORM} " \
         "(load average: #{load_average || 'unavailable'}). Both answer every request case identically " \
         "(checked by digest before reporting).\n"
markdown = "#{header}\n#{report.join("\n")}\n"
puts markdown
name = "#{RUBY_VERSION}-#{runtime['yjit'] ? 'yjit' : 'interp'}-new-vs-roda"
results_dir = File.expand_path(ENV.fetch("RESULTS", File.join(HERE, "results")))
FileUtils.mkdir_p(results_dir)
File.write(File.join(results_dir, "#{name}.md"), markdown)
File.write(File.join(results_dir, "#{name}.json"), JSON.pretty_generate(runtime.merge(requests: data)))
