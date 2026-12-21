# frozen_string_literal: true

# Boot worker: one app (BOOT_APP) per process, IMPL=new. Prints one JSON line.
# Driven by benchmarks/before_after.rb.
#
# - shop:          examples/shop
# - endpoints-200: 200 endpoint classes in one file, each with a Path, a Query and a Header parameter
#
# require: requiring the implementation; define: loading the app's classes; build: App.new
# (parameter reading, compilation, OpenAPI document); retained: live heap slots and
# ObjectSpace.memsize_of_all bytes added by define + build (after full GCs); rss: after boot.
#
#   IMPL=new BOOT_APP=shop ruby benchmarks/boot.rb
require_relative "support"
required = BenchSupport.load!
require "objspace"
require "fileutils"
require "digest"

ENDPOINTS = 200

def endpoints_source
  classes = Array.new(ENDPOINTS) do |i|
    <<~RUBY
      class BootBench#{i}Out
        include Adornment::Model[extra: :forbid]

        Field Integer
        attr_reader :id
      end

      class BootBench#{i}Endpoint
        include NS::Endpoint

        Get "/bench#{i}/{id}"
        Output BootBench#{i}Out
        Params id: Path[Integer], limit: Query[Integer, default: 10], trace: Header[Optional[String], default: nil]
        def show(id:, limit:, trace:) = { id: id }
      end
    RUBY
  end
  "# frozen_string_literal: true\n\n#{classes.join("\n")}"
end

clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
label = ENV.fetch("BOOT_APP")
raise ArgumentError, "BOOT_APP must be shop or endpoints-200" unless %w[shop endpoints-200].include?(label)

source = nil
if label == "endpoints-200"
  dir = File.join(BenchSupport::API, "tmp", "bench") # generated files stay inside the package
  FileUtils.mkdir_p(dir)
  source = File.join(dir, "endpoints_#{Process.pid}.rb")
  at_exit { FileUtils.rm_f(source) }
  File.write(source, endpoints_source)
end

3.times { GC.start(full_mark: true, immediate_sweep: true) }
live = GC.stat(:heap_live_slots)
bytes = ObjectSpace.memsize_of_all
t1 = clock.call
if label == "shop"
  load BenchSupport.impl.fetch(:shop)
  t2 = clock.call
  app = Shop.app
else
  load source
  t2 = clock.call
  classes = Array.new(ENDPOINTS) { |i| Object.const_get(:"BootBench#{i}Endpoint") }
  app = Class.new(NS::App) { mount(*classes) }.new
end
t3 = clock.call
3.times { GC.start(full_mark: true, immediate_sweep: true) }
raise "#{label}: no OpenAPI document" unless app.openapi

result = BenchSupport.runtime.merge(
  app: label, routes: app.operations.size, require_ms: required * 1000, define_ms: (t2 - t1) * 1000,
  build_ms: (t3 - t2) * 1000, objects: GC.stat(:heap_live_slots) - live, bytes: ObjectSpace.memsize_of_all - bytes,
  rss_mb: Integer(`ps -o rss= -p #{Process.pid}`.strip) / 1024.0,
  openapi: Digest::SHA256.hexdigest(JSON.generate(app.openapi))[0, 16]
)
puts JSON.generate(result)
