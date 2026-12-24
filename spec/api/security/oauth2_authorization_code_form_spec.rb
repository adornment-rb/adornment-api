# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module SecurityOauth2AuthorizationCodeFormSpec
  include Adornment::API::Parameters

  require_relative "support"

  RSpec.describe "the OAuth2 authorization code form" do
    include_context "security"

    let(:app) do
      stub_const("ExchangeOut", Models.build(code: String, redirect: ANY, client: ANY, verifier: ANY, shown: String))
      build(endpoint do
        Post "/token"
        Output ExchangeOut
        Params form: Dep[S::OAuth2AuthorizationCodeRequestForm]
        define_method(:token) do |form:|
          { code: form.code, redirect: form.redirect_uri, client: [form.client_id, form.client_secret],
            verifier: form.code_verifier, shown: form.inspect }
        end
      end)
    end
    let(:verifier) { "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk" } # RFC 7636, appendix B

    def exchange(body) = request(app, :post, "/token", env: { input: body, "CONTENT_TYPE" => "application/x-www-form-urlencoded" })
    def details(body) = body_of(exchange(body))["detail"]

    it "reads the token request" do
      sent = "grant_type=authorization_code&code=SplxlOBeZQQYbYS6WxSbIA&redirect_uri=https%3A%2F%2Fclient.example%2Fcb" \
             "&client_id=c&client_secret=s&code_verifier=#{verifier}"
      expect(body_of(exchange(sent))).to include(
        "code" => "SplxlOBeZQQYbYS6WxSbIA", "redirect" => "https://client.example/cb", "client" => %w[c s], "verifier" => verifier
      )
    end

    it "needs only grant_type and code" do
      expect(body_of(exchange("grant_type=authorization_code&code=abc")))
        .to include("code" => "abc", "redirect" => nil, "client" => [nil, nil], "verifier" => nil)
      expect(details("").map { |d| d["loc"] }).to eq([%w[body grant_type], %w[body code]])
    end

    it "refuses another grant type and an empty code" do
      expect(details("grant_type=password&code=abc")).to eq(
        [{ "type" => "string_pattern_mismatch", "loc" => %w[body grant_type], "msg" => "String should match pattern '\\Aauthorization_code\\z'",
           "ctx" => { "pattern" => "\\Aauthorization_code\\z" } }]
      )
      expect(details("grant_type=authorization_code&code=").map { |d| d["loc"] }).to eq([%w[body code]])
    end

    it "takes a code_verifier of 43 to 128 unreserved characters" do
      sent = -> (value) { exchange("grant_type=authorization_code&code=abc&code_verifier=#{value}") }
      expect(body_of(sent.call("a-._~0Z#{'a' * 121}"))["verifier"].size).to eq(128)
      ["a" * 42, "a" * 129, "#{'a' * 42}%2B", "#{'a' * 43}%0A", ""].each do |refused|
        expect(body_of(sent.call(refused))["detail"].map { |d| [d["type"], d["loc"]] })
          .to eq([["string_pattern_mismatch", %w[body code_verifier]]]), "for #{refused.inspect}"
      end
    end

    it "keeps the code, the secret and the verifier out of inspect" do
      shown = body_of(exchange("grant_type=authorization_code&code=the-code&client_id=c&client_secret=the-secret&code_verifier=#{verifier}"))["shown"]
      expect(shown).to eq('#<Adornment::API::Security::OAuth2AuthorizationCodeRequestForm client_id="c" redirect_uri=nil>')
    end

    it "documents the form, the secret with format: password" do
      schema = app.openapi.dig("components", "schemas", "Body_token_token_post")
      expect(schema["properties"].keys).to eq(%w[grant_type code redirect_uri client_id client_secret code_verifier])
      expect(schema["required"]).to eq(%w[grant_type code])
      expect(schema.dig("properties", "client_secret")).to include("format" => "password")
      expect(schema.dig("properties", "grant_type", "pattern")).to eq("^authorization_code$")
      expect(app.openapi.dig("paths", "/token", "post", "requestBody", "content").keys).to eq(["application/x-www-form-urlencoded"])
    end
  end
end
