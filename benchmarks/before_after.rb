# frozen_string_literal: true

# Two checkouts of adornment-api, such as a commit and the working tree: boot, memory and requests.
# Each side runs its own workers and apps. "change" is after against before.
#
#   mkdir -p /scratch/adornment-api && git archive main | tar -x -C /scratch/adornment-api
#   BEFORE=/scratch/adornment-api ruby [--yjit] benchmarks/before_after.rb
#
# A side uses the adornment-core and adornment-model folders beside it, or else the installed gems:
# the report names their versions. AFTER is this checkout unless it is set.
require_relative "driver"
extend Driver

FOLDERS = { "before" => ENV.fetch("BEFORE"), "after" => ENV.fetch("AFTER", File.join(__dir__, "..")) }.freeze
BOOT_APPS = %w[shop endpoints-200].freeze
BOOT_NUMBERS = { "require_ms" => "require, ms", "define_ms" => "define the classes, ms", "build_ms" => "App.new, ms",
                 "objects" => "objects kept", "bytes" => "bytes kept", "rss_mb" => "RSS, MB" }.freeze

def worker(side, script) = File.expand_path("benchmarks/#{script}", FOLDERS.fetch(side))

def boot_rows(app, results)
  before, after = results.each_value.map { |side| medians(side.map { |result| result.slice(*BOOT_NUMBERS.keys) }) }
  BOOT_NUMBERS.map { |key, label| [app, label, before[key].round(1), after[key].round(1), change(before[key], after[key])] }
end

boot_count = runs("BOOT_RUNS", 11)
request_count = runs("REQUEST_RUNS", 3)
boots = BOOT_APPS.to_h do |app|
  [app, rounds(boot_count, FOLDERS.keys) { |side| measure(worker(side, "boot.rb"), "BOOT_APP" => app) }]
end
requests = rounds(request_count, FOLDERS.keys) { |side| measure(worker(side, "requests.rb")) }

documents = boots.reject { |_, results| results.values.flatten.map { |result| result["openapi"] }.uniq.one? }.keys
report(ENV.fetch("NAME", "before-vs-after"),
       heading("Before and after", requests),
       "## Boot (medians of #{boot_count} processes)",
       table(%w[app measured before after change], boots.flat_map { |app, results| boot_rows(app, results) }),
       "## Requests (medians of #{request_count} processes)",
       requests_table(requests),
       "Different answers: #{different_answers(requests).join(', ').then { |names| names.empty? ? 'none' : names }}. " \
       "Different OpenAPI documents: #{documents.empty? ? 'none' : documents.join(', ')}.")
