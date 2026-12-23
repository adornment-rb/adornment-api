# frozen_string_literal: true

# Block-bodied endpoints below resolve constants lexically: this module makes the markers visible.
module SecurityParametersSpec
  include Adornment::API::Parameters

  require_relative "support"

  RSpec.describe "Security[...], Dep[SCHEME] and SecurityScopes[]" do
    include_context "security"

    describe "Security[...] and Dep[...] parameters" do
      it "gives the same value and documentation for Dep[SCHEME] and Security[SCHEME]" do
        stub_const("KEY", S::APIKeyHeader.new(name: "X-Key"))
        out = self.out
        app = build(endpoint do
          Get "/a"
          Output out
          Params key: Dep[KEY]
          define_method(:a) { |key:| { v: key } }

          Get "/b"
          Output out
          Params key: Security[KEY]
          define_method(:b) { |key:| { v: key } }
        end)
        expect(%w[/a /b].map { |path| body_of(request(app, :get, path, env: { "HTTP_X_KEY" => "k" })) }).to all(eq("v" => "k"))
        expect(%w[/a /b].map { |path| app.openapi.dig("paths", path, "get").slice("security", "parameters") })
          .to all(eq("security" => [{ "APIKeyHeader" => [] }]))
      end

      it "rejects what is not a class or a scheme, and scopes that are not Strings, where they are written" do
        expect { Security[:token] }
          .to raise_error(ArgumentError, "Security[...] Security takes a class or a security scheme, got :token; symbol keys are not supported: write Security[SomeClass]")
        expect { Security[String, scopes: "me"] }.to raise_error(ArgumentError, 'Security[...] scopes: must be an Array of Strings, got "me"')
        expect { Security[String, scopes: [1]] }.to raise_error(ArgumentError, "Security[...] scopes: must be an Array of Strings, got [1]")
        expect { Dep[String, scopes: ["me"]] }.to raise_error(ArgumentError, "unknown keyword: :scopes")
        expect { SecurityScopes[String] }.to raise_error(ArgumentError, /wrong number of arguments \(given 1, expected 0\)/)
        expect { Query[String, json_schema_extra: "password"] }
          .to raise_error(ArgumentError, 'Query[...] json_schema_extra: must be a Hash with Symbol or String keys, got "password"')
      end

      it "stubs a scheme like a dependency class, and still documents it" do
        stub_const("TOKEN", S::OAuth2PasswordBearer.new(token_url: "/token"))
        out = self.out
        app = build(endpoint do
          Get "/me"
          Output out
          Params token: Security[TOKEN]
          define_method(:me) { |token:| { v: token } }
        end, stub: { TOKEN => "stubbed" })
        expect(body_of(request(app, :get, "/me"))).to eq("v" => "stubbed")
        expect(app.openapi.dig("paths", "/me", "get", "security")).to eq([{ "OAuth2PasswordBearer" => [] }])
        stub_const("Holder", Class.new do # a scheme used only inside a dependency can be stubbed too
          include R::Deps[]

          attr_reader :token

          Params token: Security[TOKEN]
          def initialize(token:) = (@token = token)
        end)
        nested = build(endpoint("NestedEndpoint") do
          Get "/nested"
          Output out
          Params holder: Dep[Holder]
          define_method(:nested) { |holder:| { v: holder.token } }
        end, stub: { TOKEN => "nested-stub" })
        expect(body_of(request(nested, :get, "/nested"))).to eq("v" => "nested-stub")
      end
    end

    describe "scopes and SecurityScopes[]" do
      before do
        stub_const("BUILT", [])
        # takes SecurityScopes: one instance per set of required scopes
        stub_const("Scoped", Class.new do
          include R::Deps[]

          attr_reader :scopes

          Params security_scopes: SecurityScopes
          def initialize(security_scopes:)
            @scopes = security_scopes.scopes
            BUILT << [:scoped, @scopes]
          end
        end)
        # takes no SecurityScopes: one instance per request, whatever the scopes
        stub_const("Plain", Class.new do
          include R::Deps[]

          def initialize = BUILT << [:plain]
        end)
        # depends on Scoped: keyed by scopes too, so each path gets its own Scoped
        stub_const("Outer", Class.new do
          include R::Deps[]

          attr_reader :inner

          Params inner: Security[Scoped, scopes: ["inner"]]
          def initialize(inner:)
            @inner = inner
            BUILT << [:outer, inner.scopes]
          end
        end)
      end

      it "refuses scopes that nothing will compare: on a scheme, or on a class that never takes SecurityScopes" do
        stub_const("OAUTH", S::OAuth2PasswordBearer.new(token_url: "/token", scopes: { "admin" => "Admin", "inner" => "Inner" }))
        stub_const("Holder", Class.new do
          include R::Deps[]

          Params token: Security[OAUTH, scopes: ["inner"]], security_scopes: SecurityScopes # its own SecurityScopes has no "inner"
          def initialize(token:, security_scopes:); end
        end)
        out = self.out
        unchecked = endpoint do
          Get "/token"
          Output out
          Params token: Security[OAUTH, scopes: ["admin"]]
          define_method(:token) { |token:| { v: token } }

          Get "/plain"
          Output out
          Params user: Security[Plain, scopes: ["admin"]]
          define_method(:plain) { |user:| { v: 1 } }

          Get "/listed"
          Operation dependencies: [S.scoped(Plain, scopes: %w[a b])]
          Output out
          define_method(:listed) { { v: 1 } }

          Get "/holder"
          Output out
          Params holder: Dep[Holder]
          define_method(:holder) { |holder:| { v: 1 } }
        end
        expect { build(unchecked) }.to raise_error(R::RegistryError) { |error|
          expect(error.message.lines.map(&:strip).grep(/scopes/)).to contain_exactly(
            '- Holder#initialize: scopes ["inner"] on #<Adornment::API::Security::OAuth2PasswordBearer OAuth2PasswordBearer> are checked by ' \
            "nothing: a security scheme only reads the credential, it does not take SecurityScopes",
            '- TestEndpoint#token: scopes ["admin"] on #<Adornment::API::Security::OAuth2PasswordBearer OAuth2PasswordBearer> are checked by ' \
            "nothing: a security scheme only reads the credential, it does not take SecurityScopes",
            '- TestEndpoint#plain: scopes ["admin"] on Plain are checked by nothing: neither Plain nor a dependency it builds takes SecurityScopes',
            '- TestEndpoint#listed: scopes ["a", "b"] on Plain are checked by nothing: neither Plain nor a dependency it builds takes SecurityScopes'
          )
        }
      end

      it "takes scopes on a class when a dependency it builds takes SecurityScopes, and on a stub" do
        out = self.out
        checked = endpoint do
          Get "/a"
          Output out
          Params outer: Security[Outer, scopes: ["a"]], plain: Security[Plain, scopes: ["b"]]
          define_method(:a) { |outer:, plain:| { v: outer.inner.scopes } }
        end
        expect(body_of(request(build(checked, stub: { Plain => :stub }), :get, "/a"))).to eq("v" => %w[a inner])
      end

      it "accumulates scopes along the path, parent first, each once" do
        out = self.out
        app = build(endpoint do
          Get "/a"
          Output out
          Params outer: Security[Outer, scopes: %w[outer inner]]
          define_method(:a) { |outer:| { v: outer.inner.scopes } }
        end)
        expect(body_of(request(app, :get, "/a"))).to eq("v" => %w[outer inner])
      end

      it "caches a SecurityScopes dependency per scope set, anything else once per request" do
        out = self.out
        app = build(endpoint do
          Get "/a"
          Output out
          Params one: Security[Scoped, scopes: ["x"]],
                 two: Dep[Scoped],
                 three: Security[Scoped, scopes: ["x"]],
                 p1: Dep[Plain],
                 p2: Dep[Plain],
                 own: SecurityScopes
          define_method(:a) do |one:, two:, three:, p1:, p2:, own:|
            { v: [one.scopes, two.scopes, one.equal?(three), p1.equal?(p2), own.scopes] }
          end
        end)
        expect(body_of(request(app, :get, "/a"))).to eq("v" => [["x"], [], true, true, []])
        expect(BUILT).to eq([[:scoped, ["x"]], [:scoped, []], [:plain]])
      end

      it "keys a dependency by scopes when one of its own dependencies takes SecurityScopes" do
        out = self.out
        app = build(endpoint do
          Get "/a"
          Output out
          Params one: Security[Outer, scopes: ["a"]], two: Dep[Outer], three: Dep[Outer, cache: false]
          define_method(:a) do |one:, two:, three:|
            { v: [one.inner.scopes, two.inner.scopes, two.equal?(three)] }
          end
        end)
        expect(body_of(request(app, :get, "/a"))).to eq("v" => [%w[a inner], ["inner"], false])
        expect(BUILT.count { |kind, _| kind == :outer }).to eq(3) # two scope sets, and cache: false
      end
    end

    describe "the scope cache key, through dependencies" do
      before do
        stub_const("TOKEN", S::OAuth2PasswordBearer.new(token_url: "/token"))
        stub_const("Forbidden", Class.new(R::HTTPError) { status 403 })
        stub_const("GRANTS", { "reader" => ["items:read"], "writer" => ["items:read", "items:write"] })
        # takes SecurityScopes: checks the token's grants against the scopes required on its path
        stub_const("ScopeCheck", Class.new do
          include R::Deps[]

          Raises Forbidden
          Params token: Security[TOKEN], security_scopes: SecurityScopes
          def initialize(token:, security_scopes:)
            raise Forbidden unless (security_scopes.scopes - GRANTS.fetch(token, [])).empty?
          end
        end)
        # does not take SecurityScopes itself, but depends on a class that does
        stub_const("CurrentUser", Class.new do
          include R::Deps[]

          Params check: Dep[ScopeCheck]
          def initialize(check:) = (@check = check)
        end)
      end

      it "builds the user again for the action's scopes, so a read-only token cannot write" do
        out = self.out
        klass = Class.new
        stub_const("WriteEndpoint", klass)
        klass.include(R::Endpoint[dependencies: [S.scoped(CurrentUser, scopes: ["items:read"])]])
        klass.class_eval do
          Post "/items"
          Output out
          Params _user: Security[CurrentUser, scopes: ["items:write"]]
          define_method(:create) { |_user:| { v: "written" } }
        end
        app = build(klass, strict: true)
        expect(request(app, :post, "/items", env: auth("Bearer reader")).status).to eq(403)
        expect(body_of(request(app, :post, "/items", env: auth("Bearer writer")))).to eq("v" => "written")
      end
    end
  end
end
