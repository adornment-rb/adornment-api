# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module SecurityOpenapiSpec
  include Adornment::API::Parameters

  require_relative "support"

  RSpec.describe "security in OpenAPI" do
    include_context "security"

    describe "OpenAPI" do
      before { load File.expand_path("../../fixtures/security/endpoint.rb", __dir__) unless defined?(SecurityFixture) }

      let(:doc) { SecurityFixture::App.new.openapi }
      let(:snapshot) { File.expand_path("../../fixtures/security/openapi.json", __dir__) }

      it "matches the snapshot, key order included (UPDATE_SNAPSHOTS=1 rewrites it)" do
        File.write(snapshot, "#{JSON.pretty_generate(doc)}\n") if ENV["UPDATE_SNAPSHOTS"]
        # compact JSON keeps the key order and, unlike pretty_generate, prints [] alike on every json version
        expect(JSON.generate(doc)).to eq(JSON.generate(JSON.parse(File.read(snapshot))))
      end

      it "documents a 401 on operations that use a scheme, none on those that do not" do
        me = doc.dig("paths", "/users/me", "get", "responses", "401")
        expect(me["content"]["application/json"]["schema"]).to eq("anyOf" => [{ "$ref" => "#/components/schemas/NotAuthenticated" },
                                                                              { "$ref" => "#/components/schemas/ErrorOut" }])
        expect(me["headers"]).to eq("WWW-Authenticate" => { "required" => true, "schema" => { "type" => "string" } })
        expect(doc.dig("components", "schemas", "NotAuthenticated", "required")).to eq(["detail"])
        out = self.out
        plain = build(endpoint do
          Get "/open"
          Output out
          define_method(:open) { { v: 1 } }
        end)
        expect(plain.openapi.dig("paths", "/open", "get").keys).not_to include("security")
        expect(plain.openapi.dig("paths", "/open", "get", "responses").keys).to eq(%w[200 500])
        expect(plain.openapi["components"].keys).to eq(["schemas"])
      end

      it "rejects one scheme name with two definitions" do
        stub_const("ONE", S::APIKeyHeader.new(name: "X-One", scheme_name: "Key"))
        stub_const("TWO", S::APIKeyHeader.new(name: "X-Two", scheme_name: "Key"))
        stub_const("SAME", S::APIKeyHeader.new(name: "X-One", scheme_name: "Key"))
        out = self.out
        klass = endpoint do
          Get "/a"
          Output out
          Params one: Security[ONE], same: Security[SAME]
          define_method(:a) { |one:, same:| { v: [one, same] } }

          Get "/b"
          Output out
          Params two: Security[TWO]
          define_method(:b) { |two:| { v: two } }
        end
        expect(registry_problems { build(klass) }).to eq([
                                                           'security scheme name "Key" has 2 different definitions: {"type":"apiKey","in":"header","name":"X-One"}, ' \
                                                           '{"type":"apiKey","in":"header","name":"X-Two"}; give each its own scheme_name:'
                                                         ])
      end

      it "serves Swagger UI's OAuth2 redirect page, configurable and reserved" do
        app = SecurityFixture::App.new
        page = request(app, :get, "/docs/oauth2-redirect")
        expect([page.status, page.body]).to match([200, a_string_including("swagger-ui-dist@5.36.0/oauth2-redirect.js")])
        moved = SecurityFixture::App[swagger_ui_oauth2_redirect_url: "/auth/callback"].new
        expect(request(moved, :get, "/auth/callback").status).to eq(200)
        callback = JSON.generate("/auth/callback", script_safe: true) # "\/auth\/callback" before json 3.3
        expect(request(moved, :get, "/docs").body).to include("window.location.origin + #{callback}")
        off = SecurityFixture::App[swagger_ui_oauth2_redirect_url: nil].new
        expect(request(off, :get, "/docs/oauth2-redirect").status).to eq(404)
        expect(request(off, :get, "/docs").body).to include("oauth2RedirectUrl: undefined")
        out = self.out
        klass = endpoint do
          Get "/docs/oauth2-redirect"
          Output out
          define_method(:clash) { { v: 1 } }
        end
        expect(registry_problems { build(klass) }).to eq([
                                                           "TestEndpoint#clash: GET /docs/oauth2-redirect is reserved for Swagger UI's OAuth2 redirect page; " \
                                                           "to serve it, set swagger_ui_oauth2_redirect_url: nil or another path"
                                                         ])
        expect(build(klass, swagger_ui_oauth2_redirect_url: nil).operations.size).to eq(1)
      end
    end

    describe "the fixture app" do
      before { load File.expand_path("../../fixtures/security/endpoint.rb", __dir__) unless defined?(SecurityFixture) }

      let(:app) { SecurityFixture::App.new }

      it "verifies scopes in the current-user dependency and answers its own 401" do
        cookie = { "HTTP_COOKIE" => "session=s" }
        expect(request(app, :get, "/users/me", env: cookie).status).to eq(401)
        denied = request(app, :get, "/users/me/items", env: cookie.merge(auth("Bearer good-me")))
        expect([denied.status, denied.headers["www-authenticate"]]).to eq([401, 'Bearer scope="items me"'])
        ok = request(app, :get, "/users/me/items", env: cookie.merge(auth("Bearer good-me-items")))
        expect(body_of(ok)).to eq("v" => %w[items me])
        token = body_of(request(app, :post, "/token", env: { input: "username=ann&password=pw&scope=items",
                                                             "CONTENT_TYPE" => "application/x-www-form-urlencoded" }))
        expect(token).to eq("access_token" => "good-items", "token_type" => "bearer")
      end

      it "accepts either of two optional schemes (auto_error: false)" do
        bearer = auth("Bearer good-items")
        either = -> (env) { body_of(request(app, :get, "/items/either", env: env)) }
        expect(either.call(bearer.merge("HTTP_X_KEY" => "k"))).to eq("v" => "k")
        expect(either.call(bearer)).to eq("v" => "good-items") # OptionalBearer reads the same Authorization header
      end
    end
  end
end
