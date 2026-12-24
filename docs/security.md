# Security

How to read a credential with adornment-api: every scheme, every option, and how to combine them.
Then [what the schemes do and why](#behavior). The [README](../README.md#security) has the longer
walkthroughs (JWT with scopes, sign in with Google).

A scheme **only reads** the credential: it answers 401 when there is none and describes itself in
OpenAPI. Whether the key, password, token or certificate is good is for your code to say.

- [Choose a scheme](#choose-a-scheme)
- [Options of every scheme](#options-of-every-scheme)
- [API key](#api-key): [header](#header), [query](#query), [cookie](#cookie)
- [HTTP authentication](#http-authentication): [Basic](#basic), [Bearer](#bearer), [Digest](#digest), [another scheme](#another-scheme)
- [OAuth2](#oauth2): [password](#password-flow), [authorization code](#authorization-code-flow),
  [client credentials](#client-credentials-flow), [implicit](#implicit-flow), [several flows](#several-flows)
- [OpenID Connect](#openid-connect)
- [Mutual TLS](#mutual-tls)
- [Combine them](#combine-them): [in a dependency](#verify-in-a-dependency), [scopes](#scopes), [roles](#roles),
  [both](#both-a-and-b), [either](#either-a-or-b), [optional](#optional), [whole app or class](#for-a-whole-app-class-or-operation)
- [Swagger UI](#swagger-ui), [tests](#tests)
- [OpenAPI coverage](#openapi-coverage)
- [Behavior](#behavior), [design decisions](#design-decisions), [status codes and challenges](#status-codes-and-challenges)

## Choose a scheme

| The client sends | Scheme | Your code gets | OpenAPI |
|---|---|---|---|
| a key in a header | `APIKeyHeader.new(name:)` | the key, a String | `apiKey` in `header` |
| a key in the URL | `APIKeyQuery.new(name:)` | the key, a String | `apiKey` in `query` |
| a session cookie | `APIKeyCookie.new(name:)` | the cookie, a String | `apiKey` in `cookie` |
| a user name and a password | `HTTPBasic.new` | `username`, `password` | `http`, `basic` |
| a token somebody else issued | `HTTPBearer.new` | `scheme`, `credentials` | `http`, `bearer` |
| a digest | `HTTPDigest.new` | `scheme`, `credentials` | `http`, `digest` |
| another `Authorization` scheme | `HTTPBase.new(scheme:)` | `scheme`, `credentials` | `http`, your scheme |
| a token from your own password form | `OAuth2PasswordBearer.new(token_url:)` | the token, a String | `oauth2`, `password` |
| a token from a sign-in page | `OAuth2AuthorizationCodeBearer.new(authorization_url:, token_url:)` | the token, a String | `oauth2`, `authorizationCode` |
| a token from another OAuth2 flow | `OAuth2.new(flows:)` | the whole `Authorization` header | `oauth2`, any flows |
| a token from an OpenID provider | `OpenIdConnect.new(open_id_connect_url:)` | the whole `Authorization` header | `openIdConnect` |
| a TLS client certificate | `MutualTLS.new(env:)` | what your server puts in the Rack env | `mutualTLS` |

The examples below run as they are, in this order (`spec/api/security/guide_spec.rb` does it), on
these definitions. To try one, mount its endpoint in an app and `run` it:

```ruby
require "adornment/api"

S = Adornment::API::Security

class CallerOut
  include Adornment::Model[]

  Field String
  attr_reader :caller
end

class TokenOut
  include Adornment::Model[]

  Field String
  attr_reader :access_token

  Field String
  attr_reader :token_type
end

# Stand-ins for your own lookups: nil for a credential nobody has. Real ones keep digests of keys,
# passwords and tokens, not the text.
module Accounts
  Token = Data.define(:user, :scopes)
  TOKENS = { "token-ann" => Token.new(user: "ann", scopes: %w[items:read]),
             "token-bob" => Token.new(user: "bob", scopes: %w[items:read items:write]) }.freeze

  module_function

  def by_key(key) = { "key-ann" => "ann" }[key]
  def by_session(id) = { "session-ann" => "ann" }[id]
  def by_token(token) = TOKENS[token]
  def by_digest(credentials) = ("ann" if credentials.include?('response="right"'))

  def by_password(name, password)
    name if name == "ann" && Rack::Utils.secure_compare(password, "secret") # in constant time
  end
end
```

## Options of every scheme

| Option | Default | What it does |
|---|---|---|
| `scheme_name:` | the class name | the scheme's key in `components.securitySchemes`. Two different schemes need two names: one name with two definitions is an error when the app is built |
| `description:` | none | text for the reader of the document (Markdown) |
| `auto_error:` | `true` | a request without the credential is a 401; `false` gives `nil` instead, and your code decides |
| `extra:` | `{}` | the scheme's own `x-` fields in OpenAPI (Specification Extensions), as plain data |

`extra:` is for tools that read the document. AWS API Gateway, for one, takes a scheme's
authorizer from it:

```ruby
GATEWAY = S::OpenIdConnect.new(
  open_id_connect_url: "https://id.example.com/.well-known/openid-configuration",
  scheme_name: "Gateway",
  description: "A token of the example.com identity provider",
  extra: {
    "x-amazon-apigateway-authorizer" => {
      type: "jwt",
      identitySource: "$request.header.Authorization",
      jwtConfiguration: { audience: ["shop"], issuer: "https://id.example.com" }
    }
  }
)

class ProfileEndpoint
  include Adornment::API::Endpoint

  Get "/profile"
  Output CallerOut
  Params authorization: Security[GATEWAY]
  def show(authorization:) = { caller: Accounts.by_token(authorization.split.last)&.user || "nobody" }
end
```

```json
{
  "Gateway": {
    "type": "openIdConnect",
    "description": "A token of the example.com identity provider",
    "openIdConnectUrl": "https://id.example.com/.well-known/openid-configuration",
    "x-amazon-apigateway-authorizer": {
      "type": "jwt",
      "identitySource": "$request.header.Authorization",
      "jwtConfiguration": { "audience": ["shop"], "issuer": "https://id.example.com" }
    }
  }
}
```

Make a scheme once and keep it in a constant: it is frozen, and many endpoints can name it.

## API key

`name:` is the header, query parameter or cookie to read.

### Header

```ruby
API_KEY = S::APIKeyHeader.new(name: "X-API-Key")

class ReportsEndpoint
  include Adornment::API::Endpoint

  Get "/reports"
  Output CallerOut
  Params key: Security[API_KEY]
  def index(key:)
    owner = Accounts.by_key(key) or raise S::NotAuthenticated, API_KEY.challenge
    { caller: owner }
  end
end
```

```bash
curl localhost:9292/reports                           # 401  WWW-Authenticate: APIKey
curl -H "X-API-Key: nobody" localhost:9292/reports    # 401  WWW-Authenticate: APIKey
curl -H "X-API-Key: key-ann" localhost:9292/reports   # 200  {"caller":"ann"}
```

```json
{ "APIKeyHeader": { "type": "apiKey", "in": "header", "name": "X-API-Key" } }
```

The first 401 is the scheme's: there is no key. The second is the action's: the key is nobody's.
`raise S::NotAuthenticated, challenge` answers the same body, and needs no `Raises` here, because
the operation has a scheme that answers 401 itself.

### Query

A URL ends up in logs, browser history and `Referer` headers, so use this only where a header
cannot be sent, such as a download link, with a key that is good for little else.

```ruby
LINK_KEY = S::APIKeyQuery.new(name: "key", description: "The key in the link we emailed")

class DownloadsEndpoint
  include Adornment::API::Endpoint

  Get "/downloads"
  Output CallerOut
  Params key: Security[LINK_KEY]
  def show(key:)
    owner = Accounts.by_key(key) or raise S::NotAuthenticated, LINK_KEY.challenge
    { caller: owner }
  end
end
```

```bash
curl localhost:9292/downloads                 # 401  WWW-Authenticate: APIKey
curl "localhost:9292/downloads?key=key-ann"   # 200  {"caller":"ann"}
```

```json
{ "APIKeyQuery": { "type": "apiKey", "description": "The key in the link we emailed", "in": "query", "name": "key" } }
```

### Cookie

```ruby
SESSION = S::APIKeyCookie.new(name: "session")

class AccountEndpoint
  include Adornment::API::Endpoint

  Get "/account"
  Output CallerOut
  Params session: Security[SESSION]
  def show(session:)
    user = Accounts.by_session(session) or raise S::NotAuthenticated, SESSION.challenge
    { caller: user }
  end
end
```

```bash
curl localhost:9292/account                          # 401  WWW-Authenticate: APIKey
curl -b "session=session-ann" localhost:9292/account # 200  {"caller":"ann"}
```

```json
{ "APIKeyCookie": { "type": "apiKey", "in": "cookie", "name": "session" } }
```

The browser sends a cookie with every request, also with one another site starts. Set it with
`httponly`, `secure` and `same_site` (`Response#set_cookie`), and check a token on operations that
change something. With `Rack::Session::Cookie`, read `request.session` in your code: the scheme
gives the raw cookie.

## HTTP authentication

These read `Authorization: <scheme> <credentials>`. The name of the scheme is matched in any case.

### Basic

`realm:` goes into the challenge. The value has `username` and `password`.

```ruby
BASIC = S::HTTPBasic.new(realm: "admin")

class StatsEndpoint
  include Adornment::API::Endpoint

  Get "/stats"
  Output CallerOut
  Params sent: Security[BASIC]
  def show(sent:)
    user = Accounts.by_password(sent.username, sent.password) or raise S::NotAuthenticated, BASIC.challenge
    { caller: user }
  end
end
```

```bash
curl localhost:9292/stats                 # 401  WWW-Authenticate: Basic realm="admin"
curl -u ann:wrong localhost:9292/stats    # 401  WWW-Authenticate: Basic realm="admin"
curl -u ann:secret localhost:9292/stats   # 200  {"caller":"ann"}
```

```json
{ "HTTPBasic": { "type": "http", "scheme": "basic" } }
```

### Bearer

For a token this API does not issue. `bearer_format:` tells the reader what it looks like; it
checks nothing. The value has `scheme` and `credentials` (the token).

```ruby
BEARER = S::HTTPBearer.new(bearer_format: "JWT")

class InvoicesEndpoint
  include Adornment::API::Endpoint

  Get "/invoices"
  Output CallerOut
  Params sent: Security[BEARER]
  def index(sent:)
    token = Accounts.by_token(sent.credentials) or raise S::NotAuthenticated, BEARER.challenge
    { caller: token.user }
  end
end
```

```bash
curl localhost:9292/invoices                                       # 401  WWW-Authenticate: Bearer
curl -u ann:secret localhost:9292/invoices                         # 401  WWW-Authenticate: Bearer
curl -H "Authorization: Bearer token-ann" localhost:9292/invoices  # 200  {"caller":"ann"}
```

```json
{ "HTTPBearer": { "type": "http", "scheme": "bearer", "bearerFormat": "JWT" } }
```

### Digest

The scheme reads the header and computes nothing. A client needs a `nonce` from the server before
it can answer, and the scheme's own 401 has none: take `auto_error: false` and send your own
challenge. Prefer Basic over TLS unless a client you cannot change speaks only Digest.

```ruby
DIGEST = S::HTTPDigest.new(auto_error: false)

class MetersEndpoint
  include Adornment::API::Endpoint

  Get "/meters"
  Output CallerOut
  Raises S::NotAuthenticated
  Params sent: Security[DIGEST]
  def index(sent:)
    user = sent && Accounts.by_digest(sent.credentials) # sent.credentials: username="ann", nonce="...", response="..."
    raise S::NotAuthenticated, 'Digest realm="meters", qop="auth", algorithm=SHA-256, nonce="5ccc069c"' unless user

    { caller: user }
  end
end
```

```bash
curl localhost:9292/meters  # 401  WWW-Authenticate: Digest realm="meters", qop="auth", algorithm=SHA-256, nonce="5ccc069c"
curl -H 'Authorization: Digest username="ann", response="right"' localhost:9292/meters  # 200  {"caller":"ann"}
```

```json
{ "HTTPDigest": { "type": "http", "scheme": "digest" }, "security": [{ "HTTPDigest": [] }] }
```

### Another scheme

`HTTPBase` reads the `scheme:` you name, one word. A request with another one is a 401, as with Bearer.
To take several, make a scheme object for each ([either](#either-a-or-b)).

```ruby
LEGACY = S::HTTPBase.new(scheme: "Token", scheme_name: "LegacyToken")

class LegacyEndpoint
  include Adornment::API::Endpoint

  Get "/legacy"
  Output CallerOut
  Params sent: Security[LEGACY]
  def show(sent:)
    owner = Accounts.by_key(sent.credentials) or raise S::NotAuthenticated, LEGACY.challenge
    { caller: owner }
  end
end
```

```bash
curl localhost:9292/legacy                                      # 401  WWW-Authenticate: Token
curl -H "Authorization: Bearer key-ann" localhost:9292/legacy   # 401  WWW-Authenticate: Token
curl -H "Authorization: Token key-ann" localhost:9292/legacy    # 200  {"caller":"ann"}
```

```json
{ "LegacyToken": { "type": "http", "scheme": "Token" } }
```

## OAuth2

A flow is how a client gets its token. Whatever the flow, a request then carries
`Authorization: Bearer <token>`. The flow is for the document, and for the Authorize button of
Swagger UI.

| Flow | Use it for | URLs | Scheme |
|---|---|---|---|
| authorization code, with PKCE | people signing in | `authorization_url:`, `token_url:` | `OAuth2AuthorizationCodeBearer` |
| client credentials | one server calling another | `token_url:` | `OAuth2.new(flows:)` |
| password | your own client, in an API that predates the advice against it (RFC 9700) | `token_url:` | `OAuth2PasswordBearer` |
| implicit | documenting an API that still has it (RFC 9700 advises against it) | `authorization_url:` | `OAuth2.new(flows:)` |

Every flow also takes `refresh_url:` and `scopes:` (name => description). A URL may be relative
(`"/token"`). When a scheme declares scopes, an operation that requires another one is an error
when the app is built.

### Password flow

`OAuth2PasswordRequestForm` reads the token request: `username`, `password`, `scopes` (`scope` split
on spaces), and the optional `grant_type`, `client_id` and `client_secret`.
`OAuth2PasswordRequestFormStrict` also requires `grant_type=password`, as the standard does.

```ruby
PASSWORD = S::OAuth2PasswordBearer.new(
  token_url: "/token",
  refresh_url: "/token/refresh",
  scopes: { "items:read" => "See items", "items:write" => "Change items" }
)

class PasswordTokenEndpoint
  include Adornment::API::Endpoint

  Post "/token"
  Output TokenOut
  Raises S::NotAuthenticated
  Params form: Dep[S::OAuth2PasswordRequestForm]
  def create(form:)
    user = Accounts.by_password(form.username, form.password) or raise S::NotAuthenticated, "Bearer"
    { access_token: "token-#{user}", token_type: "bearer" }
  end
end

class MeEndpoint
  include Adornment::API::Endpoint

  Get "/me"
  Output CallerOut
  Params token: Security[PASSWORD]
  def show(token:)
    found = Accounts.by_token(token) or raise S::NotAuthenticated, PASSWORD.challenge
    { caller: found.user }
  end
end
```

```bash
curl -d username=ann -d password=secret localhost:9292/token   # 200  {"access_token":"token-ann","token_type":"bearer"}
curl -d username=ann -d password=wrong localhost:9292/token    # 401  WWW-Authenticate: Bearer
curl localhost:9292/me                                         # 401  WWW-Authenticate: Bearer
curl -H "Authorization: Bearer token-ann" localhost:9292/me    # 200  {"caller":"ann"}
```

```json
{
  "OAuth2PasswordBearer": {
    "type": "oauth2",
    "flows": {
      "password": {
        "tokenUrl": "/token",
        "refreshUrl": "/token/refresh",
        "scopes": { "items:read": "See items", "items:write": "Change items" }
      }
    }
  }
}
```

### Authorization code flow

When a provider signs people in, the scheme is all you need: name the provider's pages and verify
its token ([sign in with Google](../README.md#sign-in-with-google-or-another-provider-from-swagger-ui)).

When this API is the authorization server, `OAuth2AuthorizationCodeRequestForm` reads the request
that exchanges a code for a token: `grant_type` (required, `authorization_code`), `code`, and the
optional `redirect_uri`, `client_id`, `client_secret` and PKCE `code_verifier`. It reads, and your
code checks: the code is known, unused and this client's, `redirect_uri` is the one it was issued
for, and the verifier fits the challenge.

```ruby
require "digest"

SIGN_IN = S::OAuth2AuthorizationCodeBearer.new(
  authorization_url: "/authorize",
  token_url: "/oauth/token",
  scopes: { "items:read" => "See items" }
)

# The codes GET /authorize gave out, with the challenge each was asked for with.
module Codes
  Grant = Data.define(:user, :client_id, :redirect_uri, :challenge)
  ISSUED = { "code-1" => Grant.new(user: "ann", client_id: "web", redirect_uri: "https://app.example.com/back",
                                   challenge: "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM") }

  def self.take(code) = ISSUED.delete(code) # a code is good for one exchange
end

class InvalidGrant < Adornment::API::HTTPError[status: 400]; end

class CodeTokenEndpoint
  include Adornment::API::Endpoint

  Post "/oauth/token"
  Output TokenOut
  Raises InvalidGrant
  Params form: Dep[S::OAuth2AuthorizationCodeRequestForm]
  def create(form:)
    grant = Codes.take(form.code)
    sent = [form.client_id, form.redirect_uri, s256(form.code_verifier.to_s)]
    raise InvalidGrant unless grant && sent == [grant.client_id, grant.redirect_uri, grant.challenge]

    { access_token: "token-#{grant.user}", token_type: "bearer" }
  end

  private

  # RFC 7636: the URL-safe Base64 of the verifier's SHA-256, without padding.
  def s256(verifier) = [Digest::SHA256.digest(verifier)].pack("m0").tr("+/", "-_").delete("=")
end

class OrdersEndpoint
  include Adornment::API::Endpoint

  Get "/orders"
  Output CallerOut
  Params token: Security[SIGN_IN]
  def index(token:)
    found = Accounts.by_token(token) or raise S::NotAuthenticated, SIGN_IN.challenge
    { caller: found.user }
  end
end
```

```bash
curl -d grant_type=authorization_code -d code=code-1 -d client_id=web -d redirect_uri=https://app.example.com/back -d code_verifier=dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk localhost:9292/oauth/token  # 200  {"access_token":"token-ann","token_type":"bearer"}
curl -d grant_type=authorization_code -d code=code-1 localhost:9292/oauth/token  # 400  {"code":"invalid_grant","message":"Bad Request"}
curl -H "Authorization: Bearer token-ann" localhost:9292/orders                  # 200  {"caller":"ann"}
```

```json
{
  "OAuth2AuthorizationCodeBearer": {
    "type": "oauth2",
    "flows": {
      "authorizationCode": {
        "authorizationUrl": "/authorize",
        "tokenUrl": "/oauth/token",
        "scopes": { "items:read": "See items" }
      }
    }
  }
}
```

### Client credentials flow

`OAuth2` takes any flows, by their snake_case names. **Its value is the whole `Authorization`
header**, whatever scheme it has, so take the token out of it. The token request has no form class:
its two fields are ordinary `Form` parameters, and the client authenticates with Basic.

```ruby
SERVICES = S::OAuth2.new(
  flows: { client_credentials: { token_url: "/services/token", scopes: { "items:read" => "See items" } } },
  scheme_name: "Services"
)
CLIENT = S::HTTPBasic.new(realm: "clients", scheme_name: "Client")

class ServiceTokenEndpoint
  include Adornment::API::Endpoint

  Post "/services/token"
  Output TokenOut
  Params client: Security[CLIENT],
         grant_type: Form[String, pattern: /\Aclient_credentials\z/],
         scope: Form[String, default: ""]
  def create(client:, grant_type:, scope:)
    name = Accounts.by_password(client.username, client.password) or raise S::NotAuthenticated, CLIENT.challenge
    { access_token: "token-#{name}", token_type: "bearer" }
  end
end

class StockEndpoint
  include Adornment::API::Endpoint

  Get "/stock"
  Output CallerOut
  Params authorization: Security[SERVICES]
  def index(authorization:)
    token = authorization[/\ABearer +(\S+)\z/i, 1]
    found = Accounts.by_token(token) or raise S::NotAuthenticated, SERVICES.challenge
    { caller: found.user }
  end
end
```

```bash
curl -u ann:secret -d grant_type=client_credentials localhost:9292/services/token  # 200  {"access_token":"token-ann","token_type":"bearer"}
curl -H "Authorization: Bearer token-ann" localhost:9292/stock                     # 200  {"caller":"ann"}
curl -u ann:secret localhost:9292/stock                                            # 401  WWW-Authenticate: Bearer
```

```json
{
  "Services": {
    "type": "oauth2",
    "flows": { "clientCredentials": { "tokenUrl": "/services/token", "scopes": { "items:read": "See items" } } }
  }
}
```

### Implicit flow

```ruby
IMPLICIT = S::OAuth2.new(flows: { implicit: { authorization_url: "https://id.example.com/authorize" } }, scheme_name: "Implicit")

class WidgetsEndpoint
  include Adornment::API::Endpoint

  Get "/widgets"
  Output CallerOut
  Params authorization: Security[IMPLICIT]
  def index(authorization:)
    found = Accounts.by_token(authorization[/\ABearer +(\S+)\z/i, 1]) or raise S::NotAuthenticated, IMPLICIT.challenge
    { caller: found.user }
  end
end
```

```bash
curl -H "Authorization: Bearer token-ann" localhost:9292/widgets  # 200  {"caller":"ann"}
```

```json
{
  "Implicit": {
    "type": "oauth2",
    "flows": { "implicit": { "authorizationUrl": "https://id.example.com/authorize", "scopes": {} } }
  }
}
```

### Several flows

One provider, several ways to get its token:

```ruby
READ = { "items:read" => "See items" }.freeze
PROVIDER = S::OAuth2.new(
  flows: {
    authorization_code: { authorization_url: "https://id.example.com/authorize", token_url: "https://id.example.com/token",
                          refresh_url: "https://id.example.com/refresh", scopes: READ },
    client_credentials: { token_url: "https://id.example.com/token", scopes: READ }
  },
  scheme_name: "Provider"
)

class CatalogEndpoint
  include Adornment::API::Endpoint

  Get "/catalog"
  Output CallerOut
  Params authorization: Security[PROVIDER]
  def index(authorization:)
    found = Accounts.by_token(authorization[/\ABearer +(\S+)\z/i, 1]) or raise S::NotAuthenticated, PROVIDER.challenge
    { caller: found.user }
  end
end
```

```bash
curl -H "Authorization: Bearer token-bob" localhost:9292/catalog  # 200  {"caller":"bob"}
```

```json
{
  "Provider": {
    "type": "oauth2",
    "flows": {
      "clientCredentials": { "tokenUrl": "https://id.example.com/token", "scopes": { "items:read": "See items" } },
      "authorizationCode": {
        "authorizationUrl": "https://id.example.com/authorize",
        "tokenUrl": "https://id.example.com/token",
        "refreshUrl": "https://id.example.com/refresh",
        "scopes": { "items:read": "See items" }
      }
    }
  }
}
```

## OpenID Connect

`open_id_connect_url:` is the provider's discovery document, which lists its flows and scopes for
tools. adornment-api does not fetch it. **The value is the whole `Authorization` header**, as with
`OAuth2`. Verifying the token (signature, `iss`, `aud`, `exp`) is your code, with a JWT gem.

```ruby
OPENID = S::OpenIdConnect.new(open_id_connect_url: "https://accounts.example.com/.well-known/openid-configuration")

class NotesEndpoint
  include Adornment::API::Endpoint

  Get "/notes"
  Output CallerOut
  Params authorization: Security[OPENID]
  def index(authorization:)
    found = Accounts.by_token(authorization[/\ABearer +(\S+)\z/i, 1]) or raise S::NotAuthenticated, OPENID.challenge
    { caller: found.user }
  end
end
```

```bash
curl localhost:9292/notes                                       # 401  WWW-Authenticate: Bearer
curl -H "Authorization: Bearer token-ann" localhost:9292/notes  # 200  {"caller":"ann"}
```

```json
{
  "OpenIdConnect": {
    "type": "openIdConnect",
    "openIdConnectUrl": "https://accounts.example.com/.well-known/openid-configuration"
  }
}
```

## Mutual TLS

The TLS handshake checks the client's certificate, before the request reaches Rack: a certificate
your CA did not sign never gets here. The scheme gives your code the certificate, to say whose it
is. `env:` is the Rack env key your server puts it under:

| Server | `env:` | Value |
|---|---|---|
| Puma | `"puma.peercert"` | an `OpenSSL::X509::Certificate` |
| WEBrick | `"SSL_CLIENT_CERT"` | PEM text |
| a proxy that ends TLS (nginx: `proxy_set_header X-Client-Cert $ssl_client_escaped_cert;`) | `"HTTP_X_CLIENT_CERT"` | what the proxy writes (from nginx, URL-encoded PEM) |

```ruby
# config/puma.rb
ssl_bind "0.0.0.0", "9292", cert: "server.pem", key: "server.key", ca: "ca.pem", verify_mode: "peer"
```

```ruby
CERTIFICATE = S::MutualTLS.new(env: "puma.peercert", description: "A certificate signed by the example.com CA")

class LedgerEndpoint
  include Adornment::API::Endpoint

  Get "/ledger"
  Output CallerOut
  Params certificate: Security[CERTIFICATE]
  def show(certificate:) = { caller: certificate.subject.to_s }
end
```

```bash
curl --cacert ca.pem https://localhost:9292/ledger                                       # 401  WWW-Authenticate: MutualTLS
curl --cacert ca.pem --cert client.pem --key client.key https://localhost:9292/ledger    # 200  {"caller":"/CN=billing"}
```

```json
{ "MutualTLS": { "type": "mutualTLS", "description": "A certificate signed by the example.com CA" } }
```

- With `verify_mode: "peer"` a client without a certificate still connects, and gets the 401. With
  `"force_peer"` the handshake refuses it too.
- **Read a header only behind a proxy that always replaces it** (as `proxy_set_header` does), on a
  server clients cannot reach directly. Anyone can send `X-Client-Cert`.

## Combine them

### Verify in a dependency

Once more than one operation needs the caller, move the check to a dependency class. Its scheme is
part of every operation that uses it, in the document too.

```ruby
KEY = S::APIKeyHeader.new(name: "X-Key", scheme_name: "Key")

class KeyOwner
  include Adornment::API::Deps[]

  attr_reader :name

  Params key: Security[KEY]
  def initialize(key:)
    @name = Accounts.by_key(key) or raise S::NotAuthenticated, KEY.challenge
  end
end

class CartEndpoint
  include Adornment::API::Endpoint[prefix: "/cart"]

  Get "/"
  Output CallerOut
  Params owner: Dep[KeyOwner]
  def show(owner:) = { caller: owner.name }

  Delete "/"
  Output nil, status: 204
  Params owner: Dep[KeyOwner]
  def clear(owner:) = nil
end
```

```bash
curl localhost:9292/cart                      # 401  WWW-Authenticate: APIKey
curl -H "X-Key: key-ann" localhost:9292/cart  # 200  {"caller":"ann"}
```

`Dep[SCHEME]` and `Security[SCHEME]` are the same thing. A dependency is built once per request;
`Security[KeyOwner, cache: false]` builds another one for that parameter.

### Scopes

`Security[Class, scopes: [...]]` requires scopes, and the class that takes `SecurityScopes` compares
them with what the token grants. Nothing else checks them: scopes that reach no `SecurityScopes`
are an error when the app is built.

```ruby
ITEMS = S::OAuth2PasswordBearer.new(token_url: "/token", scheme_name: "Items",
                                    scopes: { "items:read" => "See items", "items:write" => "Change items" })

class InsufficientScope < Adornment::API::HTTPError[status: 403, headers: { "WWW-Authenticate" => String }]; end

class ItemsUser
  include Adornment::API::Deps[]

  attr_reader :name

  Raises InsufficientScope
  Params token: Security[ITEMS], needed: SecurityScopes
  def initialize(token:, needed:)
    found = Accounts.by_token(token) or raise S::NotAuthenticated, ITEMS.challenge
    unless (needed.scopes - found.scopes).empty?
      raise InsufficientScope.new.with_headers("WWW-Authenticate" => %(Bearer error="insufficient_scope", scope="#{needed.scope_str}"))
    end

    @name = found.user
  end
end

class ItemsEndpoint
  include Adornment::API::Endpoint[prefix: "/items"]

  Post "/"
  Output CallerOut
  Params user: Security[ItemsUser, scopes: ["items:write"]]
  def create(user:) = { caller: user.name }

  Get "/"
  Output CallerOut
  Params user: Security[ItemsUser, scopes: ["items:read"]]
  def index(user:) = { caller: user.name }
end
```

```bash
curl -H "Authorization: Bearer token-ann" localhost:9292/items          # 200  {"caller":"ann"}
curl -X POST -H "Authorization: Bearer token-ann" localhost:9292/items  # 403  WWW-Authenticate: Bearer error="insufficient_scope", scope="items:write"
curl -X POST -H "Authorization: Bearer token-bob" localhost:9292/items  # 200  {"caller":"bob"}
```

The document lists what each operation requires, here `GET /items`:

```json
{ "security": [{ "Items": ["items:read"] }] }
```

### Roles

Scopes work with any scheme, not only OAuth2. OpenAPI 3.1 reads them as role names there:

```ruby
STAFF_KEY = S::APIKeyHeader.new(name: "X-Staff-Key", scheme_name: "StaffKey")

class Forbidden < Adornment::API::HTTPError[status: 403]; end

class Staff
  include Adornment::API::Deps[]

  ROLES = { "ann" => %w[support], "bob" => %w[support admin] }.freeze

  attr_reader :name

  Raises Forbidden
  Params key: Security[STAFF_KEY], needed: SecurityScopes
  def initialize(key:, needed:)
    @name = Accounts.by_key(key) or raise S::NotAuthenticated, STAFF_KEY.challenge
    raise Forbidden unless (needed.scopes - ROLES.fetch(@name)).empty?
  end
end

class TicketsEndpoint
  include Adornment::API::Endpoint

  Get "/tickets"
  Output CallerOut
  Params staff: Security[Staff, scopes: ["support"]]
  def index(staff:) = { caller: staff.name }

  Delete "/tickets"
  Output nil, status: 204
  Params staff: Security[Staff, scopes: ["admin"]]
  def clear(staff:) = nil
end
```

```bash
curl -H "X-Staff-Key: key-ann" localhost:9292/tickets            # 200  {"caller":"ann"}
curl -X DELETE -H "X-Staff-Key: key-ann" localhost:9292/tickets  # 403  {"code":"forbidden","message":"Forbidden"}
```

```json
{ "security": [{ "StaffKey": ["support"] }] }
```

### Both: A and B

Every scheme with `auto_error: true` must be satisfied. OpenAPI lists them in one requirement:

```ruby
PARTNER = S::APIKeyHeader.new(name: "X-Partner", scheme_name: "Partner")
PARTNER_USER = S::HTTPBearer.new(scheme_name: "PartnerUser")

class PartnerOrdersEndpoint
  include Adornment::API::Endpoint

  Get "/partner/orders"
  Output CallerOut
  Params partner: Security[PARTNER], user: Security[PARTNER_USER]
  def index(partner:, user:)
    found = Accounts.by_token(user.credentials) if Accounts.by_key(partner)
    raise S::NotAuthenticated, PARTNER_USER.challenge unless found

    { caller: found.user }
  end
end
```

```bash
curl -H "X-Partner: key-ann" localhost:9292/partner/orders                                        # 401  WWW-Authenticate: Bearer
curl -H "X-Partner: key-ann" -H "Authorization: Bearer token-bob" localhost:9292/partner/orders   # 200  {"caller":"bob"}
```

```json
{ "security": [{ "Partner": [], "PartnerUser": [] }] }
```

A request has one `Authorization` header, so two schemes that read it (Basic and Bearer, say) can
never both be satisfied. Those are for "either".

### Either: A or B

`auto_error: false` makes a scheme give `nil` instead of a 401, and your code refuses a request that
has neither:

```ruby
SCRIPT = S::APIKeyHeader.new(name: "X-Script-Key", scheme_name: "Script", auto_error: false)
PERSON = S::HTTPBearer.new(scheme_name: "Person", auto_error: false)

class ScriptOrPerson
  include Adornment::API::Deps[]

  attr_reader :name

  Raises S::NotAuthenticated
  Params key: Security[SCRIPT], bearer: Security[PERSON]
  def initialize(key:, bearer:)
    @name = (key && Accounts.by_key(key)) || (bearer && Accounts.by_token(bearer.credentials)&.user)
    raise S::NotAuthenticated, PERSON.challenge unless @name
  end
end

class ExportsEndpoint
  include Adornment::API::Endpoint

  Get "/exports"
  Output CallerOut
  Params caller: Dep[ScriptOrPerson]
  def index(caller:) = { caller: caller.name }
end
```

```bash
curl localhost:9292/exports                                       # 401  WWW-Authenticate: Bearer
curl -H "X-Script-Key: key-ann" localhost:9292/exports            # 200  {"caller":"ann"}
curl -H "Authorization: Bearer token-bob" localhost:9292/exports  # 200  {"caller":"bob"}
```

```json
{ "security": [{ "Script": [] }, { "Person": [] }] }
```

**Keep the `Raises`.** The 401 is sent without it, but only `Raises` tells the document that a
request with neither is refused; without it the document lists `{}`, anonymous access, as an
alternative and no 401.

### Optional

The same `auto_error: false`, when a request without a credential is fine:

```ruby
VISITOR = S::HTTPBearer.new(scheme_name: "Visitor", auto_error: false)

class FeedEndpoint
  include Adornment::API::Endpoint

  Get "/feed"
  Output CallerOut
  Params sent: Security[VISITOR]
  def index(sent:) = { caller: (sent && Accounts.by_token(sent.credentials)&.user) || "a visitor" }
end
```

```bash
curl localhost:9292/feed                                       # 200  {"caller":"a visitor"}
curl -H "Authorization: Bearer token-ann" localhost:9292/feed  # 200  {"caller":"ann"}
```

```json
{ "security": [{}, { "Visitor": [] }] }
```

Where the document cannot be right by itself, write the requirement:
`Operation extra: { security: [{ "Script" => [] }] }`.

### For a whole app, class or operation

`dependencies:` runs a dependency whose value the action does not take. An entry is a class, a
scheme, or `Security.scoped(Class, scopes: [...])`. The app's run first, then the endpoint class's,
then the operation's.

```ruby
class BackOfficeEndpoint
  include Adornment::API::Endpoint[prefix: "/office", dependencies: [S.scoped(ItemsUser, scopes: ["items:read"])]]

  Get "/"
  Output CallerOut
  def index = { caller: "somebody who may read items" }

  Delete "/items"
  Operation dependencies: [S.scoped(ItemsUser, scopes: ["items:write"])]
  Output nil, status: 204
  def clear = nil
end

class OfficeApp < Adornment::API::App[dependencies: [KeyOwner]] # every operation of the app
  mount BackOfficeEndpoint
end
```

```bash
curl -H "Authorization: Bearer token-ann" localhost:9292/office                                   # 401  WWW-Authenticate: APIKey
curl -H "X-Key: key-ann" -H "Authorization: Bearer token-ann" localhost:9292/office               # 200  {"caller":"somebody who may read items"}
curl -X DELETE -H "X-Key: key-ann" -H "Authorization: Bearer token-ann" localhost:9292/office/items  # 403
curl -X DELETE -H "X-Key: key-ann" -H "Authorization: Bearer token-bob" localhost:9292/office/items  # 204
```

```json
{ "security": [{ "Key": [], "Items": ["items:read"] }] }
```

An operation cannot leave out what its app or class requires: put public operations in an endpoint
class of their own, in an app without `dependencies:`. `/docs` and `/openapi.json` stay public.

## Swagger UI

The Authorize button at `/docs` lists every scheme of the document. Three settings of the app are
about signing in:

```ruby
class DocsApp < Adornment::API::App[
  # the OAuth2 client Swagger UI signs in as; the page is public, so no secret here
  swagger_ui_init_oauth: { client_id: "docs", scopes: ["items:read"], use_pkce_with_authorization_code_grant: true },
  # where the provider sends the browser back to; allow this URL at the provider
  swagger_ui_oauth2_redirect_url: "/docs/oauth2-redirect",
  # keep what was typed after a reload, and send cookies to another origin
  swagger_ui_parameters: { persist_authorization: true, with_credentials: true }
]
  mount OrdersEndpoint
end
```

```bash
curl localhost:9292/docs                   # 200
curl localhost:9292/docs/oauth2-redirect   # 200
```

The README lists [every `swagger_ui_init_oauth:` key](../README.md#sign-in-with-google-or-another-provider-from-swagger-ui).

## Tests

Replace the scheme with the credential every request then has, and the check still runs:

```ruby
class SignedInApp < Adornment::API::App
  mount CartEndpoint
  stub KEY, "key-ann"
end
```

```bash
curl localhost:9292/cart  # 200  {"caller":"ann"}
```

Or replace the class that checks it with whoever the caller is. The scheme is not asked either:

```ruby
class AnnsApp < Adornment::API::App
  mount CartEndpoint
  stub KeyOwner, Data.define(:name).new(name: "ann")
end
```

```bash
curl localhost:9292/cart  # 200  {"caller":"ann"}
```

## OpenAPI coverage

The document is OpenAPI 3.1.0. Every field of its
[Security Scheme](https://spec.openapis.org/oas/v3.1.0.html#security-scheme-object),
[OAuth Flows](https://spec.openapis.org/oas/v3.1.0.html#oauth-flows-object),
[OAuth Flow](https://spec.openapis.org/oas/v3.1.0.html#oauth-flow-object) and
[Security Requirement](https://spec.openapis.org/oas/v3.1.0.html#security-requirement-object) objects:

| OpenAPI | Here |
|---|---|
| `type: apiKey`, `in`, `name` | `APIKeyHeader`, `APIKeyQuery`, `APIKeyCookie`; `name:` |
| `type: http`, `scheme` | `HTTPBasic`, `HTTPBearer`, `HTTPDigest`; `HTTPBase.new(scheme:)` |
| `bearerFormat` | `HTTPBearer.new(bearer_format:)` |
| `type: mutualTLS` | `MutualTLS` |
| `type: oauth2`, `flows` | `OAuth2.new(flows:)`, `OAuth2PasswordBearer`, `OAuth2AuthorizationCodeBearer` |
| `implicit`, `password`, `clientCredentials`, `authorizationCode` | `implicit:`, `password:`, `client_credentials:`, `authorization_code:` |
| `authorizationUrl`, `tokenUrl`, `refreshUrl`, `scopes` | `authorization_url:`, `token_url:`, `refresh_url:`, `scopes:` |
| `type: openIdConnect`, `openIdConnectUrl` | `OpenIdConnect.new(open_id_connect_url:)` |
| `description` | `description:` |
| the name in `components.securitySchemes` | `scheme_name:` |
| `x-` fields of a scheme | `extra:` |
| a requirement with several schemes | schemes with `auto_error: true` |
| several requirements, and `{}` | schemes with `auto_error: false` |
| the scopes or roles of a requirement | `Security[Class, scopes:]`, `Security.scoped(Class, scopes:)` |
| `security` of one operation | written from its schemes; `Operation extra: { security: }` replaces it |

Not written:

- `security` at the top of the document: each operation has its own, which says the same.
- `x-` fields inside `flows`.
- What OpenAPI 3.2 adds (the `deviceAuthorization` flow, `oauth2MetadataUrl`, `deprecated`): a 3.1
  document may not hold these.

## Behavior

- **Schemes only extract.** `Adornment::API::Security::*` read credentials from the request,
  answer 401 when they are missing (with `auto_error: true`), and describe themselves in OpenAPI.
  They never verify passwords, signatures or tokens and never touch sessions: verification is
  application code in a dependency class (a "current user" class that checks the token).
- **The token request forms only read too.** `OAuth2PasswordRequestForm` and
  `OAuth2AuthorizationCodeRequestForm` are dependency classes that validate the shape of a token
  request (a 422 when it is broken). Checking the password, the code, the client and the PKCE
  verifier, and issuing the token, is application code.
- **`Security` is both the parameter marker and the namespace** of the schemes, so the name
  resolves the same way in endpoint and dependency classes.
- **One extraction path.** Every scheme is configured by data: a reader (header, query, cookie,
  `Authorization`, the Rack env), a parser (raw value, `scheme credentials`, bearer token, Basic
  Base64), a `WWW-Authenticate` challenge and an OpenAPI entry. Schemes are frozen objects created once, in
  constants.
- **`dependencies:`** at the app (`App[dependencies:]`), the endpoint class (`Endpoint[dependencies:]`)
  and the operation (`Operation dependencies:`) run dependencies whose values the action does not
  take. Entries are classes, schemes or `Security.scoped(Class, scopes: [...])`. They run first,
  in that order, then the action's `Dep`/`Security` parameters.
- **Dependency declarations use `include Adornment::API::Deps[]`.** This enables `Params`
  and `Raises` above `def initialize`. `Raises` declares the constructor's errors for every
  operation that builds it, directly or through other dependencies.
- **Schemes' own 401s are implicitly declared**, like 422s, with the body
  `{"detail": "Not authenticated"}`, for schemes that may refuse a request (`auto_error: true`, and Basic).
- **Swagger UI signs in as the client of `App[swagger_ui_init_oauth:]`**: Swagger UI's `initOAuth`
  settings, by their snake_case names. Only settings Swagger UI has are taken, with values of
  their types, so a misspelt key is an error when the app class is made and not a dialog that
  silently lacks PKCE. The docs page is public: what is set there can be read by anyone.
- **Swagger UI's OAuth2 redirect page** is served at `/docs/oauth2-redirect`, configurable with
  `App[swagger_ui_oauth2_redirect_url:]`, and reserved like `/docs`.

## Design decisions

1. **A scheme's 401 comes before every 422; a dependency's own 422 comes before an error a
   later dependency raises.** Every scheme the operation needs is asked for its credential before
   anything of the request is parsed, so a request without credentials learns nothing about the
   operation's parameters and costs no parsing. Then all dependency parameters are validated (one
   422 with every error), then the dependencies are built, so an invalid parameter is reported
   even when a later dependency's constructor would refuse the request. This keeps one validation
   pass.
2. **Cache key.** A dependency is built once per request, except classes that take
   `SecurityScopes`, themselves or through a dependency they build: those are built once per
   scope set, because their value depends on the scopes. The rule is transitive rather than
   "directly only": otherwise a class whose own dependency takes `SecurityScopes` would be cached
   once and hand every path the first path's scopes (`spec/api/security/parameters_spec.rb`). The
   OpenAPI traversal collects the scopes of every scheme on the way to an operation.
3. **A 401 response is documented** on operations with a scheme that may refuse a request
   (`NotAuthenticated` `{detail: string}` plus `WWW-Authenticate`): everything the app may answer is in the
   document. Schemes that must be sent are one `security` requirement; each with `auto_error: false` is an
   alternative that adds to it, and so is sending none, unless the operation declares a 401 of its own.
4. **One scheme name with two definitions is a build error**, not a silent choice of one.
5. **Scheme objects are built by Ruby at declaration time.** Examples keep them in constants
   so several endpoints can reuse one configured scheme. `Params` receives the resulting
   objects directly; Adornment does not parse source expressions or restrict them to literals
   and constants.
6. **Credentials are frozen `Data`**; `inspect` hides the password and token (`to_h`, pattern
   matching and the readers return them: don't log credentials).
7. **Basic credentials are strict Base64 of UTF-8 text.** A character that is not Base64, wrong
   padding, bytes that are not UTF-8 or a missing `:` is a 401, like any malformed credential.
8. **Keyword names are Ruby's** (`token_url:`, `bearer_format:`, `open_id_connect_url:`, snake_case
   keys in `OAuth2.new(flows:)`); they are emitted in OpenAPI's camelCase.
9. **`json_schema_extra:` takes Symbol keys** (`{ format: "password" }`), because annotation option
   keys must be symbols; they are emitted as strings.
10. **`extra:` takes only `x-` names.** Every other field of a Security Scheme has a keyword, and a
    field OpenAPI does not know makes the document invalid.
11. **`MutualTLS` has no default for `env:`.** Servers and proxies put the certificate in different
    places, and a wrong guess would read as "no certificate", or trust a header anyone can send.

## Status codes and challenges

Every scheme answers 401 with a `WWW-Authenticate` challenge:

| Scheme | Challenge |
|---|---|
| `APIKeyHeader`, `APIKeyQuery`, `APIKeyCookie` | `APIKey` |
| `HTTPBasic` | `Basic realm="<realm>"`, or `Basic` |
| `HTTPBearer`, `OAuth2*`, `OpenIdConnect` | `Bearer` |
| `HTTPDigest` | `Digest` |
| `HTTPBase(scheme:)` | the scheme, title-cased |
| `MutualTLS` | `MutualTLS` |

A credential that is blank, holds a NUL byte or is not UTF-8 text counts as missing, and so does one
under another `Authorization` scheme. Only `OAuth2` and `OpenIdConnect`, which give your code the whole
header, do not compare the scheme.

Malformed Basic credentials (what is not Base64, bytes that are not UTF-8, a NUL byte, no `:`) are a
401 even with `auto_error: false`.
