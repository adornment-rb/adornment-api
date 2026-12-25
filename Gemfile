# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "benchmark-ips", "~> 2.14"
gem "dry-schema", "~> 1.13"     # optional integration: adornment/api/dry
gem "dry-validation", "~> 1.10"
gem "json_schemer", "~> 2.4"    # OpenAPI 3.1 validation in specs
gem "rack-session", ">= 2.1.2"  # Rack::Session::Cookie on Rack 3 (specs, shop example)
gem "rack-test", "~> 2.2"       # the shop example's own suite
gem "rack-unreloader", "~> 2.1" # code reloading in the shop example (development only)
gem "rackup", "~> 2.1"
gem "rake", "~> 13.0"
gem "roda", "~> 3.100"          # benchmarks and their specs
gem "rspec", "~> 3.13"
gem "simplecov", "~> 1.2", require: false # COVERAGE=1
gem "webrick", "~> 1.8"
gem "zeitwerk", "~> 2.7" # loads the app that `adorn new` writes (spec/api/cli_spec.rb)

# Lint and type signatures only: `BUNDLE_WITH=tooling bundle install`.
group :tooling, optional: true do
  gem "rbs", "~> 4.2"
  gem "rubocop", "~> 1.90"
end
