# frozen_string_literal: true

require "json_schemer"
require "timeout"

# What a document says holds for the app that serves it: component names, references, security,
# defaults and responses. Every document built here is also checked as a whole ({#document}).
module OpenapiDocumentSpec
  include Adornment::API::Parameters

  # `Out` has the same schema both ways; `Inner` has a default, so what it reads and what it writes
  # differ, and so do `Outer`'s two schemas, though only inside `Inner`.
  class Out
    include Adornment::Model[]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :name
  end

  class Inner
    include Adornment::Model[]

    Field Integer, default: 1
    attr_reader :size
  end

  class Outer
    include Adornment::Model[]

    Field Inner
    attr_reader :inner
  end

  class Filters
    include Adornment::Model[]

    Field Integer, default: 1
    attr_reader :page
  end

  class Thing
    include Adornment::Model[]

    Field Integer
    attr_reader :id
  end

  class Thing_2 # rubocop:disable Naming/ClassAndModuleCamelCase -- the name a second Thing would get
    include Adornment::Model[]

    Field String
    attr_reader :a
  end

  class Address
    include Adornment::Model[]

    Field String
    attr_reader :street_name

    Field Integer, default: 1
    attr_reader :house_no
  end

  class Booking
    include Adornment::Model[]

    Field Date
    attr_reader :starts_on
  end

  class Problem
    include Adornment::Model[]

    Field String
    attr_reader :problem
  end

  class PageMeta
    include Adornment::Model[]

    Field Integer
    attr_reader :total
  end

  class CountMeta
    include Adornment::Model[]

    Field Integer
    attr_reader :count
  end

  class Article
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "articles"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :title
  end

  class ArticleIn
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "articles"]

    Field Optional[Integer], default: nil
    attr_reader :id

    Field String
    attr_reader :title
  end

  # A relationship to `Writer` needs the writer's name; one to `Label` needs nothing but the id.
  class Writer
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "writers"]

    Field Optional[String], default: nil
    attr_reader :id

    Field String
    attr_reader :pen_name
  end

  class Label
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "labels"]

    Field String
    attr_reader :id
  end

  class Story
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "stories"]

    Field Optional[String], default: nil
    attr_reader :id

    Field Optional[Writer], default: nil
    attr_reader :writer

    Field List[Label], default: []
    attr_reader :labels
  end

  SCOPED = Adornment::API::Security::OAuth2PasswordBearer.new(token_url: "https://auth.example/token", scopes: { "read" => "Read" }, scheme_name: "Scoped")
  UNSCOPED = Adornment::API::Security::OAuth2PasswordBearer.new(token_url: "https://auth.example/token", scheme_name: "Unscoped")

  class ScopedUser
    include Adornment::API::Deps[]

    Params token: Security[SCOPED], scopes: SecurityScopes
    def initialize(token:, scopes:) = nil
  end

  class UnscopedUser
    include Adornment::API::Deps[]

    Params token: Security[UNSCOPED], scopes: SecurityScopes
    def initialize(token:, scopes:) = nil
  end

  # Reads the path's `id` its own way.
  class ShortId
    include Adornment::API::Deps[]

    Params id: Path[String, max_length: 3]
    def initialize(id:) = nil
  end

  class SameId
    include Adornment::API::Deps[]

    Params id: Path[Integer]
    def initialize(id:) = nil
  end

  RSpec.describe "the OpenAPI document" do
    # The document of `app`, checked: valid OpenAPI 3.1, no reference to nothing, component keys as
    # OpenAPI wants them, a parameter for every path variable, and one path item per path.
    def document(app)
      doc = app.openapi
      expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
      expect(references(doc).reject { |ref| ref.start_with?("#/") && doc.dig(*ref.delete_prefix("#/").split("/")) }).to eq([])
      expect(doc["components"].values.flat_map(&:keys)).to all(match(/\A[a-zA-Z0-9._-]+\z/))
      expect(doc["paths"].keys.map { |path| path.gsub(/\{[^}]*\}/, "{}") }.tally.values.uniq - [1]).to eq([])
      doc["paths"].each do |path, item|
        item.each_value do |operation|
          names = operation.fetch("parameters", []).select { |each| each["in"] == "path" }.map { |each| each["name"] }
          expect(names).to match_array(path.scan(/\{([^}]*)\}/).flatten)
        end
      end
      doc
    end

    def references(node)
      case node
      when Hash then node.flat_map { |key, value| key == "$ref" ? [value] : references(value) }
      when Array then node.flat_map { |value| references(value) }
      else []
      end
    end

    def schemas(doc) = doc.dig("components", "schemas")

    def request_ref(doc, path, verb = "post") = doc.dig("paths", path, verb, "requestBody", "content", "application/json", "schema", "$ref")

    def response_schema(doc, path, verb, status, type = "application/json")
      doc.dig("paths", path, verb, "responses", status.to_s, "content", type, "schema")
    end

    # Whether the body of `response` fits the schema documented for its status.
    def documented?(doc, path, verb, response, type = "application/json")
      pointer = ["paths", path, verb, "responses", response.status.to_s, "content", type, "schema"]
                .map { |segment| segment.gsub("~", "~0").gsub("/", "~1").gsub(/[^\w.~-]/) { |c| format("%%%02X", c.ord) } }.join("/")
      JSONSchemer.openapi(doc).ref("#/#{pointer}").valid?(body_of(response))
    end

    def error(name, code: nil, status: 409, title: nil, **fields)
      klass = Class.new(R::HTTPError[**{ status: status, code: code, title: title }.compact])
      stub_const(name, klass)
      fields.each do |field, type|
        klass.Field(type)
        klass.attr_reader(field)
      end
      klass
    end

    let(:prefix) { "#/components/schemas/OpenapiDocumentSpec" }

    describe "component names" do
      it "gives a model whose input and output schemas are the same one component" do
        app = build(endpoint do
          Post "/same"
          Output Out
          Params body: Body[Out]
          define_method(:create) { |body:| body }
        end)
        doc = document(app)
        expect(schemas(doc).keys.grep(/Spec/)).to eq(["OpenapiDocumentSpec.Out"])
        expect([request_ref(doc, "/same"), response_schema(doc, "/same", "post", 200)["$ref"]]).to eq(["#{prefix}.Out"] * 2)
      end

      it "splits a model whose schemas differ only in a model inside it" do
        app = build(endpoint do
          Post "/outer"
          Output Outer
          Params body: Body[Outer]
          define_method(:create) { |body:| body }
        end)
        doc = document(app)
        expect(schemas(doc).keys.grep(/er(Input|Output)?\z/)).to eq(%w[InnerInput InnerOutput OuterInput OuterOutput].map { |n| "OpenapiDocumentSpec.#{n}" })
        expect(schemas(doc).dig("OpenapiDocumentSpec.OuterInput", "properties", "inner", "$ref")).to eq("#{prefix}.InnerInput")
        expect(schemas(doc).dig("OpenapiDocumentSpec.OuterOutput", "properties", "inner", "$ref")).to eq("#{prefix}.InnerOutput")
      end

      it "counts the models inside errors, JSON:API documents and their meta as output" do
        failed = error("InnerFailed", status: 422, inner: Inner)
        app = build(endpoint do
          Post "/inner"
          Output nil, status: 204
          Raises failed
          Params body: Body[Inner], meta: Body[Filters]
          def create(body:, meta:) = nil

          Get "/articles"
          Output R::JSONAPI[[Article], meta: Filters]
          define_method(:index) { [] }
        end)
        doc = document(app)
        expect(schemas(doc).keys.grep(/Error_|Inner|Filters/))
          .to eq(%w[Error_inner_failed] + %w[FiltersInput FiltersOutput InnerInput InnerOutput].map { |name| "OpenapiDocumentSpec.#{name}" })
        expect(schemas(doc).dig("Error_inner_failed", "properties", "inner", "$ref")).to eq("#{prefix}.InnerOutput")
        expect(schemas(doc).dig("OpenapiDocumentSpec.ArticleCollectionDocument", "properties", "meta", "$ref")).to eq("#{prefix}.FiltersOutput")
      end

      it "does not count a query model as an input component: its fields are the parameters" do
        app = build(endpoint do
          Get "/filters"
          Output Filters
          Params filters: Query[Filters]
          define_method(:show) { |filters:| filters }
        end)
        expect(schemas(document(app)).keys.grep(/Filters/)).to eq(["OpenapiDocumentSpec.Filters"])
      end

      it "names each class after itself, one named like another's numbered component included" do
        same = Class.new(Thing) { def self.name = "OpenapiDocumentSpec::Thing" }
        klass = endpoint do
          Post "/things"
          Output Thing
          Params a: Body[Thing], b: Body[Thing_2], c: Body[same]
          def create(a:, b:, c:) = a
        end
        doc = document(Timeout.timeout(10) { build(klass) })
        expect(schemas(doc).keys.grep(/Thing/)).to contain_exactly(*%w[Thing Thing_2 Thing_3].map { |name| "OpenapiDocumentSpec.#{name}" })
      end

      it "names a component alike whatever else the app mounts" do
        out = Out
        one = endpoint("OneEndpoint") do
          Get "/articles"
          Output R::JSONAPI[[Article], meta: PageMeta]
          define_method(:index) { [] }

          Get "/counted"
          Output R::JSONAPI[[Article], meta: CountMeta]
          define_method(:counted) { [] }
        end
        other = endpoint("OtherEndpoint") do
          Get "/a_first" # paths are documented in order
          Output out
          define_method(:other) { nil }
        end
        names = -> (app) { schemas(document(app)).keys.grep(/Article/) }
        expect(names.call(build(other, one))).to eq(names.call(build(one)))
        expect(names.call(build(one))).to include("OpenapiDocumentSpec.ArticleCollectionDocument", "OpenapiDocumentSpec.ArticleCollectionDocument_2")
      end

      it "replaces what a component key may not hold, in the key and in its references" do
        sold_out = error("SoldOut", code: "out of stock/1", item: String)
        scheme = R::Security::APIKeyHeader.new(name: "X-Key", scheme_name: "optional key/x")
        app = build(endpoint do
          Post "/caf\u00E9/{id}"
          Operation id: "my op/1 \u00E9"
          Output nil, status: 204
          Raises sold_out
          Params id: Path[Integer], a: Body[Integer], b: Body[Integer], key: Security[scheme]
          def create(id:, a:, b:, key:) = nil
        end)
        doc = document(app)
        expect(schemas(doc).keys).to include("Body_my_op_1__", "Error_out_of_stock_1")
        expect(doc.dig("paths", "/caf\u00E9/{id}", "post").slice("operationId", "security"))
          .to eq("operationId" => "my op/1 \u00E9", "security" => [{ "optional_key_x" => [] }])
        expect(doc.dig("components", "securitySchemes").keys).to eq(["optional_key_x"])
      end

      it "leaves the application's own text alone, also when it reads like a reference" do
        texts = ["#/components/schemas/~0", "#/components/schemas/~99", "~0"]
        klass = endpoint do
          Post "/a"
          Output Outer
          Params a: Query[String, default: texts[0], description: texts[1]], b: Query[String, default: texts[2]], body: Body[Outer]
          define_method(:create) { |a:, b:, body:| body }
        end
        doc = document(build(klass))
        first, second = doc.dig("paths", "/a", "post", "parameters")
        expect([first.dig("schema", "default"), first["description"], second.dig("schema", "default")]).to eq(texts)
        expect(schemas(doc).keys.grep(/~/)).to eq([])
      end

      it "keeps apart two components whose names differ only in what a key may not hold" do
        app = build(endpoint do
          Post "/a"
          Operation id: "a b"
          Output nil, status: 204
          Params x: Body[Integer, embed: true]
          def a(x:) = nil

          Post "/b"
          Operation id: "a/b"
          Output nil, status: 204
          Params y: Body[String, embed: true]
          def b(y:) = nil
        end)
        doc = document(app)
        expect(schemas(doc).fetch(request_ref(doc, "/a").split("/").last)["properties"].keys).to eq(["x"])
        expect(schemas(doc).fetch(request_ref(doc, "/b").split("/").last)["properties"].keys).to eq(["y"])
      end

      it "rejects two schemes whose names are one component key" do
        one = R::Security::APIKeyHeader.new(name: "X-One", scheme_name: "my key")
        two = R::Security::APIKeyHeader.new(name: "X-Two", scheme_name: "my/key")
        klass = endpoint do
          Get "/a"
          Output nil, status: 204
          Params one: Security[one], two: Security[two]
          def a(one:, two:) = nil
        end
        expect(registry_problems { build(klass) }).to contain_exactly(a_string_including('security scheme name "my_key" has 2 different definitions'))
      end

      it "references the models inside a form model as components" do
        visit = stub_const("VisitIn", Models.build(address: Adornment::Model::AnyOf[String, Address])) # a form sends the String
        app = build(endpoint do
          Post "/visits"
          Output nil, status: 204
          Params visit: Form[visit]
          def create(visit:) = nil
        end)
        doc = document(app)
        expect(schemas(doc).dig("Body_create_visits_post", "properties", "address", "anyOf", 1, "$ref")).to eq("#{prefix}.Address")
        expect(schemas(doc)).to have_key("OpenapiDocumentSpec.Address")
      end
    end

    describe "responses" do
      it "documents a declared Output beside the errors that share its status" do
        broken = error("Broken", status: 500, reason: String)
        app = build(endpoint do
          Post "/a"
          Output Out
          Output Problem, status: 422, headers: { "X-Why" => String }
          Output Problem, status: 500
          Raises broken
          Params q: Query[Integer], response: Response
          define_method(:a) do |q:, response:|
            raise broken.new(reason: "r") if q.zero?
            next { id: q, name: "n" } if q == 1

            response.status = q
            response.headers["X-Why"] = "w" if q == 422
            { problem: "p" }
          end
        end)
        doc = document(app)
        expect(response_schema(doc, "/a", "post", 422)).to eq("anyOf" => [{ "$ref" => "#{prefix}.Problem" }, { "$ref" => "#/components/schemas/HTTPValidationError" }])
        expect(response_schema(doc, "/a", "post", 500)["anyOf"].size).to eq(3)
        expect(doc.dig("paths", "/a", "post", "responses", "422", "headers", "X-Why", "required")).to be(false) # the validation error has none
        { "/a?q=422" => 422, "/a?q=x" => 422, "/a?q=500" => 500, "/a?q=0" => 500, "/a?q=1" => 200 }.each do |path, status|
          response = request(app, :post, path)
          expect([response.status, documented?(doc, "/a", "post", response)]).to eq([status, true]), "#{path}: #{response.body}"
        end
      end

      it "keeps the bodies of one status apart by media type" do
        app = build(endpoint do
          Post "/a"
          Output Problem, status: 422, type: "application/problem+json"
          Params q: Query[Integer]
          def a(q:) = { problem: "p" }
        end)
        expect(document(app).dig("paths", "/a", "post", "responses", "422", "content").keys).to eq(%w[application/problem+json application/json])
      end

      it "documents errors that share a status so that each one's body fits" do
        custom = error("Custom422", status: 422, reason: String)
        plain = error("Plain409")
        fielded = error("Fielded409", why: String)
        app = build(endpoint do
          Get "/a"
          Output Out
          Raises [custom, plain, fielded]
          Params q: Query[Integer]
          define_method(:a) { |q:| raise [custom.new(reason: "r"), plain.new, fielded.new(why: "w")][q] }
        end)
        doc = document(app)
        { "/a?q=x" => 422, "/a?q=0" => 422, "/a?q=1" => 409, "/a?q=2" => 409 }.each do |path, status|
          response = request(app, :get, path)
          expect([response.status, documented?(doc, "/a", "get", response)]).to eq([status, true]), "#{path}: #{response.body}"
        end
        expect(schemas(doc).dig("HTTPValidationError", "required")).to eq(["detail"])
      end

      it "documents a declared error beside the built-in one that has its code (JSON:API)" do
        type = "application/vnd.api+json"
        failed = error("ValidationFailed", status: 422, title: "Custom validation", reason: String)
        refused = error("RefusedRequest", code: "bad_request", status: 400)
        app = build(endpoint do
          Get "/" # comes first in the document, and has the declared error only
          Output nil, status: 204
          Raises failed
          define_method(:root) { nil }

          Get "/a"
          Output R::JSONAPI[Article], selection: true
          Raises [failed, refused]
          Params q: Query[Integer]
          define_method(:a) { |q:| raise(q.zero? ? failed.new(reason: "r") : refused.new) }
        end, error_renderer: :json_api)
        doc = document(app)
        expect(schemas(doc).dig("Error_validation_failed", "properties", "title", "const")).to eq("Unprocessable Content")
        expect(schemas(doc).dig("Error_validation_failed_2", "properties", "title", "const")).to eq("Custom validation")
        { "/a?q=x" => 422, "/a?q=0" => 422, "/a?q=1" => 400, "/a?q=1&include=x" => 400 }.each do |path, status|
          response = request(app, :get, path)
          expect([response.status, documented?(doc, "/a", "get", response, type)]).to eq([status, true]), "#{path}: #{response.body}"
        end
      end

      it "documents the 406 and 415 of JSON:API operations, unless json_api_negotiation: false" do
        klass = endpoint do
          Get "/articles/{id}"
          Output R::JSONAPI[Article]
          Params id: Path[Integer]
          define_method(:show) { |id:| { id: id, title: "t" } }

          Post "/articles"
          Output R::JSONAPI[Article], status: 201
          Params article: Body[R::JSONAPI[ArticleIn]]
          define_method(:create) { |article:| { id: 1, title: article.title } }

          Put "/article"
          Output nil, status: 204
          Params article: Body[R::JSONAPI[ArticleIn]]
          define_method(:replace) { |article:| article && nil }

          Get "/plain"
          Output nil, status: 204
          define_method(:plain) { nil }
        end
        statuses = -> (doc) { doc["paths"].transform_values { |item| item.values.first["responses"].keys } }
        app = build(klass)
        doc = document(app)
        expect(statuses.call(doc)).to eq("/articles/{id}" => %w[200 406 415 422 500], "/articles" => %w[201 406 415 422 500],
                                         "/article" => %w[204 415 422 500], "/plain" => %w[204 500])
        with = "application/vnd.api+json; charset=utf-8"
        expect(request(app, :get, "/articles/1", env: { "HTTP_ACCEPT" => with }).status).to eq(406)
        expect(request(app, :get, "/articles/1", env: { "CONTENT_TYPE" => with }).status).to eq(415) # the header alone: no body is read
        expect(request(app, :post, "/articles", json: {}, env: { "CONTENT_TYPE" => with }).status).to eq(415)
        expect(statuses.call(document(build(klass, json_api_negotiation: false))))
          .to eq("/articles/{id}" => %w[200 422 500], "/articles" => %w[201 422 500], "/article" => %w[204 422 500], "/plain" => %w[204 500])
      end

      it "lists one schema once in an AnyOf" do
        app = build(endpoint do
          Get "/a"
          Output R::AnyOf[Out, Out]
          define_method(:a) { { id: 1, name: "n" } }
        end)
        expect(response_schema(document(app), "/a", "get", 200)).to eq("$ref" => "#{prefix}.Out")
      end

      it "names a schema without a name after its operation, and numbers those of an AnyOf" do
        one, two = [Integer, String].map do |type|
          Class.new do
            include Adornment::Model[]

            Field type
            attr_reader :id
          end
        end
        app = build(endpoint do
          Get "/a"
          Operation id: "show_v2"
          Output R::AnyOf[one, two]
          define_method(:a) { { id: 1 } }
        end)
        expect(response_schema(document(app), "/a", "get", 200)["anyOf"].map { |each| each["$ref"].split("/").last }).to eq(%w[ShowV2200_1 ShowV2200_2])
      end
    end

    describe "security" do
      let(:key) { R::Security::APIKeyHeader.new(name: "X-Key", scheme_name: "Key") }
      let(:token) { R::Security::HTTPBearer.new(scheme_name: "Token") }
      let(:maybe_key) { R::Security::APIKeyHeader.new(name: "X-Maybe", scheme_name: "MaybeKey", auto_error: false) }
      let(:maybe_token) { R::Security::HTTPBearer.new(scheme_name: "MaybeToken", auto_error: false) }

      # The operation of an action that takes the credentials of `schemes` and answers 204.
      def secured(*schemes, raises: [])
        one, two = schemes
        app = build(endpoint do
          Get "/a"
          Output nil, status: 204
          Raises raises
          Params one: Security[one], two: Security[two || one]
          def a(one:, two:) = nil
        end)
        [app, document(app).dig("paths", "/a", "get")]
      end

      it "requires every scheme that answers 401 without its credentials" do
        app, operation = secured(key, token)
        expect(operation["security"]).to eq([{ "Key" => [], "Token" => [] }])
        expect(request(app, :get, "/a", env: { "HTTP_X_KEY" => "k" }).status).to eq(401)
        expect(request(app, :get, "/a", env: { "HTTP_X_KEY" => "k", "HTTP_AUTHORIZATION" => "Bearer t" }).status).to eq(204)
      end

      it "lists optional schemes as alternatives, no credentials among them, and documents no 401" do
        app, operation = secured(maybe_key, maybe_token)
        expect(operation["security"]).to eq([{}, { "MaybeKey" => [] }, { "MaybeToken" => [] }])
        expect(operation["responses"].keys).to eq(%w[204 500])
        expect(request(app, :get, "/a").status).to eq(204)
      end

      it "adds optional schemes to the required ones" do
        _, operation = secured(maybe_key, token)
        expect(operation["security"]).to eq([{ "Token" => [] }, { "Token" => [], "MaybeKey" => [] }])
        expect(operation["responses"].keys).to eq(%w[204 401 500])
      end

      it "asks for one of the optional schemes where the operation declares a 401 of its own" do
        unauthorized = error("Unauthorized", status: 401)
        _, operation = secured(maybe_key, maybe_token, raises: [unauthorized])
        expect(operation["security"]).to eq([{ "MaybeKey" => [] }, { "MaybeToken" => [] }])
        expect(operation.dig("responses", "401", "content", "application/json", "schema")).to eq("$ref" => "#/components/schemas/ErrorOut")
      end

      it "documents the 401 that malformed Basic credentials get, optional or not" do
        app, operation = secured(R::Security::HTTPBasic.new(auto_error: false))
        expect(operation["security"]).to eq([{}, { "HTTPBasic" => [] }])
        expect(operation["responses"].keys).to eq(%w[204 401 500])
        expect(request(app, :get, "/a", env: { "HTTP_AUTHORIZATION" => "Basic x" }).status).to eq(401)
      end
    end

    describe "paths and parameters" do
      it "documents one path for verbs that name its parameters differently" do
        app = build(endpoint do
          Get "/items/{id}/parts/{part}"
          Output nil, status: 204
          Params id: Path[Integer], part: Path[String]
          def show(id:, part:) = nil

          Put "/items/{item_id}/parts/{id}"
          Output nil, status: 204
          Params id: Path[String, description: "The part"], item_id: Path[Integer]
          def update(id:, item_id:) = nil
        end)
        doc = document(app)
        expect(doc["paths"].keys).to eq(["/items/{id}/parts/{part}"])
        put = doc.dig("paths", "/items/{id}/parts/{part}", "put", "parameters")
        expect(put.map { |each| [each["name"], each.dig("schema", "type")] }).to contain_exactly(%w[id integer], %w[part string])
      end

      it "documents a path parameter with include_in_schema: false: its path names it" do
        app = build(endpoint do
          Get "/items/{id}/{secret}"
          Output nil, status: 204
          Params id: Path[Integer], secret: Path[String, include_in_schema: false], token: Query[String, include_in_schema: false]
          def show(id:, secret:, token:) = nil
        end)
        expect(document(app).dig("paths", "/items/{id}/{secret}", "get", "parameters").map { |each| each["name"] }).to eq(%w[id secret])
      end

      it "documents defaults as a request sends them, in the casing of the body" do
        app = build(endpoint do
          Post "/a"
          Output nil, status: 204
          Params address: Body[Address, default: Address.new(street_name: "Main")]
          def a(address:) = nil

          Post "/b"
          Output nil, status: 204
          Params addresses: Body[List[Address], default: [Address.new(street_name: "Main")]],
                 counts: Body[List[Adornment::Model::Map[String, Integer]], default: [{ "main_site" => 1, "x_y_z" => 2 }]],
                 clash: Body[List[Adornment::Model::Map[String, Integer]], default: [{ "a_b" => 1, "aB" => 2 }]],
                 other: Body[Address, casing: :declared, default: Address.new(street_name: "Main")]
          def b(addresses:, counts:, clash:, other:) = nil
        end, casing: :camel)
        doc = document(app)
        address = doc.dig("paths", "/a", "post", "requestBody", "content", "application/json", "schema")
        expect(address["default"]).to eq("streetName" => "Main", "houseNo" => 1)
        expect(request(app, :post, "/a", json: address["default"]).status).to eq(204)
        body = schemas(doc).fetch(request_ref(doc, "/b").split("/").last)["properties"].transform_values { |each| each["default"] }
        expect(body).to eq("addresses" => [{ "streetName" => "Main", "houseNo" => 1 }], "counts" => [{ "mainSite" => 1, "xYZ" => 2 }], "clash" => nil,
                           "other" => { "street_name" => "Main", "house_no" => 1 })
        expect(request(app, :post, "/b", json: body.compact).status).to eq(204)
      end

      it "documents Date and Time defaults, in models too" do
        app = build(endpoint do
          Post "/a"
          Output nil, status: 204
          Params from: Query[Date, default: Date.new(2024, 1, 2)], to: Query[Date, format: "%d.%m.%Y", default: Date.new(2024, 1, 2)],
                 booking: Body[Booking, default: Booking.new(starts_on: Date.new(2024, 1, 2))]
          def a(from:, to:, booking:) = nil
        end)
        operation = document(app).dig("paths", "/a", "post")
        expect(operation["parameters"].map { |each| each.dig("schema", "default") }).to eq(%w[2024-01-02 02.01.2024])
        expect(operation.dig("requestBody", "content", "application/json", "schema", "default")).to eq("starts_on" => "2024-01-02")
      end
    end

    describe "metadata" do
      it "rejects Operation values the document cannot hold, all at once" do
        klass = endpoint do
          Get "/a"
          Operation summary: 123, description: :text, id: "", tags: [1], deprecated: "yes", hidden: 1
          Output nil, status: 204
          define_method(:a) { nil }

          Get "/b"
          Operation tags: "x"
          Output nil, status: 204
          define_method(:b) { nil }
        end
        expect(registry_problems { build(klass) }).to eq([
                                                           "TestEndpoint#a: Operation summary: must be a String, got 123",
                                                           "TestEndpoint#a: Operation description: must be a String, got :text",
                                                           'TestEndpoint#a: Operation id: must be a non-empty String, got ""',
                                                           "TestEndpoint#a: Operation tags: must be an Array of Strings, got [1]",
                                                           'TestEndpoint#a: Operation deprecated: must be true or false, got "yes"',
                                                           "TestEndpoint#a: Operation hidden: must be true or false, got 1",
                                                           'TestEndpoint#b: Operation tags: must be an Array of Strings, got "x"'
                                                         ])
      end

      it "takes Operation deprecated: nil and hidden: nil for false" do
        klass = endpoint do
          Get "/a"
          Operation deprecated: nil, hidden: nil
          Output nil, status: 204
          define_method(:a) { nil }
        end
        expect(document(build(klass)).dig("paths", "/a", "get").keys).not_to include("deprecated")
      end

      it "rejects App info: and servers: values that are not Strings, and leaves out nil ones" do
        expect { R::App[info: { title: "T", version: "1", summary: 1 }] }.to raise_error(ArgumentError, /info: must be a Hash/)
        expect { R::App[info: { title: "T", version: "1", description: 2 }] }.to raise_error(ArgumentError, /info: must be a Hash/)
        expect { R::App[servers: [{ url: "/v1", description: 2 }]] }.to raise_error(ArgumentError, /servers: must be an Array/)
        klass = endpoint do
          Get "/a"
          Output nil, status: 204
          define_method(:a) { nil }
        end
        doc = document(build(klass, info: { title: "T", version: "1", summary: nil }, servers: [{ url: "/v1", description: nil }]))
        expect(doc.slice("info", "servers")).to eq("info" => { "title" => "T", "version" => "1" }, "servers" => [{ "url" => "/v1" }])
      end

      it "tags the operations of a class named Endpoint" do
        klass = endpoint("Endpoint") do
          Get "/a"
          Output nil, status: 204
          define_method(:a) { nil }
        end
        expect(document(build(klass)).dig("paths", "/a", "get", "tags")).to eq(["Endpoint"])
      end

      it "rejects one path for two of the app's own pages" do
        klass = endpoint do
          Get "/a"
          Output nil, status: 204
          define_method(:a) { nil }
        end
        expect(registry_problems { build(klass, docs_url: "/openapi.json") })
          .to eq(['openapi_url: and docs_url: have the same path "/openapi.json"; give each its own'])
        expect(registry_problems { build(klass, swagger_ui_oauth2_redirect_url: "/docs") })
          .to eq(['docs_url: and swagger_ui_oauth2_redirect_url: have the same path "/docs"; give each its own'])
        expect(build(klass, docs_url: nil, swagger_ui_oauth2_redirect_url: "/openapi.json").openapi).not_to be_nil # not served
        expect(build(klass, openapi_url: nil, docs_url: "/docs", swagger_ui_oauth2_redirect_url: "/docs").openapi).to be_nil
      end
    end

    describe "declarations the document could not keep true" do
      it "rejects examples:, json_schema_extra: and Operation extra: that are not plain data" do
        value = Object.new
        expect { endpoint { Params q: Query[String, examples: [value]] } }
          .to raise_error(ArgumentError, /examples: must hold JSON values \(plain data: the document is written from them\), got \[#<Object/)
        expect { endpoint { Params q: Query[String, json_schema_extra: { "x-owner" => value }] } }
          .to raise_error(ArgumentError, /json_schema_extra: must hold JSON values/)
        klass = endpoint do
          Get "/a"
          Operation extra: { "x-owner" => value }
          Output nil, status: 204
          define_method(:a) { nil }
        end
        expect(registry_problems { build(klass) })
          .to contain_exactly(a_string_matching(/\ATestEndpoint#a: Operation extra: must hold JSON values \(plain data.*\), got \{"x-owner" ?=> ?#<Object/)) # Ruby 3.3 writes no spaces
        plain = endpoint do
          Get "/a"
          Operation extra: { "x-owner" => { team: :core, since: Date.new(2026, 1, 2), tags: ["a", 1, nil] } }
          Output nil, status: 204
          Params q: Query[String, default: "a", examples: %w[a b], json_schema_extra: { "x-unit" => "name" }]
          define_method(:a) { |q:| nil }
        end
        operation = document(build(plain)).dig("paths", "/a", "get")
        expect(operation["x-owner"]).to eq("team" => "core", "since" => "2026-01-02", "tags" => ["a", 1, nil])
        expect(operation.dig("parameters", 0, "schema").slice("examples", "x-unit")).to eq("examples" => %w[a b], "x-unit" => "name")
        expect(JSON.generate(build(plain).openapi)).to eq(JSON.generate(build(plain).openapi)) # the same on every boot
      end

      it "rejects a Query parameter that selection: true would read too" do
        problems = %w[include fields fields[stories]].map do |name|
          registry_problems do
            build(endpoint do
              Get "/stories"
              Output R::JSONAPI[Story], selection: true
              Params own: Query[String, alias: name, default: ""]
              define_method(:index) { |own:| { id: "1" } }
            end)
          end
        end
        expect(problems.flatten).to eq(%w[include fields fields[stories]].map do |name|
          "TestEndpoint#index: Output selection: true reads the query parameters include and fields[TYPE]; the Query parameter " \
            "#{name.inspect} would be read from the same text: rename it (alias:), or read the selection yourself without selection: true"
        end)
        both = registry_problems do
          build(endpoint do
            Get "/stories"
            Output R::JSONAPI[Story], selection: true
            Params include: Query[String, default: ""], fields: Query[String, default: ""]
            define_method(:index) { |include:, fields:| { id: "1" } }
          end)
        end
        expect(both).to contain_exactly(/the Query parameters "include", "fields" would be read from the same text: rename them \(alias:\)/)
        renamed = endpoint do
          Get "/stories"
          Output R::JSONAPI[Story], selection: true
          Params with: Query[String, default: ""]
          define_method(:index) { |with:| { id: "1" } }

          Get "/plain"
          Output R::JSONAPI[Story]
          Params include: Query[String, default: ""]
          define_method(:plain) { |include:| { id: include } }
        end
        doc = document(build(renamed))
        expect(doc.dig("paths", "/stories", "get", "parameters").map { |each| each["name"] }).to eq(%w[with include fields])
        expect(doc.dig("paths", "/plain", "get", "parameters").map { |each| each["name"] }).to eq(%w[include]) # the action's own
      end

      it "rejects one path segment declared with two types, by the action and a dependency" do
        klass = endpoint do
          Get "/items/{id}"
          Output nil, status: 204
          Params id: Path[Integer], short: Dep[ShortId]
          define_method(:show) { |id:, short:| nil }
        end
        expect(registry_problems { build(klass) }).to eq(
          ['TestEndpoint#show: the Path parameter id: is declared with different types (TestEndpoint#show: {"type":"integer"}; ' \
           'OpenapiDocumentSpec::ShortId#initialize: {"type":"string","maxLength":3}); it is one segment of the path, and the document ' \
           "describes it once: declare it the same way in each"]
        )
        same = endpoint do
          Get "/items/{id}"
          Output nil, status: 204
          Params id: Path[Integer], same: Dep[SameId]
          define_method(:show) { |id:, same:| nil }
        end
        expect(document(build(same)).dig("paths", "/items/{id}", "get", "parameters"))
          .to eq([{ "name" => "id", "in" => "path", "required" => true, "schema" => { "type" => "integer", "title" => "Id" } }])
      end

      it "rejects a body on a status that has none: 1xx, 204 and 304" do
        out = Out
        klass = endpoint do
          Get "/a"
          Output out, status: 204
          define_method(:a) { { id: 1, name: "a" } }

          Get "/b"
          Output [out], status: 304
          define_method(:b) { [] }

          Get "/c"
          Output File, type: "text/plain", status: 101
          define_method(:c) { "" }

          Get "/d"
          Output R::JSONAPI[Article], status: 204
          define_method(:d) { { id: 1, title: "t" } }
        end
        expect(registry_problems { build(klass) }).to eq(
          ["TestEndpoint#a: Output status 204 has no body in HTTP (1xx, 204 and 304 never do): declare `Output nil, status: 204`, " \
           "or another status for OpenapiDocumentSpec::Out",
           "TestEndpoint#b: Output status 304 has no body in HTTP (1xx, 204 and 304 never do): declare `Output nil, status: 304`, " \
           "or another status for [OpenapiDocumentSpec::Out]",
           "TestEndpoint#c: Output status 101 has no body in HTTP (1xx, 204 and 304 never do): declare `Output nil, status: 101`, " \
           "or another status for File",
           "TestEndpoint#d: Output status 204 has no body in HTTP (1xx, 204 and 304 never do): declare `Output nil, status: 204`, " \
           "or another status for JSONAPI[OpenapiDocumentSpec::Article]"]
        )
        empty = endpoint do
          Get "/a"
          Output nil, status: 204
          Output nil, status: 304
          Output out, status: 205
          define_method(:a) { nil }
        end
        expect(document(build(empty)).dig("paths", "/a", "get", "responses").transform_values { |each| each.key?("content") })
          .to include("204" => false, "304" => false, "205" => true)
      end

      it "rejects a scope the scheme's flows do not declare, and leaves a scheme without declared scopes alone" do
        klass = endpoint do
          Get "/a"
          Output nil, status: 204
          Params user: Security[ScopedUser, scopes: %w[read write admin]]
          define_method(:a) { |user:| nil }
        end
        expect(registry_problems { build(klass) })
          .to eq(['TestEndpoint#a: scopes ["write", "admin"] are not declared by Scoped, whose flows declare ["read"]: add them to the scheme\'s scopes:'])
        declared = endpoint do
          Get "/a"
          Output nil, status: 204
          Params user: Security[ScopedUser, scopes: ["read"]], other: Security[UnscopedUser, scopes: ["anything"]]
          define_method(:a) { |user:, other:| nil }
        end
        expect(document(build(declared)).dig("paths", "/a", "get", "security")).to eq([{ "Scoped" => ["read"], "Unscoped" => ["anything"] }])
      end

      it "gives each verb of a Route its own id from Operation id:" do
        out = Out
        klass = endpoint do
          Route %i[put patch], "/items"
          Operation id: "saveItem"
          Output out
          define_method(:save) { { id: 1, name: "a" } }

          Get "/items"
          Operation id: "listItems"
          Output [out]
          define_method(:index) { [] }
        end
        app = build(klass)
        expect(document(app)["paths"]["/items"].transform_values { |each| each["operationId"] })
          .to eq("put" => "saveItem_put", "patch" => "saveItem_patch", "get" => "listItems")
        expect(%i[put patch].map { |verb| request(app, verb, "/items").status }).to eq([200, 200])
      end

      it "says which linked resources a request must include, where the runtime wants them" do
        out = Out
        klass = endpoint do
          Post "/stories"
          Output out
          Params story: Body[R::JSONAPI[Story]]
          define_method(:create) { |story:| { id: 1, name: story.writer&.pen_name.to_s } }
        end
        app = build(klass)
        relationships = document(app).dig("components", "schemas", "OpenapiDocumentSpec.StoryRequestDocument", "properties", "data", "properties",
                                          "relationships", "properties")
        expect(relationships.transform_values { |each| each["description"] }).to eq(
          "writer" => "A linked resource is read from `included`; one that is not there is read from its id alone. " \
                      "`writers` requires `pen_name`: include each resource linked here.",
          "labels" => nil
        )
        post = lambda do |included|
          body = { data: { type: "stories", relationships: { writer: { data: { type: "writers", id: "1" } }, labels: { data: [{ type: "labels", id: "2" }] } } } }
          body[:included] = included if included
          response = request(app, :post, "/stories", env: { input: JSON.generate(body), "CONTENT_TYPE" => "application/vnd.api+json" })
          [response.status, response.status == 200 ? body_of(response)["name"] : body_of(response)["detail"].map { |each| each["loc"] }]
        end
        expect(post.call(nil)).to eq([422, [%w[body data relationships writer data attributes pen_name]]]) # what the description says
        expect(post.call([{ type: "writers", id: "1", attributes: { pen_name: "Ann" } }])).to eq([200, "Ann"]) # the label needs no entry
      end

      it "leaves Accept, Content-Type and Authorization header parameters out: a document ignores them, the action reads them" do
        out = Out
        klass = endpoint do
          Get "/a"
          Output out
          Params accept: Header[String, default: ""], kind: Header[String, alias: "Content-Type", default: ""],
                 authorization: Header[String, default: ""], trace: Header[String, alias: "X-Trace", default: ""]
          define_method(:a) { |accept:, kind:, authorization:, trace:| { id: 1, name: [accept, kind, authorization, trace].join("|") } }
        end
        app = build(klass)
        expect(document(app).dig("paths", "/a", "get", "parameters").map { |each| each.values_at("in", "name") }).to eq([%w[header X-Trace]])
        response = request(app, :get, "/a", env: { "HTTP_ACCEPT" => "application/json", "CONTENT_TYPE" => "text/plain", "HTTP_AUTHORIZATION" => "Bearer t",
                                                   "HTTP_X_TRACE" => "1" })
        expect(body_of(response)["name"]).to eq("application/json|text/plain|Bearer t|1")
      end
    end
  end
end
