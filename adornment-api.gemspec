# frozen_string_literal: true

require_relative "lib/adornment/api/version"

Gem::Specification.new do |spec|
  spec.name = "adornment-api"
  spec.version = Adornment::API::VERSION
  spec.authors = ["Yaroslav Zahoruiko"]
  spec.email = ["zahoruiko.yaroslav@gmail.com"]

  spec.summary = "Typed HTTP APIs for Rack, declared with adornment-core annotations."
  spec.description = <<~DESC
    Turns plain Ruby classes with annotated methods into a Rack application. Routes,
    parameters (`Params id: Path[Integer]`), outputs and errors are method annotations above
    `def`; models are adornment-model classes (or any registered schema adapter). Everything is
    checked and compiled when the app is built, exported as OpenAPI 3.1, and served without
    reflection. Never wraps user methods.
  DESC
  spec.homepage = "https://github.com/adornment-rb/adornment-api"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"
  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["changelog_uri"] = "#{spec.homepage}/blob/main/CHANGELOG.md"
  spec.metadata["bug_tracker_uri"] = "#{spec.homepage}/issues"
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.files = Dir["lib/**/*.{rb,erb}", "exe/*", "sig/**/*.rbs", "README.md", "CHANGELOG.md", "LICENSE"]
  spec.require_paths = ["lib"]
  spec.bindir = "exe"
  spec.executables = ["adorn"]

  spec.add_dependency "adornment-core", "~> 0.1", ">= 0.1.3"
  spec.add_dependency "adornment-model", "~> 0.2", ">= 0.2.3"
  spec.add_dependency "rack", ">= 2.2", "< 4"
end
