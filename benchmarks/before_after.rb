# frozen_string_literal: true

# Two versions of this repository against each other (e.g. a commit before a change and the
# working tree): each side runs its own benchmarks/boot.rb and benchmarks/requests.rb, so each
# uses its own syntax and app. One fresh process per measurement, the sides interleaved, medians.
# Unlike compare.rb, different responses or OpenAPI documents are listed, not treated as errors
# (use it when a change alters them on purpose).
#
#   mkdir -p /scratch/before && git archive <commit> | tar -x -C /scratch/before
#   BEFORE=/scratch/before AFTER=.. LABEL="<commit>" ruby benchmarks/before_after.rb [--yjit]
#
# BEFORE and AFTER are checkouts that contain adornment-core/ and adornment-api/. Writes
# benchmarks/results/<ruby>-<interp|yjit>-<NAME, default before-vs-after>.md and prints it.
require_relative "../../benchmarks/support"
extend BenchmarkSupport

require "fileutils"

HERE = __dir__
DIRS = { "before" => File.expand_path(ENV.fetch("BEFORE")), "after" => File.expand_path(ENV.fetch("AFTER", File.join(__dir__, "../.."))) }.freeze
LABEL = ENV.fetch("LABEL", "before")
YJIT = ARGV.include?("--yjit")
BOOT_RUNS = positive_integer("BOOT_RUNS", 11)
REQUEST_RUNS = positive_integer("REQUEST_RUNS", 3)
SIDES = %w[before after].freeze

def worker(side, script, env)
  dir = File.join(DIRS.fetch(side), "adornment-api")
  json_result(File.join(dir, "benchmarks", script), env: { "IMPL" => "new" }.merge(env), yjit: YJIT, chdir: dir)
end

def change(old, new, lower_is_better:)
  pct = (new - old) / old.to_f * 100
  better = lower_is_better ? pct.negative? : pct.positive?
  verdict = if pct.abs < 3 then "(~same)"
            elsif better then "better"
            else "worse"
            end
  format("%<pct>+.0f%% %<verdict>s", pct: pct, verdict: verdict)
end

out = []
boot = Hash.new { |h, k| h[k] = [] }
BOOT_RUNS.times do
  %w[shop endpoints-200].each { |app| SIDES.each { |side| boot[[side, app]] << worker(side, "boot.rb", { "BOOT_APP" => app }) } }
end
runtime = boot.values.first.first
out << "# #{runtime['ruby']}, YJIT #{YJIT ? 'on' : 'off'}, Rack #{runtime['rack']}\n"
out << "before = #{LABEL} (#{DIRS['before']}), after = #{DIRS['after']}. " \
       "Measured #{Time.now.utc.strftime('%Y-%m-%d %H:%M UTC')}, load average: #{load_average || 'unavailable'}.\n"
out << "## Boot (median of #{BOOT_RUNS} processes per cell)\n"
out << "| app | metric | before | after | change |"
out << "|---|---|---|---|---|"
%w[shop endpoints-200].each do |app|
  { "require_ms" => "require ms", "define_ms" => "define ms", "build_ms" => "App.new ms", "objects" => "retained objects",
    "bytes" => "retained KB", "rss_mb" => "RSS MB" }.each do |key, label|
    old = median(boot[["before", app]].map { |r| r[key] })
    new = median(boot[["after", app]].map { |r| r[key] })
    if key == "bytes"
      old /= 1024.0
      new /= 1024.0
    end
    digits = key.end_with?("ms") || key == "rss_mb" ? 1 : 0
    routes = boot[["after", app]].first["routes"]
    out << "| #{app} (#{routes} routes) | #{label} | #{old.round(digits)} | #{new.round(digits)} | #{change(old, new, lower_is_better: true)} |"
  end
end
docs = %w[shop endpoints-200].to_h { |app| [app, SIDES.map { |side| boot[[side, app]].map { |r| r["openapi"] }.uniq }] }
out << "\nOpenAPI digests (before / after): #{docs.map { |app, d| "#{app} #{d.inspect}" }.join('; ')}"

runs = Hash.new { |h, k| h[k] = [] }
REQUEST_RUNS.times { SIDES.each { |side| runs[side] << worker(side, "requests.rb", {}) } }
out << "\n## Requests (median of #{REQUEST_RUNS} processes per cell; each a benchmark-ips run)\n"
out << "| case | before req/s | after req/s | change | before alloc/req | after alloc/req | same response |"
out << "|---|---|---|---|---|---|---|"
runs["after"].first["results"].each_key do |name|
  old = runs["before"].map { |r| r["results"][name] }
  new = runs["after"].map { |r| r["results"][name] }
  oi = median(old.map { |r| r["ips"] })
  ni = median(new.map { |r| r["ips"] })
  same = runs["before"].first["checks"][name] == runs["after"].first["checks"][name] ? "yes" : "no"
  out << "| #{name} | #{oi.round} | #{ni.round} | #{change(oi, ni, lower_is_better: false)} | " \
         "#{median(old.map { |r| r['allocations'] })} | #{median(new.map { |r| r['allocations'] })} | #{same} |"
end
errors = runs.to_h { |side, rs| [side, rs.flat_map { |r| r["results"].values.map { |v| (v["error"] / v["ips"] * 100).round(1) } }.max] }
out << "\nLargest benchmark-ips error: #{errors.map { |s, e| "#{s} ±#{e}%" }.join(', ')}"
markdown = "#{out.join("\n")}\n"
puts markdown
results_dir = File.expand_path(ENV.fetch("RESULTS", File.join(HERE, "results")))
FileUtils.mkdir_p(results_dir)
NAME = ENV.fetch("NAME", "before-vs-after") # another NAME keeps earlier reports
File.write(File.join(results_dir, "#{RUBY_VERSION}-#{YJIT ? 'yjit' : 'interp'}-#{NAME}.md"), markdown)
