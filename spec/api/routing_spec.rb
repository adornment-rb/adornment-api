# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module RoutingSpec
  include Adornment::API::Parameters

  RSpec.describe "routing and path parameters" do
    let(:out) { Models.build(v: ANY) }

    let(:app) do
      out = self.out
      build(endpoint do
        Get "/items/{id}"
        Output out
        Params id: Path[Integer]
        define_method(:by_id) { |id:| { v: [id, id.class.name] } }

        Get "/items/new"
        Output out
        define_method(:fresh) { { v: "static" } }

        Post "/items/{id}/tags/{tag}"
        Output out
        Params tag: Path[String], id: Path[Integer]
        define_method(:tag) { |tag:, id:| { v: [id, tag] } }
      end)
    end

    it "casts Path parameters and passes them by name, in any order" do
      expect(body_of(request(app, :get, "/items/42"))).to eq("v" => [42, "Integer"])
      expect(body_of(request(app, :post, "/items/7/tags/red"))).to eq("v" => [7, "red"])
    end

    it "routes every method that has an annotation" do
      verbs = %w[Get Post Put Patch Delete Head Options]
      app = build(endpoint do
        verbs.each do |verb|
          public_send(verb, "/#{verb.downcase}")
          Output nil, status: 204
          define_method(verb.downcase) { nil }
        end
      end)
      expect(app.operations.map(&:verb)).to eq(verbs.map(&:upcase))
      expect(verbs.map { |verb| request(app, verb, "/#{verb.downcase}").status }).to all(eq(204))
    end

    it "calls an action whose name or keywords plain Ruby could not spell in a call" do
      out = self.out
      app = build(endpoint do
        Get "/size"
        Output out
        Params größe: Query[Integer]
        define_method(:size) { |größe:| { v: größe } } # rubocop:disable Naming/AsciiIdentifiers -- what is tested

        Get "/items/{id}"
        Output out
        Params id: Path[Integer]
        define_method(:[]) { |id:| { v: id } }
      end)
      expect(%w[/size?gr%C3%B6%C3%9Fe=42 /items/7].map { |path| body_of(request(app, :get, path)) }).to eq([{ "v" => 42 }, { "v" => 7 }])
    end

    it "prefers static segments over parameters" do
      expect(body_of(request(app, :get, "/items/new"))).to eq("v" => "static")
      expect(body_of(request(app, :get, "/items/-3"))).to eq("v" => [-3, "Integer"])
    end

    it "answers 422 when a Path value cannot be cast (routing is untyped)" do
      response = request(app, :post, "/items/abc/tags/red")
      expect(response.status).to eq(422)
      expect(body_of(response)["detail"]).to eq([{ "type" => "int_parsing", "loc" => %w[path id],
                                                   "msg" => "Input should be a valid integer, unable to parse string as an integer" }])
    end

    it "answers 404 for unknown paths" do
      response = request(app, :get, "/nothing/here")
      expect([response.status, body_of(response)]).to eq([404, { "code" => "not_found", "message" => "Not Found" }])
    end

    it "matches a path by its decoded segments: empty ones are skipped, and %2F stays inside its segment" do
      out = self.out
      routed = build(endpoint("CanonicalEndpoint") do
        Get "/admin/users"
        Output out
        define_method(:users) { { v: "users" } }

        Get "/files/{name}"
        Output out
        Params name: Path[String]
        define_method(:file) { |name:| { v: name } }
      end)
      %w[/admin/users //admin/users /admin//users /admin/users/ /admin/users// /%61dmin/users /admin/%75sers].each do |path|
        # the path as a server passes it (a URL that starts with // would name a host)
        expect([path, body_of(request(routed, :get, "/", env: { "PATH_INFO" => path }))]).to eq([path, { "v" => "users" }])
      end
      expect(body_of(request(routed, :get, "/files/a%2Fb"))).to eq("v" => "a/b")
      expect(body_of(request(routed, :get, "/files/..%2F..%2Fetc"))).to eq("v" => "../../etc") # a value: the app decides what a name may be
      expect(request(routed, :get, "/files/a/b").status).to eq(404)
      expect(request(routed, :get, "/admin%2Fusers").status).to eq(404) # one segment, "admin/users": no route
    end

    it "percent-decodes segments and ignores trailing slashes" do
      out = self.out
      decoded = build(endpoint("DecodeEndpoint") do
        Get "/names/{name}"
        Output out
        Params name: Path[String]
        define_method(:show) { |name:| { v: name } }
      end)
      expect(body_of(request(decoded, :get, "/names/a%20b/"))).to eq("v" => "a b")
    end

    it "answers 405 with Allow for a known path and another verb" do
      response = request(app, :delete, "/items/1")
      expect(response.status).to eq(405)
      expect(response.headers["allow"]).to eq("GET, HEAD")
    end

    it "answers HEAD from the GET route without a body" do
      response = request(app, :head, "/items/1")
      expect(response.status).to eq(200)
      expect(response.body).to eq("")
    end

    it "serves static routes from the exact table, including HEAD, trailing slashes and 405" do
      expect(body_of(request(app, :get, "/items/new/"))).to eq("v" => "static")
      expect(request(app, :head, "/items/new").status).to eq(200)
      expect(request(app, :put, "/items/new").headers["allow"]).to eq("GET, HEAD")
    end

    it "backtracks path values when a deeper segment fails" do
      out = self.out
      app = build(endpoint("BacktrackEndpoint") do
        Get "/a/{x}/b"
        Output out
        Params x: Path[String]
        define_method(:x_b) { |x:| { v: [:b, x] } }

        Get "/a/static/c"
        Output out
        define_method(:static_c) { { v: [:c] } }
      end)
      expect(body_of(request(app, :get, "/a/static/b"))).to eq("v" => %w[b static])
      expect(body_of(request(app, :get, "/a/static/c"))).to eq("v" => ["c"])
    end

    it "drops values of a failed parameter branch before trying another" do
      out = self.out
      app = build(endpoint("PopEndpoint") do
        Get "/a/{x}/b"
        Output out
        Params x: Path[String]
        define_method(:under_a) { |x:| { v: [:a, x] } }

        Get "/{y}/{z}/c"
        Output out
        Params y: Path[String], z: Path[String]
        define_method(:any) { |y:, z:| { v: [y, z] } }
      end)
      expect(body_of(request(app, :get, "/a/q/c"))).to eq("v" => %w[a q])
    end

    it "parses untyped templates into a key, OpenAPI path and names" do
      template = R::RouteTemplate.parse("/a/{id}/{name}")
      expect(template.key).to eq("/a/{}/{}")
      expect(template.openapi).to eq("/a/{id}/{name}")
      expect(template.param_names).to eq(%i[id name])
    end

    it "rejects malformed and typed templates" do
      expect { R::RouteTemplate.parse("items") }.to raise_error(ArgumentError, /starting with/)
      expect { R::RouteTemplate.parse("/a/{id}/{id}") }.to raise_error(ArgumentError, /appears twice/)
      expect { R::RouteTemplate.parse("/a/file.{ext}") }.to raise_error(ArgumentError, /invalid segment/)
      expect { R::RouteTemplate.parse("/a/{id:Integer}") }
        .to raise_error(ArgumentError, /typed templates are not supported: write \{id\}.*id: Path\[Integer\]/)
    end
  end
end
