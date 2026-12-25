# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module SecurityOauth2PasswordFormSpec
  include Adornment::API::Parameters

  require_relative "support"

  RSpec.describe "the OAuth2 password forms" do
    include_context "security"

    describe "OAuth2PasswordRequestForm" do
      let(:app) do
        stub_const("TokenOut", Models.build(user: String, scopes: R::List[String], grant: ANY, client: ANY))
        build(endpoint do
          Post "/token"
          Output TokenOut
          Params form: Dep[S::OAuth2PasswordRequestForm]
          define_method(:token) do |form:|
            { user: form.username, scopes: form.scopes, grant: form.grant_type, client: [form.client_id, form.client_secret] }
          end

          Post "/strict"
          Output TokenOut
          Params form: Dep[S::OAuth2PasswordRequestFormStrict]
          define_method(:strict) do |form:|
            { user: form.username, scopes: form.scopes, grant: form.grant_type, client: nil }
          end
        end)
      end

      def form(body) = { input: body, "CONTENT_TYPE" => "application/x-www-form-urlencoded" }

      it "reads the token request; grant_type is optional, and must be password when sent" do
        ok = request(app, :post, "/token", env: form("username=ann&password=pw&scope=me%20items&client_id=c&client_secret=s"))
        expect(body_of(ok)).to eq("user" => "ann", "scopes" => %w[me items], "grant" => nil, "client" => %w[c s])
        shown = S::OAuth2PasswordRequestForm.new(grant_type: nil, username: "ann", password: "pw", scope: "me", client_id: "c", client_secret: "s").inspect
        expect(shown).to eq('#<Adornment::API::Security::OAuth2PasswordRequestForm username="ann" scopes=["me"]>') # no password, no secret
        wrong = body_of(request(app, :post, "/token", env: form("grant_type=code&username=ann&password=pw")))["detail"]
        expect(wrong).to eq([{ "type" => "string_pattern_mismatch", "loc" => %w[body grant_type], "msg" => "String should match pattern '\\Apassword\\z'",
                               "ctx" => { "pattern" => "\\Apassword\\z" } }])
        missing = body_of(request(app, :post, "/token", env: form("")))["detail"].map { |d| d["loc"] }
        expect(missing).to eq([%w[body username], %w[body password]])
      end

      it "requires grant_type in the strict form" do
        expect(body_of(request(app, :post, "/strict", env: form("username=ann&password=pw")))["detail"].map { |d| d["loc"] })
          .to eq([%w[body grant_type]])
        expect(body_of(request(app, :post, "/strict", env: form("grant_type=password&username=ann&password=pw")))["user"]).to eq("ann")
      end

      it "documents the form, passwords with format: password" do
        schema = app.openapi.dig("components", "schemas", "Body_token_token_post")
        expect(schema["properties"].keys).to eq(%w[grant_type username password scope client_id client_secret])
        expect(schema["properties"].values_at("password", "client_secret")).to all(include("format" => "password"))
        expect(schema["required"]).to eq(%w[username password])
        expect(app.openapi.dig("components", "schemas", "Body_strict_strict_post", "required")).to eq(%w[grant_type username password])
      end
    end
  end
end
