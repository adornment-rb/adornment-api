# frozen_string_literal: true

# Requests: adornment-api (apps.rb) against the same app written by hand in Roda (roda_app.rb).
# "change" is Roda's requests per second against adornment-api's.
#
#   ruby [--yjit] benchmarks/compare.rb
#   REQUEST_RUNS=5 TIME=3 RESULTS=/tmp/benchmarks ruby benchmarks/compare.rb
require_relative "driver"
extend Driver

count = runs("REQUEST_RUNS", 3)
results = rounds(count, %w[adornment-api Roda]) do |side|
  measure(File.join(__dir__, "requests.rb"), "IMPL" => side.downcase)
end
different = different_answers(results)
raise "the apps do not answer alike: #{different.join(', ')}" unless different.empty?

report("adornment-api-vs-roda",
       heading("adornment-api and Roda", results),
       "## Requests (medians of #{count} processes)",
       requests_table(results))
