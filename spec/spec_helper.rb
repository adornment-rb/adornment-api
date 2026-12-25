# frozen_string_literal: true

if ENV["COVERAGE"] == "1"
  require "simplecov" # its settings are in .simplecov
  SimpleCov.start # before the gem: only what loads after this is counted
end

require "fileutils"

# Temporary files (Rack's multipart uploads, generated sources) stay inside this package.
ENV["TMPDIR"] = File.expand_path("../tmp", __dir__)
FileUtils.mkdir_p(ENV.fetch("TMPDIR"))

require "adornment/api"
require "rack/mock"
require "rack/lint"
require "rack/session/cookie"

# The suite must exercise this package: adornment-api from this folder's lib/, on adornment-core.
LIB = File.expand_path("../lib", __dir__)
unless $LOADED_FEATURES.grep(%r{/adornment/api\.rb\z}).all? { |path| path.start_with?(LIB) } &&
       Adornment::API.method(:generate_unique_id).source_location.first.start_with?(LIB)
  abort "spec_helper: adornment-api was not loaded from #{LIB}"
end

R = Adornment::API
ANY = Adornment::Model::Any

# Test models: anonymous Model classes built from a field list (`extra: :forbid`).
# `Models.build(name: String, note: Models.opt(String))`: an anonymous Model class with one `Field`
# reader per keyword (`opt(T)`: `Optional[T]`, default nil). Name it with stub_const, as `class` would.
module Models
  Opt = Data.define(:type)

  def self.opt(type) = Opt.new(type: type)

  def self.build(**fields)
    klass = Class.new
    klass.include(Adornment::Model[extra: :forbid])
    fields.each do |name, type|
      if type.is_a?(Opt)
        klass.Field(type.type.is_a?(Adornment::Model::Optional::Type) ? type.type : R::Optional[type.type], default: nil)
      else
        klass.Field(type)
      end
      klass.attr_reader(name)
    end
    klass
  end
end

module AppHelpers
  # A named endpoint class whose body is evaluated in a block. Block bodies resolve constants
  # lexically, so write `R::AnyOf` there (a keyword `class` body can say `AnyOf`).
  def endpoint(name = "TestEndpoint", &body)
    klass = Class.new
    stub_const(name, klass)
    klass.include(R::Endpoint)
    klass.class_eval(&body) if body
    klass
  end

  # Builds an app class mounting the endpoints, then the app. `stub:` maps dependency classes to
  # objects; other keywords are `App[...]` configuration.
  def build(*endpoints, stub: {}, strict: false, **config)
    app_class(*endpoints, stub: stub, strict: strict, **config).new
  end

  def app_class(*endpoints, stub: {}, **config)
    Class.new(R::App[**config]) do
      mount(*endpoints)
      stub.each { |klass, object| stub(klass, object) }
    end
  end

  # Rack::Session::Cookie options for the installed Rack (rack-session on Rack 3, built in on Rack 2).
  SESSION_OPTIONS = {
    2 => { key: "app.session", secret: "s" * 64, coder: Rack::Session::Cookie::Base64::JSON.new },
    3 => { key: "app.session", secrets: "s" * 64, serialize_json: true }
  }.fetch(Rack.release.to_i).freeze

  # `app` behind a cookie session.
  def with_session(app)
    Rack::Builder.new do
      use Rack::Session::Cookie, **SESSION_OPTIONS
      run app
    end
  end

  # Issues a request through Rack::Lint. `json:` sends a JSON body.
  def request(app, method, path, json: nil, env: {})
    env = env.dup
    if json
      env[:input] = json.is_a?(String) ? json : JSON.generate(json)
      env["CONTENT_TYPE"] ||= "application/json"
    end
    Rack::MockRequest.new(Rack::Lint.new(app)).request(method.to_s.upcase, path, env)
  end

  def body_of(response) = JSON.parse(response.body)

  # A multipart/form-data env: `parts` are [name, value] pairs, a value being a String or
  # [filename, content, content_type] for a file. Names repeat as written (`files[]` twice).
  def multipart(parts)
    boundary = "AdornmentBoundary"
    body = parts.map do |name, value|
      if value.is_a?(Array)
        filename, content, type = value
        "--#{boundary}\r\ncontent-disposition: form-data; name=\"#{name}\"; filename=\"#{filename}\"\r\n" \
          "content-type: #{type || 'text/plain'}\r\n\r\n#{content}\r\n"
      else
        "--#{boundary}\r\ncontent-disposition: form-data; name=\"#{name}\"\r\n\r\n#{value}\r\n"
      end
    end.join + "--#{boundary}--\r\n"
    { input: body, "CONTENT_TYPE" => "multipart/form-data; boundary=#{boundary}" }
  end

  # Set-Cookie values as an Array: Rack 3 sends an Array, Rack 2 one String joined by newlines.
  def response_cookies(response) = Array(response.headers["set-cookie"]).flat_map { |v| v.split("\n") }

  def registry_problems
    yield
    raise "expected a RegistryError"
  rescue R::RegistryError => e
    e.problems
  end

  def fixture(*path) = File.expand_path(File.join("fixtures", *path), __dir__)
end

RSpec.configure do |config|
  config.include AppHelpers
  config.disable_monkey_patching!
  config.order = :random
  config.expect_with(:rspec) { |c| c.syntax = :expect }
  config.warnings = false

  # A declaration left pending by an example that raised (a fixture that fails to load) would be
  # reported by the next example's first declaration on another owner.
  config.after do
    Adornment.verify_all!(lint: false)
  rescue Adornment::LeftoverAnnotations
    nil
  end
end
