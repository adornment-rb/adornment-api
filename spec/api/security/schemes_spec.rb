# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module SecuritySchemesSpec
  include Adornment::API::Parameters

  require_relative "support"

  RSpec.describe "the security schemes" do
    include_context "security"

    describe "schemes" do
      # scheme => [[env or path, expected value or [:error, challenge]], ...].
      cases = {
        -> { S::APIKeyHeader.new(name: "X-Key") } => [
          [{ "HTTP_X_KEY" => "k1" }, "k1"],
          [{}, [:error, "APIKey"]],
          [{ "HTTP_X_KEY" => "" }, [:error, "APIKey"]],
          [{ "HTTP_X_KEY" => "  " }, [:error, "APIKey"]] # spaces are no key
        ],
        -> { S::APIKeyHeader.new(name: "X-Key", auto_error: false) } => [[{}, nil], [{ "HTTP_X_KEY" => "k" }, "k"]],
        -> { S::APIKeyQuery.new(name: "key") } => [
          ["/?key=a", "a"],
          ["/?key=a&key=b", "b"], # the last value, as Starlette's query_params.get
          ["/", [:error, "APIKey"]],
          [{ "QUERY_STRING" => "key=%zz" }, [:error, "APIKey"]] # a malformed query reads as missing
        ],
        -> { S::APIKeyQuery.new(name: "key", auto_error: false) } => [["/", nil]],
        -> { S::APIKeyCookie.new(name: "session") } => [
          [{ "HTTP_COOKIE" => "session=s1; other=x" }, "s1"],
          [{ "HTTP_COOKIE" => "other=x" }, [:error, "APIKey"]]
        ],
        -> { S::APIKeyCookie.new(name: "session", auto_error: false) } => [[{}, nil]],
        -> { S::HTTPBasic.new(realm: "shop") } => [
          [-> (t) { t.auth(t.basic("ann:secret")) }, S::HTTPBasicCredentials.new(username: "ann", password: "secret")],
          [-> (t) { t.auth(t.basic("ann:se:cret")) }, S::HTTPBasicCredentials.new(username: "ann", password: "se:cret")],
          [-> (t) { t.auth("basic #{['ann:x'].pack('m0')}") }, S::HTTPBasicCredentials.new(username: "ann", password: "x")],
          [{}, [:error, 'Basic realm="shop"']],
          [-> (t) { t.auth("Bearer abc") }, [:error, 'Basic realm="shop"']], # wrong scheme
          [-> (t) { t.auth(t.basic("no-colon")) }, [:error, 'Basic realm="shop"']],
          [-> (t) { t.auth("Basic abc") }, [:error, 'Basic realm="shop"']], # bad padding
          [-> (t) { t.auth("Basic #{["\xC3\xA9:p\xC3\xA4ss".b].pack('m0')}") }, S::HTTPBasicCredentials.new(username: "\u00E9", password: "p\u00E4ss")],
          [-> (t) { t.auth("Basic #{["\xFF:x".b].pack('m0')}") }, [:error, 'Basic realm="shop"']], # not UTF-8
          [-> (t) { t.auth("Basic dTpw!!@@") }, [:error, 'Basic realm="shop"']], # not Base64: nothing is skipped to read "u:p"
          [-> (t) { t.auth("Basic dT pw") }, [:error, 'Basic realm="shop"']]
        ],
        -> { S::HTTPBasic.new(auto_error: false) } => [
          [{}, nil],
          [-> (t) { t.auth("Bearer abc") }, nil],
          # malformed credentials are a 401 even with auto_error: false
          [-> (t) { t.auth(t.basic("no-colon")) }, [:error, "Basic"]]
        ],
        -> { S::HTTPBearer.new } => [
          [-> (t) { t.auth("Bearer tok") }, S::HTTPAuthorizationCredentials.new(scheme: "Bearer", credentials: "tok")],
          [-> (t) { t.auth("bearer tok") }, S::HTTPAuthorizationCredentials.new(scheme: "bearer", credentials: "tok")],
          [-> (t) { t.auth("Basic abc") }, [:error, "Bearer"]],
          [-> (t) { t.auth("Bearer") }, [:error, "Bearer"]],
          [{}, [:error, "Bearer"]]
        ],
        -> { S::HTTPBearer.new(auto_error: false) } => [[-> (t) { t.auth("Basic abc") }, nil], [{}, nil]],
        -> { S::HTTPDigest.new } => [
          [-> (t) { t.auth("Digest a=1") }, S::HTTPAuthorizationCredentials.new(scheme: "Digest", credentials: "a=1")],
          [-> (t) { t.auth("Bearer x") }, [:error, "Digest"]]
        ],
        -> { S::HTTPBase.new(scheme: "custom") } => [
          [-> (t) { t.auth("Custom v") }, S::HTTPAuthorizationCredentials.new(scheme: "Custom", credentials: "v")],
          [-> (t) { t.auth("custom a=1, b=2") }, S::HTTPAuthorizationCredentials.new(scheme: "custom", credentials: "a=1, b=2")],
          [-> (t) { t.auth("Bearer v") }, [:error, "Custom"]], # wrong scheme
          [-> (t) { t.auth("Customs v") }, [:error, "Custom"]],
          [-> (t) { t.auth("Custom") }, [:error, "Custom"]], # no credentials
          [{}, [:error, "Custom"]]
        ],
        -> { S::HTTPBase.new(scheme: "Token", auto_error: false) } => [
          [-> (t) { t.auth("TOKEN v") }, S::HTTPAuthorizationCredentials.new(scheme: "TOKEN", credentials: "v")],
          [-> (t) { t.auth("Bearer v") }, nil]
        ],
        -> { S::HTTPBase.new(scheme: "x-token") } => [[{}, [:error, "X-Token"]]], # Python's str.title()
        -> { S::OAuth2PasswordBearer.new(token_url: "/token") } => [
          [-> (t) { t.auth("Bearer t1") }, "t1"],
          [-> (t) { t.auth("Bearer") }, [:error, "Bearer"]], # no token
          [-> (t) { t.auth("Bearer   ") }, [:error, "Bearer"]],
          [-> (t) { t.auth("Basic x") }, [:error, "Bearer"]],
          [{}, [:error, "Bearer"]]
        ],
        -> { S::OAuth2PasswordBearer.new(token_url: "/token", auto_error: false) } => [[-> (t) { t.auth("Basic x") }, nil]],
        -> { S::OAuth2AuthorizationCodeBearer.new(authorization_url: "/a", token_url: "/t") } => [
          [-> (t) { t.auth("Bearer t2") }, "t2"],
          [{}, [:error, "Bearer"]]
        ],
        -> { S::OAuth2.new } => [[-> (t) { t.auth("Anything x") }, "Anything x"], [{}, [:error, "Bearer"]]],
        -> { S::OpenIdConnect.new(open_id_connect_url: "https://id.example.com") } => [
          [-> (t) { t.auth("Bearer id") }, "Bearer id"],
          [{}, [:error, "Bearer"]]
        ],
        -> { S::OpenIdConnect.new(open_id_connect_url: "https://id.example.com", auto_error: false) } => [[{}, nil]],
        -> { S::MutualTLS.new(env: "puma.peercert") } => [
          [{ "puma.peercert" => :certificate }, :certificate], # the server's own object, as it is
          [{ "SSL_CLIENT_CERT" => "pem" }, [:error, "MutualTLS"]],
          [{}, [:error, "MutualTLS"]]
        ],
        -> { S::MutualTLS.new(env: "SSL_CLIENT_CERT") } => [
          [{ "SSL_CLIENT_CERT" => "pem" }, "pem"],
          [{ "SSL_CLIENT_CERT" => "" }, [:error, "MutualTLS"]] # WEBrick, when the client sent none
        ],
        -> { S::MutualTLS.new(env: "HTTP_X_CLIENT_CERT", auto_error: false) } => [
          [{ "HTTP_X_CLIENT_CERT" => "caf\xC3\xA9".b }, "caf\u00E9"],
          [{ "HTTP_X_CLIENT_CERT" => "\xFF".b }, nil],
          [{}, nil]
        ]
      }

      cases.each_with_index do |(build_scheme, examples), i|
        it "extracts credentials (#{i + 1}/#{cases.size})" do
          scheme = build_scheme.call
          examples.each do |input, expected|
            actual = case input
                     when String then extract(scheme, path: input)
                     when Proc then extract(scheme, input.call(self))
                     else extract(scheme, input)
                     end
            expect([scheme.class.name, input.is_a?(Proc) ? :env : input, actual]).to eq([scheme.class.name, input.is_a?(Proc) ? :env : input, expected])
          end
        end
      end

      it "takes no credential with a NUL byte, wherever it is read" do
        missing = {
          S::APIKeyHeader.new(name: "X-Key") => { "HTTP_X_KEY" => "a\0b" },
          S::APIKeyQuery.new(name: "key") => { "QUERY_STRING" => "key=a%00b" },
          S::APIKeyCookie.new(name: "session") => { "HTTP_COOKIE" => "session=a%00b" },
          S::HTTPBasic.new => auth(basic("ann:se\0cret")),
          S::HTTPBearer.new => auth("Bearer a\0b"),
          S::HTTPBase.new(scheme: "custom") => auth("Custom a\0b"),
          S::OAuth2PasswordBearer.new(token_url: "/token") => auth("Bearer a\0b"),
          S::OpenIdConnect.new(open_id_connect_url: "https://id.example.com") => auth("Bearer a\0b"),
          S::MutualTLS.new(env: "HTTP_X_CLIENT_CERT") => { "HTTP_X_CLIENT_CERT" => "a\0b" }
        }
        expect(missing.to_h { |scheme, env| [scheme.scheme_name, extract(scheme, env)] })
          .to eq(missing.keys.to_h { |scheme| [scheme.scheme_name, [:error, scheme.challenge]] })
      end

      it "refuses a challenge that is not one line, when the scheme is made and when an action raises one" do
        expect { S::HTTPBasic.new(realm: "shop\r\nSet-Cookie: a=1") }
          .to raise_error(ArgumentError, "HTTPBasic.new: the WWW-Authenticate challenge must not hold a line break or a NUL, " \
                                         'got "Basic realm=\"shop\r\nSet-Cookie: a=1\""')
        app = build(endpoint do
          Get "/me"
          Output nil, status: 204
          Raises S::NotAuthenticated
          Params realm: Query[String]
          define_method(:me) { |realm:| raise S::NotAuthenticated, "Bearer realm=\"#{realm}\"" }
        end)
        errors = StringIO.new
        forged = request(app, :get, "/me", env: { "QUERY_STRING" => "realm=a%22%0D%0ASet-Cookie:%20admin=1", "rack.errors" => errors })
        expect([forged.status, forged.headers.to_h.keys.map(&:downcase) - %w[content-type content-length]]).to eq([500, []])
        expect(errors.string).to include("header www-authenticate must not hold a line break or a NUL")
        plain = request(app, :get, "/me", env: { "QUERY_STRING" => "realm=shop" })
        expect([plain.status, plain.headers["www-authenticate"]]).to eq([401, 'Bearer realm="shop"'])
      end

      it "answers 401 with the challenge, without Raises, even in strict mode" do
        oauth2 = S::OAuth2PasswordBearer.new(token_url: "/token")
        basic = S::HTTPBasic.new(realm: "shop")
        stub_const("OAUTH2", oauth2)
        stub_const("BASIC", basic)
        out = self.out
        app = build(endpoint do
          Get "/token"
          Output out
          Params token: Security[OAUTH2]
          define_method(:token) { |token:| { v: token } }

          Get "/basic"
          Output out
          Params credentials: Security[BASIC]
          define_method(:basic) { |credentials:| { v: credentials.username } }
        end, strict: true)
        missing = request(app, :get, "/token")
        expect([missing.status, missing.headers["www-authenticate"], missing.headers["content-type"], body_of(missing)])
          .to eq([401, "Bearer", "application/json", { "detail" => "Not authenticated" }])
        expect(body_of(request(app, :get, "/token", env: auth("Bearer abc")))).to eq("v" => "abc")
        expect(request(app, :get, "/basic").headers["www-authenticate"]).to eq('Basic realm="shop"')
        expect(body_of(request(app, :get, "/basic", env: auth(basic("ann:x"))))).to eq("v" => "ann")
      end

      it "checks constructor arguments, freezes instances and hides secrets in inspect" do
        expect { S::APIKeyHeader.new(name: "") }.to raise_error(ArgumentError, 'APIKeyHeader.new name: must be a non-empty String, got ""')
        expect { S::APIKeyQuery.new(name: "k", auto_error: "yes") }.to raise_error(ArgumentError, /APIKeyQuery.new auto_error: must be true or false/)
        expect { S::HTTPBearer.new(scheme_name: :jwt) }.to raise_error(ArgumentError, /scheme_name: must be a non-empty String or nil/)
        expect { S::HTTPBearer.new(scheme_name: "") }.to raise_error(ArgumentError, /scheme_name: must be a non-empty String or nil, got ""/)
        expect { S::HTTPBearer.new(description: 1) }.to raise_error(ArgumentError, "HTTPBearer.new description: must be a String or nil, got 1")
        expect { S::OAuth2PasswordBearer.new(token_url: "/t", scopes: ["me"]) }.to raise_error(ArgumentError, /scopes: must be a Hash of scope name/)
        expect { S::OAuth2.new(flows: { hybrid: {} }) }.to raise_error(ArgumentError, /flows: must be a Hash of OAuth2 flows/)
        expect { S::OAuth2.new(flows: { password: {} }) }.to raise_error(ArgumentError, /OAuth2.new flows: password: token_url: must be a non-empty String/)
        expect { S::OAuth2.new(flows: { implicit: { authorization_url: "/a", token_url: "/t" } }) }
          .to raise_error(ArgumentError, /flows: implicit: takes authorization_url:, refresh_url:, scopes:/)
        expect { S::OpenIdConnect.new(open_id_connect_url: nil) }.to raise_error(ArgumentError, /open_id_connect_url: must be a non-empty String/)
        ["", "Token ", "My Token", "x\ny", "Token\n", :token, nil].each do |name| # no request could match these
          expect { S::HTTPBase.new(scheme: name) }
            .to raise_error(ArgumentError, "HTTPBase.new scheme: must be one word, such as \"Token\", got #{name.inspect}")
        end
        expect { S::MutualTLS.new(env: nil) }.to raise_error(ArgumentError, "MutualTLS.new env: must be a non-empty String, got nil")
        scheme = S::APIKeyHeader.new(name: "X-Key")
        expect([scheme.frozen?, scheme.openapi.frozen?, scheme.scheme_name, scheme.inspect])
          .to eq([true, true, "APIKeyHeader", "#<Adornment::API::Security::APIKeyHeader APIKeyHeader>"])
        expect(S::HTTPBasicCredentials.new(username: "ann", password: "secret").inspect).not_to include("secret")
        expect(S::HTTPAuthorizationCredentials.new(scheme: "Bearer", credentials: "tok").inspect).not_to include("tok")
        expect(S::SecurityScopes.new(scopes: %w[a b]).scope_str).to eq("a b")
        expect(S.scoped(scheme, scopes: ["a"]).inspect).to eq("Security.scoped(#{scheme.inspect}, scopes: [\"a\"])")
      end
    end
  end
end
