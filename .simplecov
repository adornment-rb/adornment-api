# frozen_string_literal: true

# Read by `require "simplecov"` in spec/spec_helper.rb (`COVERAGE=1 bundle exec rspec`): every line and
# branch of lib/ runs in the suite. The report is coverage/index.html.
SimpleCov.configure do
  cover "lib/**/*.rb"
  skip "lib/adornment/api/version.rb" # Bundler has read it, for the gemspec, before counting starts
  coverage(:line) { minimum 100 }
  coverage(:branch) { minimum 100 }
end
