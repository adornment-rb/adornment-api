# frozen_string_literal: true

# Request worker: one implementation (IMPL=new|roda) per process. Builds benchmarks/apps.rb
# (IMPL=roda: its hand-written Roda version, benchmarks/roda_app.rb), checks every case's response,
# then measures each case: iterations per second (benchmark-ips) and objects allocated per request.
# Prints one JSON line. Driven by benchmarks/compare.rb.
#
#   IMPL=new ruby benchmarks/requests.rb
require_relative "support"
BenchSupport.load!
require "benchmark/ips"
require "digest"
require "rack/mock"

APP = BenchSupport.requests_app
JSON_BODY = { input: '{"name":"lamp","price":12.5,"tags":["a"],"dims":{"w":1,"h":2}}', "CONTENT_TYPE" => "application/json" }.freeze
BAD_BODY = { input: '{"price":"cheap","tags":"x","dims":{"w":"y"}}', "CONTENT_TYPE" => "application/json" }.freeze
BEARER = { "HTTP_AUTHORIZATION" => "Bearer good", "HTTP_X_KEY" => "k" }.freeze

# name => [method, path, env options, expected status]
CASES = {
  "GET /ping (no parameters)" => ["GET", "/ping", {}, 200],
  "GET /items/{id} (path + Dep)" => ["GET", "/items/3", {}, 200],
  "GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes)" => ["GET", "/service-name/offices/1/services/7", {}, 200],
  "GET /search (query list, header, cookie, list output)" =>
    ["GET", "/search?q=item&limit=5&tags=a&tags=c", { "HTTP_X_TRACE" => "t1", "HTTP_COOKIE" => "locale=de" }, 200],
  "POST /items (JSON body model)" => ["POST", "/items", JSON_BODY, 201],
  "GET /me (scheme + dependency class)" => ["GET", "/me", BEARER, 200],
  "GET /scoped (SecurityScopes + dependencies:)" => ["GET", "/scoped", BEARER, 200],
  "POST /items invalid (422, 4 errors)" => ["POST", "/items", BAD_BODY, 422],
  "GET /items/{id} missing (declared 404)" => ["GET", "/items/99", {}, 404]
}.to_h { |name, (method, path, options, status)| [name, [Rack::MockRequest.env_for(path, { method: method }.merge(options)).freeze, status]] }.freeze

# A fresh, rewindable copy of the env: Rack memoizes into the env and reads rack.input.
def fresh(env)
  copy = env.dup
  input = env["rack.input"] # Rack 3's env_for leaves it out without a body
  copy["rack.input"] = StringIO.new(input.string) if input
  copy
end

def call(env)
  status, _headers, body = APP.call(env)
  text = +""
  body.each { |chunk| text << chunk }
  body.close if body.respond_to?(:close)
  [status, text]
end

# Every case must answer the same in both implementations: the driver compares these digests.
checks = CASES.to_h do |name, (env, expected)|
  status, text = call(fresh(env))
  raise "#{name}: expected #{expected}, got #{status} #{text}" unless status == expected

  [name, Digest::SHA256.hexdigest("#{status} #{text}")[0, 16]]
end

# Prepare request environments before counting: only the app call and body consumption count.
def allocations(env, count = 2_000)
  envs = Array.new(count) { fresh(env) }
  BenchSupport.allocations_per_request(envs) { |request_env| call(request_env) }
end

warmup = Float(ENV.fetch("WARMUP", "1"))
time = Float(ENV.fetch("TIME", "3"))
raise ArgumentError, "WARMUP must be finite and non-negative" unless warmup.finite? && warmup >= 0
raise ArgumentError, "TIME must be finite and positive" unless time.finite? && time.positive?

results = CASES.to_h do |name, (env, _)|
  call(fresh(env)) # first call outside the measurement
  report = Benchmark.ips(quiet: true) do |x|
    x.config(warmup: warmup, time: time)
    x.report(name) { call(fresh(env)) }
  end
  entry = report.entries.first
  [name, { ips: entry.stats.central_tendency, error: entry.stats.error, allocations: allocations(env) }]
end

puts JSON.generate(BenchSupport.runtime.merge(checks: checks, results: results))
