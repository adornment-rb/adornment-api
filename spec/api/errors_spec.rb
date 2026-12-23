# frozen_string_literal: true

RSpec.describe "Raises and HTTPError" do
  before do
    stub_const("NotFoundError", Class.new(R::HTTPError) { status 404 })
    stub_const("GoneError", Class.new(NotFoundError) { status 410 })
    stub_const("ConflictError", Class.new(R::HTTPError) do
      status 409
      code "taken"

      Field(String)
      attr_reader :value
    end)
    stub_const("RateLimitedError", Class.new(R::HTTPError) do
      status 429
      headers "Retry-After" => Integer
    end)
    stub_const("TeapotError", Class.new(R::HTTPError) { status 418 })
  end

  let(:ok) { Models.build(ok: R::Boolean) }

  def app_for(strict: false, raises: [NotFoundError, ConflictError, RateLimitedError], &body)
    out = ok
    errors = raises
    klass = endpoint do
      Get "/x"
      Output out
      Raises(errors)
      define_method(:x, &body)
    end
    build(klass, strict: strict)
  end

  it "configures status, headers, code and title with inherited class macros" do
    expect([NotFoundError.status, GoneError.status, ConflictError.status]).to eq([404, 410, 409])
    expect(RateLimitedError.headers_spec).to eq("Retry-After" => Integer)
    expect([NotFoundError.code, GoneError.code, ConflictError.code]).to eq(%w[not_found gone taken])
    expect([NotFoundError.title, GoneError.title]).to eq(["Not Found", "Gone"])
    titled = Class.new(NotFoundError) { title "No such item" }
    expect([titled.title, Class.new(titled).title]).to eq(["No such item", "No such item"])
    expect { Class.new(R::HTTPError) { status 99 } }.to raise_error(ArgumentError, /100..599/)
    expect { Class.new(R::HTTPError) { code "" } }.to raise_error(ArgumentError, /code must be a non-empty String/)
  end

  it "answers a declared error with the standard body" do
    response = request(app_for { raise NotFoundError }, :get, "/x")
    expect([response.status, body_of(response)]).to eq([404, { "code" => "not_found", "message" => "Not Found" }])
    custom = request(app_for { raise NotFoundError, "no such item" }, :get, "/x")
    expect(body_of(custom)["message"]).to eq("no such item")
    detailed = request(app_for { raise NotFoundError.new.with_detail("gone for good") }, :get, "/x")
    expect(body_of(detailed)["message"]).to eq("gone for good")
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

  it "answers a foreign exception mapped with from (and its subclasses)" do
    stub_const("PaymentGatewayDown", Class.new(StandardError))
    stub_const("GatewayTimeout", Class.new(PaymentGatewayDown))
    stub_const("GatewayDownError", Class.new(R::HTTPError) do
      status 503
      code "gateway_down"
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
