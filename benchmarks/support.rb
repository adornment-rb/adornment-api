# frozen_string_literal: true

# Loads one implementation into this process, by IMPL:
# - "new": adornment-api (this package) on adornment-core;
# - "roda": no adornment code: the request app hand-written in Roda (benchmarks/roda_app.rb), for
#   requests only.
#
# Every measurement runs one implementation per process. Both are loaded without Bundler, from the
# same installed gems (rack, json), so they run against the same dependency versions.
module BenchSupport
  API = File.expand_path("..", __dir__)

  # adornment-core and adornment-model: checkouts next to this one when there are any, otherwise
  # the installed gems.
  def self.lib_paths(name)
    checkout = File.expand_path("../../#{name}/lib", __dir__)
    File.directory?(checkout) ? [checkout] : Gem::Specification.find_by_name(name).full_require_paths
  end

  IMPLS = {
    "new" => { load_path: [File.join(API, "lib"), *lib_paths("adornment-core"), *lib_paths("adornment-model")],
               require: "adornment/api",
               namespace: "Adornment::API", shop: File.join(API, "examples/shop/app.rb") },
    "roda" => { load_path: [], require: "roda", namespace: nil, requests_app: "roda_app" }
  }.freeze

  extend self

  def impl = IMPLS.fetch(ENV.fetch("IMPL"))

  # @return [Float] seconds to require the implementation
  def load!
    $LOAD_PATH.unshift(*impl.fetch(:load_path))
    clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    require impl.fetch(:require)
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - clock
    Object.const_set(:NS, Object.const_get(impl.fetch(:namespace))) if impl.fetch(:namespace)
    elapsed
  end

  # @return [Object] the request benchmark app (benchmarks/apps.rb, or the Roda app)
  def requests_app
    require_relative impl.fetch(:requests_app, "apps")
    impl.fetch(:namespace) ? BenchApps::APP : RodaBench::APP
  end

  # Counts allocations while processing prepared requests, excluding environment setup.
  def allocations_per_request(envs, &)
    raise ArgumentError, "at least one request is required" if envs.empty?

    before = GC.stat(:total_allocated_objects)
    envs.each(&)
    ((GC.stat(:total_allocated_objects) - before) / envs.size.to_f).round(1)
  end

  def runtime
    { ruby: RUBY_DESCRIPTION, yjit: (defined?(RubyVM::YJIT) && RubyVM::YJIT.enabled?) || false, rack: Rack.release,
      impl: ENV.fetch("IMPL"), roda: defined?(Roda::RodaVersion) ? Roda::RodaVersion : nil }.compact
  end
end
