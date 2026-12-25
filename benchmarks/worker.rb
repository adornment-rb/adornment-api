# frozen_string_literal: true

# What the workers (requests.rb, boot.rb) share. A worker measures one app in a process of its own,
# without Bundler, and prints one JSON line: adornment-api from this folder, or with IMPL=roda the
# request app written by hand in Roda.
module Worker
  extend self

  ROOT = File.expand_path("..", __dir__)

  # @return [Float] milliseconds
  def time
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) * 1000
  end

  def require_api
    $LOAD_PATH.unshift(File.join(ROOT, "lib"), *lib_paths("adornment-core"), *lib_paths("adornment-model"))
    require "adornment/api"
  end

  # @return [#call] the app the requests go to
  def requests_app
    if ENV["IMPL"] == "roda"
      require_relative "roda_app"
      return RodaBench::APP
    end
    require_api
    require_relative "apps"
    BenchApps::APP
  end

  # @return [Hash{String => String}] the Ruby and the gems that were measured
  def versions
    gems = { "ruby" => RUBY_DESCRIPTION, "rack" => Rack.release }
    return gems.merge("roda" => Roda::RodaVersion) if defined?(Roda)

    gems.merge("adornment-core" => Adornment::Core::VERSION, "adornment-model" => Adornment::Model::VERSION,
               "adornment-api" => Adornment::API::VERSION)
  end

  private

  # The checkout beside this one, or else the installed gem.
  def lib_paths(gem)
    checkout = File.expand_path("../#{gem}/lib", ROOT)
    File.directory?(checkout) ? [checkout] : Gem::Specification.find_by_name(gem).full_require_paths
  end
end
