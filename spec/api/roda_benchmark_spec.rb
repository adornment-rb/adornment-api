# frozen_string_literal: true

require "rack/mock"

# benchmarks/roda_app.rb is the request benchmark app hand-written in Roda. The comparison is only
# fair if both apps do the same checks, so the Roda app must answer every request like the
# adornment-api app: the benchmark cases, and the failures each check produces.
RSpec.describe "the Roda benchmark app" do
  before(:all) do
    Object.const_set(:NS, Adornment::API) unless defined?(NS) # benchmarks/apps.rb is written against NS
    require_relative "../../benchmarks/apps"
    require_relative "../../benchmarks/roda_app"
  end

  json = { "CONTENT_TYPE" => "application/json" }
  bearer = { "HTTP_AUTHORIZATION" => "Bearer good", "HTTP_X_KEY" => "k" }
  cases = {
    # the benchmark cases (benchmarks/requests.rb)
    "ping" => ["GET", "/ping", {}],
    "item" => ["GET", "/items/3", {}],
    "nested route" => ["GET", "/service-name/offices/1/services/7", {}],
    "search" => ["GET", "/search?q=item&limit=5&tags=a&tags=c", { "HTTP_X_TRACE" => "t1", "HTTP_COOKIE" => "locale=de" }],
    "create" => ["POST", "/items", json.merge(input: '{"name":"lamp","price":"12.5","tags":["a"],"dims":{"w":1,"h":2}}')],
    "me" => ["GET", "/me", bearer],
    "scoped" => ["GET", "/scoped", bearer],
    "create invalid" => ["POST", "/items", json.merge(input: '{"price":"cheap","tags":"x","dims":{"w":"y"}}')],
    "item missing" => ["GET", "/items/99", {}],
    # every other check
    "filler" => ["GET", "/filler3/5", {}],
    "filler negative" => ["GET", "/filler49/-2", {}],
    "filler not an integer" => ["GET", "/filler0/x", {}],
    "unknown route" => ["GET", "/nope", {}],
    "unknown nested route" => ["GET", "/service-name/offices/1", {}],
    "unknown route below a known one" => ["GET", "/items/3/4", {}],
    "trailing slash" => ["GET", "/ping/", {}],
    "HEAD" => ["HEAD", "/ping", {}],
    "method not allowed" => ["POST", "/ping", {}],
    "method not allowed on a body route" => ["GET", "/items", {}],
    "item id not an integer" => ["GET", "/items/x", {}],
    "item id with a sign" => ["GET", "/items/+3", {}],
    "nested route, both ids invalid" => ["GET", "/service-name/offices/a/services/b", {}],
    "search defaults" => ["GET", "/search", {}],
    "search limit above le" => ["GET", "/search?limit=101", {}],
    "search limit not an integer, repeated q, tags[]" => ["GET", "/search?limit=x&q=a&q=item1&tags[]=b", {}],
    "search repeated limit" => ["GET", "/search?limit=2&limit=3&tags[]=b&tags=a", {}],
    # set directly: Ruby 3.3's URI parser rejects this query in Rack::MockRequest.env_for
    "search malformed query" => ["GET", "/search", { "QUERY_STRING" => "a=%E0%A4%A" }],
    "search nested query keys" => ["GET", "/search?a[b]=1&a[]=2", {}],
    "no body" => ["POST", "/items", {}],
    "blank body" => ["POST", "/items", json.merge(input: "  ")],
    "malformed JSON" => ["POST", "/items", json.merge(input: "{x")],
    "wrong media type" => ["POST", "/items", { "CONTENT_TYPE" => "text/plain", input: "{}" }],
    "JSON suffix media type" => ["POST", "/items", { "CONTENT_TYPE" => "application/vnd.api+json", input: '{"name":"a","price":1,"dims":{"w":1,"h":2}}' }],
    "body not an object" => ["POST", "/items", json.merge(input: "[1]")],
    "body field types" => ["POST", "/items", json.merge(input: '{"name":1,"price":2,"note":null,"tags":[1,"b",null],"dims":[]}')],
    "body nulls" => ["POST", "/items", json.merge(input: '{"name":null,"price":null,"tags":null,"dims":{"w":1.0,"h":1.5},"note":3}')],
    "body empty object" => ["POST", "/items", json.merge(input: "{}")],
    "body extra keys" => ["POST", "/items", json.merge(input: '{"name":"a","price":1e2,"dims":{"w":"2","h":3},"note":"n","x":1}')],
    "no credentials" => ["GET", "/me", {}],
    "not a bearer" => ["GET", "/me", { "HTTP_AUTHORIZATION" => "Basic x" }],
    "lowercase bearer" => ["GET", "/me", { "HTTP_AUTHORIZATION" => "bearer   good " }],
    "unknown token (500)" => ["GET", "/me", { "HTTP_AUTHORIZATION" => "Bearer nope" }],
    "empty token (500)" => ["GET", "/me", { "HTTP_AUTHORIZATION" => "Bearer " }],
    "scoped without credentials" => ["GET", "/scoped", {}],
    "scoped without the API key" => ["GET", "/scoped", { "HTTP_AUTHORIZATION" => "Bearer good" }],
    "scoped without the bearer" => ["GET", "/scoped", { "HTTP_X_KEY" => "k" }]
  }

  def answer(app, method, path, options)
    errors = StringIO.new
    env = Rack::MockRequest.env_for(path, { method: method, "rack.errors" => errors }.merge(options))
    status, headers, body = app.call(env)
    text = +""
    body.each { |chunk| text << chunk }
    body.close if body.respond_to?(:close)
    compared = headers.to_h.transform_keys(&:downcase).slice("content-type", "www-authenticate", "allow")
    [status, compared, text, errors.string.empty?]
  end

  cases.each do |name, (method, path, options)|
    it "answers #{name} like the adornment-api app" do
      expected = answer(BenchApps::APP, method, path, options)
      expect(answer(RodaBench::APP, method, path, options)).to eq(expected)
    end
  end

  it "covers every status the app answers" do
    statuses = cases.values.map { |(method, path, options)| answer(BenchApps::APP, method, path, options).first }
    expect(statuses.uniq.sort).to eq([200, 201, 401, 404, 405, 422, 500])
  end
end
