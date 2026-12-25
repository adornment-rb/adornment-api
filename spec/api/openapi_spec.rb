# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module OpenapiSpec
  include Adornment::API::Parameters

  require "json_schemer"
  require_relative "../../examples/shop/app"

  RSpec.describe "OpenAPI" do
    let(:snapshot) { File.expand_path("../fixtures/shop_openapi.json", __dir__) }
    let(:app) { Shop.app(strict: false) }

    it "matches the snapshot, key order included (UPDATE_SNAPSHOTS=1 rewrites it)" do
      File.write(snapshot, "#{JSON.pretty_generate(app.openapi)}\n") if ENV["UPDATE_SNAPSHOTS"]
      # Compared compactly: pretty-printing of empty arrays differs between json gem versions.
      expect(JSON.generate(app.openapi)).to eq(JSON.generate(JSON.parse(File.read(snapshot))))
    end

    describe "parameter annotations" do
      let(:parameters_snapshot) { File.expand_path("../fixtures/parameters_openapi.json", __dir__) }

      before { load File.expand_path("../fixtures/parameters_endpoint.rb", __dir__) unless defined?(ParametersFixture) }

      let(:doc) { ParametersFixture::App.new.openapi }

      it "matches the snapshot and is valid OpenAPI 3.1" do
        File.write(parameters_snapshot, "#{JSON.pretty_generate(doc)}\n") if ENV["UPDATE_SNAPSHOTS"]
        expect(JSON.generate(doc)).to eq(JSON.generate(JSON.parse(File.read(parameters_snapshot))))
        expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
      end

      it "documents path, query, header and cookie parameters, models field by field, and a dependency's parameters" do
        params = doc.dig("paths", "/boards/{board_id}/notes", "get", "parameters")
        expect(params.map { |p| p.values_at("in", "name", "required") }).to eq([
                                                                                 ["path", "board_id", true], ["query", "q", false], ["query", "limit", false], ["query", "ids", false],
                                                                                 ["query", "word", false],
                                                                                 ["query", "page", false], ["query", "size", false], # declared by Dep[Pagination]; grouped by `in`
                                                                                 ["header", "user-agent", false], ["header", "X-Trace-Id", false], ["header", "legacy_key", false], ["header", "x-request-id", true], ["header", "x-span", false],
                                                                                 ["cookie", "locale", false], ["cookie", "theme", false]
                                                                               ])
        expect(params[0]).to eq("name" => "board_id", "in" => "path", "required" => true, "description" => "The board",
                                "schema" => { "type" => "integer", "title" => "Board", "description" => "The board", "minimum" => 1 })
        expect(params[4]).to eq("name" => "word", "in" => "query", "required" => false, "deprecated" => true,
                                "schema" => { "type" => %w[string null], "minLength" => 2, "pattern" => "^[a-z]+$",
                                              "title" => "Word", "examples" => ["lamp"], "default" => nil })
        # a nil default of a non-nilable type is left out; the type stays as declared
        expect(params[9]).to eq("name" => "legacy_key", "in" => "header", "required" => false, "schema" => { "type" => %w[string null], "title" => "Legacy Key", "default" => nil })
        expect(params[8]["schema"]).to eq("type" => "string", "title" => "X-Trace-Id", "default" => "-")
        expect(params.map { |p| p["name"] }).not_to include("internal") # include_in_schema: false
      end

      it "documents embedded JSON bodies and forms as Body_<operationId> components, files by media type" do
        schemas = doc.dig("components", "schemas")
        expect(doc.dig("paths", "/boards/{board_id}/notes", "post", "requestBody", "content").keys).to eq(["application/json"])
        expect(schemas["Body_create_boards__board_id__notes_post"]["properties"].keys).to eq(%w[note meta priority])
        expect(schemas["Body_create_boards__board_id__notes_post"]["required"]).to eq(%w[note meta])
        expect(schemas["Body_rename_boards__board_id__title_put"]["properties"]).to eq("title" => { "type" => "string", "maxLength" => 80, "title" => "Title" })
        expect(doc.dig("paths", "/boards/{board_id}/cover", "put", "requestBody", "content").keys).to eq(["multipart/form-data"])
        expect(schemas["Body_cover_boards__board_id__cover_put"]["properties"].slice("image", "extras")).to eq(
          "image" => { "type" => "string", "contentMediaType" => "application/octet-stream", "title" => "Image", "description" => "The cover" },
          "extras" => { "type" => "array", "items" => { "type" => "string", "contentMediaType" => "application/octet-stream" }, "title" => "Extras" }
        )
        expect(doc.dig("paths", "/login", "post", "requestBody", "content").keys).to eq(["application/x-www-form-urlencoded"])
        expect(schemas["Body_login_login_post"]["required"]).to eq(%w[username pass])
      end

      it "adds the ValidationError schemas and a 422 on every operation with parameters or a body" do
        expect(doc.dig("components", "schemas", "HTTPValidationError")).to eq(
          "type" => "object", "title" => "HTTPValidationError",
          "properties" => { "detail" => { "type" => "array", "title" => "Detail", "items" => { "$ref" => "#/components/schemas/ValidationError" } } },
          "required" => ["detail"]
        )
        expect(doc.dig("components", "schemas", "ValidationError", "required")).to eq(%w[loc msg type])
        expect(doc.dig("components", "schemas", "ValidationError", "properties").keys).to eq(%w[loc msg type ctx])
        with = doc["paths"].except("/health").values.flat_map(&:values)
        expect(with.map { |op| op.dig("responses", "422") }).to all(eq(
                                                                      "description" => "Validation Error",
                                                                      "content" => { "application/json" => { "schema" => { "$ref" => "#/components/schemas/HTTPValidationError" } } }
                                                                    ))
        expect(doc.dig("paths", "/health", "get", "responses").keys).to eq(%w[200 500])
      end
    end

    describe "routing, metadata and outputs" do
      let(:operations_snapshot) { File.expand_path("../fixtures/operations_openapi.json", __dir__) }

      before { load File.expand_path("../fixtures/operations_endpoint.rb", __dir__) unless defined?(OperationsFixture) }

      let(:doc) { OperationsFixture::App.new.openapi }

      it "matches the snapshot and is valid OpenAPI 3.1" do
        File.write(operations_snapshot, "#{JSON.pretty_generate(doc)}\n") if ENV["UPDATE_SNAPSHOTS"]
        expect(JSON.generate(doc)).to eq(JSON.generate(JSON.parse(File.read(operations_snapshot))))
        expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
      end

      it "tags an operation without tags with its class's name, without Routes or Endpoint at its end" do
        names = %w[Shop::ItemsRoutes OrdersEndpoint Routes Endpoint Reports]
        classes = names.map do |name|
          endpoint(name) do
            Get "/#{name.downcase.tr(':', '-')}"
            Output nil, status: 204
            def show = nil
          end
        end
        tags = build(*classes).openapi["paths"].values.map { |path| path.dig("get", "tags") }
        expect(tags.flatten).to match_array(%w[Items Orders Routes Endpoint Reports])
      end

      it "documents App[info:, servers:, tag_docs:]" do
        expect(doc["info"]).to eq("title" => "Operations", "version" => "2.0", "description" => "Phase 2 features")
        expect(doc["servers"]).to eq([{ "url" => "https://api.example.com", "description" => "production" }])
        expect(doc["tags"]).to eq([{ "name" => "Reports", "description" => "Everything about reports" },
                                   { "name" => "Pets", "description" => "Cats and dogs" }])
      end

      it "documents Operation metadata, prefixes, mount at:/tags:, Route and hidden operations" do
        show = doc.dig("paths", "/reports/{id}", "get")
        expect(show.slice("operationId", "summary", "description", "tags"))
          .to eq("operationId" => "getReport", "summary" => "Show a report", "description" => "One report by id.", "tags" => %w[Reports Read])
        latest = doc.dig("paths", "/reports/{id}/latest", "get")
        expect(latest.slice("deprecated", "x-internal")).to eq("deprecated" => true, "x-internal" => true)
        expect(doc.dig("paths", "/reports/{id}").keys).to eq(%w[get put patch])
        expect(doc.dig("paths", "/reports/{id}", "put", "operationId")).to eq("update_reports__id__put")
        expect(doc.dig("paths", "/v2/pets/{name}", "get", "tags")).to eq(["Pets"])
        expect(doc["paths"].keys).not_to include("/reports/debug", "/pets/{name}")
      end

      it "documents every Output: several statuses, AnyOf, nil, File, Redirect, and raises: of the class" do
        create = doc.dig("paths", "/reports", "post", "responses")
        expect(create.keys).to eq(%w[201 202 410 500])
        expect(create.dig("201", "headers", "Location")).to eq("required" => true, "schema" => { "type" => "string" })
        expect(doc.dig("paths", "/v2/pets/{name}", "get", "responses", "200", "content", "application/json", "schema"))
          .to eq("anyOf" => [{ "$ref" => "#/components/schemas/OperationsFixture.CatOut" },
                             { "$ref" => "#/components/schemas/OperationsFixture.DogOut" }])
        expect(doc.dig("paths", "/reports/{id}", "put", "responses", "204")).to eq("description" => "No Content")
        expect(doc.dig("paths", "/reports/{id}/export.csv", "get", "responses", "200", "content"))
          .to eq("text/csv" => { "schema" => { "type" => "string", "format" => "binary" } })
        expect(doc.dig("paths", "/reports/{id}/latest", "get", "responses", "307"))
          .to eq("description" => "Temporary Redirect", "headers" => { "Location" => { "required" => true, "schema" => { "type" => "string" } } })
      end
    end

    it "is a valid OpenAPI 3.1 document, but for the relative tokenUrl" do
      # OpenAPI 3.1's schema wants an absolute tokenUrl (format: uri); the shop's is
      # relative ("/auth/token"), which Swagger UI resolves against the page. That is the only
      # failure allowed: the flow then also fails the scheme's unevaluatedProperties.
      errors = JSONSchemer.openapi(app.openapi).validate.map { |e| e.slice("error", "data_pointer") }
      flows = "/components/securitySchemes/OAuth2PasswordBearer/flows"
      expect(errors.map { |e| e["data_pointer"] }).to contain_exactly("#{flows}/password/tokenUrl", flows)
      expect(errors.find { |e| e["data_pointer"].end_with?("tokenUrl") }["error"]).to include("does not match format: uri")
    end

    it "is deterministic across builds" do
      expect(JSON.generate(Shop.app.openapi)).to eq(JSON.generate(app.openapi))
    end

    it "documents parameters, bodies, responses and components from the registry" do
      doc = app.openapi
      index = doc.dig("paths", "/items", "get")
      expect(index["parameters"].map { |p| p.values_at("name", "in") }) # a flattened query model, then the action's own
        .to eq([%w[q query], %w[category_id query], %w[min_price query], %w[max_price query], %w[sort query],
                %w[tag query], %w[page query], %w[per_page query], %w[X-Request-ID header], %w[currency cookie]])
      expect(index["parameters"][5]["schema"])
        .to eq("type" => "array", "items" => { "type" => "string" }, "maxItems" => 5, "title" => "Tag",
               "description" => "Items with all of these: `?tag=a&tag=b`", "default" => [])
      expect(index["parameters"][4]["schema"])
        .to eq("type" => "string", "enum" => %w[newest name price -price], "title" => "Sort",
               "description" => "`-price`: the highest price first", "default" => "newest")
      expect(index["parameters"][7]["schema"])
        .to eq("type" => "integer", "minimum" => 1, "maximum" => 100, "title" => "Per Page", "default" => 20)
      expect(index.dig("responses", "200", "content", "application/json", "schema")).to eq("$ref" => "#/components/schemas/Shop.ItemPageResponse")
      expect(index.dig("responses", "200", "headers")).to eq("X-Request-ID" => { "required" => true, "schema" => { "type" => "string" } })
      expect(index).not_to include("security") # public: no CurrentUser
      expect(doc.dig("paths", "/items/{id}", "patch", "security"))
        .to eq([{ "APIKeyCookie" => ["items"] }, { "OAuth2PasswordBearer" => ["items"] }, { "APIKeyHeader" => ["items"] }])
      expect(doc.dig("paths", "/items/{id}", "patch", "responses").keys).to eq(%w[200 401 403 404 409 422 500 503])
      expect(doc.dig("paths", "/auth/login", "post", "responses", "429", "headers"))
        .to eq("Retry-After" => { "required" => true, "schema" => { "type" => "integer" } })

      place = doc.dig("paths", "/orders", "post")
      expect(place.dig("responses", "409", "content", "application/json", "schema"))
        .to eq("$ref" => "#/components/schemas/Error_out_of_stock") # named by the error's code
      expect(place["operationId"]).to eq("orders_create") # ShopApp[generate_unique_id:]
      expect(doc.dig("components", "schemas", "Shop.OrderResponse", "properties", "lines"))
        .to eq("type" => "array", "items" => { "$ref" => "#/components/schemas/Shop.OrderLineResponse" }, "title" => "Lines")
      expect(doc.dig("components", "schemas", "Shop.CategoryTreeResponse", "properties", "children", "items"))
        .to eq("$ref" => "#/components/schemas/Shop.CategoryTreeResponse") # recursive

      create = doc.dig("paths", "/items", "post")
      expect(create.dig("requestBody", "content", "application/json", "schema"))
        .to eq("$ref" => "#/components/schemas/Shop.CreateItemRequest")
      expect(create.dig("responses", "201", "headers", "Location")).to eq("required" => true, "schema" => { "type" => "string" })
      expect(doc.dig("components", "schemas", "Shop.CreateItemRequest", "properties", "category_id"))
        .to eq("type" => %w[integer null], "title" => "Category Id", "description" => "The category it is listed in",
               "examples" => [1], "default" => nil)
      expect(doc.dig("paths", "/items/{id}", "delete", "responses", "204")).to eq("description" => "Removed")
      expect(doc.dig("paths", "/items/{id}/image", "put", "requestBody", "content").keys).to eq(["multipart/form-data"])
    end

    it "groups errors that share a status with anyOf: a body may fit two of them" do
      out = Models.build(v: ANY)
      stub_const("AError", Class.new(R::HTTPError[status: 409]))
      stub_const("BError", Class.new(R::HTTPError[status: 409, headers: { "X-Why" => String }]) do
        Field(String)
        attr_reader :why
      end)
      klass = endpoint do
        Get "/x"
        Output out
        Raises [AError, BError]
        define_method(:x) { { v: 1 } }
      end
      conflict = build(klass, info: { title: "T", version: "1" }).openapi.dig("paths", "/x", "get", "responses", "409")
      expect(conflict.dig("content", "application/json", "schema", "anyOf"))
        .to eq([{ "$ref" => "#/components/schemas/ErrorOut" }, { "$ref" => "#/components/schemas/Error_b" }])
      doc = build(klass, info: { title: "T", version: "1" }).openapi
      expect(doc.dig("components", "schemas", "Error_b")).to eq(
        "type" => "object", "title" => "BError",
        "properties" => { "code" => { "const" => "b" }, "message" => { "type" => "string" }, "why" => { "type" => "string", "title" => "Why" } },
        "required" => %w[code message why]
      )
      expect(conflict["headers"]).to eq("X-Why" => { "required" => false, "schema" => { "type" => "string" } })
    end

    describe "serving" do
      it "serves /openapi.json with the mount point as server" do
        plain = request(app, :get, "/openapi.json")
        expect(body_of(plain)).to eq(JSON.parse(JSON.generate(app.openapi)))
        mounted = request(app, :get, "/openapi.json", env: { "SCRIPT_NAME" => "/api" })
        expect(body_of(mounted)["servers"]).to eq([{ "url" => "/api" }])
      end

      it "serves Swagger UI at /docs unless docs_url: nil" do
        docs = request(app, :get, "/docs", env: { "SCRIPT_NAME" => "/api" })
        expect(docs.headers["content-type"]).to eq("text/html; charset=utf-8")
        # Script-safe JSON: json 3.3 writes "<" as \u003c, older versions "/" as "\/"
        url, redirect = ["/api/openapi.json", "/api/docs/oauth2-redirect"].map { |text| JSON.generate(text, script_safe: true) }
        expect(docs.body).to include("swagger-ui-dist@5", %("url":#{url}), "oauth2RedirectUrl: window.location.origin + #{redirect}",
                                     "<title>Shop API</title>")
        hidden = Shop::ShopApp[docs_url: nil].new
        expect(request(hidden, :get, "/docs").status).to eq(404)
      end

      # What the docs page hands to SwaggerUIBundle, before its own oauth2RedirectUrl.
      def swagger_ui_options(app, env = {})
        JSON.parse(request(app, :get, "/docs", env: env).body[/SwaggerUIBundle\(Object\.assign\((\{.*?\}), \{ oauth2RedirectUrl/, 1])
      end

      it "gives Swagger UI the settings of swagger_ui_parameters:, under its own names" do
        expect(swagger_ui_options(Shop::ShopApp[swagger_ui_parameters: nil].new)).to eq("url" => "/openapi.json", "dom_id" => "#swagger-ui")
        set = Shop::ShopApp[swagger_ui_parameters: {
          persist_authorization: true, doc_expansion: "none", filter: "items", default_models_expand_depth: -1,
          syntax_highlight: { activated: true, theme: "nord" }, supported_submit_methods: %w[get head], validator_url: nil,
          operations_sorter: "alpha", try_it_out_enabled: false
        }].new
        expect(swagger_ui_options(set, { "SCRIPT_NAME" => "/api" })).to eq(
          "persistAuthorization" => true, "docExpansion" => "none", "filter" => "items", "defaultModelsExpandDepth" => -1,
          "syntaxHighlight" => { "activated" => true, "theme" => "nord" }, "supportedSubmitMethods" => %w[get head], "validatorUrl" => nil,
          "operationsSorter" => "alpha", "tryItOutEnabled" => false, "url" => "/api/openapi.json", "dom_id" => "#swagger-ui"
        )
        expect(swagger_ui_options(Shop::ShopApp[swagger_ui_parameters: { syntax_highlight: false, filter: true }].new))
          .to include("syntaxHighlight" => false, "filter" => true)
      end

      it "keeps a setting's text inside the script" do
        closing = Shop::ShopApp[swagger_ui_parameters: { filter: "</script><script>alert(1)</script>" }].new
        expect(request(closing, :get, "/docs").body.scan("</script>").size).to eq(2) # the bundle's tag and the page's own
        expect(swagger_ui_options(closing)["filter"]).to eq("</script><script>alert(1)</script>")
      end

      it "refuses swagger_ui_parameters: that are not Swagger UI's plain settings, and values of another type" do
        refused = -> (value) { Adornment::API::App[swagger_ui_parameters: value] }
        # The page's own settings, JavaScript ones, and the one that lets a link change the others.
        %i[url dom_id oauth2_redirect_url request_interceptor plugins query_config_enabled].each do |key|
          expect { refused.call({ key => "x" }) }.to raise_error(ArgumentError, /swagger_ui_parameters: takes deep_linking:, .*; not :#{key}/)
        end
        expect { refused.call({ doc_expansion: "all" }) }.to raise_error(ArgumentError, /doc_expansion: must be one of "list", "full", "none"/)
        expect { refused.call({ operations_sorter: "size" }) }.to raise_error(ArgumentError, /operations_sorter: must be one of "alpha", "method"/)
        expect { refused.call({ persist_authorization: "yes" }) }.to raise_error(ArgumentError, /persist_authorization: must be true or false/)
        expect { refused.call({ max_displayed_tags: "3" }) }.to raise_error(ArgumentError, /max_displayed_tags: must be an Integer/)
        expect { refused.call({ filter: 1 }) }.to raise_error(ArgumentError, /filter: must be true, false or a String/)
        expect { refused.call({ validator_url: false }) }.to raise_error(ArgumentError, /validator_url: must be a String or nil/)
        expect { refused.call({ supported_submit_methods: "get" }) }.to raise_error(ArgumentError, /must be an Array of Strings/)
        [true, { theme: "dracula" }, { activated: "yes" }, { style: "nord" }].each do |highlight|
          expect { refused.call({ syntax_highlight: highlight }) }.to raise_error(ArgumentError, /syntax_highlight: must be false, or a Hash of activated:/)
        end
        expect { refused.call(%w[persistAuthorization]) }.to raise_error(ArgumentError, /must be a Hash of Swagger UI settings/)
        expect(Adornment::API::App[swagger_ui_parameters: nil].config.swagger_ui_settings).to eq({})
      end

      it "takes every setting of swagger_ui_parameters: with a value of its type" do
        samples = { boolean: true, integer: 2, boolean_or_string: "items", strings: %w[get], optional_string: "https://validator.example",
                    syntax_highlight: { theme: "idea" } }
        table = Adornment::API::App::SwaggerUI::PARAMETERS
        all = table.to_h { |key, (_name, type)| [key, type.is_a?(Array) ? type.first : samples.fetch(type)] }
        expect(swagger_ui_options(Shop::ShopApp[swagger_ui_parameters: all].new).keys).to eq(table.values.map(&:first) + %w[url dom_id])
      end

      it "loads Swagger UI by exact version, each file with its hash" do
        from = %(="https://cdn.jsdelivr.net/npm/swagger-ui-dist@5.36.0/)
        anonymous = %(crossorigin="anonymous")
        tags = (request(app, :get, "/docs").body + request(app, :get, "/docs/oauth2-redirect").body).scan(/<(?:link|script)[^>]*jsdelivr[^>]*>/)
        expect(tags).to eq(
          [%(<link rel="stylesheet" href#{from}swagger-ui.css" integrity="sha256-frn1oSXkvJs/C3GGm2bRo9fFAfly9T1E75HCrmxb2l4=" #{anonymous}>),
           %(<script src#{from}swagger-ui-bundle.js" integrity="sha256-sWTFoiU15A2uCMACcWdKZ+Q37BlQmMVfzt+P+sesPIg=" #{anonymous}>),
           %(<script src#{from}oauth2-redirect.js" integrity="sha256-pcijTgnklzc4LMUBlEbux8PbNGGWP8W/5Eg2HTxVSek=" #{anonymous}>)]
        )
      end

      it "serves the document and the docs page to everyone, whatever the app's own dependencies require" do
        stub_const("DOCS_KEY", Adornment::API::Security::APIKeyHeader.new(name: "X-Key", scheme_name: "DocsKey"))
        closed = Shop::ShopApp[dependencies: [DOCS_KEY]].new
        expect(%w[/openapi.json /docs /docs/oauth2-redirect].map { |path| request(closed, :get, path).status }).to eq([200, 200, 200])
        off = Shop::ShopApp[dependencies: [DOCS_KEY], openapi_url: nil].new
        expect(%w[/openapi.json /docs /docs/oauth2-redirect].map { |path| request(off, :get, path).status }).to eq([404, 404, 404])
      end
    end
  end
end
