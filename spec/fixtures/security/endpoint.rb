# frozen_string_literal: true

# Loaded by spec/api/security/openapi_spec.rb: every security scheme, scopes,
# SecurityScopes and `dependencies:` at the app, endpoint and operation levels, and every parameter
# kind (ParamsEndpoint).
module SecurityFixture
  R = Adornment::API
  S = R::Security

  OAUTH2 = S::OAuth2PasswordBearer.new(
    token_url: "/token",
    scopes: { "me" => "Read information about the current user.", "items" => "Read items.", "status" => "Read the system's status." }
  )
  API_QUERY = S::APIKeyQuery.new(name: "api_key", auto_error: false)
  API_COOKIE = S::APIKeyCookie.new(name: "session", description: "The session cookie")
  BASIC = S::HTTPBasic.new(realm: "shop")
  BEARER = S::HTTPBearer.new(bearer_format: "JWT")
  DIGEST = S::HTTPDigest.new
  CUSTOM = S::HTTPBase.new(scheme: "custom", scheme_name: "CustomAuth")
  CODE = S::OAuth2AuthorizationCodeBearer.new(authorization_url: "/authorize", token_url: "/token",
                                              refresh_url: "/refresh", scopes: { "read" => "Read" })
  CLIENT = S::OAuth2.new(flows: { client_credentials: { token_url: "/cc-token", scopes: { "admin" => "Admin" } },
                                  implicit: { authorization_url: "/implicit" } },
                         scheme_name: "ClientCredentials")
  OIDC = S::OpenIdConnect.new(open_id_connect_url: "https://example.com/.well-known/openid-configuration")
  CERTIFICATE = S::MutualTLS.new(env: "puma.peercert", description: "A certificate signed by the example CA")
  OPTIONAL_KEY = S::APIKeyHeader.new(name: "X-Key", scheme_name: "OptionalKey", auto_error: false)
  OPTIONAL_BEARER = S::HTTPBearer.new(scheme_name: "OptionalBearer", auto_error: false)

  Out = Models.build(v: ANY)
  TokenOut = Models.build(access_token: String, token_type: String)

  class Unauthorized < R::HTTPError[status: 401, headers: { "WWW-Authenticate" => String }]; end

  # The current user: verifies the token (here: "good-<scopes>") against the scopes
  # required on the way to it.
  class CurrentUser
    include R::Deps[]

    attr_reader :name, :scopes

    Raises Unauthorized
    Params token: Security[OAUTH2], security_scopes: SecurityScopes
    def initialize(token:, security_scopes:)
      granted = token.delete_prefix("good").split("-").reject(&:empty?)
      missing = security_scopes.scopes - granted
      unless token.start_with?("good") && missing.empty?
        raise Unauthorized.new.with_headers("WWW-Authenticate" => %(Bearer scope="#{security_scopes.scope_str}"))
      end

      @name = "ann"
      @scopes = security_scopes.scopes
    end
  end

  # Reaches a scheme and takes the scopes required on the way to it (a real one compares them with
  # the token's): the scopes of every path are documented.
  class TokenHolder
    include R::Deps[]

    attr_reader :token

    Params token: Security[OAUTH2], security_scopes: SecurityScopes
    def initialize(token:, security_scopes:) = (@token = token)
  end

  # The same for the authorization code and the client credentials schemes.
  class CodeGrant
    include R::Deps[]

    attr_reader :token

    Params token: Security[CODE], security_scopes: SecurityScopes
    def initialize(token:, security_scopes:) = (@token = token)
  end

  class ClientGrant
    include R::Deps[]

    attr_reader :authorization

    Params authorization: Security[CLIENT], security_scopes: SecurityScopes
    def initialize(authorization:, security_scopes:) = (@authorization = authorization)
  end

  class ActiveUser
    include R::Deps[]

    attr_reader :user

    Params user: Security[CurrentUser, scopes: ["me"]]
    def initialize(user:)
      @user = user
    end
  end

  class UsersEndpoint
    include R::Endpoint[prefix: "/users", tags: ["users"], dependencies: [API_COOKIE]]

    Get "/me"
    Output Out
    Params user: Security[ActiveUser]
    def me(user:) = { v: user.user.scopes }

    Get "/me/items"
    Output Out
    Params user: Security[ActiveUser, scopes: ["items"]]
    def my_items(user:) = { v: user.user.scopes }

    Get "/status"
    Operation dependencies: [S.scoped(CurrentUser, scopes: ["status"])]
    Output Out
    Params user: Dep[CurrentUser]
    def status(user:) = { v: user.scopes }
  end

  class ItemsEndpoint
    include R::Endpoint[prefix: "/items", tags: ["items"], dependencies: [S.scoped(CurrentUser, scopes: ["items"])]]

    Get "/list"
    Output Out
    def index = { v: "items" }

    Get "/basic"
    Output Out
    Params credentials: Security[BASIC]
    def basic(credentials:) = { v: credentials.username }

    Get "/bearer"
    Output Out
    Params credentials: Dep[BEARER]
    def bearer(credentials:) = { v: credentials.credentials }

    Get "/digest"
    Operation dependencies: [DIGEST]
    Output Out
    def digest = { v: "digest" }

    Get "/custom"
    Output Out
    Params credentials: Security[CUSTOM]
    def custom(credentials:) = { v: credentials.scheme }

    Get "/code"
    Output Out
    Params grant: Security[CodeGrant, scopes: ["read"]]
    def code(grant:) = { v: grant.token }

    Get "/client"
    Output Out
    Params grant: Security[ClientGrant, scopes: ["admin"]]
    def client(grant:) = { v: grant.authorization }

    Get "/oidc"
    Output Out
    Params authorization: Security[OIDC]
    def oidc(authorization:) = { v: authorization }

    Get "/certificate"
    Output Out
    Params certificate: Security[CERTIFICATE]
    def certificate(certificate:) = { v: certificate.to_s }

    Get "/merged"
    Output Out
    Params one: Security[TokenHolder, scopes: ["me"]], two: Security[TokenHolder, scopes: ["items"]]
    def merged(one:, two:) = { v: [one.token, two.token] }

    Get "/either"
    Output Out
    Params key: Security[OPTIONAL_KEY], bearer: Security[OPTIONAL_BEARER]
    def either(key:, bearer:)
      raise Unauthorized.new.with_headers("WWW-Authenticate" => "Bearer") unless key || bearer

      { v: key || bearer.credentials }
    end
  end

  # This model ignores extra keys (`extra: :forbid` would add
  # `additionalProperties: false`).
  class ItemIn
    include Adornment::Model[]

    Field String
    attr_reader :name

    Field Float
    attr_reader :price

    Field List[String]
    attr_reader :tags

    Field Optional[String], default: nil
    attr_reader :description
  end

  class ParamsEndpoint
    include R::Endpoint[prefix: "/params", tags: ["params"]]

    Get "/{item_id}"
    Output Out
    Params item_id: Path[Integer, ge: 1, description: "The item"],
           q: Query[Optional[String], default: nil, max_length: 50],
           limit: Query[Integer, default: 10, le: 100],
           ids: Query[List[Integer], default: []],
           flag: Query[R::Boolean, default: false],
           x_token: Header[String, default: "none"],
           user_agent: Header[Optional[String], default: nil],
           session_id: Cookie[Optional[String], default: nil],
           renamed: Query[String, alias: "item-query", title: "Item query", default: "x"]
    def read_params(item_id:, q:, limit:, ids:, flag:, x_token:, user_agent:, session_id:, renamed:)
      { v: [item_id, q, limit, ids, flag, x_token, user_agent, session_id, renamed].inspect }
    end

    Post "/items"
    Output Out
    Params item: Body[ItemIn]
    def create_item(item:) = { v: item.name }

    Post "/embedded"
    Output Out
    Params item: Body[ItemIn], importance: Body[Integer, gt: 0], note: Body[Optional[String], default: nil]
    def embedded(item:, importance:, note:) = { v: importance.to_s }

    Post "/upload"
    Output Out
    Params file: Upload[description: "A file"],
           files: Upload[List[UploadFile]],
           note: Form[String, min_length: 1],
           count: Form[Optional[Integer], default: nil]
    def upload(file:, files:, note:, count:) = { v: file.filename }
  end

  class TokenEndpoint
    include R::Endpoint[tags: ["auth"]]

    Post "/token"
    Raises Unauthorized
    Output TokenOut
    Params form: Dep[S::OAuth2PasswordRequestForm]
    def token(form:)
      { access_token: "good-#{form.scopes.join('-')}", token_type: "bearer" }
    end
  end

  class App < R::App[info: { title: "Security", version: "1.0.0" }, dependencies: [API_QUERY]]
    mount UsersEndpoint, ItemsEndpoint, TokenEndpoint, ParamsEndpoint
  end
end
