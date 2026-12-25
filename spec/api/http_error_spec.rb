# frozen_string_literal: true

require "json_schemer"

# HTTPError as an exception and a model; `from` and `ExceptionHandler` mappings; runtime dispatch.
#
# `from` mappings are global (every app built afterwards reads them), so each example maps
# exception classes of its own, and an example that declares a broken one removes it again.
# Handler classes are listed per app (`error_handlers:`).
module HTTPErrorSpec
  module Elsewhere
    class Error < Adornment::API::HTTPError[status: 400]
      Field(Optional[Integer])
      attr_reader :eta
    end
  end

  RSpec.describe "HTTPError" do
    let(:out) { Models.build(v: ANY) }

    before do
      stub_const("ItemNotFound", Class.new(R::HTTPError[status: 404, code: "item_not_found"]) do
        Field(Integer)
        attr_reader :item_id

        def detail = "Item #{item_id} does not exist"
      end)
    end

    let(:handler_classes) { [] }

    # An app with one GET /x whose action runs `body`.
    def app_for(raises: [], strict: false, error_handlers: handler_classes, **config, &body)
      out = self.out
      errors = raises
      klass = endpoint do
        Get "/x"
        Output out
        Raises(errors) unless errors.empty?
        define_method(:x, &body)
      end
      build(klass, strict: strict, error_handlers: error_handlers, **config)
    end

    def get(app, errors = StringIO.new) = request(app, :get, "/x", env: { "rack.errors" => errors })

    describe "as an exception and a model" do
      it "is raised, rescued and validated like both" do
        error = ItemNotFound.new(item_id: 5)
        expect(error).to be_a(StandardError)
        expect(ItemNotFound.include?(Adornment::Model::InstanceMethods)).to be(true)
        expect(Adornment::Model.model?(ItemNotFound)).to be(true)
        expect([error.message, error.to_s, error.detail]).to eq(["Item 5 does not exist"] * 3)
        expect([error.status, error.code, error.title, error.meta]).to eq([404, "item_not_found", "Not Found", { item_id: 5 }])
        expect { raise error }.to raise_error(ItemNotFound, "Item 5 does not exist")
        expect { ItemNotFound.new(item_id: "abc") }.to raise_error(Adornment::Model::ValidationError, /item_id: Input should be a valid integer/)
      end

      it "takes a backtrace and a cause when raised (instances are not frozen)" do
        raised = begin
          begin
            raise ArgumentError, "inner"
          rescue ArgumentError
            raise ItemNotFound.new(item_id: 1)
          end
        rescue ItemNotFound => e
          e
        end
        expect(raised).not_to be_frozen
        expect(raised.backtrace).to include(a_string_matching(/http_error_spec\.rb/))
        expect(raised.cause).to be_a(ArgumentError)
      end

      it "compiles with the plain engine, inherited by every error class" do
        expect([R::HTTPError, R::NotFound, R::RequestValidationError, ItemNotFound].map { |klass| klass.model_config.engine }).to all(eq(:plain))
      end

      it "compares by identity, as exceptions do" do
        a = ItemNotFound.new(item_id: 1)
        b = ItemNotFound.new(item_id: 1)
        expect([a == b, a.eql?(b), [a, b].uniq.size, a == a]).to eq([false, false, 2, true])
      end

      it "inherits fields and settings, and resolves model types in any namespace" do
        stub_const("WithEta", Class.new(ItemNotFound[code: "item_not_found_with_eta"]) do
          Field(R::Optional[String], default: nil) # a block body: constants resolve lexically
          attr_reader :eta
        end)
        expect([WithEta.status, WithEta.new(item_id: 1).meta]).to eq([404, { item_id: 1, eta: nil }])
        expect(Elsewhere::Error.new(eta: nil).meta).to eq(eta: nil)
      end

      it "sets its source, detail and headers after it is built" do
        error = R::NotFound.new.at(:order, :items, 0).with_detail("gone").with_headers("X-Why" => "x")
        expect([error.source, error.detail, error.headers]).to eq([[:order, :items, 0], "gone", { "X-Why" => "x" }])
        expect(ItemNotFound.new(item_id: 1).with_detail("ignored").detail).to eq("Item 1 does not exist") # an override wins
      end

      it "takes the text of `raise error, text` as its detail, on a copy that keeps the rest" do
        stub_const("Sold", Class.new(R::HTTPError[status: 409, headers: { "X-Why" => String }]) do
          Field(String)
          attr_reader :sku
        end)
        error = Sold.new(sku: "A-1").at(:sku).with_headers("X-Why" => "x")
        raised = begin
          raise error, "gone for good"
        rescue Sold => e
          e
        end
        expect([raised.detail, raised.message, raised.sku, raised.source, raised.headers]).to eq(["gone for good", "gone for good", "A-1", [:sku], { "X-Why" => "x" }])
        expect([raised.equal?(error), error.detail]).to eq([false, "Conflict"])
        expect { raise error }.to raise_error(an_object_equal_to(error))
        expect(body_of(get(app_for(raises: [Sold]) { raise error, "gone for good" }))).to eq("code" => "sold", "message" => "gone for good", "sku" => "A-1")
      end

      describe "a field with a key: of its own" do
        before do
          stub_const("Stock", Class.new do
            include Adornment::Model[]

            Field(Integer, key: "qtyLeft")
            attr_reader :quantity
          end)
          stub_const("OutOfStock", Class.new(R::HTTPError[status: 409]) do
            Field(String, key: "itemNumber")
            attr_reader :sku

            Field(Stock)
            attr_reader :main_stock
          end)
          stub_const("Plain", Class.new(R::ErrorRenderer) do
            def body(error, _context) = { data: fields(error) }
            def schema(_error_class, fields) = { type: "object", properties: { data: fields || { type: "object" } }, required: %w[data] }
          end)
        end

        it "is written under it, as the document says, in every format and casing" do
          written = { default: -> (body) { body.except("code", "message") }, json_api: -> (body) { body["errors"][0]["meta"] }, Plain.new => -> (body) { body["data"] } }
          written.to_a.product([[:declared, "main_stock"], [:camel, "mainStock"]]) do |(format, read), (casing, stock)|
            app = app_for(raises: [OutOfStock], error_renderer: format, casing: casing) { raise OutOfStock.new(sku: "A-1", main_stock: Stock.new(quantity: 2)) }
            body = body_of(get(app))
            expect(read.call(body)).to eq("itemNumber" => "A-1", stock => { "qtyLeft" => 2 })
            schema = app.openapi.dig("paths", "/x", "get", "responses", "409", "content").values.first["schema"]
            document = { "$schema" => "https://json-schema.org/draft/2020-12/schema", "components" => app.openapi["components"], **schema }
            expect(JSONSchemer.schema(document).validate(body).map { |error| error["error"] }).to eq([])
          end
        end

        it "may not be written as the error's code or message" do
          %w[code message].each do |key|
            stub_const("Broken", Class.new(R::HTTPError[status: 400]) do
              Field(String, key: key)
              attr_reader :voucher
            end)
            expect(registry_problems { app_for(raises: [Broken]) { { v: 1 } } })
              .to contain_exactly(a_string_matching(/http_error_spec\.rb:\d+: Broken field voucher has the key "#{key}", which is the error's own; give it another/))
          end
        end
      end

      it "rejects reserved field names when the app is built, naming the field's line" do
        stub_const("Broken", Class.new(R::HTTPError[status: 400]) do
          Field(String)
          attr_reader :message
        end)
        problems = registry_problems { app_for(raises: [Broken]) { { v: 1 } } }
        expect(problems).to include(a_string_matching(/http_error_spec\.rb:\d+: Broken field message is reserved/))
      end
    end

    describe "settings" do
      it "are given in brackets, and inherited: a code is the class's own" do
        stub_const("Missing", Class.new(R::HTTPError[status: 404, code: "nowhere", title: "No such thing", headers: { "X-Why" => String }]))
        stub_const("Gone", Class.new(Missing[status: 410]))
        stub_const("Teapot", R::HTTPError[status: 418, code: "short_and_stout"]) # no class body: the brackets' class itself
        settings = [Missing, Gone, Teapot].map { |error| [error.status, error.code, error.title, error.headers] }
        expect(settings).to eq([[404, "nowhere", "No such thing", { "X-Why" => String }], [410, "gone", "No such thing", { "X-Why" => String }],
                                [418, "short_and_stout", "HTTP Error", {}]])
        expect { raise Gone }.to raise_error(Missing)
        expect([R::HTTPError.status, R::HTTPError.headers, R::NotFound.title]).to eq([nil, {}, "Not Found"])
      end

      it "are checked where they are written" do
        { { status: 99 } => "status: must be an Integer in 100..599, got 99", { code: "" } => "code: must be a non-empty String, got \"\"",
          { title: :gone } => "title: must be a non-empty String, got :gone",
          { headers: ["X-Why"] } => "headers: must be a Hash of name => type, got [\"X-Why\"]",
          { statuss: 404 } => "got unknown key(s) statuss:; allowed: status:, headers:, code:, title:, description:" }.each do |config, message|
          expect { R::HTTPError[**config] }.to raise_error(ArgumentError, "HTTPError[...] #{message}")
        end
        expect { Class.new(R::HTTPError) { status(404) } }.to raise_error(ArgumentError, /given 1, expected 0/)
      end

      it "may be overridden for a class, with super, and by a subclass's brackets" do
        stub_const("ShopError", Class.new(R::HTTPError[status: 400]) do
          def self.code = "shop.#{super}"
          def self.title = "Shop error #{status}"
          def self.headers = { "X-Shop" => String }

          def headers = { "X-Shop" => "main" }
        end)
        stub_const("SoldOut", Class.new(ShopError[status: 409]))
        stub_const("Renamed", Class.new(ShopError[code: "renamed", title: "Renamed"]) { def self.status = 422 })
        app = app_for(raises: [SoldOut, Renamed], error_renderer: :json_api) { raise SoldOut }
        response = get(app)
        expect([response.status, response.headers["x-shop"], body_of(response)["errors"][0]])
          .to eq([409, "main", { "status" => "409", "code" => "shop.sold_out", "title" => "Shop error 409" }])
        expect([Renamed.status, Renamed.code, Renamed.title]).to eq([422, "renamed", "Renamed"])
        documented = app.openapi.dig("paths", "/x", "get", "responses")
        expect([documented.keys, documented["409"]["headers"].keys]).to eq([%w[200 409 422 500], ["X-Shop"]])
        expect(app.openapi["components"]["schemas"].keys).to include("Error_shop.sold_out", "Error_renamed")
      end

      it "may be overridden for one error, which the document allows for" do
        stub_const("Limited", Class.new(R::HTTPError[status: 409]) do
          Field(Integer)
          attr_reader :left

          def title = "#{left} left"
          def code = "limited_#{left}"
        end)
        { default: "limited_2", json_api: "2 left" }.each do |format, text|
          app = app_for(raises: [Limited], error_renderer: format) { raise Limited.new(left: 2) }
          response = get(app)
          expect(response.body).to include(text)
          schema = app.openapi.dig("paths", "/x", "get", "responses", "409", "content").values.first["schema"]
          document = { "$schema" => "https://json-schema.org/draft/2020-12/schema", "components" => app.openapi["components"], **schema }
          expect(JSONSchemer.schema(document).validate(body_of(response)).map { |error| error["error"] }).to eq([])
        end
      end

      it "answers with an error's own status, which strict mode says the document does not list" do
        stub_const("Moved", Class.new(R::HTTPError[status: 404]) do
          Field(R::Boolean)
          attr_reader :forever

          def status = forever ? 410 : super
        end)
        log = { true => StringIO.new, false => StringIO.new }
        statuses = log.map { |forever, errors| get(app_for(raises: [Moved], strict: true) { raise Moved.new(forever: forever) }, errors).status }
        expect([statuses, log[false].string]).to eq([[410, 404], ""])
        expect(log[true].string).to eq("adornment-api: warning: TestEndpoint#x raised Moved with the status 410, which the document does not list: it has 404\n")
      end

      it "are checked when the app is built, where a class overrides them" do
        stub_const("Broken", Class.new(R::HTTPError) do
          def self.status = "404"
          def self.code = nil
          def self.title = ""
          def self.headers = nil
        end)
        wrong = ["Broken.status must be an Integer in 100..599, got \"404\"", "Broken.headers must be a Hash of name => type, got nil",
                 "Broken.code must be a non-empty String, got nil", "Broken.title must be a non-empty String, got \"\""]
        expect(registry_problems { app_for(raises: [Broken]) { { v: 1 } } }).to match_array(wrong.map { |problem| "TestEndpoint#x: #{problem}" })
        stub_const("Handlers", Class.new { include Adornment::API::ErrorHandlers }).class_eval { ExceptionHandler(KeyError, Broken); def a(exc) = exc }
        expect(registry_problems { app_for(error_handlers: [Handlers]) { { v: 1 } } }).to match_array(wrong.map { |problem| "Handlers#a: #{problem}" })
      end
    end

    describe "from" do
      it "maps a domain exception with a block, splitting out source and detail" do
        stub_const("Orders::OutOfStock", Class.new(StandardError) { def sku = "A-1" })
        stub_const("OutOfStock", Class.new(R::HTTPError[status: 409]) do
          Field(String)
          attr_reader :sku

          from(Orders::OutOfStock) { |e| { sku: e.sku, source: %i[order sku], detail: "#{e.sku} is gone" } }
        end)
        app = app_for(raises: [OutOfStock]) { raise Orders::OutOfStock }
        response = get(app)
        expect([response.status, body_of(response)]).to eq([409, { "code" => "out_of_stock", "message" => "A-1 is gone", "sku" => "A-1" }])
        entry = app.operations.first.instance_variable_get(:@reporter).registry.resolve(Orders::OutOfStock)
        rescued = entry.converter.call(Orders::OutOfStock.new, {})
        expect([rescued.source, rescued.detail]).to eq([%i[order sku], "A-1 is gone"])
      end

      it "reads the fields from the exception's readers without a block" do
        stub_const("Orders::Missing", Class.new(StandardError) { def item_id = 7 })
        ItemNotFound.from(Orders::Missing)
        response = get(app_for(raises: [ItemNotFound]) { raise Orders::Missing })
        expect([response.status, body_of(response)]).to eq([404, { "code" => "item_not_found", "message" => "Item 7 does not exist", "item_id" => 7 }])
      end

      it "reports a block-less from whose exception lacks a field's reader" do
        stub_const("Orders::Opaque", Class.new(StandardError))
        ItemNotFound.from(Orders::Opaque)
        problems = registry_problems { app_for(raises: [ItemNotFound]) { { v: 1 } } }
        expect(problems).to include(a_string_matching(/ItemNotFound \(.*http_error_spec\.rb:\d+\): from Orders::Opaque without a block reads #item_id/))
      ensure
        ItemNotFound.instance_variable_set(:@__api_from, nil)
      end

      it "answers subclasses through their nearest mapped ancestor, the most specific mapping winning" do
        stub_const("Orders::Error", Class.new(StandardError))
        stub_const("Orders::Closed", Class.new(Orders::Error))
        stub_const("Orders::Sold", Class.new(Orders::Error))
        stub_const("Orders::SoldOut", Class.new(Orders::Sold))
        stub_const("DomainError", Class.new(R::HTTPError[status: 400]) { from Orders::Error })
        stub_const("SoldError", Class.new(R::HTTPError[status: 409]) { from Orders::Sold })
        statuses = [Orders::Closed, Orders::SoldOut, ArgumentError].map do |exception|
          get(app_for(raises: [DomainError, SoldError]) { raise exception }).status
        end
        expect(statuses).to eq([400, 409, 500])
      end

      it "reports one exception mapped twice, with both locations" do
        stub_const("Orders::Twice", Class.new(StandardError))
        stub_const("A", Class.new(R::HTTPError[status: 409]) { from Orders::Twice })
        stub_const("B", Class.new(R::HTTPError[status: 409]) { from Orders::Twice })
        twice = a_string_matching(/\AOrders::Twice mapped 2 times: A \(.*_spec\.rb:\d+\), B \(.*_spec\.rb:\d+\)\z/)
        expect(registry_problems { app_for(raises: [A, B]) { { v: 1 } } }).to contain_exactly(twice)
        expect(registry_problems { app_for(raises: [Orders::Twice]) { { v: 1 } } }).to contain_exactly(twice) # the exception, named
        expect(registry_problems { app_for(raises: [Orders::Twice, A, B]) { { v: 1 } } }).to contain_exactly(twice) # both: once
      end

      it "takes no class it would never answer: an HTTPError, a wrong return value, what is not an error" do
        own = "is answered by the app itself, never through a mapping (App[error_renderer:] changes its format)"
        no_error = "is not an exception an app answers (a StandardError, a ScriptError or a SystemStackError)"
        { ItemNotFound => own, R::NotFound => own, R::RequestValidationError => own, R::ResponseValidationError => own,
          String => no_error, SystemExit => no_error, Interrupt => no_error, NoMemoryError => no_error }.each do |exception, problem|
          expect { Class.new(R::HTTPError) { from exception } }.to raise_error(ArgumentError, a_string_including(problem, exception.inspect))
          expect { Class.new { include Adornment::API::ErrorHandlers }.class_eval { ExceptionHandler(exception, ItemNotFound); def a(exc) = exc } }
            .to raise_error(Adornment::DefinitionError, a_string_including(problem, exception.inspect))
        end
        expect { Class.new(R::HTTPError) { from "text" } }.to raise_error(ArgumentError, "from takes an exception class, got \"text\"")
        [Exception, StandardError, NotImplementedError, SystemStackError, R::Error, Comparable].each do |exception| # a module: one an exception may include
          error = Class.new(R::HTTPError)
          expect { error.from(exception) }.not_to raise_error
          error.instance_variable_set(:@__api_from, nil)
        end
      end

      it "takes the mappings of the errors an app declares: another class's from is nothing to it" do
        stub_const("Unrelated", Class.new(R::HTTPError[status: 402]) { from ZeroDivisionError })
        errors = StringIO.new
        response = get(app_for { 1 / 0 }, errors)
        expect([response.status, body_of(response)["code"]]).to eq([500, "internal_server_error"])
        expect(errors.string).to match(/\Aadornment-api: TestEndpoint#x: ZeroDivisionError: divided by 0 \(ZeroDivisionError is mapped by Unrelated \(.*_spec\.rb:\d+\), an error no operation of this app declares\)$/)
        expect { get(app_for(strict: true) { 1 / 0 }) }.to raise_error(ZeroDivisionError)
        expect(get(app_for(raises: [Unrelated]) { 1 / 0 }).status).to eq(402)
        expect(app_for { 1 }.openapi.dig("paths", "/x", "get", "responses").keys).not_to include("402")
      end

      it "lets two apps in one process map one exception to different errors" do
        stub_const("Orders::Twice", Class.new(StandardError))
        stub_const("A", Class.new(R::HTTPError[status: 409]) { from Orders::Twice })
        stub_const("B", Class.new(R::HTTPError[status: 410]) { from Orders::Twice })
        statuses = [[A], [B], []].map { |raises| get(app_for(raises: raises) { raise Orders::Twice }).status }
        expect(statuses).to eq([409, 410, 500])
      end

      it "takes a from on a built-in error, which every app answers with" do
        stub_const("Orders::Gone", Class.new(StandardError))
        R::NotFound.from(Orders::Gone)
        response = get(app_for { raise Orders::Gone })
        expect([response.status, body_of(response)]).to eq([404, { "code" => "not_found", "message" => "Not Found" }])
      ensure
        R::NotFound.instance_variable_set(:@__api_from, nil)
      end

      it "answers a block that builds an invalid error with a 500 (strict mode raises)" do
        stub_const("Orders::Typo", Class.new(StandardError) { def sku = "A-1" })
        stub_const("TypoError", Class.new(R::HTTPError[status: 409]) do
          Field(String)
          attr_reader :sku

          from(Orders::Typo) { |e| { skuu: e.sku } }
        end)
        errors = StringIO.new
        expect(get(app_for(raises: [TypoError]) { raise Orders::Typo }, errors).status).to eq(500)
        expect(errors.string).to include("TypoError (", "failed on Orders::Typo: Adornment::Model::ValidationError", "http_error_spec.rb")
        expect { get(app_for(raises: [TypoError], strict: true) { raise Orders::Typo }) }
          .to raise_error(Adornment::Model::ValidationError, /skuu: Extra inputs are not permitted/)
      end

      it "answers a block that returns no Hash with a 500" do
        stub_const("Orders::Text", Class.new(StandardError))
        stub_const("TextError", Class.new(R::HTTPError[status: 409]) { from(Orders::Text, &:message) })
        errors = StringIO.new
        expect(get(app_for(raises: [TextError]) { raise Orders::Text }, errors).status).to eq(500)
        expect(errors.string).to include("the from block must return a Hash of TextError field values, got String")
      end
    end

    describe "ExceptionHandler" do
      let(:handler_classes) { [Handlers] }

      before do
        stub_const("Billing::RateLimited", Class.new(StandardError) { def retry_in = 30 })
        stub_const("Payments::Declined", Class.new(StandardError) { attr_accessor :retryable })
        stub_const("TooManyRequests", Class.new(R::HTTPError[status: 429, headers: { "Retry-After" => Integer }]))
        stub_const("CardDeclined", Class.new(R::HTTPError[status: 402]))
        stub_const("PaymentUnavailable", Class.new(R::HTTPError[status: 402, code: "payment_unavailable"]))
        stub_const("Handlers", Class.new do
          include Adornment::API::ErrorHandlers

          ExceptionHandler(Billing::RateLimited, TooManyRequests)
          def rate_limited(exc, request) = TooManyRequests.new.with_headers("Retry-After" => exc.retry_in, "X-Path" => request.path)

          ExceptionHandler(Payments::Declined, [CardDeclined, PaymentUnavailable])
          def declined(exc) = exc.retryable ? PaymentUnavailable.new : CardDeclined.new
        end)
      end

      it "calls a handler with (exc, request), or with (exc), and checks its headers" do
        limited = get(app_for(raises: [Billing::RateLimited]) { raise Billing::RateLimited }, errors = StringIO.new)
        expect([limited.status, body_of(limited)["code"]]).to eq([500, "internal_server_error"])
        expect(errors.string).to include("undeclared header(s) x-path")

        Handlers.class_eval do
          ExceptionHandler(Billing::RateLimited, TooManyRequests)
          def rate_limited(exc, _request) = TooManyRequests.new.with_headers("Retry-After" => exc.retry_in)
        end
        limited = get(app_for(raises: [Billing::RateLimited]) { raise Billing::RateLimited })
        expect([limited.status, limited.headers["retry-after"]]).to eq([429, "30"])

        declined = Payments::Declined.new
        expect(body_of(get(app_for(raises: [Payments::Declined]) { raise declined }))["code"]).to eq("card_declined")
        declined.retryable = true
        expect(body_of(get(app_for(raises: [Payments::Declined]) { raise declined }))["code"]).to eq("payment_unavailable")
      end

      it "answers an undeclared return type with a 500, logged with the original exception; strict mode raises" do
        stub_const("Billing::Odd", Class.new(StandardError))
        Handlers.class_eval do
          ExceptionHandler(Billing::Odd, TooManyRequests)
          def odd(_exc) = CardDeclined.new
        end
        errors = StringIO.new
        expect(get(app_for { raise Billing::Odd, "odd" }, errors).status).to eq(500)
        expect(errors.string).to include("Handlers#odd (", "returned CardDeclined, declared TooManyRequests", "Billing::Odd: odd", "http_error_spec.rb")
        expect { get(app_for(strict: true) { raise Billing::Odd }) }.to raise_error(R::UndeclaredError, /Handlers#odd .* returned CardDeclined/)
      end

      it "takes a declared error that a handler raises as one it returns, and no other" do
        stub_const("Billing::Late", Class.new(StandardError))
        stub_const("Billing::Odd", Class.new(StandardError))
        Handlers.class_eval do
          ExceptionHandler(Billing::Late, CardDeclined)
          def late(_exc) = raise(CardDeclined, "too late")

          ExceptionHandler(Billing::Odd, TooManyRequests)
          def odd(_exc) = raise(CardDeclined)
        end
        [false, true].each do |strict|
          errors = StringIO.new
          response = get(app_for(raises: [Billing::Late], strict: strict) { raise Billing::Late }, errors)
          expect([response.status, body_of(response), errors.string]).to eq([402, { "code" => "card_declined", "message" => "too late" }, ""])
        end

        errors = StringIO.new
        expect(get(app_for { raise Billing::Odd, "odd" }, errors).status).to eq(500)
        expect(errors.string).to include("Handlers#odd (", "raised CardDeclined, declared TooManyRequests", "Billing::Odd: odd")
        expect { get(app_for(strict: true) { raise Billing::Odd }) }.to raise_error(R::UndeclaredError, /Handlers#odd .* raised CardDeclined/)
      end

      it "leaves a failed mapping's exception in env[\"rack.exception\"], and nothing for one that answers" do
        stub_const("Billing::Late", Class.new(StandardError))
        stub_const("Billing::Odd", Class.new(StandardError))
        stub_const("Upstream::Down", Class.new(StandardError))
        stub_const("ServiceUnavailable", Class.new(R::HTTPError[status: 503]))
        Handlers.class_eval do
          ExceptionHandler(Billing::Late, CardDeclined)
          def late(_exc) = raise(KeyError, "a bug in the handler")

          ExceptionHandler(Billing::Odd, TooManyRequests)
          def odd(_exc) = CardDeclined.new

          ExceptionHandler(Upstream::Down, ServiceUnavailable)
          def down(_exc) = ServiceUnavailable.new
        end
        found = [Billing::Late, Billing::Odd, Upstream::Down].map do |exception|
          env = Rack::MockRequest.env_for("/x", "rack.errors" => StringIO.new)
          [app_for { raise exception }.call(env)[0], env["rack.exception"]]
        end
        expect(found).to match([[500, an_instance_of(KeyError).and(have_attributes(cause: an_instance_of(Billing::Late)))],
                                [500, an_instance_of(Billing::Odd)], [503, nil]])
      end

      it "keeps the original exception, and logs it with a server error it is answered with" do
        stub_const("Upstream::Down", Class.new(StandardError))
        stub_const("ServiceUnavailable", Class.new(R::HTTPError[status: 503]))
        Handlers.class_eval do
          ExceptionHandler(Upstream::Down, ServiceUnavailable)
          def down(_exc) = ServiceUnavailable.new
        end
        app = app_for(raises: [Upstream::Down]) { raise Upstream::Down, "no route to host" }
        entry = app.operations.first.instance_variable_get(:@reporter).registry.resolve(Upstream::Down)
        origin = begin
          raise Upstream::Down
        rescue Upstream::Down => e
          e
        end
        converted = app.operations.first.instance_variable_get(:@reporter).convert({ "rack.errors" => StringIO.new }, origin, "x")
        expect([entry.errors, converted.__api_origin]).to eq([[ServiceUnavailable], origin])
        errors = StringIO.new
        expect(get(app, errors).status).to eq(503)
        expect(errors.string).to include("Upstream::Down: no route to host answered with ServiceUnavailable (503)", "http_error_spec.rb")
      end

      it "documents a mapped exception in Raises as every error it may return" do
        app = app_for(raises: [Payments::Declined, ItemNotFound]) { { v: 1 } }
        expect(app.operations.first.errors.keys).to eq([CardDeclined, PaymentUnavailable, ItemNotFound])
        stub_const("Orders::Unmapped", Class.new(StandardError))
        expect(registry_problems { app_for(raises: [Orders::Unmapped]) { { v: 1 } } })
          .to include("TestEndpoint#x: Raises Orders::Unmapped must be an Adornment::API::HTTPError subclass with a status, " \
                      "or an exception class mapped with `from` or `ExceptionHandler`")
      end

      it "checks the declaration where it is written" do
        define = -> (&body) { Class.new { include Adornment::API::ErrorHandlers }.class_eval(&body) }
        stub_const("Plain", Models.build(v: ANY))
        expect { define.call { ExceptionHandler(Billing::RateLimited, Plain); def a(exc) = exc } }
          .to raise_error(Adornment::DefinitionError, /declares Plain, which is not an Adornment::API::HTTPError/)
        expect { define.call { ExceptionHandler(Billing::RateLimited, []); def none(exc) = exc } }
          .to raise_error(Adornment::DefinitionError, /declares no return type, which is not an Adornment::API::HTTPError/)
        expect { define.call { ExceptionHandler(Billing::RateLimited, TooManyRequests); def b(exc, request, extra) = exc } }
          .to raise_error(Adornment::DefinitionError, /expected \(exc\) or \(exc, request\)/)
        expect { define.call { ExceptionHandler(:nope, TooManyRequests); def c(exc) = exc } }
          .to raise_error(Adornment::DefinitionError, /takes an exception class first/)
        expect { Class.new { include Adornment::API::Parameters; include Adornment[R::ExceptionHandler] }.class_eval { ExceptionHandler(StandardError, TooManyRequests); def d(exc) = exc } }
          .to raise_error(Adornment::DefinitionError, /goes in a class that includes Adornment::API::ErrorHandlers/)
      end

      it "reports a return type it could not answer with: no status, a header of an unknown type" do
        stub_const("NoStatus", Class.new(R::HTTPError))
        stub_const("BadHeader", Class.new(R::HTTPError[status: 409, headers: { "X-Why" => Hash }]))
        Handlers.class_eval do
          ExceptionHandler(Billing::RateLimited, [NoStatus, BadHeader])
          def rate_limited(_exc) = NoStatus.new
        end
        expect(registry_problems { app_for { { v: 1 } } })
          .to contain_exactly("Handlers#rate_limited: ExceptionHandler returns NoStatus, which has no status",
                              "Handlers#rate_limited: BadHeader: header X-Why type must be one of String, Integer, Float, got Hash")
      end

      it "reports a handler class that cannot be built without arguments" do
        stub_const("Billing::Unbuilt", Class.new(StandardError))
        stub_const("NeedsArgs", Class.new do
          include Adornment::API::ErrorHandlers

          def initialize(logger) = (@logger = logger)

          ExceptionHandler(Billing::Unbuilt, TooManyRequests)
          def unbuilt(exc) = exc
        end)
        expect(registry_problems { app_for(error_handlers: [NeedsArgs]) { { v: 1 } } })
          .to include(a_string_matching(/\ANeedsArgs: an error handler class is built with new and no arguments \(ArgumentError/))
      end

      it "uses only the handler classes the app lists" do
        expect(get(app_for(raises: [Payments::Declined]) { raise Payments::Declined }).status).to eq(402)
        unlisted = get(app_for(error_handlers: []) { raise Payments::Declined }, errors = StringIO.new)
        expect([unlisted.status, errors.string]).to match([500, /Payments::Declined/])
        expect(registry_problems { app_for(raises: [Payments::Declined], error_handlers: []) { { v: 1 } } })
          .to include(a_string_matching(/Raises Payments::Declined must be an Adornment::API::HTTPError subclass/))
        stub_const("Empty", Class.new { include Adornment::API::ErrorHandlers })
        expect(registry_problems { app_for(error_handlers: [Empty]) { { v: 1 } } })
          .to include("Empty is listed in error_handlers: but declares no ExceptionHandler")
        expect { Module.new { include Adornment::API::ErrorHandlers } }
          .to raise_error(ArgumentError, /\Ainclude Adornment::API::ErrorHandlers in a class, not in #<Module/)
        expect { R::App[error_handlers: [String]] }.to raise_error(ArgumentError, /error_handlers: must be an Array of classes that include Adornment::API::ErrorHandlers/)
      end
    end

    describe "compilation" do
      it "compiles the errors the app answers with when it is built, and no other" do
        stub_const("Orders::Late", Class.new(StandardError))
        stub_const("Declared", Class.new(R::HTTPError[status: 409]))
        stub_const("MappedTarget", Class.new(R::HTTPError[status: 409]) { from Orders::Late })
        stub_const("Unused", Class.new(R::HTTPError[status: 400]))
        stub_const("UnusedMapped", Class.new(R::HTTPError[status: 400]) { from Class.new(StandardError) })
        app_for(raises: [Declared, Orders::Late]) { { v: 1 } }
        expect([Declared, MappedTarget, R::NotFound, R::InternalError].map(&:model_compiled?)).to all(be(true))
        expect([Unused, UnusedMapped].map(&:model_compiled?)).to eq([false, false])
      end
    end

    describe "built-in errors" do
      it "answers the router's 404 and 405 with the renderer" do
        app = app_for { { v: 1 } }
        missing = request(app, :get, "/nope")
        expect([missing.status, body_of(missing)]).to eq([404, { "code" => "not_found", "message" => "Not Found" }])
        wrong = request(app, :post, "/x")
        expect([wrong.status, wrong.headers["allow"], body_of(wrong)])
          .to eq([405, "GET, HEAD", { "code" => "method_not_allowed", "message" => "Method Not Allowed" }])
      end

      it "needs no Raises, even in strict mode" do
        errors = StringIO.new
        response = get(app_for(strict: true) { raise R::NotFound }, errors)
        expect([response.status, errors.string]).to eq([404, ""])
      end
    end
  end
end
