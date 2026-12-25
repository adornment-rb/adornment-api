# frozen_string_literal: true

# Worker: sends every request of cases.rb to one app, checks the answers, and measures requests per
# second (benchmark-ips) and the objects a request allocates. Run by compare.rb and before_after.rb.
#
#   [IMPL=roda] [TIME=3] [WARMUP=1] ruby benchmarks/requests.rb
require_relative "worker"
APP = Worker.requests_app

require "benchmark/ips"
require "digest"
require "json"
require "rack/mock"
require_relative "cases"

TIMES = { warmup: Float(ENV.fetch("WARMUP", 1)), time: Float(ENV.fetch("TIME", 3)) }.freeze
COUNTED = 2_000 # requests an allocation count is the average of

# A copy for one request: Rack keeps what it parsed in the env, and reads its input once.
def fresh(env)
  input = env["rack.input"] or return env.dup # Rack 3 has none without a body
  env.merge("rack.input" => StringIO.new(input.string))
end

def answer(env)
  status, _headers, body = APP.call(env)
  text = +""
  body.each { |chunk| text << chunk }
  body.close if body.respond_to?(:close)
  [status, text]
end

# A digest of the answer, by which the drivers tell whether two apps answered alike.
def check(name, env, expected)
  status, text = answer(fresh(env))
  raise "#{name}: expected #{expected}, got #{status} #{text}" unless status == expected

  Digest::SHA256.hexdigest("#{status} #{text}")[0, 16]
end

def speed(env)
  report = Benchmark.ips(quiet: true) do |x|
    x.config(**TIMES)
    x.report { answer(fresh(env)) }
  end
  stats = report.entries.first.stats
  { ips: stats.central_tendency, error: stats.error }
end

def allocations(env)
  envs = Array.new(COUNTED) { fresh(env) } # not counted
  before = GC.stat(:total_allocated_objects)
  envs.each { |each| answer(each) }
  ((GC.stat(:total_allocated_objects) - before) / COUNTED.to_f).round(1)
end

envs = BenchCases::ALL.transform_values do |(method, path, options, _status)|
  Rack::MockRequest.env_for(path, { method: method, **options }).freeze
end
# Every request once before any is measured: YJIT compiles for what the app has seen, and code compiled
# for the first case alone serves the others up to a third slower. A server sees all of them.
checks = envs.to_h { |name, env| [name, check(name, env, BenchCases::ALL.fetch(name).last)] }
results = envs.transform_values { |env| { **speed(env), allocations: allocations(env) } }
puts JSON.generate({ **Worker.versions, checks: checks, results: results })
