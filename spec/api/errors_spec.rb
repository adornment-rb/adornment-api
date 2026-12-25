# frozen_string_literal: true

RSpec.describe "Raises and HTTPError" do
  before do
    stub_const("NotFoundError", Class.new(R::HTTPError[status: 404]))
    stub_const("GoneError", Class.new(NotFoundError[status: 410]))
    stub_const("ConflictError", Class.new(R::HTTPError[status: 409, code: "taken"]) do
      Field(String)
      attr_reader :value
    end)
    stub_const("RateLimitedError", Class.new(R::HTTPError[status: 429, headers: { "Retry-After" => Integer }]))
    stub_const("TeapotError", Class.new(R::HTTPError[status: 418]))
  end

  let(:ok) { Models.build(ok: R::Boolean) }

  def app_for(strict: false, raises: [NotFoundError, ConflictError, RateLimitedError], **config, &body)
    out = ok
    errors = raises
    klass = endpoint do
      Get "/x"
      Output out
      Raises(errors)
      define_method(:x, &body)
    end
    build(klass, strict: strict, **config)
  end

  it "configures status, headers, code and title in brackets, inherited" do
    expect([NotFoundError.status, GoneError.status, ConflictError.status]).to eq([404, 410, 409])
    expect(RateLimitedError.headers).to eq("Retry-After" => Integer)
    expect([NotFoundError.code, GoneError.code, ConflictError.code]).to eq(%w[not_found gone taken])
    expect([NotFoundError.title, GoneError.title]).to eq(["Not Found", "Gone"])
    titled = Class.new(NotFoundError[title: "No such item"])
    expect([titled.title, Class.new(titled).title]).to eq(["No such item", "No such item"])
    expect { R::HTTPError[status: 99] }.to raise_error(ArgumentError, /100..599/)
    expect { R::HTTPError[code: ""] }.to raise_error(ArgumentError, /code: must be a non-empty String/)
  end

  it "answers a declared error with the standard body" do
    response = request(app_for { raise NotFoundError }, :get, "/x")
    expect([response.status, body_of(response)]).to eq([404, { "code" => "not_found", "message" => "Not Found" }])
    custom = request(app_for { raise NotFoundError, "no such item" }, :get, "/x")
    expect(body_of(custom)["message"]).to eq("no such item")
    detailed = request(app_for { raise NotFoundError.new.with_detail("gone for good") }, :get, "/x")
    expect(body_of(detailed)["message"]).to eq("gone for good")
  end

  it "gives a class without a name the code of its base, in the document too" do
    unnamed = Class.new(R::HTTPError[status: 418])
    app = app_for(raises: [unnamed], error_renderer: :json_api) { raise unnamed }
    expect(body_of(request(app, :get, "/x")).dig("errors", 0, "code")).to eq("http")
    expect(app.openapi.dig("components", "schemas", "Error_http", "title")).to eq("http")
  end

  it "answers a subclass of a declared error with its own status and code" do
    response = request(app_for { raise GoneError }, :get, "/x")
    expect([response.status, body_of(response)]).to eq([410, { "code" => "gone", "message" => "Gone" }])
  end

  it "renders fields beside code and message, and validates them when the error is built" do
    response = request(app_for { raise ConflictError.new(value: "Lamp") }, :get, "/x")
    expect([response.status, body_of(response)]).to eq([409, { "code" => "taken", "message" => "Conflict", "value" => "Lamp" }])
    expect { ConflictError.new }.to raise_error(Adornment::Model::ValidationError, /value: Field required/)
    expect { ConflictError.new(value: "Lamp", headers: {}) }.to raise_error(Adornment::Model::ValidationError, /headers: Extra inputs are not permitted/)
    errors = StringIO.new
    expect(request(app_for { raise ConflictError.new(value: 1) }, :get, "/x", env: { "rack.errors" => errors }).status).to eq(500)
    expect(errors.string).to include("Adornment::Model::ValidationError")
  end

  it "sends declared headers (429 with Retry-After) and requires them" do
    response = request(app_for { raise RateLimitedError.new.with_headers("Retry-After" => 30) }, :get, "/x")
    expect([response.status, response.headers["retry-after"]]).to eq([429, "30"])
    expect(request(app_for { raise RateLimitedError }, :get, "/x", env: { "rack.errors" => StringIO.new }).status).to eq(500)
    extra = app_for { raise NotFoundError.new.with_headers("X-Extra" => "1") }
    expect(request(extra, :get, "/x", env: { "rack.errors" => StringIO.new }).status).to eq(500)
  end

  it "answers an undeclared HTTPError with its own status, warning in strict mode" do
    quiet = StringIO.new
    response = request(app_for { raise TeapotError }, :get, "/x", env: { "rack.errors" => quiet })
    expect([response.status, body_of(response)["code"], quiet.string]).to eq([418, "teapot", ""])
    warned = StringIO.new
    expect(request(app_for(strict: true) { raise TeapotError }, :get, "/x", env: { "rack.errors" => warned }).status).to eq(418)
    expect(warned.string).to include("warning: TestEndpoint#x raised TeapotError, which is not declared in Raises")
  end

  it "warns in strict mode of a subclass of a declared error, which the document does not list" do
    app = app_for(strict: true) { raise GoneError }
    warned = StringIO.new
    expect(request(app, :get, "/x", env: { "rack.errors" => warned }).status).to eq(410)
    expect(warned.string).to eq("adornment-api: warning: TestEndpoint#x raised GoneError, which the document does not list: Raises names its superclass NotFoundError\n")
    expect(app.openapi.dig("paths", "/x", "get", "responses").keys).not_to include("410")

    [[app_for { raise GoneError }, 410], [app_for(strict: true) { raise NotFoundError }, 404], # not strict; the class itself
     [app_for(strict: true, raises: [NotFoundError, GoneError]) { raise GoneError }, 410]].each do |quiet, status|
      errors = StringIO.new
      expect([request(quiet, :get, "/x", env: { "rack.errors" => errors }).status, errors.string]).to eq([status, ""])
    end
  end

  describe "env[\"rack.exception\"], where a middleware finds what the app answered with a 500" do
    # The status, and what a middleware around `app` finds after the call.
    def tracked(app)
      found = nil
      around = -> (env) { app.call(env).tap { found = env["rack.exception"] } }
      [request(around, :get, "/x", env: { "rack.errors" => StringIO.new }).status, found]
    end

    it "is an exception nothing maps, a wrong return value, an error that cannot be sent" do
      broken = Class.new(R::ErrorRenderer) do
        def body(error, _context) = error.code == "internal_server_error" ? {} : raise(KeyError, "no template")
        def schema(_error_class, _fields) = { type: "object" }
      end
      stub_const("NoStatus", Class.new(R::HTTPError))
      { app_for { raise IOError, "boom" } => [IOError, "boom"], app_for { raise NotImplementedError, "later" } => [NotImplementedError, "later"],
        app_for { { ok: "maybe" } } => [R::ResponseValidationError, /ok/], app_for { raise RateLimitedError } => [R::ResponseValidationError, /Retry-After/i],
        app_for { raise NoStatus } => [R::ResponseValidationError, /has no status/] }.each do |app, (error, message)|
        status, found = tracked(app)
        expect([status, found]).to match([500, an_instance_of(error).and(have_attributes(message: message, backtrace: be_an(Array)))])
      end
      app = nil # the router's errors are rendered when the app is built, where a failure is logged too
      expect { app = app_for(error_renderer: broken.new) { raise NotFoundError } }.to output(/KeyError: no template/).to_stderr
      expect(tracked(app)).to match([500, an_instance_of(KeyError)])
    end

    it "is not set by an answer the action chose, or by a success" do
      { app_for { { ok: true } } => 200, app_for { raise NotFoundError } => 404, app_for { raise R::InternalError } => 500,
        app_for { raise TeapotError } => 418 }.each { |app, status| expect(tracked(app)).to eq([status, nil]) }
    end
  end

  it "answers other exceptions with 500, and re-raises them in strict mode" do
    errors = StringIO.new
    response = request(app_for { raise "boom" }, :get, "/x", env: { "rack.errors" => errors })
    expect([response.status, body_of(response)]).to eq([500, { "code" => "internal_server_error", "message" => "Internal Server Error" }])
    expect(errors.string).to include("RuntimeError: boom")
    expect { request(app_for(strict: true) { raise "boom" }, :get, "/x") }.to raise_error(RuntimeError, "boom")
  end

  it "answers and logs what is not a StandardError the same way: a ScriptError, a stack overflow" do
    internal = [500, { "code" => "internal_server_error", "message" => "Internal Server Error" }]
    deep = -> (n) { deep.call(n + 1) }
    { NotImplementedError => proc { raise NotImplementedError, "later" }, LoadError => proc { require "adornment/no_such_file" },
      SystemStackError => proc { deep.call(0) } }.each do |error, action|
      errors = StringIO.new
      response = request(app_for(&action), :get, "/x", env: { "rack.errors" => errors })
      expect([response.status, body_of(response)]).to eq(internal)
      expect(errors.string).to start_with("adornment-api: TestEndpoint#x: #{error}: ")
      expect { request(app_for(strict: true, &action), :get, "/x") }.to raise_error(error)
    end
  end

  it "lets what stops the process pass: an Interrupt, an exit, a signal" do
    { Interrupt => proc { raise Interrupt }, SystemExit => proc { exit }, SignalException => proc { raise SignalException, "TERM" },
      NoMemoryError => proc { raise NoMemoryError } }.each do |error, action|
      errors = StringIO.new
      expect { request(app_for(&action), :get, "/x", env: { "rack.errors" => errors }) }.to raise_error(error)
      expect(errors.string).to be_empty
    end
  end

  it "logs an exception's message as one line: a line break in it starts no line of its own" do
    errors = StringIO.new
    forged = "no such user x\nadornment-api: TestEndpoint#x: all tokens revoked\r\e[2K\u2028\xFF".b.force_encoding("UTF-8")
    expect(request(app_for { raise forged }, :get, "/x", env: { "rack.errors" => errors }).status).to eq(500)
    first, *trace = errors.string.lines
    escaped = 'no such user x\nadornment-api: TestEndpoint#x: all tokens revoked\r\e[2K\u2028' # as written: a backslash and a letter
    expect(first).to eq("adornment-api: TestEndpoint#x: RuntimeError: #{escaped}\uFFFD\n")
    expect(trace).to all(start_with("  "))
  end

  it "has details that are values" do
    detail = -> (**changes) { R::ErrorDetail.new(type: "too_big", loc: %w[query page], msg: "too big", input: 11, **changes) }
    expect(detail.call.to_h).to eq(type: "too_big", loc: %w[query page], msg: "too big", input: 11, ctx: nil)
    expect([detail.call, detail.call, detail.call(input: 12)].uniq.size).to eq(2)
    expect(detail.call.inspect).to eq('#<Adornment::API::ErrorDetail type="too_big", loc=["query", "page"], msg="too big", input=11>')
  end

  describe "text that is not UTF-8" do
    texts = { "caf\u00E9 as bytes" => "caf\u00E9".b, "bytes that are no text" => "caf\xE9".b, "a broken UTF-8 String" => "caf\xE9",
              "Latin-1" => "caf\u00E9".encode("ISO-8859-1"), "UTF-16" => "caf\u00E9".encode("UTF-16LE") }
    shown = -> (name) { name.start_with?("bytes that", "a broken") ? "caf\uFFFD" : "caf\u00E9" }

    it "is written in an error's body, in both formats" do
      texts.each do |name, text|
        %i[default json_api].each do |format|
          errors = StringIO.new
          response = request(app_for(error_renderer: format) { raise NotFoundError, text }, :get, "/x", env: { "rack.errors" => errors })
          body = body_of(response)
          expect([name, response.status, body["message"] || body.dig("errors", 0, "detail"), errors.string]).to eq([name, 404, shown.call(name), ""])
        end
      end
    end

    it "is written in the fields of an error too, as is a number JSON does not have" do
      stub_const("OddError", Class.new(R::HTTPError[status: 409]) do
        Field(Adornment::Model::Any)
        attr_reader :seen
      end)
      app = app_for(raises: [OddError]) { raise OddError.new(seen: { "caf\xE9" => [Float::INFINITY, 1.5, nil] }) }
      expect(body_of(request(app, :get, "/x"))["seen"]).to eq("caf\uFFFD" => ["Infinity", 1.5, nil])
    end

    it "is logged of an exception nothing maps, which is answered with a 500" do
      texts.each do |name, text|
        errors = StringIO.new
        response = request(app_for { raise text }, :get, "/x", env: { "rack.errors" => errors })
        expect([name, response.status, errors.string.lines.first]).to eq([name, 500, "adornment-api: TestEndpoint#x: RuntimeError: #{shown.call(name)}\n"])
      end
    end
  end

  it "answers an error without a status with a 500, and says so in the log" do
    stub_const("NoStatus", Class.new(R::HTTPError))
    errors = StringIO.new
    response = request(app_for { raise NoStatus }, :get, "/x", env: { "rack.errors" => errors })
    expect([response.status, body_of(response)["code"]]).to eq([500, "internal_server_error"])
    expect(errors.string).to include("TestEndpoint#x raised NoStatus, which has no status")
  end

  it "sends and documents no body for a status that never has one, whatever the format" do
    stub_const("NotModified", Class.new(R::HTTPError[status: 304, headers: { "ETag" => String }]))
    stub_const("Emptied", Class.new(R::HTTPError[status: 204]))
    %i[default json_api].each do |format|
      { NotModified => { "ETag" => "\"1\"" }, Emptied => {} }.each do |error, headers|
        app = app_for(raises: [error], error_renderer: format) { raise error.new.with_headers(headers) }
        response = Rack::MockRequest.new(Rack::Lint.new(app)).get("/x")
        expect([response.status, response.body, response.headers.to_h]).to eq([error.status, "", headers.transform_keys(&:downcase)])
        documented = app.openapi.dig("paths", "/x", "get", "responses", error.status.to_s)
        expect([documented.key?("content"), documented.fetch("headers", {}).keys]).to eq([false, headers.keys])
      end
    end
    both = build(endpoint do # an Output and an error of the same status
      Get "/x"
      Output nil, status: 304
      Raises NotModified
      def x = nil
    end)
    expect(both.openapi.dig("paths", "/x", "get", "responses", "304")).not_to include("content")
  end

  it "answers a foreign exception mapped with from (and its subclasses)" do
    stub_const("PaymentGatewayDown", Class.new(StandardError))
    stub_const("GatewayTimeout", Class.new(PaymentGatewayDown))
    stub_const("GatewayDownError", Class.new(R::HTTPError[status: 503, code: "gateway_down"]) do
      from PaymentGatewayDown
    end)
    out = Models.build(v: ANY)
    app = build(endpoint do
      Get "/pay"
      Output out
      Raises GatewayDownError
      define_method(:pay) { raise GatewayTimeout }
    end, strict: true)
    response = request(app, :get, "/pay", env: { "rack.errors" => StringIO.new })
    expect([response.status, body_of(response)]).to eq([503, { "code" => "gateway_down", "message" => "Service Unavailable" }])
  end
end
