# frozen_string_literal: true

require "json_schemer"

# Error renderers (:default, :json_api) and where an error's source points (PointerResolver).
module ErrorRenderersSpec
  include Adornment::API::Parameters

  class AddressIn
    include Adornment::Model[]

    Field(String)
    attr_reader :city
  end

  class OrderIn
    include Adornment::Model[]

    Field(Integer, ge: 1)
    attr_reader :quantity

    Field(AddressIn)
    attr_reader :address

    Field(List[String], default: -> { [] })
    attr_reader :tags
  end

  class FilterQuery
    include Adornment::Model[]

    Field(String, in: %w[open closed], default: "open")
    attr_reader :status
  end

  class OrderConflict < Adornment::API::HTTPError[status: 409, code: "order_conflict", title: "Order conflict"]
    Field(Integer)
    attr_reader :max
  end

  RSpec.describe "error renderers" do
    let(:out) { Models.build(v: ANY) }

    # POST /orders/{id} with a body, a query model and a header; the action raises an
    # OrderConflict at `source` (nil: it succeeds).
    def orders_app(source: nil, renderer: :json_api, embed: false, raises: OrderConflict, &raise_with)
      out = self.out
      raiser = raise_with || -> { source ? raise(OrderConflict.new(max: 10).at(*source)) : true }
      klass = endpoint do
        Post "/orders/{id}"
        Output out
        Raises raises
        if embed
          Params id: Path[Integer], order: Body[OrderIn], note: Body[String], filters: Query[FilterQuery],
                 tenant: Header[String, alias: "X-Tenant"]
          define_method(:update) { |id:, order:, note:, filters:, tenant:| raiser.call && { v: 1 } }
        else
          Params id: Path[Integer], order: Body[OrderIn], filters: Query[FilterQuery], tenant: Header[String, alias: "X-Tenant"]
          define_method(:update) { |id:, order:, filters:, tenant:| raiser.call && { v: 1 } }
        end
      end
      build(klass, error_renderer: renderer)
    end

    let(:order) { { quantity: 2, address: { city: "Kyiv" }, tags: %w[a b c] } }

    def post(app, json: order, query: "", tenant: "acme")
      env = { "rack.errors" => StringIO.new }
      env["HTTP_X_TENANT"] = tenant if tenant
      request(app, :post, "/orders/7#{query}", json: json, env: env)
    end

    def errors_of(response) = body_of(response).fetch("errors")

    describe ":json_api" do
      it "answers with one error object: status as a String, code, title, meta" do
        response = post(orders_app(source: [:balance]))
        expect([response.status, response.headers["content-type"]]).to eq([409, "application/vnd.api+json"])
        expect(body_of(response)).to eq("errors" => [{ "status" => "409", "code" => "order_conflict", "title" => "Order conflict",
                                                       "meta" => { "max" => 10 } }])
      end

      {
        %i[order quantity] => { "pointer" => "/quantity" },
        %i[order address city] => { "pointer" => "/address/city" },
        [:order, :tags, 2] => { "pointer" => "/tags/2" },
        [:order] => { "pointer" => "" },
        %i[filters status] => { "parameter" => "status" },
        [:tenant] => { "header" => "X-Tenant" },
        [:id] => nil,
        [:balance] => nil,
        %i[order nope] => nil,
        [:order, :tags, 9] => nil,
        %i[order quantity deeper] => nil
      }.each do |source, expected|
        it "shows the source #{source.inspect} as #{expected.inspect}" do
          object = errors_of(post(orders_app(source: source), query: "?status=closed")).first
          expect(object["source"]).to eq(expected)
        end
      end

      it "points into an embedded body under its key" do
        object = errors_of(post(orders_app(source: %i[order quantity], embed: true), json: { order: order, note: "x" })).first
        expect(object["source"]).to eq("pointer" => "/order/quantity")
      end

      it "omits a pointer to a value the request body does not have" do
        object = errors_of(post(orders_app(source: [:order, :tags, 0]), json: order.merge(tags: []))).first
        expect(object).not_to have_key("source")
      end

      it "answers a validation error with one error object per failed input" do
        response = post(orders_app, json: order.merge(quantity: 0, address: {}), query: "?status=pending", tenant: nil)
        expect(response.status).to eq(422)
        objects = errors_of(response).map { |object| object.slice("status", "code", "title", "source", "meta") }
        expect(objects).to contain_exactly(
          { "status" => "422", "code" => "validation_failed", "title" => "Unprocessable Content", "source" => { "pointer" => "/quantity" },
            "meta" => { "type" => "greater_than_equal", "input" => 0, "ctx" => { "ge" => 1 } } },
          { "status" => "422", "code" => "validation_failed", "title" => "Unprocessable Content", # the city is missing: no value to point at
            "meta" => { "type" => "missing" } },
          { "status" => "422", "code" => "validation_failed", "title" => "Unprocessable Content", "source" => { "parameter" => "status" },
            "meta" => { "type" => "literal_error", "input" => "pending", "ctx" => { "expected" => "'open' or 'closed'" } } },
          { "status" => "422", "code" => "validation_failed", "title" => "Unprocessable Content", "source" => { "header" => "X-Tenant" },
            "meta" => { "type" => "missing" } }
        )
        expect(errors_of(response).find { |o| o.dig("source", "pointer") == "/quantity" }["detail"]).to eq("Input should be greater than or equal to 1")
      end

      describe "meta.input" do
        let(:app) do
          stub_const("Login", Models.build(n: Integer, password: Models.opt(String), note: Models.opt(String)))
          out = self.out
          build(endpoint do
            Post "/login"
            Output out
            Params login: Body[Login]
            define_method(:login) { |login:| { v: 1 } }

            Post "/form"
            Output out
            Params name: Form[String, max_length: 3], count: Form[Integer, default: 1], file: Upload[default: nil]
            define_method(:form) do |name:, count:, file:|
              file ? raise(R::RequestValidationError.new(details: [R::ErrorDetail.new(type: "virus", loc: %w[body file], msg: "Infected", input: file)])) : { v: 1 }
            end
          end, error_renderer: :json_api)
        end

        def metas(response) = errors_of(response).map { |object| object["meta"] }

        it "repeats nothing of a missing field: its input is the object it is missing from" do
          response = request(app, :post, "/login", json: { password: "hunter2" })
          expect([response.status, metas(response)]).to eq([422, [{ "type" => "missing" }]])
          expect(response.body).not_to include("hunter2")
        end

        it "repeats a scalar, and neither an object nor a list" do
          sent = [1.5, true, 7, -(2**63), 2**64, { "password" => "hunter2" }, ["hunter2"]]
          repeated = sent.map { |input| errors_of(request(app, :post, "/login", json: { n: 1, note: input })).first["meta"] }
          expect(repeated.map { |meta| meta["type"] }.uniq).to eq(["string_type"])
          expect(repeated.map { |meta| meta["input"] }).to eq([1.5, true, 7, -(2**63), nil, nil, nil])
          expect(metas(request(app, :post, "/login", json: { n: "x" }))).to eq([{ "type" => "int_parsing", "input" => "x" }])
        end

        it "cuts a long String" do
          response = request(app, :post, "/login", json: { n: "x" * 100_000 })
          expect(metas(response)).to eq([{ "type" => "int_parsing", "input" => "#{'x' * 200}..." }])
          expect(response.body.size).to be < 600
        end

        it "names a file as a file, without the part's headers or its object" do
          response = request(app, :post, "/form", env: multipart([["name", ["secret.txt", "content"]], ["count", ["b.txt", "7"]]]))
          expect([response.status, metas(response).map { |meta| meta["input"] }]).to eq([422, ["<file>", "<file>"]])
          expect(response.body).not_to match(/tempfile|Content-Disposition|secret\.txt/i)
          refused = request(app, :post, "/form", env: multipart([%w[name ann], ["file", ["secret.txt", "content"]]])) # by the action: an UploadFile
          expect(metas(refused)).to eq([{ "type" => "virus", "input" => "<file>" }])
        end

        it "documents what it answers" do
          schema = app.openapi.dig("components", "schemas").values.filter_map { |s| s.dig("properties", "meta", "properties", "input") }.uniq
          expect(schema).to eq([{ "type" => %w[string number boolean] }])
          document = JSONSchemer.openapi(app.openapi)
          expect(document.validate.to_a).to be_empty
          answers = [request(app, :post, "/login", json: { n: "x", note: 1.5, password: true }),
                     request(app, :post, "/login", json: { n: { "a" => 1 } }),
                     request(app, :post, "/form", env: multipart([["name", ["a.txt", "a"]]]))]
          validation = app.openapi.dig("paths", "/login", "post", "responses", "422", "content", "application/vnd.api+json", "schema")
          answers.each do |response|
            expect(response.status).to eq(422)
            expect(document.ref("#/paths/~1login/post/responses/422/content/application~1vnd.api%2Bjson/schema").validate(body_of(response)).to_a).to be_empty
          end
          expect(validation).not_to be_nil
        end
      end

      it "answers malformed JSON with 422 json_invalid" do
        response = post(orders_app, json: "{")
        expect([response.status, errors_of(response).map { |o| o.dig("meta", "type") }]).to eq([422, ["json_invalid"]])
      end

      it "takes a from block's source:" do
        stub_const("Orders::TooMany", Class.new(StandardError))
        stub_const("TooMany", Class.new(R::HTTPError[status: 422]) do
          from(Orders::TooMany) { |_e| { source: %i[order quantity], detail: "at most 10" } }
        end)
        app = orders_app(raises: TooMany) { raise Orders::TooMany }
        object = errors_of(post(app)).first
        expect(object.slice("code", "detail", "source")).to eq("code" => "too_many", "detail" => "at most 10", "source" => { "pointer" => "/quantity" })
      end

      it "answers the router, a 401, and a 500 with error documents; a 500 shows no detail" do
        app = orders_app { raise "boom" }
        expect(errors_of(request(app, :get, "/nope"))).to eq([{ "status" => "404", "code" => "not_found", "title" => "Not Found" }])
        failed = post(app)
        expect([failed.status, errors_of(failed)]).to eq([500, [{ "status" => "500", "code" => "internal_server_error", "title" => "Internal Server Error" }]])
        denied = orders_app { raise R::Security::NotAuthenticated, "Bearer" }
        response = post(denied)
        expect([response.status, response.headers["www-authenticate"], errors_of(response)])
          .to eq([401, "Bearer", [{ "status" => "401", "code" => "not_authenticated", "title" => "Not authenticated" }]])
      end

      it "falls back to a fixed 500 document when rendering fails" do
        stub_const("BadHeader", Class.new(R::HTTPError[status: 429, headers: { "Retry-After" => Integer }]))
        app = orders_app { raise BadHeader }
        response = post(app)
        expect([response.status, response.body]).to eq([500, '{"errors":[{"status":"500","code":"internal_server_error","title":"Internal Server Error"}]}'])
      end
    end

    describe ":default" do
      it "keeps its body: code, message and fields, no source" do
        response = post(orders_app(source: %i[order quantity], renderer: :default))
        expect([response.headers["content-type"], body_of(response)])
          .to eq(["application/json", { "code" => "order_conflict", "message" => "Order conflict", "max" => 10 }])
      end
    end

    it "rejects an unknown renderer" do
      expect { R::App[error_renderer: :xml] }.to raise_error(ArgumentError, /error_renderer: must be one of :default, :json_api, or a renderer/)
    end

    it "answers 422 for input that is not valid text, in both renderers" do
      stub_const("TextEndpoint", Class.new do
        include Adornment::API::Endpoint

        Get "/text"
        Output nil
        Params size: Query[Integer]
        def show(size:) = nil
      end)

      %i[default json_api].each do |renderer|
        app = Class.new(Adornment::API::App[error_renderer: renderer, strict: true]) { mount TextEndpoint }.new
        response = Rack::MockRequest.new(app).get("/text?size=%FF")
        expect(response.status).to eq(422)
        expect(JSON.parse(response.body).to_s).to include("int_parsing")
      end
    end
  end
end
