# Security: behavior and design decisions

For application setup and examples, start with [Security in the API guide](../README.md#security).
This page explains what the built-in schemes do and why they work the way they do. It is a
reference, not a complete authentication system.

## The model

- **Schemes only extract.** `Adornment::API::Security::*` read credentials from the request,
  answer 401 when they are missing (with `auto_error: true`), and describe themselves in OpenAPI.
  They never verify passwords, signatures or tokens and never touch sessions: verification is
  application code in a dependency class (a "current user" class that checks the token).
- **`Security` is both the parameter marker and the namespace** of the schemes, so the name
  resolves the same way in endpoint and dependency classes.
- **One extraction path.** Every scheme is configured by data: a reader (header, query, cookie,
  `Authorization`), a parser (raw value, `scheme credentials`, bearer token, Basic base64), a
  `WWW-Authenticate` challenge and an OpenAPI entry. Schemes are frozen objects created once, in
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
7. **Basic credentials are standard base64**, decoded after removing non-alphabet characters.
   Malformed padding is a 401, like any malformed credential.
8. **Keyword names are Ruby's** (`token_url:`, `bearer_format:`, `open_id_connect_url:`, snake_case
   keys in `OAuth2.new(flows:)`); they are emitted in OpenAPI's camelCase.
9. **`json_schema_extra:` takes Symbol keys** (`{ format: "password" }`), because annotation option
   keys must be symbols; they are emitted as strings.

## Status codes and challenges

Every scheme answers 401 with a `WWW-Authenticate` challenge:

| Scheme | Challenge |
|---|---|
| `APIKeyHeader`, `APIKeyQuery`, `APIKeyCookie` | `APIKey` |
| `HTTPBasic` | `Basic realm="<realm>"`, or `Basic` |
| `HTTPBearer`, `OAuth2*`, `OpenIdConnect` | `Bearer` |
| `HTTPDigest` | `Digest` |
| `HTTPBase(scheme:)` | the scheme, title-cased |

Malformed Basic credentials (what is not Base64, bytes that are not UTF-8, no `:`) are a 401 even with
`auto_error: false`.
