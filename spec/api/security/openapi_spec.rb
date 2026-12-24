# frozen_string_literal: true

require "json_schemer"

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

      # The fields of the OpenAPI 3.1 Security Scheme, OAuth Flows and OAuth Flow Objects.
      it "documents every scheme type and every field of it, and the document is valid OpenAPI" do
        flow = { refresh_url: "https://id.example.com/refresh", scopes: { "read" => "Read" } }
        authorization = { authorization_url: "https://id.example.com/authorize" }
        token = { token_url: "https://id.example.com/token" }
        schemes = [
          S::APIKeyHeader.new(name: "X-Key", description: "A key"), S::APIKeyQuery.new(name: "key"), S::APIKeyCookie.new(name: "session"),
          S::HTTPBasic.new, S::HTTPBearer.new(bearer_format: "JWT"), S::HTTPDigest.new, S::HTTPBase.new(scheme: "HOBA"),
          S::OAuth2.new(flows: { implicit: authorization.merge(flow), password: token.merge(flow), client_credentials: token.merge(flow),
                                 authorization_code: authorization.merge(token, flow) }),
          S::OpenIdConnect.new(open_id_connect_url: "https://id.example.com/.well-known/openid-configuration"),
          S::MutualTLS.new(env: "puma.peercert", extra: { "x-issuer": { cn: "Example CA" } })
        ]
        out = self.out
        doc = build(endpoint do
          Get "/all"
          Operation dependencies: schemes
          Output out
          define_method(:all) { { v: 1 } }
        end).openapi
        expect(JSONSchemer.openapi(doc).validate.map { |e| e.slice("error", "data_pointer") }).to eq([])
        found = doc.dig("components", "securitySchemes")
        expect(found.values.map { |scheme| scheme["type"] }.uniq.sort).to eq(%w[apiKey http mutualTLS oauth2 openIdConnect])
        expect(found.values.flat_map(&:keys).uniq.sort).to eq(%w[bearerFormat description flows in name openIdConnectUrl scheme type x-issuer])
        expect(found["OAuth2"]["flows"].transform_values { |fields| fields.keys.sort })
          .to eq("implicit" => %w[authorizationUrl refreshUrl scopes], "password" => %w[refreshUrl scopes tokenUrl],
                 "clientCredentials" => %w[refreshUrl scopes tokenUrl], "authorizationCode" => %w[authorizationUrl refreshUrl scopes tokenUrl])
        expect(found["MutualTLS"]).to eq("type" => "mutualTLS", "x-issuer" => { "cn" => "Example CA" })
      end

      it "adds the x- fields of extra: to any scheme, and refuses other fields" do
        extra = { "x-gateway" => { "type" => "jwt" } }
        made = [
          S::APIKeyHeader.new(name: "X-Key", extra: extra), S::APIKeyQuery.new(name: "key", extra: extra), S::APIKeyCookie.new(name: "c", extra: extra),
          S::HTTPBasic.new(extra: extra), S::HTTPBearer.new(extra: extra), S::HTTPDigest.new(extra: extra), S::HTTPBase.new(scheme: "x", extra: extra),
          S::OAuth2.new(extra: extra), S::OAuth2PasswordBearer.new(token_url: "/t", extra: extra),
          S::OAuth2AuthorizationCodeBearer.new(authorization_url: "/a", token_url: "/t", extra: extra),
          S::OpenIdConnect.new(open_id_connect_url: "https://id.example.com", extra: extra), S::MutualTLS.new(env: "puma.peercert", extra: extra)
        ]
        expect(made.map { |scheme| scheme.openapi["x-gateway"] }.uniq).to eq([{ "type" => "jwt" }])
        expect(made.map { |scheme| scheme.openapi["x-gateway"].frozen? }.uniq).to eq([true])
        [{ "scheme" => "basic" }, { deprecated: true }, { "x-at" => Object.new }, ["x-a"], nil].each do |wrong|
          expect { S::HTTPBearer.new(extra: wrong) }
            .to raise_error(ArgumentError, /HTTPBearer.new extra: must be a Hash of fields that start with x- \(plain data\), got/)
        end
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

      it "tells Swagger UI which OAuth2 client to sign in as (swagger_ui_init_oauth:)" do
        expect(request(SecurityFixture::App.new, :get, "/docs").body).not_to include("initOAuth")
        app = SecurityFixture::App[swagger_ui_init_oauth: {
          client_id: "docs.apps.example", scopes: %w[openid email], use_pkce_with_authorization_code_grant: true,
          additional_query_string_params: { access_type: "offline" }, app_name: "</script>"
        }].new
        script = request(app, :get, "/docs").body[%r{<script>window\.ui = .*</script>}]
        sent = JSON.parse(script[%r{ window\.ui\.initOAuth\((.*)\);</script>\z}, 1])
        expect(sent).to eq("clientId" => "docs.apps.example", "scopes" => %w[openid email], "usePkceWithAuthorizationCodeGrant" => true,
                           "additionalQueryStringParams" => { "access_type" => "offline" }, "appName" => "</script>")
        expect(script.scan("</script>").size).to eq(1) # a value cannot end the script
      end

      it "refuses swagger_ui_init_oauth: settings Swagger UI does not have, and values of another type" do
        refused = -> (value) { R::App[swagger_ui_init_oauth: value] }
        expect { refused.call({ pkce: true }) }
          .to raise_error(ArgumentError, /swagger_ui_init_oauth: takes client_id:, client_secret:, realm:, app_name:, scope_separator:, scopes:, .*; not :pkce/)
        expect { refused.call({ client_id: 1 }) }.to raise_error(ArgumentError, /swagger_ui_init_oauth: client_id: must be a String/)
        expect { refused.call({ scopes: "openid email" }) }.to raise_error(ArgumentError, /scopes: must be an Array of Strings/)
        expect { refused.call({ use_pkce_with_authorization_code_grant: "yes" }) }.to raise_error(ArgumentError, /must be true or false/)
        expect { refused.call({ additional_query_string_params: { prompt: 1 } }) }.to raise_error(ArgumentError, /must be a Hash of name => String/)
        expect { refused.call("docs.apps.example") }.to raise_error(ArgumentError, /must be a Hash of Swagger UI's initOAuth settings/)
        expect(R::App[swagger_ui_init_oauth: nil].config.init_oauth).to be_nil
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
