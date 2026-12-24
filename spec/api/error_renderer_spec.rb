# frozen_string_literal: true

require "json_schemer"

# ErrorRenderer: an error format written as a subclass with `body` and `schema`.
module ErrorRendererSpec
  include Adornment::API::Parameters

  class ItemIn
    include Adornment::Model[extra: :forbid]

    Field(String)
    attr_reader :name
  end

  class Depot
    include Adornment::Model[]

    Field(String)
    attr_reader :city_name
  end

  class OutOfStock < Adornment::API::HTTPError[status: 409]
    Field(String)
    attr_reader :sku

    Field(Integer)
    attr_reader :in_stock_count
  end

  class Moved < Adornment::API::HTTPError[status: 409]
    Field(Depot)
    attr_reader :new_depot

    Field(Time)
    attr_reader :moved_at
  end

  class Gone < Adornment::API::HTTPError[status: 410]; end

  # What `GET /items/{id}?failing=` raises.
  FAILURES = {
    "none" => -> {},
    "stock" => -> { raise OutOfStock.new(sku: "A-1", in_stock_count: 0) },
    "moved" => -> { raise Moved.new(new_depot: Depot.new(city_name: "Lviv"), moved_at: Time.utc(2026, 12, 24, 10)) },
    "gone" => -> { raise Gone },
    "page" => -> { raise Gone.new.at(:page) },
    "boom" => -> { raise "boom" }
  }.freeze

  # One object for every error: its fields under `data`, a validation error's failed inputs under `invalid`.
  class Flat < Adornment::API::ErrorRenderer
    INVALID = { type: :object, properties: { field: { type: "string" }, message: { type: "string" } }, required: %i[field message] }.freeze

    def body(error, _context)
      out = { error: error.code, message: error.detail, data: fields(error) }
      out[:invalid] = error.details.map { |each| { field: each.loc.join("."), message: each.msg } } if error.is_a?(R::RequestValidationError)
      out
    end

    def schema(error_class, fields)
      properties = { error: { const: error_class.code }, message: { type: "string" }, data: fields || { type: "object" } }
      properties[:invalid] = { type: "array", items: INVALID } if error_class <= R::RequestValidationError
      { type: "object", properties: properties, required: %w[error message data] }
    end
  end

  class Problem
    include Adornment::Model[]

    Field(String)
    attr_reader :error

    Field(String)
    attr_reader :message

    Field(String)
    attr_reader :docs_url
  end

  # Every error described by one model.
  class Described < Adornment::API::ErrorRenderer
    def body(error, _context) = { error: error.code, message: error.detail, docs_url: "https://docs.example/#{error.code}" }
    def schema(_error_class, _fields) = Problem
  end

  # The model, narrowed for each error class.
  class Narrowed < Described
    def body(error, _context) = super.merge(data: fields(error))

    def schema(error_class, fields)
      own = { error: { const: error_class.code } }
      own[:data] = fields if fields
      { allOf: [Problem, { properties: own }] }
    end
  end

  # A list under a key, a media type and a setting of its own, and where the error is.
  class Wrapped < Adornment::API::ErrorRenderer
    def initialize(docs:, **)
      @docs = docs
      super(**)
    end

    def content_type = "application/problem+json"
    def needs_context?(error) = !error.source.nil?

    def body(error, context)
      where = context&.location(error.source)
      problem = { type: "#{@docs}/#{error.code}", title: error.title }
      problem[:where] = [where.in, *where.path].join("/") if where
      { problems: [problem] }
    end

    def schema(error_class, _fields)
      { type: "object", required: %i[type title],
        properties: { type: { const: "#{@docs}/#{error_class.code}" }, title: { const: error_class.title }, where: { type: "string" } } }
    end

    def envelope(error) = { type: "object", properties: { problems: { type: "array", items: error } }, required: %i[problems] }
  end

  # Not an ErrorRenderer: an object that answers the renderer's six methods.
  class Bare
    def content_type = "text/plain"
    def needs_context?(_error) = false
    def render(error, headers, _context) = [error.status, headers.merge("content-type" => content_type), [error.code]]
    def fallback = [500, { "content-type" => content_type }, ["internal_server_error"]]
    def openapi_ref(error_class, components) = components.add("Text_#{error_class.code}", { "type" => "string", "const" => error_class.code })
    def openapi_body(refs) = Adornment::API::OpenAPI.any_of(refs)
  end

  RSpec.describe Adornment::API::ErrorRenderer do
    let(:out) { Models.build(v: ANY) }

    before { stub_const("KEY", R::Security::APIKeyHeader.new(name: "X-Key")) }

    def shop(renderer, **config)
      out = self.out
      klass = endpoint do
        Get "/items/{id}"
        Output out
        Raises [OutOfStock, Moved, Gone]
        Params id: Path[Integer], page: Query[Integer, ge: 1, default: 1], failing: Query[String, default: "none"]
        define_method(:show) { |id:, page:, failing:| FAILURES.fetch(failing).call || { v: [id, page] } }

        Get "/secret"
        Output out
        Params key: Security[KEY]
        define_method(:secret) { |key:| { v: key } }

        Post "/items"
        Output out, status: 201
        Params item: Body[ItemIn]
        define_method(:create) { |item:| { v: item.name } }
      end
      build(klass, error_renderer: renderer, **config)
    end

    def answer(app, path, method = :get, **options)
      response = request(app, method, path, **options)
      [response.status, body_of(response)]
    end

    # The schema the document gives a response, as a validator of its bodies.
    def documented(app, path, method, status, type = "application/json")
      pointer = ["paths", path, method.to_s, "responses", status.to_s, "content", type, "schema"]
                .map { |segment| segment.gsub("~", "~0").gsub("/", "~1").gsub(/[^\w.~-]/) { |c| format("%%%02X", c.ord) } }.join("/")
      JSONSchemer.openapi(app.openapi).ref("#/#{pointer}")
    end

    # Every error of the shop, as [request path, method, the path in the document, status].
    let(:errors) do
      [["/items/1?failing=stock", :get, "/items/{id}", 409], ["/items/1?failing=moved", :get, "/items/{id}", 409],
       ["/items/1?failing=gone", :get, "/items/{id}", 410], ["/items/x?page=0", :get, "/items/{id}", 422],
       ["/items/1?failing=boom", :get, "/items/{id}", 500], ["/secret", :get, "/secret", 401]]
    end

    def expect_documented_bodies(app, type = "application/json")
      expect(JSONSchemer.openapi(app.openapi).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
      errors.each do |path, method, template, status|
        response = request(app, method, path)
        expect(response.status).to eq(status), path
        expect(response.headers["content-type"]).to eq(type), path
        expect(documented(app, template, method, status, type).validate(body_of(response)).map { |e| e["error"] }).to eq([]), "#{path}: #{response.body}"
      end
    end

    describe "a format: body and schema" do
      it "answers every error with its body: declared, validation, a scheme's 401, the router's, an unknown exception" do
        app = shop(Flat.new)
        expect(answer(app, "/items/1")).to eq([200, { "v" => [1, 1] }])
        expect(answer(app, "/items/1?failing=stock"))
          .to eq([409, { "error" => "out_of_stock", "message" => "Conflict", "data" => { "sku" => "A-1", "in_stock_count" => 0 } }])
        expect(answer(app, "/items/1?failing=moved"))
          .to eq([409, { "error" => "moved", "message" => "Conflict",
                         "data" => { "new_depot" => { "city_name" => "Lviv" }, "moved_at" => "2026-12-24T10:00:00Z" } }])
        expect(answer(app, "/items/1?failing=gone")).to eq([410, { "error" => "gone", "message" => "Gone", "data" => {} }])
        expect(answer(app, "/nope")).to eq([404, { "error" => "not_found", "message" => "Not Found", "data" => {} }])
        expect(answer(app, "/items/1?failing=boom"))
          .to eq([500, { "error" => "internal_server_error", "message" => "Internal Server Error", "data" => {} }])
      end

      it "gives a validation error no fields: its failed inputs are the error's details" do
        status, body = answer(shop(Flat.new), "/items/x?page=0")
        expect(status).to eq(422)
        expect(body.slice("error", "data")).to eq("error" => "validation_failed", "data" => {})
        expect(body["invalid"]).to eq([{ "field" => "path.id", "message" => "Input should be a valid integer, unable to parse string as an integer" },
                                       { "field" => "query.page", "message" => "Input should be greater than or equal to 1" }])
      end

      it "keeps the error's status and headers, and sets the content type" do
        app = shop(Flat.new)
        denied = request(app, :get, "/secret")
        expect([denied.status, denied.headers["www-authenticate"], denied.headers["content-type"]]).to eq([401, "APIKey", "application/json"])
        expect(body_of(denied)).to eq("error" => "not_authenticated", "message" => "Not authenticated", "data" => {})
        wrong = request(app, :delete, "/secret")
        expect([wrong.status, wrong.headers["allow"], body_of(wrong)["error"]]).to eq([405, "GET, HEAD", "method_not_allowed"])
      end

      it "documents one component per error class, and anyOf for the errors of one status" do
        app = shop(Flat.new)
        schemas = app.openapi.dig("components", "schemas")
        expect(schemas.keys.grep(/\AError_/))
          .to eq(%w[Error_gone Error_internal_server_error Error_moved Error_not_authenticated Error_out_of_stock Error_validation_failed])
        expect(schemas["Error_out_of_stock"]).to eq(
          "type" => "object",
          "properties" => {
            "error" => { "const" => "out_of_stock" }, "message" => { "type" => "string" },
            "data" => { "type" => "object", "title" => "OutOfStock", "required" => %w[sku in_stock_count],
                        "properties" => { "sku" => { "type" => "string", "title" => "Sku" },
                                          "in_stock_count" => { "type" => "integer", "title" => "In Stock Count" } } }
          },
          "required" => %w[error message data]
        )
        expect(schemas["Error_validation_failed"]["properties"].slice("data", "invalid")).to eq(
          "data" => { "type" => "object" },
          "invalid" => { "type" => "array",
                         "items" => { "type" => "object", "required" => %w[field message],
                                      "properties" => { "field" => { "type" => "string" }, "message" => { "type" => "string" } } } }
        )
        responses = app.openapi.dig("paths", "/items/{id}", "get", "responses")
        expect(responses.keys).to eq(%w[200 409 410 422 500])
        expect(responses.dig("409", "content")).to eq("application/json" => { "schema" => {
                                                        "anyOf" => [{ "$ref" => "#/components/schemas/Error_out_of_stock" },
                                                                    { "$ref" => "#/components/schemas/Error_moved" }]
                                                      } })
        expect(responses.dig("410", "content", "application/json", "schema")).to eq("$ref" => "#/components/schemas/Error_gone")
      end

      it "answers what it documents" do
        expect_documented_bodies(shop(Flat.new))
      end

      it "writes the errors' own fields in the app's casing, in the body and in the schema" do
        app = shop(Flat.new, casing: :camel)
        expect(answer(app, "/items/1?failing=stock")[1]["data"]).to eq("sku" => "A-1", "inStockCount" => 0)
        expect(answer(app, "/items/1?failing=moved")[1]["data"]).to eq("newDepot" => { "cityName" => "Lviv" }, "movedAt" => "2026-12-24T10:00:00Z")
        expect(app.openapi.dig("components", "schemas", "Error_out_of_stock", "properties", "data", "required")).to eq(%w[sku inStockCount])
        expect_documented_bodies(app)
      end

      it "takes the schema's names as Symbols or Strings, also next to the fields' schema" do
        mixed = Class.new(Flat) { def schema(_error_class, fields) = { type: "object", title: "Mine" }.merge(fields || {}) }
        schemas = shop(mixed.new).openapi.dig("components", "schemas")
        expect(schemas["Error_gone"]).to eq("type" => "object", "title" => "Mine")
        expect(schemas["Error_out_of_stock"].slice("type", "title", "required")).to eq("type" => "object", "title" => "OutOfStock", "required" => %w[sku in_stock_count])
      end

      it "answers 422, not a 500, for a name that is not text" do
        response = request(shop(Flat.new), :post, "/items", json: "{\"name\": \"lamp\", \"a\xFFb\": 1}".b)
        expect(response.status).to eq(422)
        expect(body_of(response)["invalid"]).to eq([{ "field" => "body.a\uFFFDb", "message" => "Extra inputs are not permitted" }])
      end
    end

    describe "a model in the schema" do
      it "describes every error with the model's component when the schema is the model" do
        app = shop(Described.new)
        schemas = app.openapi.dig("components", "schemas")
        expect(schemas.keys.grep(/\AError_/)).to eq([])
        expect(schemas["ErrorRendererSpec.Problem"]["required"]).to eq(%w[error message docs_url])
        expect(app.openapi.dig("paths", "/items/{id}", "get", "responses", "409", "content", "application/json", "schema"))
          .to eq("$ref" => "#/components/schemas/ErrorRendererSpec.Problem")
        expect_documented_bodies(app)
      end

      it "documents the model with the names it declares, whatever the casing of the app: the body is the format's to write" do
        [Described, Narrowed].each do |format|
          app = shop(format.new, casing: :camel)
          expect(app.openapi.dig("components", "schemas", "ErrorRendererSpec.Problem", "required")).to eq(%w[error message docs_url])
          expect_documented_bodies(app)
        end
        expect(answer(shop(Narrowed.new, casing: :camel), "/items/1?failing=stock")[1])
          .to eq("error" => "out_of_stock", "message" => "Conflict", "docs_url" => "https://docs.example/out_of_stock",
                 "data" => { "sku" => "A-1", "inStockCount" => 0 })
      end

      it "refers to the model wherever its class stands in the schema" do
        app = shop(Narrowed.new)
        expect(app.openapi.dig("components", "schemas", "Error_gone"))
          .to eq("allOf" => [{ "$ref" => "#/components/schemas/ErrorRendererSpec.Problem" }, { "properties" => { "error" => { "const" => "gone" } } }])
        expect(app.openapi.dig("components", "schemas", "Error_out_of_stock", "allOf", 1, "properties", "data", "title")).to eq("OutOfStock")
        expect_documented_bodies(app)
      end
    end

    describe "what a format may change" do
      let(:renderer) { Wrapped.new(docs: "https://docs.example") }

      it "answers in its media type, with its envelope, and shows where an error is when it asks for the context" do
        app = shop(renderer)
        gone = request(app, :get, "/items/1?failing=gone")
        expect([gone.status, gone.headers["content-type"], body_of(gone)])
          .to eq([410, "application/problem+json", { "problems" => [{ "type" => "https://docs.example/gone", "title" => "Gone" }] }])
        expect(answer(app, "/items/1?failing=page")[1]["problems"].first["where"]).to eq("query/page")
      end

      it "gives a context only to a format that asks for one" do
        seen = Class.new(Flat) { def body(error, context) = super.merge(context: !context.nil?) }
        asking = Class.new(seen) { def needs_context?(_error) = true }
        expect(answer(shop(seen.new), "/items/1?failing=page")[1]["context"]).to be(false)
        expect(answer(shop(asking.new), "/items/1?failing=page")[1]["context"]).to be(true)
      end

      it "documents the envelope around the errors' schemas" do
        app = shop(renderer)
        expect(app.openapi.dig("paths", "/items/{id}", "get", "responses", "410", "content")).to eq(
          "application/problem+json" => { "schema" => {
            "type" => "object", "required" => %w[problems],
            "properties" => { "problems" => { "type" => "array", "items" => { "$ref" => "#/components/schemas/Error_gone" } } }
          } }
        )
        expect_documented_bodies(app, "application/problem+json")
      end

      it "keeps its class and settings in the copy an app's casing makes" do
        cased = renderer.with_casing(:camel)
        expect(renderer.with_casing(nil)).to equal(renderer)
        expect(cased).to be_a(Wrapped).and be_frozen
        expect([cased.casing, renderer.casing]).to eq([:camel, nil])
        expect(cased.with_casing(:camel)).to equal(cased)
        expect(answer(shop(renderer, casing: :camel), "/items/1?failing=gone")[1]).to eq("problems" => [{ "type" => "https://docs.example/gone", "title" => "Gone" }])
      end
    end

    describe "the 500 of a failed rendering" do
      it "is the format's body for a plain 500, in its media type, written when the renderer is built" do
        expect(Flat.new.fallback)
          .to eq([500, { "content-type" => "application/json" }, ['{"error":"internal_server_error","message":"Internal Server Error","data":{}}']])
        wrapped = Wrapped.new(docs: "https://docs.example").fallback
        expect(wrapped.first(2)).to eq([500, { "content-type" => "application/problem+json" }])
        expect(JSON.parse(wrapped.last.join)).to eq("problems" => [{ "type" => "https://docs.example/internal_server_error", "title" => "Internal Server Error" }])
      end

      it "gives each caller its own response: headers a middleware may change, a body that cannot change" do
        renderer = Flat.new
        first = renderer.fallback
        first[1]["x-added"] = "1"
        expect(renderer.fallback[1]).to eq("content-type" => "application/json")
        expect(first[2]).to be_frozen
        expect(first[2].first).to be_frozen
      end

      it "is answered when the format fails on an error" do
        failing = Class.new(Flat) { def body(error, context) = error.is_a?(Gone) ? raise("a bug in the format") : super }
        errors = StringIO.new
        response = request(shop(failing.new), :get, "/items/1?failing=gone", env: { "rack.errors" => errors })
        expect([response.status, body_of(response)]).to eq([500, { "error" => "internal_server_error", "message" => "Internal Server Error", "data" => {} }])
        expect(errors.string).to include("a bug in the format")
      end
    end

    describe "a mistake in a format" do
      def format(&) = Class.new(described_class, &).tap { |klass| stub_const("Mine", klass) }

      it "is refused when the renderer is built: no body, or a setting put after super" do
        expect { format.new }.to raise_error(NotImplementedError, "Mine has no body(error, context): what one error answers with")
        expect { described_class.new }.to raise_error(NotImplementedError, /ErrorRenderer has no body/)
        late = format do
          def initialize
            super
            @late = true
          end

          def body(error, _context) = { code: error.code }
        end
        expect { late.new }.to raise_error(FrozenError)
      end

      it "is refused when the app is built: an initialize that does not call super" do
        unbuilt = format do
          define_method(:initialize) { @docs = "https://docs.example" }
          def body(error, _context) = { code: error.code }
          def schema(_error_class, _fields) = { type: "object" }
        end
        expect { shop(unbuilt.new) }.to raise_error(TypeError, "Mine#initialize does not call super: the renderer is not built")
      end

      it "is refused when the app is built: no schema, or one that is neither a Hash nor a model" do
        bodied = -> (&more) { format { def body(error, _context) = { code: error.code } }.tap { |klass| klass.class_eval(&more) if more } }
        expect { shop(bodied.call.new) }.to raise_error(NotImplementedError, /\AMine has no schema\(error_class, fields\)/)
        expect { shop(bodied.call { def schema(_error_class, _fields) = nil }.new) }
          .to raise_error(TypeError, /\AMine#schema\(.+, fields\) returns a JSON Schema \(a Hash\) or a model class, got nil\z/)
        expect { shop(bodied.call { def schema(_error_class, _fields) = String }.new) }
          .to raise_error(TypeError, /returns a JSON Schema \(a Hash\) or a model class, got String\z/)
        expect { shop(bodied.call { def schema(_error_class, _fields) = { type: "object", properties: { code: String } } }.new) }
          .to raise_error(TypeError, /\AMine#schema\(.+, fields\) holds String, which is not a model class\z/)
      end

      it "is refused when the app is built: a class in the envelope" do
        enveloped = format do
          def body(error, _context) = { errors: [{ code: error.code }] }
          def schema(_error_class, _fields) = { type: "object" }
          def envelope(_error) = { type: "object", properties: { errors: { type: "array", items: Problem } } }
        end
        expect { shop(enveloped.new) }.to raise_error(TypeError, /\AMine#envelope holds ErrorRendererSpec::Problem: a model class goes in schema/)
      end
    end

    describe "the built-in renderers" do
      it "are ErrorRenderers, and their 500 is what they render for a plain InternalError" do
        R::Runtime::Renderers::BY_NAME.each_value do |renderer|
          expect(renderer).to be_a(described_class).and be_frozen
          status, headers, body = renderer.render(R::InternalError.new, R::Headers.new)
          expect(renderer.fallback).to eq([status, headers, body])
          expect(renderer.with_casing(:camel).fallback).to eq(renderer.fallback)
        end
      end
    end

    it "still takes any object that answers the renderer's methods" do
      app = shop(Bare.new)
      response = request(app, :get, "/items/1?failing=gone")
      expect([response.status, response.headers["content-type"], response.body]).to eq([410, "text/plain", "gone"])
      expect(app.openapi.dig("paths", "/items/{id}", "get", "responses", "410", "content", "text/plain", "schema"))
        .to eq("$ref" => "#/components/schemas/Text_gone")
    end
  end
end
