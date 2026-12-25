# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module SecurityDependenciesSpec
  include Adornment::API::Parameters

  require_relative "support"

  RSpec.describe "security dependencies" do
    include_context "security"

    describe "dependencies: (value-less dependencies)" do
      before do
        stub_const("LOG", [])
        %w[AppDep EndpointDep OperationDep ParamDep].each do |name|
          stub_const(name, Class.new do
            include R::Deps[]

            define_method(:initialize) { LOG << name }
          end)
        end
      end

      it "builds app, endpoint and operation dependencies, then parameters, in order; values are discarded" do
        out = self.out
        klass = Class.new
        stub_const("OrderEndpoint", klass)
        klass.include(R::Endpoint[dependencies: [EndpointDep]])
        klass.class_eval do
          Get "/a"
          Operation dependencies: [OperationDep]
          Output out
          Params param: Dep[ParamDep]
          define_method(:a) { |param:| { v: [LOG.dup, param.class.name] } }
        end
        app = build(klass, dependencies: [AppDep])
        expect(body_of(request(app, :get, "/a"))).to eq("v" => [%w[AppDep EndpointDep OperationDep ParamDep], "ParamDep"])
      end

      it "validates their parameters and documents them" do
        stub_const("Tenant", Class.new do
          include R::Deps[]

          attr_reader :id

          Params tenant: Header[Integer, alias: "X-Tenant"]
          def initialize(tenant:) = TENANTS << (@id = tenant)
        end)
        stub_const("TENANTS", [])
        out = self.out
        app = build(endpoint do
          Get "/a"
          Operation dependencies: [Tenant]
          Output out
          define_method(:a) { { v: TENANTS.last } }
        end)
        expect(body_of(request(app, :get, "/a", env: { "HTTP_X_TENANT" => "7" }))).to eq("v" => 7)
        expect(body_of(request(app, :get, "/a"))["detail"].first).to include("type" => "missing", "loc" => %w[header X-Tenant])
        expect(app.openapi.dig("paths", "/a", "get", "parameters").map { |p| p["name"] }).to eq(["X-Tenant"])
      end

      it "stops the request when one raises, before the action's own parameters are validated" do
        stub_const("KEY", S::APIKeyHeader.new(name: "X-Key"))
        out = self.out
        app = build(endpoint do
          Get "/a"
          Operation dependencies: [KEY]
          Output out
          Params n: Query[Integer]
          define_method(:a) { |n:| { v: n } }
        end)
        expect(request(app, :get, "/a?n=x").status).to eq(401) # 401 wins over the action's 422
        expect(request(app, :get, "/a?n=x", env: { "HTTP_X_KEY" => "k" }).status).to eq(422)
      end

      it "validates the action's path parameters after the dependencies, those of a dependency before them" do
        stub_const("KEY", S::APIKeyHeader.new(name: "X-Key"))
        stub_const("Board", Class.new do
          include R::Deps[]

          Params board_id: Path[Integer]
          def initialize(board_id:) = (@board_id = board_id)
        end)
        out = self.out
        app = build(endpoint do
          Get "/items/{id}"
          Operation dependencies: [KEY]
          Output out
          Params id: Path[Integer]
          define_method(:item) { |id:| { v: id } }

          Get "/boards/{board_id}"
          Operation dependencies: [Board, KEY]
          Output out
          define_method(:board) { { v: 1 } }
        end)
        key = { "HTTP_X_KEY" => "k" }
        expect(request(app, :get, "/items/abc").status).to eq(401) # the action's own path value comes after
        expect([request(app, :get, "/items/abc", env: key).status, request(app, :get, "/items/3", env: key).status]).to eq([422, 200])
        # a dependency's Path parameter is validated in the dependency phase, before any dependency is built
        expect(request(app, :get, "/boards/abc").status).to eq(401) # and after the credential of a scheme listed behind it
        expect(body_of(request(app, :get, "/boards/abc", env: key))["detail"].first).to include("type" => "int_parsing", "loc" => %w[path board_id])
      end

      it "answers a scheme's 401 before a dependency's own 422, also for a scheme listed after the dependency" do
        stub_const("KEY", S::APIKeyHeader.new(name: "X-Key"))
        stub_const("Paged", Class.new do
          include R::Deps[]

          Params page: Query[Integer]
          def initialize(page:) = (@page = page)
        end)
        out = self.out
        app = build(endpoint do
          Get "/a"
          Operation dependencies: [Paged, KEY]
          Output out
          define_method(:a) { { v: 1 } }
        end)
        expect(request(app, :get, "/a?page=x").status).to eq(401)
        expect(request(app, :get, "/a?page=x", env: { "HTTP_X_KEY" => "k" }).status).to eq(422)
      end

      it "rejects entries that are not classes, schemes or Security.scoped" do
        expect { R::Endpoint[dependencies: ["x"]] }
          .to raise_error(ArgumentError, /Endpoint\[...\] dependencies: entries must be dependency classes, security schemes or Security.scoped/)
        expect { R::App[dependencies: AppDep] }.to raise_error(ArgumentError, /App\[...\] dependencies: must be an Array/)
        expect { S.scoped(:user, scopes: []) }.to raise_error(ArgumentError, /Security.scoped takes a dependency class or a security scheme/)
        expect { S.scoped(AppDep, scopes: "me") }.to raise_error(ArgumentError, /Security.scoped scopes: must be an Array of Strings/)
        expect(S.scoped(AppDep, scopes: ["me"])).to be_frozen
        out = self.out
        klass = endpoint do
          Get "/a"
          Operation dependencies: [:user]
          Output out
          define_method(:a) { { v: 1 } }
        end
        expect(registry_problems { build(klass) })
          .to eq(["TestEndpoint#a: Operation dependencies: entries must be dependency classes, security schemes or Security.scoped(...), got :user"])
      end
    end

    describe "credentials first" do
      before do
        stub_const("BUILT", [])
        stub_const("ASKED", [])
        stub_const("BEARER", Class.new(S::HTTPBearer) do
          def call(request)
            ASKED << :bearer
            super
          end
        end.new(scheme_name: "bearer"))
        stub_const("KEY", S::APIKeyHeader.new(name: "X-Key"))
        stub_const("Pager", Class.new do
          include R::Deps[]

          Params page: Query[Integer, ge: 1, default: 1]
          def initialize(page:) = BUILT << [:pager, page]
        end)
        stub_const("User", Class.new do
          include R::Deps[]

          attr_reader :token

          Params credentials: Security[BEARER]
          def initialize(credentials:)
            BUILT << :user
            @token = credentials.credentials
          end
        end)
        stub_const("OrderIn", Models.build(n: Integer))
      end

      let(:app) do
        out = self.out
        build(endpoint do
          Post "/order/{id}"
          Output out
          Params id: Path[Integer], order: Body[OrderIn], pager: Dep[Pager], user: Dep[User]
          define_method(:order) { |id:, order:, pager:, user:| { v: [id, order.n, user.token] } }

          Post "/keyed/{id}"
          Operation dependencies: [Pager]
          Output out
          Params id: Path[Integer], user: Dep[User], key: Security[KEY]
          define_method(:keyed) { |id:, user:, key:| { v: [id, user.token, key] } }
        end)
      end

      def post(path, body, headers = {})
        response = request(app, :post, path, env: { :input => body, "CONTENT_TYPE" => "application/json" }.merge(headers))
        [response.status, body_of(response)]
      end

      let(:unauthorized) { [401, { "detail" => "Not authenticated" }] }
      let(:token) { { "HTTP_AUTHORIZATION" => "Bearer t" } }

      it "answers a request without the credential of a scheme a dependency takes with 401, whatever else is wrong with it" do
        expect(post("/order/1", JSON.generate(n: 1))).to eq(unauthorized)
        expect(post("/order/x?page=0", JSON.generate(n: "zz"))).to eq(unauthorized)
        expect(post("/order/x", "not json", "QUERY_STRING" => "page=0&%zz")).to eq(unauthorized)
        expect(BUILT).to be_empty # no dependency before the scheme's, either
      end

      it "asks every scheme first, in the order they are declared" do
        expect(post("/keyed/x?page=0", "")).to eq(unauthorized)
        expect(post("/keyed/x?page=0", "", "HTTP_X_KEY" => "k").first).to eq(401) # the dependency's bearer token
        expect(post("/keyed/x?page=0", "", token).first).to eq(401) # the action's key
        expect(BUILT).to be_empty
        expect(post("/keyed/7?page=2", "", token.merge("HTTP_X_KEY" => "k"))).to eq([200, { "v" => [7, "t", "k"] }])
        expect(BUILT).to eq([[:pager, 2], :user])
      end

      it "reports an authenticated request's errors as before: every one, in one answer, and nothing built" do
        status, body = post("/order/x?page=0", JSON.generate(n: "zz"), token)
        expect([status, body["detail"].map { |detail| detail.values_at("loc", "type") }])
          .to eq([422, [[%w[query page], "greater_than_equal"], [%w[path id], "int_parsing"], [%w[body n], "int_parsing"]]])
        expect(BUILT).to be_empty
        expect(post("/order/5?page=3", JSON.generate(n: 2), token)).to eq([200, { "v" => [5, 2, "t"] }])
        expect(BUILT).to eq([[:pager, 3], :user])
      end

      it "asks a scheme once for a request, also one that only a dependency takes" do
        expect(post("/order/5", JSON.generate(n: 2), token).first).to eq(200)
        expect(post("/order/x", JSON.generate(n: 2), token).first).to eq(422)
        expect(post("/order/5", JSON.generate(n: 2)).first).to eq(401)
        expect(ASKED).to eq(%i[bearer bearer bearer])
      end
    end

    describe "Raises above a dependency's initialize" do
      before do
        stub_const("Unauthorized", Class.new(R::HTTPError[status: 401]))
        stub_const("Forbidden", Class.new(R::HTTPError[status: 403]))
        stub_const("Inner", Class.new do
          include R::Deps[]

          Raises Forbidden
          Params request: Request
          def initialize(request:)
            raise Forbidden if request.params["deny"]
          end
        end)
        stub_const("Outer", Class.new do
          include R::Deps[]

          Raises Unauthorized
          Params inner: Dep[Inner], request: Request
          def initialize(inner:, request:)
            @inner = inner
            raise Unauthorized if request.params["anon"]
          end
        end)
      end

      it "declares the errors for every operation that builds it, through nested dependencies" do
        out = self.out
        app = build(endpoint do
          Get "/a"
          Output out
          Params _outer: Dep[Outer]
          define_method(:a) { |_outer:| { v: 1 } }

          Get "/b"
          Operation dependencies: [Inner]
          Output out
          define_method(:b) { { v: 1 } }
        end, strict: true)
        expect([request(app, :get, "/a?anon=1").status, request(app, :get, "/a?deny=1").status, request(app, :get, "/b?deny=1").status])
          .to eq([401, 403, 403])
        expect(app.openapi.dig("paths", "/a", "get", "responses").keys).to eq(%w[200 401 403 500])
        expect(app.openapi.dig("paths", "/b", "get", "responses").keys).to eq(%w[200 403 500])
      end

      it "rejects Raises elsewhere in a dependency class, and errors that are not HTTPErrors" do
        stub_const("Misplaced", Class.new do
          include R::Deps[]

          def initialize = nil

          Raises Forbidden
          def check = nil
        end)
        stub_const("Wrong", Class.new do
          include R::Deps[]

          Raises String
          def initialize = nil
        end)
        out = self.out
        klass = endpoint do
          Get "/a"
          Output out
          Params _m: Dep[Misplaced], _w: Dep[Wrong]
          define_method(:a) { |_m:, _w:| { v: 1 } }
        end
        expect(registry_problems { build(klass) }).to contain_exactly(
          "Misplaced#check: Raises in a dependency class goes above def initialize or its Around() method",
          "Wrong#initialize: Raises String must be an Adornment::API::HTTPError subclass with a status, or an exception class mapped with `from` or `ExceptionHandler`"
        )
      end
    end
  end
end
