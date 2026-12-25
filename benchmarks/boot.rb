# frozen_string_literal: true

# Worker: boots one app and measures the time to require adornment-api, to define the app's classes
# and to build it (App.new), and the memory it keeps. Run by before_after.rb.
#
#   BOOT_APP=shop ruby benchmarks/boot.rb            # examples/shop
#   BOOT_APP=endpoints-200 ruby benchmarks/boot.rb   # 200 endpoint classes with three parameters each
require_relative "worker"
require_ms = Worker.time { Worker.require_api }

require "digest"
require "objspace"
require "tempfile"

ENDPOINTS = 200

# The source of the 200 endpoints, in a file: an app loads its classes from files.
def endpoints_file
  classes = Array.new(ENDPOINTS) do |i|
    <<~RUBY
      class BootBench#{i}Out
        include Adornment::Model[extra: :forbid]

        Field Integer
        attr_reader :id
      end

      class BootBench#{i}Endpoint
        include Adornment::API::Endpoint

        Get "/bench#{i}/{id}"
        Output BootBench#{i}Out
        Params id: Path[Integer], limit: Query[Integer, default: 10], trace: Header[Optional[String], default: nil]
        def show(id:, limit:, trace:) = { id: id }
      end
    RUBY
  end
  file = Tempfile.new(%w[endpoints .rb])
  file.write("# frozen_string_literal: true\n\n#{classes.join("\n")}")
  file.close
  file
end

# What is alive: objects, and the bytes they take.
def retained
  3.times { GC.start(full_mark: true, immediate_sweep: true) }
  [GC.stat(:heap_live_slots), ObjectSpace.memsize_of_all]
end

case label = ENV.fetch("BOOT_APP")
when "shop"
  define = -> { load File.join(Worker::ROOT, "examples/shop/app.rb") }
  build = -> { Shop.app }
when "endpoints-200"
  source = endpoints_file
  define = -> { load source.path }
  build = lambda do
    endpoints = Array.new(ENDPOINTS) { |i| Object.const_get(:"BootBench#{i}Endpoint") }
    Class.new(Adornment::API::App) { mount(*endpoints) }.new
  end
else raise ArgumentError, "BOOT_APP must be shop or endpoints-200, got #{label}"
end

objects, bytes = retained
app = nil
define_ms = Worker.time(&define)
build_ms = Worker.time { app = build.call }
objects_after, bytes_after = retained

puts JSON.generate(
  **Worker.versions, require_ms: require_ms, define_ms: define_ms, build_ms: build_ms,
                     objects: objects_after - objects, bytes: bytes_after - bytes,
                     rss_mb: Integer(`ps -o rss= -p #{Process.pid}`.strip) / 1024.0,
                     openapi: Digest::SHA256.hexdigest(JSON.generate(app.openapi))[0, 16]
)
