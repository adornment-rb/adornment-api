# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module BuildersSpec
  include Adornment::API::Parameters

  # Phase 2: Endpoint[...] and App[...] builders, mount at:/tags:, Route and Operation.
  RSpec.describe "builders, routes and operation metadata" do
    let(:out) { Models.build(v: ANY) }

    describe "Endpoint[prefix:, tags:, raises:]" do
      it "prefixes routes, tags operations and declares shared errors" do
        stub_const("GoneError", Class.new(R::HTTPError[status: 410]))
        out = self.out
        klass = Class.new
        stub_const("ReportsEndpoint", klass)
        klass.include(R::Endpoint[prefix: "/reports", tags: ["Reports"], raises: [GoneError]])
        klass.class_eval do
          Get "/{id}"
          Output out
          Params id: Path[Integer]
          define_method(:show) { |id:| id.zero? ? raise(GoneError) : { v: id } }

          Get "/"
          Output out
          define_method(:index) { { v: "all" } }
        end
        app = build(klass, strict: true)
        expect(body_of(request(app, :get, "/reports/3"))).to eq("v" => 3)
        expect(body_of(request(app, :get, "/reports"))).to eq("v" => "all")
        expect(request(app, :get, "/reports/0").status).to eq(410) # declared by raises:, strict mode would raise otherwise
        expect(app.operations.map(&:tags)).to all(eq(["Reports"]))
        expect(klass.ancestors).to include(R::Endpoint)
        expect(R::Endpoint[prefix: "/reports", tags: ["Reports"]].inspect).to eq('Adornment::API::Endpoint[prefix: "/reports", tags: ["Reports"]]')
      end

      it "accepts only prefix:, tags: and raises:, with valid values" do
        expect { R::Endpoint[authenticate: :bearer] }
          .to raise_error(ArgumentError, "Endpoint[...] got unknown key(s) authenticate:; allowed: prefix:, tags:, raises:, dependencies:")
        expect { R::Endpoint[inject: [:repo]] }.to raise_error(ArgumentError, /unknown key\(s\) inject:/)
        expect { R::Endpoint[prefix: "reports"] }.to raise_error(ArgumentError, %r{prefix: must be a path like "/items"})
        expect { R::Endpoint[prefix: "/reports/"] }.to raise_error(ArgumentError, /prefix: must be a path/)
        expect { R::Endpoint[tags: "Reports"] }.to raise_error(ArgumentError, /tags: must be an Array of Strings/)
        expect { R::Endpoint[raises: [:gone]] }.to raise_error(ArgumentError, /raises: must be an Array of HTTPError classes/)
        expect { Module.new { include R::Endpoint } }.to raise_error(ArgumentError, /\Ainclude Adornment::API::Endpoint in a class, not in #<Module/)
      end

      it "rejects raises: entries that are not HTTPErrors, and two Endpoint[...] in one class" do
        out = self.out
        klass = Class.new
        stub_const("TwiceEndpoint", klass)
        klass.include(R::Endpoint[prefix: "/y"])
        klass.include(R::Endpoint[prefix: "/x"])
        klass.class_eval do
          Get "/a"
          Output out
          define_method(:a) { { v: 1 } }
        end
        strings = Class.new
        stub_const("StringsEndpoint", strings)
        strings.include(R::Endpoint[raises: [String]])
        strings.class_eval do
          Get "/b"
          Output out
          define_method(:b) { { v: 1 } }
        end
        expect(registry_problems { build(klass, strings) }).to include(
          "TwiceEndpoint includes Endpoint[...] 2 times; include it once",
          "StringsEndpoint#b: Raises String must be an Adornment::API::HTTPError subclass with a status, or an exception class mapped with `from` or `ExceptionHandler`"
        )
      end
    end

    describe "App[...]" do
      it "accepts only its keys, with valid values" do
        expect { R::App[errors: {}] }.to raise_error(ArgumentError, /unknown key\(s\) errors:; allowed: info:, servers:, tag_docs:, strict:, lint:, json_api_negotiation:, openapi_url:, docs_url:/)
        expect { R::App[info: { title: "T" }] }.to raise_error(ArgumentError, /info: must be a Hash with title: and version:/)
        expect { R::App[servers: ["https://x"]] }.to raise_error(ArgumentError, /servers: must be an Array of \{ url:, description: \}/)
        expect { R::App[tag_docs: { Items: 1 }] }.to raise_error(ArgumentError, /tag_docs: must be a Hash of tag name => description/)
        expect { R::App[strict: "yes"] }.to raise_error(ArgumentError, /strict: must be true or false/)
        expect { R::App[validators: [1]] }.to raise_error(ArgumentError, /validators: must be an Array of validation plugins responding to compile\(parameter\)/)
        expect { R::App[docs_url: "docs"] }.to raise_error(ArgumentError, %r{docs_url: must be a path starting with /})
      end

      it "is inherited, and App[...] on a configured class changes only the given keys" do
        base = R::App[info: { title: "Base", version: "1" }, strict: true]
        derived = Class.new(base)[strict: false]
        expect(derived.config.to_h).to include(info: { title: "Base", version: "1" }, strict: false)
        expect(Class.new(base).config.strict).to be(true)
        expect(R::App.config.strict).to be_nil
      end

      it "defaults the document's info to the class name and version 0.1.0, and serves docs at /docs" do
        out = self.out
        klass = endpoint do
          Get "/x"
          Output out
          define_method(:x) { { v: 1 } }
        end
        app_class = Class.new(R::App[strict: false]) { mount klass }
        stub_const("InventoryApp", app_class)
        app = app_class.new
        expect(app.openapi["info"]).to eq("title" => "InventoryApp", "version" => "0.1.0")
        expect(request(app, :get, "/docs").status).to eq(200)
      end
    end

    describe "App[generate_unique_id:]" do
      it "defaults to method name + path + HTTP method, non-word characters replaced" do
        route = R::RouteInfo.new(endpoint: Object, name: :show, verb: "GET", path: "/items/{item_id}", tags: [])
        expect(R.generate_unique_id(route)).to eq("show_items__item_id__get")
        expect(R.generate_unique_id(route.with(name: :ok?, path: "/", verb: "DELETE"))).to eq("ok___delete")
        expect(R::App.config.generate_unique_id).to eq(R.method(:generate_unique_id))
      end

      it "is called with each route without Operation id:, and must return a non-empty String" do
        out = self.out
        klass = Class.new
        stub_const("ReportsEndpoint", klass)
        klass.include(R::Endpoint[prefix: "/reports", tags: ["Reports"]])
        klass.class_eval do
          Get "/{id}"
          Output out
          Params id: Path[Integer]
          define_method(:show) { |id:| { v: id } }

          Post "/"
          Operation id: "createReport"
          Output out
          define_method(:create) { { v: 1 } }
        end
        seen = []
        custom = lambda do |route|
          seen << route
          "#{route.tags.first}-#{route.name}"
        end
        app = build(klass, generate_unique_id: custom)
        expect(app.operations.map(&:operation_id)).to eq(%w[Reports-show createReport])
        expect(seen.map(&:to_h)).to eq([{ endpoint: klass, name: :show, verb: "GET", path: "/reports/{id}", tags: ["Reports"] }])
        expect(app.openapi.dig("paths", "/reports/{id}", "get", "operationId")).to eq("Reports-show")

        expect(registry_problems { build(klass, generate_unique_id: -> (_) {}) })
          .to eq(["ReportsEndpoint#show: generate_unique_id returned nil; it must return a non-empty String"])
        expect { R::App[generate_unique_id: "show"] }
          .to raise_error(ArgumentError, /App\[...\] generate_unique_id: must respond to call\(route\)/)
      end
    end

    describe "mount at:, tags:" do
      it "replaces the prefix and adds tags; nothing else is overridable" do
        out = self.out
        klass = Class.new
        stub_const("PetsEndpoint", klass)
        klass.include(R::Endpoint[prefix: "/pets", tags: ["Pets"]])
        klass.class_eval do
          Get "/{name}"
          Output out
          Params name: Path[String]
          define_method(:show) { |name:| { v: name } }
        end
        app = Class.new(R::App[strict: true]) do
          mount klass
          mount klass, at: "/v2/animals", tags: ["V2"]
        end
        twice = app.new # operationIds include the path, so both mounts get their own
        expect(twice.operations.map(&:operation_id)).to eq(%w[show_pets__name__get show_v2_animals__name__get])
        expect(body_of(request(twice, :get, "/pets/rex"))).to eq("v" => "rex")
        app = Class.new(R::App[strict: true]) { mount klass, at: "/v2/animals", tags: ["V2"] }.new
        expect(body_of(request(app, :get, "/v2/animals/rex"))).to eq("v" => "rex")
        expect(request(app, :get, "/pets/rex").status).to eq(404)
        expect(app.operations.first.tags).to eq(%w[Pets V2])
        expect { Class.new(R::App) { mount klass, at: "v2" } }.to raise_error(ArgumentError, /mount at: must be a path/)
        expect { Class.new(R::App) { mount klass, tags: "V2" } }.to raise_error(ArgumentError, /mount tags: must be an Array of Strings/)
        expect { Class.new(R::App) { mount klass, prefix: "/x" } }.to raise_error(ArgumentError, /unknown keyword: :prefix/)
      end
    end

    describe "Route" do
      it "serves one path for several methods, with one operationId per method" do
        out = self.out
        klass = endpoint do
          Route %i[put patch], "/items/{id}"
          Output out
          Params id: Path[Integer], request: Request
          define_method(:update) { |id:, request:| { v: [request.request_method, id] } }
        end
        app = build(klass)
        expect(body_of(request(app, :put, "/items/1"))).to eq("v" => ["PUT", 1])
        expect(body_of(request(app, :patch, "/items/2"))).to eq("v" => ["PATCH", 2])
        expect(app.operations.map(&:operation_id)).to eq(%w[update_items__id__put update_items__id__patch])
      end

      it "rejects unknown methods when declared" do
        expect { endpoint { Route %i[get fetch], "/x" } }.to raise_error(ArgumentError, /Route methods must be some of \[:get, :post/)
        expect { endpoint { Route [], "/x" } }.to raise_error(ArgumentError, /Route methods must be some of/)
      end

      it "stores the normalized method list frozen" do
        route = Adornment::API::Route.new(%i[get get post], "/x")
        expect(route.methods).to eq(%i[get post]).and be_frozen
      end
    end

    describe "Operation" do
      it "sets the operationId, and hidden: leaves the operation out of OpenAPI but still serves it" do
        out = self.out
        klass = endpoint do
          Get "/a"
          Operation id: "fetchA", summary: "A"
          Output out
          define_method(:a) { { v: "a" } }

          Get "/internal"
          Operation hidden: true
          Output out
          define_method(:internal) { { v: "internal" } }
        end
        app = build(klass)
        expect(app.operations.map(&:operation_id)).to eq(%w[fetchA internal_internal_get])
        expect(app.openapi["paths"].keys).to eq(["/a"])
        expect(body_of(request(app, :get, "/internal"))).to eq("v" => "internal")
      end

      it "takes its dependencies: as an Array" do
        klass = endpoint do
          Get "/a"
          Operation dependencies: String
          Output nil, status: 204
          define_method(:a) { nil }
        end
        expect(registry_problems { build(klass) }).to eq(["TestEndpoint#a: Operation dependencies: must be an Array"])
      end

      it "keeps a duplicate operationId a boot error, explicit or generated" do
        out = self.out
        klass = endpoint("DupEndpoint") do
          Get "/a"
          Operation id: "same"
          Output out
          define_method(:a) { { v: 1 } }

          Get "/b"
          Operation id: "same"
          Output out
          define_method(:b) { { v: 1 } }

          Get "/c-d"
          Output out
          define_method(:cd) { { v: 1 } }

          Get "/c_d"
          Output out
          define_method(:cd2) { { v: 1 } }
        end
        expect(registry_problems { build(klass, generate_unique_id: -> (route) { route.path.tr("-", "_") }) }).to contain_exactly(
          "duplicate operationId \"same\": DupEndpoint#a, DupEndpoint#b",
          "duplicate operationId \"/c_d\": DupEndpoint#cd, DupEndpoint#cd2"
        )
      end

      it "no longer accepts status: or metadata on route annotations" do
        expect { endpoint { Get "/x", status: 201 } }.to raise_error(ArgumentError, /wrong number of arguments \(given 2, expected 1\)/)
        expect { endpoint { Post "/x", summary: "x" } }.to raise_error(ArgumentError, /wrong number of arguments \(given 2, expected 1\)/)
      end
    end
  end
end
