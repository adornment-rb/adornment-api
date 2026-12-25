# adornment-api

Typed HTTP APIs for Rack, declared with
[adornment-core](https://github.com/adornment-rb/adornment-core) annotations.

- Everything is declared above `def` with core annotations: routes, outputs, errors, and one
`Params` mapping that describes every keyword parameter:
`Params id: Path[Integer], items: Dep[ItemRepository]` + `def show(id:, items:)`.
`Query[Integer]` here is the equivalent of Spring's `@RequestParam int`. Ruby signature defaults stay plain Ruby: only the annotation's `default:`
counts for HTTP.
- Parameters can be embedded, grouped into models or sent as files, with adornment-model's types
and coercion rules (its lax mode).
A value parameter is an adornment-model `Field`: its constraints are always enforced and
documented in OpenAPI; validation errors are structured and rendered by the app's error
renderer (422 by default).
- Models are adornment-model classes: `Field` annotations above
readers, validated into frozen instances, dumped and described from one declaration.
dry-validation contracts, dry-schema processors and custom schema adapters can describe outputs too.
`Output JSONAPI[Resource]` answers JSON:API 1.0 documents, `Body[JSONAPI[Resource]]` reads them.
- The registry is closed: `MyApp.new` checks every endpoint (parameters, schemas, statuses, errors,
dependencies) and raises **one** `RegistryError` listing every problem. Then everything is
compiled and frozen; a request runs only compiled objects and never calls adornment-core.
- An OpenAPI 3.1 document is generated from the same declarations, served at `/openapi.json`,
with Swagger UI at `/docs`.
- Dependencies are classes (`Dep[SomeClass]`) whose constructors declare their own parameters.
Authentication uses the built-in security schemes (API keys, HTTP, OAuth2, OpenID Connect, mutual TLS).
Sessions are plain Rack sessions.
- Annotations never wrap your methods: the framework calls them itself.
- CRuby >= 3.3, Rack 2.2 or 3. Runtime dependencies: `adornment-core`, `adornment-model` and `rack`. No source file
is read to build an app (Prism is loaded only by the optional lint).

> Status: 0.1.5. Changes: [CHANGELOG.md](CHANGELOG.md). Architecture: [docs/architecture.md](docs/architecture.md).

## Installation

```ruby
# Gemfile
gem "adornment-api" # pulls in adornment-core, adornment-model and rack
```

```ruby
require "adornment/api"
```

## Quickstart

```ruby
require "adornment/api"

class ItemOut
  include Adornment::Model[]

  Field Integer
  attr_reader :id

  Field String
  attr_reader :name
end

class CreateItemIn
  include Adornment::Model[]

  Field String, min_length: 1
  attr_reader :name
end

class NotFoundError < Adornment::API::HTTPError[status: 404]; end

# A dependency: `Dep[ItemRepository]` builds one per request.
class ItemRepository
  ROWS = { 1 => { id: 1, name: "Lamp" } } # rubocop:disable Style/MutableConstant

  def fetch(id) = ROWS.fetch(id) { raise NotFoundError }

  def create(name:) = (ROWS[ROWS.size + 1] = { id: ROWS.size + 1, name: name })
end

class ItemsRoutes
  include Adornment::API::Endpoint[prefix: "/items"]

  Get "/{id}"
  Output ItemOut
  Raises NotFoundError
  Params id: Path[Integer], items: Dep[ItemRepository]
  def show(id:, items:) = items.fetch(id)

  Post "/"
  Output ItemOut, status: 201, headers: { "Location" => String }
  Params item: Body[CreateItemIn], items: Dep[ItemRepository], response: Response
  def create(item:, items:, response:)
    created = items.create(name: item.name) # item is a CreateItemIn
    response.headers["Location"] = "/items/#{created[:id]}"
    created
  end
end

class ItemsApp < Adornment::API::App[info: { title: "Items", version: "1.0" }]
  mount ItemsRoutes
end


# config.ru
run ItemsApp.new
```

Sent a few requests (`spec/api/readme_spec.rb` sends them), it answers:

```text
GET /items/1 => 200 {"id":1,"name":"Lamp"}
GET /items/abc => 422 {"detail":[{"loc":["path","id"],"msg":"Input should be a valid integer, unable to parse string as an integer","type":"int_parsing"}]}
GET /items/9 => 404 {"code":"not_found","message":"Not Found"}
POST /items {"name":"Desk"} => 201 /items/2 {"id":2,"name":"Desk"}
POST /items {} => 422 {"detail":[{"loc":["body","name"],"msg":"Field required","type":"missing"}]}
operations: show_items__id__get, create_items__post
OpenAPI paths: /items, /items/{id}
```

The example is [`examples/shop`](examples/shop/app.rb), a complete application laid out as a
real project would be. It is a small marketplace with 38 operations: accounts, categories,
items, a JSON:API catalogue, orders, preferences and administration. Requests and responses are
adornment-model classes in `schemas/` (`CreateItemRequest`, `ItemResponse`, ...), beside `domain/`,
`errors/`, `repositories/`, `services/`, `dependencies/` and `routes/`. It is an app of its
own, with a Gemfile on the `adornment-api` gem. It loads its files with rack-unreloader, so in
development a changed file is reloaded on the next request:
`cd examples/shop && bundle install && bundle exec rackup`, then open `/docs`.
Its own suite, [`examples/shop/spec`](examples/shop/spec/spec_helper.rb) (`bundle exec rspec`
there), has a file per endpoint class and sends requests through `config.ru` with rack-test; a
run fails if an operation has no spec.

| Topic | Where in the shop |
|---|---|
| Parameters | items search: a query model, a repeated `?tag=` list under an alias, header and cookie parameters, constraints, every failure in one 422; report form fields; a validation plugin (`validators/no_blank.rb`) |
| Bodies | nested models (orders: lines, addresses); maps of models (profile addresses); a recursive model (category tree); two body parameters (reviews); embedded bodies under an alias (quote); a per-endpoint key casing (`casing: :kebab` on the JSON:API catalogue's documents) |
| Outputs | several statuses for one action (ETag and 304), `AnyOf` of models (users), headers and cookies, `Output nil`, CSV, a redirect, a value that does not fit (500) |
| Errors | domain exceptions mapped with `from` (`errors/`) and an `ExceptionHandler` (`PaymentErrorHandlers`), error fields, headers and `source`; the JSON:API error renderer |
| Security | a session cookie, OAuth2 password flow with scopes, an API key; `Security[..., scopes:]` and `SecurityScopes`; admin- and owner-only operations; a throttled login; signing in at Google from Swagger UI (`POST /auth/google` trades Google's token for the session) |
| Documentation | what `/docs` says beside the declarations: `description:` on models (`Adornment::Model[description:]`), fields, outputs, bodies and errors, `examples:` that make a valid request, a `deprecated:` field (health); Swagger UI's settings |
| App | an app-wide dependency (read-only mode), class-wide `raises:`/`dependencies:` (admin), one endpoint mounted twice (health), custom operationIds, a hidden operation |
| JSON:API | the catalogue: to-one and to-many relationships (category and its parents, seller, reviews and their authors), nested `include`, sparse fieldsets, pagination (`page[number]`, `page[size]`) with declared document meta, declared item meta (its review summary), preloading what is included; request documents to create and replace (`PUT`, 409 on an id mismatch) |
| Testing | the shop's suite: rack-test through `config.ru`, strict mode (`RACK_ENV=test`), a test app with a stubbed payment gateway (`stub`), the JSON:API error renderer (`spec/shop_app_spec.rb`) |

## The adorn command

```bash
gem install adornment-api
adorn new library                        # an app that runs: Gemfile, config.ru, a health check, a spec
cd library && bundle install
bundle exec adorn generate resource book 'title:String, min_length: 1' 'price:Float, gt: 0' 'tags:List[String], default: []'
bundle exec rspec
bundle exec rackup                       # http://localhost:9292/docs
```

`generate resource` writes the models `BookResponse`, `CreateBookRequest` and `UpdateBookRequest`,
`BookNotFoundError`, `BookRepository` (rows in memory: put your storage there), `BooksRoutes` with
its five actions (`routes/books.rb`), and their specs, then mounts the routes in the app class.
`generate model NAME FIELD...` writes one model.

- A field is `name:` and what follows `Field` in a model. One the model refuses is reported, and
  nothing is written.
- A file that is there is never overwritten: the command names it and writes nothing. `--pretend`
  only lists the files. `--plural people` is for a plural that is not regular.
- A resource's spec sends a value for each required field, made from its type and constraints. A
  field with a `pattern:` needs one from you: `'sku:String, pattern: /\A[A-Z]+\z/, examples: ["ABC"]'`.

Two commands read an app, through its `config.ru`. `adorn routes` lists the operations, those hidden
from the document too. `adorn endpoint` says what an endpoint, or one action, takes, answers and
requires, with what its dependencies add. A model is written out as a Hash of its fields, with their
constraints, defaults and descriptions as comments. In [`examples/shop`](examples/shop/app.rb):

```console
$ bundle exec adorn endpoint items#create
POST /items  Shop::ItemsRoutes#create  routes/items.rb:67
  Sell an item
  Security
    APIKeyCookie (items)          apiKey cookie shop.session
    OAuth2PasswordBearer (items)  oauth2
    APIKeyHeader (items)          apiKey header X-API-Key
  Input
    body  application/json  An item to sell.
      {
        name: String,                        # min_length: 1, max_length: 120; Unique in the catalogue, in any case
        price: Float,                        # gt: 0; In USD
        stock: Integer,                      # ge: 0, default: 0; How many there are to sell
        tags: List[String, max_length: 30],  # max_items: 10, default: []
        category_id: Optional[Integer]       # default: nil; The category it is listed in
      }
  Output
    201  application/json  Created (Location)
      {
        id: Integer,
        ...
        image: Optional[{                # null until one is uploaded
          filename: String,
          ...
        }],
        created_at: Time
      }
  Errors
    401  Shop::UnauthorizedError        Not signed in, or the token lacks a scope (WWW-Authenticate)
    404  Shop::NotFoundError            Something the request names does not exist
    ...
  Dependencies
    Shop::ReadOnlyMode
    ...
```

## Lifecycle

| When | What happens | Code |
|---|---|---|
| **Declaration** (class bodies load) | `Get "/x"`, `Output ...`, `Raises ...` and `Params ...` are attached by adornment-core as frozen values. Markers check their options and freeze their defaults where they are written; `Params` checks its own mapping (Body vs Form, wire names) and, when it attaches, the method's signature. Security schemes are frozen objects in constants. | `annotations.rb`, `parameters.rb`, `endpoint.rb`, `security/` |
| **Build** (`MyApp.new`) | Collect routes (one reflection call per routed method); read every action's `Params` by reflection (no source), then the dependency constructors level by level; compile parameters into one representation shared by the runtime and OpenAPI, dependencies into nodes, outputs and errors into response objects; check the app as a whole; build the router and the OpenAPI document; freeze. Any problem: one `RegistryError`. | `compiler.rb`, `compiler/`, `openapi.rb` |
| **Request** (`app.call(env)`) | Route (exact table or trie); ask every security scheme for its credential (401); read and validate parameters (dependencies' first); build dependencies; validate the action's own parameters; call the action; validate and render the declared output; map errors. | `app.rb`, `runtime/` |

Nothing from adornment-core, the compiler or the OpenAPI generator runs during a request (a spec
traces every call to check this). Per-request state lives in a context object owned by the
request, created only when the operation reads more than path values.

## Coming from Spring or Rails

| Concept | Spring | Rails | adornment-api |
|---|---|---|---|
| Route | `@GetMapping`, `@RequestMapping(method=...)` | `get "/items/:id"` in routes.rb | `Get "/items/{id}"`, `Route %i[put patch], "/items/{id}"` above `def` |
| Router prefix | class-level `@RequestMapping` | `namespace` | `include Endpoint[prefix:, tags:, raises:]`, `mount X, at:, tags:` |
| Operation metadata | springdoc `@Operation` | — | `Operation summary:, id:, tags:, deprecated:, hidden:, extra:` |
| Parameters | annotated method parameters | `params` | one `Params name: Marker[...], ...` above `def`, keyword parameters |
| Path parameter | `@PathVariable Long id` | `params[:id]` | `Params id: Path[Integer, ge: 1]` (a bad value is a 422) |
| Query parameters | `@RequestParam` | `params[:q]` | `q: Query[Optional[String], default: nil]`, `ids: Query[List[Integer]]`, `filters: Query[FiltersIn]` |
| Header / cookie | `@RequestHeader`, `@CookieValue` | `request.headers`, `cookies` | `user_agent: Header[String]`, `session: Cookie[String, alias: "session_id"]` |
| JSON body | `@RequestBody @Valid Dto` | strong parameters | `item: Body[ItemIn]`, `Body[ItemIn, embed: true]` |
| Form body / files | `@ModelAttribute`, `MultipartFile` | `params` | `name: Form[String]`, `data: Form[FormIn]`, `file: Upload` (an `UploadFile`) |
| Constraints | Bean Validation | model validations | `Query[Integer, ge: 1]`, enforced and documented (the parameter is an adornment-model `Field`) |
| Validation error | 400 `MethodArgumentNotValidException` | model errors | 422 `{"detail": [...]}`, every input in one pass; `App[error_renderer: :json_api]` for JSON:API error documents |
| Response model | return type + Jackson | `render json:` | `Output ItemOut`, `Output [ItemOut]`, `Output AnyOf[A, B]`, one `Output` per status |
| No body | `ResponseEntity.noContent()` | `head :no_content` | `Output nil, status: 204`, return `nil` |
| File / redirect | `ResponseEntity<Resource>`, `redirect:` | `send_data`, `redirect_to` | `Output File, type: "text/csv"`, `Output Redirect, status: 301` |
| Status code | `@ResponseStatus(CREATED)` | `status: :created` | `Output ItemOut, status: 201`, `response.status = 202` |
| Response headers | `ResponseEntity.header` | `response.headers` | `Output X, headers: { "Location" => String }` + `response.headers` |
| Declared errors | `@ResponseStatus` exceptions, `@ExceptionHandler` | `rescue_from` | `Raises NotFoundError` + `class NotFoundError < HTTPError[status: 404]; end`; domain exceptions mapped with `from` or `ExceptionHandler` |
| Dependency injection | `@Autowired` | — | `Params commons: Dep[Commons]`; `stub Commons, fake` in tests |
| Dependencies without a value | — | `before_action` | `App[dependencies:]`, `Endpoint[dependencies:]`, `Operation dependencies:` |
| Security schemes | Spring Security | Devise | `Security::OAuth2PasswordBearer.new(...)`, `token: Security[OAUTH2]`, `Security[CurrentUser, scopes: [...]]` |
| Session | `HttpSession` | `session` | `Params request: Request`, `request.session` (any Rack session middleware) |
| Authorization | `@PreAuthorize` | Pundit / ActionPolicy | a dependency (`RequireUser`), or a check in the action raising a declared 403 |
| OpenAPI | springdoc | rswag | automatic `/openapi.json`, `/docs` |
| App config | `application.yml` | `config/` | `App[info:, servers:, tag_docs:, openapi_url:, docs_url:, generate_unique_id:, strict:, lint:, validators:, error_handlers:, error_renderer:]` |
| Startup checks | context refresh | eager load | `MyApp.new` raises one `RegistryError` |

## The one pitfall: `Operation()`, not `Operation`

A capitalized name alone is a constant read in Ruby, not a call. An annotation without arguments
and without parentheses declares nothing: in most endpoint classes it raises `NameError` at load
time, and where the constant happens to be in scope the registry reports it through
adornment-core's lint. Write `Operation()`. Annotations with arguments (`Get "/x"`, `Output ItemOut`) are calls
already.

## Endpoints

```ruby
class ItemsRoutes
  include Adornment::API::Endpoint[prefix: "/items", tags: ["Items"], raises: [NotFoundError]]
  ...
end
```

- Casing rule: a capitalized name (`Get`, `Params`, `Raises`, `Field`, `ExceptionHandler`) is an
annotation that attaches to the next method; a lowercase one (`from`, `mount`) belongs to the class.
What is set once is given in brackets: `App[strict: true]`, `HTTPError[status: 404]`.
- `include Adornment::API::Endpoint` enables the method annotations `Get`, `Post`, `Put`,
`Patch`, `Delete`, `Head`, `Options`, `Route`, `Operation`, `Output`, `Raises` and `Params`, and
makes the markers (`Path`, `Query`, `Header`, `Cookie`, `Body`, `Form`, `Upload`, `Request`,
`Response`, `Dep`, `Security`, `SecurityScopes`), the types `Boolean`, `Optional`, `List` and
`Any`, `UploadFile`, `AnyOf` and `Redirect` resolvable in a keyword `class` body.
- `Endpoint[prefix:, tags:, raises:]` configures the whole class (there are no class-level
annotations): `prefix:` is prepended to every route, `tags:` are added to every operation, and
`raises:` lists errors every action may raise besides its own `Raises`. Any other key raises
`ArgumentError`; so do invalid values (`prefix: "items"`, `prefix: "/items/"`).
- One instance per request, built after the parameters are valid. The module defines no methods,
so the instance is a plain object with no framework state; the action reaches the request only
through its injected keywords (`Request`, `Response`, ...). Endpoint classes must not define
`initialize`.
- A method annotation written with brackets (`Get["/x"]`) raises `Adornment::TargetError`, which
shows the call form.

### Routes

```ruby
Get "/{id}"                         # also Post, Put, Patch, Delete, Head, Options
Params id: Path[Integer]
def show(id:) = ...

Route %i[put patch], "/{id}"        # one path, several methods (repeatable)
Params id: Path[Integer], item: Body[ItemIn]
def update(id:, item:) = ...
```

- Route annotations carry only the path; status and metadata live on `Output` and `Operation`.
`Route` methods are some of `%i[get post put patch delete head options]` (checked when declared).
- The full path is the mount's `at:` or the class's `prefix:`, then the route's path. Templates are
untyped: `/offices/{office_id}/services/{id}`. Every `{name}` must be a `Path` parameter of the
action or of one of its dependencies, and the reverse (boot error otherwise). Typed templates
(`{id:Integer}`) are rejected with a pointer to `Path[Integer]`; a parameter must be a whole
segment (`/{id}/export.csv`, not `/{id}.csv`).
- Static segments win over parameters at the same position. Known paths with another verb answer
405 with `Allow`; HEAD falls back to GET. Routes without parameters are served from an
exact-path table.
- A path is matched by its segments, decoded: empty segments are skipped and each segment is
percent-decoded before it is compared, so `//admin/users`, `/admin//users`, `/admin/users/` and
`/%61dmin/users` all reach `Get "/admin/users"`, and `%2F` inside a segment becomes a `/` in the
value of its `Path` parameter (`/files/a%2Fb` gives `"a/b"`; it never splits the segment). A
rule in front of the app that compares the raw path (a proxy's `location /admin`, a middleware's
`start_with?`) does not see these as the same path: protect operations with `dependencies:` or a
security scheme, which run after the route is found, or normalise the path before such a rule.
- One method with several routes gets one operation per method: `items_update_put`,
`items_update_patch`.
- An alias is its own action: route annotations above `alias_method :profile, :show` (or
`alias profile show`) make `profile` a route with `show`'s body and parameters, documented as a
separate operation. An alias without route annotations is a plain method.

### Operation metadata

```ruby
Get "/{id}"
Operation summary: "Show an item", description: "One item by id.", id: "getItem", tags: ["Read"],
          deprecated: false, hidden: false, extra: { "x-rate-limit" => 100 }
Output ItemOut
Params id: Path[Integer]
def show(id:) = ...
```

- One annotation for all the OpenAPI metadata of an operation. `id:` replaces the generated
`operationId` (see `generate_unique_id:` in [The app](#the-app)), and two equal `id:`s are a boot
error (a method with several verbs, `Route %i[put patch]`, gets `<id>_put` and `<id>_patch`); `tags:` are added to the class's and the mount's; `hidden: true` leaves the operation out
of the document (it is still served); `extra:` is merged into the operation object.

### Parameters

One `Params` declaration above the method describes every keyword parameter. Its values are
markers: frozen metadata objects built with brackets.

```ruby
Get "/items/{id}"
Params id: Path[Integer],
       page: Query[Integer, default: 1],
       tags: Query[List[String], alias: "tag", default: []],
       trace: Header[Optional[String], alias: "X-Trace-ID", default: nil]
def show(id:, page:, tags:, trace:) = ...
```

- **At most one** `Params` **per method**, and it must match the signature exactly: every keyword
(also one with a Ruby default) is declared, every declared name is a keyword, and positional,
`*rest`, `**opts` and `&block` parameters are rejected. A mismatch raises
`Adornment::DefinitionError` (cause: `Adornment::API::SignatureError`) at the `def`. A method without parameters needs no `Params`
(`def health = ...`); a method with parameters but no `Params` is a boot error.
- `default:` **in the annotation is the only source of HTTP defaults** and of OpenAPI defaults.
Without it a value is required. The method's own Ruby defaults are never read, evaluated or
documented: they only apply to direct Ruby calls. Defaults in both places are allowed; the
annotation decides HTTP behavior.
  ```ruby
  Params page: Query[Integer, default: 1]
  def index(page: 99) = page   # HTTP omission => 1; Ruby `index` => 99

  Params page: Query[Integer]
  def index(page: 99) = page   # HTTP omission => 422 "page is required"; Ruby `index` => 99
  ```
- After successful validation every declared keyword is passed explicitly; a keyword is never
left out to let a Ruby default apply.
- Defaults are copied and deep-frozen once, when declared (`Ractor.make_shareable(value, copy: true)`), and the same frozen object is passed to every request. A value that cannot be made
shareable (a Proc, a Mutex) is an `ArgumentError` where `Params` is written. To mutate a default,
copy or rebuild it yourself; a shallow `dup` leaves nested objects frozen. Defaults are never
coerced or validated.
- Types are adornment-model's: `Integer`, `Float`, `String`, `Boolean`, `Time`, `Date`, `Any`, `List[T]` (a
list; `List[T, **item_constraints]` constrains each item) and `Optional[T]`. `[T]` is not a type
(a boot error says to write `List[T]`).
- `Optional[T]` is a T or nil: an explicit JSON `null` is accepted and the type is documented as
a null union. A `default: nil` does not change the type: it only says what an absent value
becomes, and is left out of the OpenAPI document for a type that is not `Optional`.
- Bare markers are allowed only when they need no arguments: `Request`, `Response`,
`SecurityScopes` and `Upload` (normalized through the marker's `build`). A bare `Path`, `Query`,
`Header`, `Cookie`, `Body`, `Form`, `Dep` or `Security` is an `ArgumentError`.
- Markers are ordinary Ruby constants, evaluated where `Params` is written. In a keyword `class`
body they resolve through `include Adornment::API::Endpoint` (or `Deps[]`); in a block body
(`Class.new do ... end`) Ruby resolves constants lexically, so write
`Adornment::API::Parameters::Query` there, or wrap the code in a module that includes
`Adornment::API::Parameters`. A class named in `Dep[...]` must exist when `Params` runs.
- `Boolean`, `Optional`, `List` and `Any` are `Adornment::API::Boolean` (and so on), the same
objects as `Adornment::Model::Boolean` (and so on), visible through `Parameters`; nothing is
defined at the top level.

**Path**: a template segment; a scalar type; always required, so `default:` and `alias:` are
rejected (also when the Ruby keyword has a default).

```ruby
Get "/items/{id}"
Params id: Path[Integer]
def show(id:) = ...            # /items/abc is a 422
```

**Query**: lists get every value in wire order (`?tag=a&tag=b`, or Rack's `tag[]=`), scalars the
last one; a query model expands into its fields.

```ruby
Get "/items"
Params q: Query[Optional[String], default: nil],
       ids: Query[List[Integer], default: []],
       page: Query[Integer, alias: "p", default: 1],
       filters: Query[Filters]                    # the model's fields decide requiredness and defaults
def index(q:, ids:, page:, filters:) = ...
```

**Header**: the name is the keyword with `_` → `-` (`user_agent` → `User-Agent`); any other name
is an `alias:`. Lists split on commas.

```ruby
Params user_agent: Header[String],
       trace: Header[Optional[String], alias: "X-Trace-ID", default: nil],
       legacy: Header[String, alias: "legacy_key", default: "-"],
       tags: Header[List[String], default: []],          # "a, b" => ["a", "b"]
       tracing: Header[TraceHeaders]                 # a model: one header per field
def show(user_agent:, trace:, legacy:, tags:, tracing:) = ...
```

**Cookie**: by name or `alias:`; `Cookie[Model]` reads one cookie per field.

```ruby
Params session: Cookie[String, alias: "session_id"], prefs: Cookie[PrefsCookies]
def show(session:, prefs:) = ...
```

**Body**: a single Body parameter receives the whole JSON document; `embed: true` wraps it in a
field named after the parameter (or its `alias:`); several Body parameters are embedded
automatically.

```ruby
Post "/items"
Params item: Body[ItemInput]                                   # {"name": "Book", "price": 20}
def create(item:) = ...

Post "/items"
Params item: Body[ItemInput, embed: true, alias: "payload"]   # {"payload": {"name": "Book", "price": 20}}
def create(item:) = ...

Patch "/items/{id}"
Params id: Path[Integer], item: Body[ItemInput], importance: Body[Integer, default: 0]
def update(id:, item:, importance:) = ...                      # {"item": {...}, "importance": 3}

Post "/preview"
Params item: Body[Optional[ItemInput], default: nil]
def preview(item:) = ...   # no body => nil (the default), "null" => nil (Optional); malformed JSON still fails
```

A single non-embedded Body's default applies to the whole absent body; embedded defaults apply to
absent fields.

**Form** and **Upload**: form fields by name, or a form model; multipart when a file is sent.
Repeated fields and parts are kept in wire order. An uploaded file is an `UploadFile`.

```ruby
Post "/login"
Params username: Form[String], password: Form[String], remember: Form[Boolean, default: false]
def login(username:, password:, remember:) = ...

Post "/attachments"
Params file: Upload,
       thumbnail: Upload[UploadFile, default: nil],
       attachments: Upload[List[UploadFile], alias: "documents", default: []],
       caption: Form[String, default: ""]
def attach(file:, thumbnail:, attachments:, caption:) = ...
# file.filename, file.content_type, file.size, file.headers, file.io, file.read(n), file.rewind
```

- Repeated unbracketed part names (`documents`, `documents`) are the canonical list form and are
documented as `documents`. Bracketed names (`documents[]`) are still read for list parameters,
as aliases of the plain name; no other bracket syntax is interpreted (`a[b]` is a name of its
own).
- A single upload accepts only `default: nil`, a list only `default: nil` or `default: []`;
default files are not allowed.
- Multipart bodies are parsed by Rack's own multipart parser, with its limits
(`Rack::Utils.multipart_file_limit`, `multipart_total_part_limit`, the parser's size limits);
exceeding one is a 422 `form_invalid`. The parser's tempfiles are closed and unlinked when the
response body is closed, at once when the action raises, and when parsing fails half way. Read
an upload inside the action; do not return its `io` as the response body.
- A NUL byte is refused wherever a request carries text outside JSON: in a path value and a header
value (422 `null_byte` at the parameter), in the query string, the `Cookie` header and a form
body, the names of uploaded files included (422 `query_invalid`, `cookie_invalid`,
`form_invalid`). It ends a C string, so what reads the value after the framework (a file name,
a database driver) could see less of it than was validated. JSON text says what it holds: a
`\u0000` in a JSON String reaches the model, whose constraints decide.
- A number of more than 10 000 digits in a JSON body is a 422 `json_invalid` before the body is
parsed: reading one takes time that grows with the square of its length (a megabyte of digits
costs what two thousand megabytes of text do). The same digits inside a JSON String are text.
- The framework sets no limit on the size of a body: it reads what the server hands it. Set that
limit in the server or the proxy in front of it.

**Request** and **Response**: the request, and a response whose status, headers and cookies are
merged into the final response while the action returns its normal value. They are injected as
keywords; endpoints have no `request` or `response` methods.

```ruby
Params request: Request, response: Response
def show(request:, response:)
  response.headers["X-Seen"] = request.path
  response.set_cookie("theme", "dark")
  { id: 1 }
end
```

**Dep** and **Security**: dependency classes and security schemes, see
[Dependencies](#dependencies) and [Security](#security).

`Path`, `Query`, `Header`, `Cookie`, `Body` and `Form` are adornment-model Fields
(`Adornment::API::Parameter < Adornment::Model::Field`): the type, `default:` and the constraints
are exactly what `Field` takes, checked by adornment-model where the marker is written
(`Adornment::Model::DefinitionError`, naming that line), and `Params` holds these built Fields.
The constraints are the model's: `gt:`/`ge:`/`lt:`/`le:`/`in:` (Integer, Float),
`min_length:`/`max_length:`/`pattern:`/`in:` (String; `pattern:` a Regexp), `min_items:`/
`max_items:` (the size of a list; `List[String, max_length: 20]` constrains each item). A literal
default must fit the type (`default: nil` needs `Optional[T]`; a model's default is an instance of
it); `default: -> { ... }` is a factory, called for each request that omits the value. It is made
Ractor-shareable, so write it in a class or module body (the endpoint's) and let it capture no
mutable local variables.

The other options: `alias:`, `title:`, `description:`, `examples:`, `deprecated:`,
`include_in_schema:`, `json_schema_extra:` (documentation), and `embed:` (Body). Problems with these
are `ArgumentError`s where the marker is written.

Scalars are `String`, `Integer`, `Float`, `Boolean`, `Time`, `Date` and `Any` (every value, unchecked).
`Time` and `Date` are Ruby's own classes; their text is ISO 8601 unless `format:` names others
(`Header[Optional[Time], alias: "If-Modified-Since", format: :httpdate, default: nil]`,
`Query[Date, format: "%d/%m/%Y"]`; see adornment-model's README, "Times and dates").

#### Coercion

Values are validated by adornment-model (an `Adornment::Model::TypeAdapter` of the parameter's own
Field), so parameters and model fields share one implementation of each type: the same coercions,
constraints, error types and messages. They are adornment-model's lax rules, for text
sources and JSON bodies alike:

| Type | Accepts |
|---|---|
| Integer | an Integer; text matching `/\A[+-]?[0-9]+\z/`; a finite Float without a fraction |
| Float | a number; text matching `/\A[+-]?(?:[0-9]+(?:\.[0-9]*)?\|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\z/` with a finite value |
| Boolean | `true`/`false`, the Integers 1 and 0; text `true`, `1`, `on`, `yes`, `t`, `y` / `false`, `0`, `off`, `no`, `f`, `n`, case-insensitively |
| String | a String (or a Symbol); numbers, booleans and null are never stringified |
| Time | ISO 8601 text (`2026-10-25T10:00:00+09:00`; no offset is UTC), or the field's `format:` (`:httpdate`, `:rfc2822`, `:unix`, a strptime pattern); never a rolled-over date (`2026-02-30` is `datetime_parsing`) |
| Date | `2026-10-25`, or the field's `format:` (`"%d/%m/%Y"`) |

Text is validated before it is converted: whitespace, underscores (`1_000`), hexadecimal (`0x1A`)
and `NaN` are `*_parsing` errors; a number too large to be finite (`1e999`) is `finite_number`.
Error types and messages are adornment-model's (`int_parsing`, "Input should be a valid integer, unable
to parse string as an integer"). Each element of a list is coerced on its own. An absent value,
an empty string (`?q=`, also `?q`) and an explicit JSON `null` are three different things.

#### Validation ownership

adornment-api owns extraction, structural errors and dispatch; adornment-model validates values.
**A parameter's constraints are its Field's: always enforced, with adornment-model's checks and
messages, and documented in OpenAPI from the same Field.** Model validation (including the
extra-field policy) belongs to the model's schema adapter.

```ruby
Params term: Query[String, alias: "q", title: "Search term", description: "Text used to match item names",
                           examples: ["ruby"], min_length: 2, max_length: 80],
       tags: Query[List[String, max_length: 20], max_items: 10, default: []], # 10 tags at most, 20 characters each
       code: Query[String, pattern: /\A[a-z]+\z/, default: "abc"]          # documented as "^[a-z]+$"
def search(term:, tags:, code:) = ...
```

- A validation plugin (`App[validators: [...]]`) adds checks of its own: it responds to
`compile(parameter)` (an `Adornment::API::Validation::ParameterInfo`: name, kind, wire name,
type, `nilable`, options, owner) once per value parameter when the app is built, and returns nil
or a callable that gets each coerced value and returns nil or `Adornment::API::Schema::Issue`s.
Plugins run after the Field's own checks. Defaults are never validated.
- Parameter types are adornment-model's: a third-party schema adapter (dry-rb, a registered one)
describes outputs and error bodies, not parameters.
- Flattened Query/Form/Cookie models get their declared fields plus every other name of the source
that no other parameter reads, so their adapter can apply its extra-field policy: a model
declared `Adornment::Model[extra: :forbid]` reports them (`extra_forbidden`); the default,
`extra: :ignore`, drops them.

#### Validation errors

Missing and invalid values from every source come back together, as one response. Errors are kept
structured (`Adornment::API::ErrorDetail`: `type`, `loc`, `msg`, `input`, `ctx`) until the app's
error formatter renders them. The default formatter answers 422:

```json
{"detail": [
  {"loc": ["path", "id"], "msg": "Input should be a valid integer", "type": "int_parsing"},
  {"loc": ["query", "limit"], "msg": "Field required", "type": "missing"},
  {"loc": ["body", "name"], "msg": "Field required", "type": "missing"}
]}
```

- `loc` starts with the source (`path`, `query`, `header`, `cookie`, `body`; form fields and files
are under `body`). Types: `missing`, `int_parsing`, `float_parsing`, `bool_parsing`,
`string_type`, `list_type`, `model_attributes_type`, `value_error` (a non-file for `Upload`),
`json_invalid`, `media_type`, `query_invalid`, `form_invalid`, plus whatever plugins and model
adapters report (`ctx` is rendered when present).
- `App[error_renderer: :json_api]` (or a renderer object, see [Errors](#errors)) changes the
rendering. An action or a dependency can raise
`Adornment::API::RequestValidationError.new(details: [ErrorDetail...])` to answer the same way (it
never needs `Raises`).
- Every security scheme the operation needs is asked for its credential first: a request without
one is a 401 whatever else is wrong with it, and nothing of it has been parsed. Then the
dependencies' parameters are validated, then the dependencies are built, then the action's own
parameters (path ones included).
- Boot errors, all listed together: parameters without `Params`; template names that don't match
the `Path` declarations; types a source cannot read, those of a flattened model's fields included;
whole-model defaults for flattened models;
`Body` combined with `Form`/`Upload` anywhere in the operation (its dependencies included); one
wire name read twice from a source across the operation (headers compared by their Rack env key,
flattened model fields included; a dependency reached several times counts once; path
placeholders may be read by the action and its dependencies alike).
- Inside endpoint and dependency classes, `File` is Ruby's `::File`. Rack stores an upload in a
`Tempfile`: `file.io.is_a?(File)` is false (as for any `Tempfile`), but
`File.size(file.io.path)` and `file.io.read` work.
- `Request`, `Response` and `Security` are markers there, so they shadow app constants with the
same names. Write `::Request` to reach yours.

### Models (adornment-model)

```ruby
class Dimensions
  include Adornment::Model[extra: :forbid]

  Field Integer, gt: 0
  attr_reader :w

  Field Integer, gt: 0
  attr_reader :h
end

class ItemIn
  include Adornment::Model[extra: :forbid]

  Field String, min_length: 1
  attr_reader :name                 # "Lamp"

  Field Float, gt: 0
  attr_reader :price                # 12.5, or "12.5" (lax mode)

  Field List[String], default: []
  attr_reader :tags                 # an Array of Strings, optional

  Field Dimensions
  attr_reader :size                 # a nested object

  Field Optional[String], default: nil
  attr_reader :note                 # may be null, and may be missing
end

Params item: Body[ItemIn]
def create(item:) = Items.create!(name: item.name, price: item.price) # item is an ItemIn
```

- A body, and a query, header, cookie or form model, is validated with the class's own
configuration (`mode: :lax` by default: the [coercion rules](#coercion) above, for text and
JSON alike; `mode: :strict` takes exact types). The action receives the frozen instance.
JSON has only text for a `Time`, a `Date` and a `Map`'s key, so a strict class reads that text in a JSON body.
Models are read with String keys: a class declared `keys: :symbol` is a boot error.
- The fields of a query, header, cookie or form model are what its source can carry: scalars, lists of scalars
(not in a cookie) and, in a query, a model or a `Map` (`?size[w]=2`). A `mode: :strict` model and the members
of an `AnyOf` convert nothing, so there text is only a `String`: a strict `Integer`, `Boolean` or `Date` cannot
be sent. A field of another type is a boot error, also when it is optional or inside a query's model; other
objects, and lists of them, go in a `Body`.
- An `Any` field of an output holds what the action returned, so the writer has the last word. It
writes plain data, numbers, Symbols, Times and Dates (ISO 8601), a model instance (as its own
Hash, in the response's casing) and an object of a class with a `to_json` of its own. A Float
that is not finite, a String that is not UTF-8 text, and an object it could only write as its
`to_s` (`#<Order:0x000...>`, a Set, a Struct, a file) are a 500 that names the operation.
- An `Any` in a request takes every value but those: a number that is not finite (JSON reads `1e400` as infinity) and
text that is not UTF-8 are the 422 they are for a typed value (`finite_number`, `string_unicode`), located at the first
one. In a JSON body with an `Any` this holds for keys that no model declares, too. A file sent to an `Any` of a form is
refused as by a `String` (`string_type`): files are an `Upload`.
- Field constraints are enforced, and every error comes back in one 422 with its path
(`["body", "size", "w"]`), its error type and message, and its `ctx`. Unknown keys are
dropped (`extra: :ignore`, the default) or are `extra_forbidden` errors (`extra: :forbid`).
- Responses are written by `Adornment::Model::JSONOutput`: `JSON.generate`, with Times and Dates as
ISO 8601 (`2026-10-25T10:00:00Z`, `2026-10-25`), error bodies included.
- Outputs: the action may return an instance (dumped as it is, not validated twice), a Hash
(String or Symbol keys) or an application object (a Struct, a Data, a record: only the declared
fields' readers are called, nested models, lists and maps alike; a list may be any `to_ary`
object). It is validated with the class, then dumped (`to_h`). See the
adornment-model README for fields, types, defaults, validators
and errors.
- OpenAPI components are the models' JSON Schemas (`Adornment::Model::JSONSchema`), nested models
included. A model used both as a request and a response model whose two schemas differ (a
field with a default is required in output), in itself or in a model it nests, is documented
twice, `<Name>Input` and `<Name>Output`; otherwise once, `<Name>`.

### dry-rb (optional)

`Dry::Validation::Contract`s (class or instance) and `Dry::Schema` processors can describe
outputs. Parameters and error bodies are adornment-model classes only.

```ruby
require "adornment/api/dry"   # needs the dry-schema and dry-validation gems

class ItemContract < Dry::Validation::Contract
  json do
    required(:name).filled(:string, max_size?: 120)
    required(:price).filled(:float, gt?: 0)
  end
  rule(:name) { key.failure("must not start with a digit") if value.match?(/\A\d/) }
end

Get "/items/{id}"
Output ItemContract
Params id: Path[Integer]
def show(id:) = ITEMS.fetch(id)
```

- The return value is validated with the contract (keys it does not declare are dropped); a value
that fails it, its rules included, is a 500 (`ResponseValidationError`).
- JSON Schema comes from dry-schema's `json_schema` extension. Contract rules cannot be expressed,
so their properties get "Also validated by contract rules.". Predicates the extension cannot
convert (e.g. `excluded_from?`) are dropped with a boot warning. If the extension crashes (e.g. on
`size?: 2..4`), the schema is documented as a plain object. Ruby regex anchors are translated to
ECMA.
- `require "adornment/api"` loads no dry-rb code, and the gem does not depend on it.

### Output

`Output schema, status: 200, headers: {}, type: nil, selection: false, casing: nil, description: nil`, repeatable, one per status. The first
`Output` gives the default status; `response.status = 202` picks another declared one.

| Declaration | The action returns |
|---|---|
| `Output ItemOut` | a model instance, a Hash or an application object (read through its readers), as JSON |
| `Output [ItemOut]` | an Array of them |
| `Output AnyOf[CatOut, DogOut]` | an instance of one of them (rendered as that model; for a subclass of several, the closest), or a Hash or object one of them accepts (the first that does renders it) |
| `Output nil, status: 204` | `nil` (anything else is a 500); no body |
| `Output File, type: "text/csv"` | a String, an IO such as a `File` (the server closes it), a list of Strings or another Rack body; a Hash, a list of anything else or a Range is a 500 |
| `Output Redirect, status: 301` | the target URL, sent as `Location` (the status must be 3xx) |
| `Output JSONAPI[ArticleOut]` | the primary data of a JSON:API document (see [JSON:API outputs](#jsonapi-outputs)) |
| `Output ItemOut, status: 201, headers: { "Location" => String }` | and sets the declared headers on `response` |

```ruby
Post "/jobs"
Output JobOut, status: 201
Output nil, status: 202
Params job: Body[JobIn], response: Response
def start(job:, response:)
  return Jobs.run!(job) if job.now

  response.status = 202
  Jobs.enqueue(job)
  nil
end
```

- A value that fails its schema is answered with **500** (`ResponseValidationError` in the log),
never 422.
- `description:` is what the document says of the response, instead of "OK" or "Created":
`Output ItemOut, description: "The item, with its current price"`. Markdown, as every description.
- `response.status = code` accepts only statuses declared with `Output`.
- Declared headers are required; `Integer` and `Float` values are stringified. Other headers set on
`response` are logged as undeclared, and raise `UndeclaredHeaderError` in strict mode.
`response.set_cookie`/`delete_cookie` are never "undeclared".
- Boot errors: two `Output`s with one status, a status outside 100..599, `type:` on anything but
`File`, a media type without `/`, `Redirect` without a 3xx status, `AnyOf` with fewer than two
schemas or with a keyword, schemas without an adapter. `Output 200 => A` raises when declared (one `Output` per status).

### Key casing

Ruby names are snake_case; a JSON API may want camelCase. `casing:` sets the key casing of JSON bodies,
responses, JSON:API documents and error bodies. The models keep
their Ruby names: the casing belongs to the place they are put on the wire.

```ruby
class ShopApp < Adornment::API::App[casing: :camel] # every JSON body and response
end

Output ProfileOut, casing: :kebab        # this response only
Params profile: Body[ProfileIn, casing: :declared] # this body as declared
Params filters: Query[OfficeFilters, casing: :kebab] # ?office-name=...: query models only when asked
```

| `casing:` | `created_at`, map key `home_office` |
|---|---|
| `:declared` (default) | as declared: `created_at`, `home_office` |
| `:snake` | `created_at`, `home_office` |
| `:camel` | `createdAt`, `homeOffice` |
| `:pascal` | `CreatedAt`, `HomeOffice` |
| `:kebab` | `created-at`, `home-office` |

- Model fields are renamed both ways; a field with its own `key:` keeps it. Under a casing, a
request that sends a renamed field by its Ruby name (`created_at` under `:camel`) sends an
undeclared key: a 422 under `extra: :forbid`, else ignored.
- Map keys (`Map[String, AddressIn]`) are written in the casing and read back into snake_case:
`{"homeOffice": ...}` arrives as `{"home_office" => ...}`. Two keys that are one in Ruby are a
422 (`duplicate_key`, at `[..., "home_office", "[key]"]`), or a 500 in a response. Integer keys
and values inside `Any` are kept (a model instance inside `Any` is written in the casing).
- Embedded body keys (`Body[...]` parameters that share the body) follow the casing unless they
have an `alias:`.
- Validation errors, and the `source` of an error the action raises, locate the input as it was
sent (`["body", "addresses", "homeOffice", "zip"]`).
- JSON:API documents name attributes, relationships, `include` paths and `fields[TYPE]` members in
the casing. Error bodies write the error's own fields in it (`{"code", "message", "retryAfter"}`;
the members the renderer defines keep their names).
- OpenAPI documents the casing: renamed properties and `required`, and for map keys a
`propertyNames` pattern (or a renamed `enum` for `Key[String, in: [...]]`). A model written in
several casings gets one component per casing, suffixed but for the app's (`AddressCamel`).
Swagger UI's example still shows its own placeholder keys (`additionalProp1`).
- Words split at `_`, `-` and case changes, and digits stay with the word before them, so
`line_1` and `line1` are both `line1` in camelCase: two fields a casing names alike are a
definition problem. Map keys that are data (SKUs, e-mail addresses) should not be renamed: write
that body with `casing: :declared`.
- Query, header, cookie and form names do not follow `App[casing:]` (they have `alias:`); a query
model takes its own `Query[Model, casing:]`.
- adornment-model compiles each casing used (`Adornment::Model::Casing`) when the app is built: a
cased body is read and written by generated code, as fast as a declared one. A class whose engine
compiles no casings cannot be served in one: that is a definition problem.

### JSON:API outputs

```ruby
Get "/articles/{id}"
Output JSONAPI[ArticleResponse], selection: true
Params id: Path[Integer], request: Request
def show(id:, request:)
  selection = Adornment::API::JSONAPI.selection(request) # include/fields, to preload what is included
  ArticleRepository.find_with_relationships(id, include: selection&.include)
end

Get "/articles"
Output JSONAPI[[ArticleResponse], meta: PageMeta] # PageMeta: a Model class (page, total)
def index = Adornment::API::JSONAPI::Response.new(data: ArticleRepository.page(1), meta: { page: 1, total: ArticleRepository.count },
                                                  include: ["author"])
```

- `ArticleResponse` is a resource model: a Model class that includes
`Adornment::API::JSONAPI::Resource[type: "articles"]` (`id:` names the id field, `:id` by
default, an Integer or a String). It describes the resource: a field whose type is a resource
class (`PersonResponse`, `Optional[PersonResponse]`, `List[CommentResponse]`, or
`Optional[List[...]]`) is a relationship; every other field but the id is an attribute.
  ```ruby
  class ArticleResponse
    include Adornment::Model[]
    include Adornment::API::JSONAPI::Resource[type: "articles"]

    Field Integer
    attr_reader :id

    Field String
    attr_reader :title

    Field Optional[PersonResponse]                      # to-one; nil is empty linkage
    attr_reader :author

    Field Optional[List[CommentResponse]], default: nil # to-many; nil: not loaded
    attr_reader :comments
  end
  ```

  `JSONAPI[...]` declares its JSON representation, the document envelope and its media type;
  `JSONAPI[[ArticleResponse]]` answers a collection, one document. `[JSONAPI[...]]` is a boot error
  (a document is not nested). `AnyOf[JSONAPI[A], JSONAPI[B]]` answers whichever document fits the data;
  mixing documents with other schemas is a boot error. Without the wrapper,
  `Output ArticleResponse` is an ordinary JSON output of the same model. The action returns the
  primary data (instances, Hashes, application objects, nil) or a `JSONAPI::Response` with
  document and resource meta, and default include paths and fieldsets. Documents carry no
  `links` yet: none is written or documented, and a request document's are ignored.
- Meta is declared with a Model class: `JSONAPI[[ArticleResponse], meta: PageMeta]` for the
document's, `Resource[type: "articles", meta: ArticleMeta]` for every resource of the type,
primary or included (`JSONAPI::Response.new(resource_meta: { "articles" => -> (article) { ... } })`
supplies it). Declared meta is required and documented with its fields, which are validated
and written in the document's casing (`per_page` is `per-page` in kebab-case); other keys of a
Hash are written as given (JSON values), for what varies by request. Meta that is not
declared is not documented, and returning it is a server error: there is no `"meta": {}` in
the documentation. Relationships carry no meta; a request document's is ignored.
- Responses are `application/vnd.api+json`. As JSON:API 1.0 requires, a request whose
`Content-Type` is that media type with parameters gets 415, and one whose `Accept` lists it only
with parameters gets 406 (`q` weights do not count as parameters). OpenAPI documents both on every
operation with a JSON:API `Output`: the 415 answers the header, also where no body is read. An operation
that only reads a JSON:API `Body` answers the 415 alone.
- `selection: true` stays on `Output`: it enables request handling, not a representation. It reads `include` and `fields[TYPE]` from the query string, validates them against
the resource's relationship graph before the action runs (400 Bad Request with the standard error body
when they do not fit), and documents both parameters and the 400 in OpenAPI. One `include` path
follows at most 64 relationships, and `include` lists at most 256 paths: more is that 400.
Without it, no query parameter is consumed. `selection: true` without `JSONAPI[...]` is a boot error.
- Related resources are validated with their owner, so an included resource always has its
data. A to-many relationship holding nil was not loaded: its linkage is omitted, and including
it is a server error (500), like one resource reached with two different representations, or
any output that does not fit.
- OpenAPI documents the content with `<Name>Document` / `<Name>CollectionDocument` components and a
`<Name>Resource` per reachable resource. The resource has the model's `description:`, and its id, its
attributes and its relationships have the `title:`, `description:` and `deprecated:` of their fields.

### JSON:API request documents

```ruby
class ArticleInput
  include Adornment::Model[]
  include Adornment::API::JSONAPI::Resource[type: "articles"]

  Field Optional[String], default: nil
  attr_reader :id

  Field String
  attr_reader :page_title                # "page-title" in an App[casing: :kebab]

  Field List[TagInput], default: Unset   # Unset when the document has no "tags"
  attr_reader :tags
end

Post "/articles"
Output JSONAPI[ArticleResponse], status: 201
Params article: Body[JSONAPI[ArticleInput]]
def create(article:) = ArticleRepository.create(article.to_h)
```

- The action gets an `ArticleInput`: its id from `data.id`, its attributes from `data.attributes`, and each
relationship from the resource it links to in `included` (only its id when it is not included).
- Errors name the place in the document: `["body", "data", "attributes", "page-title"]`.
- `Resource[type:, id_attribute: true]` also reads the id from the attributes, and writes it there.
- `JSONAPI[ArticleInput, lenient: true]` accepts any `data.type`, and gives a to-many relationship every
included resource of its type, linked or not.
- `included` holds a resource once: a second one with the type and id of an earlier one is a 422
(`duplicate_resource`, at `["body", "included", 3]`, once for a resource however often it is
repeated); a lenient document reads the first. A
resource identifier without an id finds no included resource: an included resource without an
id has no name to be found by.
- A request document holds one resource: `Body[JSONAPI[[ArticleInput]]]` raises.
- A resource is read once for every chain of relationships that leads to it, so resources that all
link to each other are read many times over. A document is read into at most 10 000 resources,
and 4 more for each one it includes; one that needs more is a 422 (`too_many_resources`). A chain
of included resources deeper than the class's `max_depth` is the model's `depth_exceeded`.
- `App[json_api_negotiation: false]` turns off the 415 and 406 of the media type rules, for clients that send
`application/vnd.api+json; charset=utf-8`.
- OpenAPI documents the body with a `<Name>RequestDocument` component.

### Errors

An error is an `HTTPError` subclass, which is also an adornment-model class: its fields
(`Field(...)` above `attr_reader`) are validated when it is built and rendered with it.
[docs/errors.md](docs/errors.md) is a runnable guide: declare, raise, handle and render errors, and write a format of your own.

```ruby
class NameTakenError < Adornment::API::HTTPError[status: 409, code: "name_taken", title: "Name taken"]
  Field String
  attr_reader :value            # what happened: the name that is taken

  def detail = "#{value} is taken"   # default: the title
end

class RateLimitedError < Adornment::API::HTTPError[status: 429, headers: { "Retry-After" => Integer }]; end

Raises [NameTakenError, RateLimitedError]
Params item: Body[ItemIn]
def create(item:)
  raise NameTakenError.new(value: item.name).at(:item, :name)   # where: the input it is about
  raise RateLimitedError.new.with_headers("Retry-After" => 30)
  raise RateLimitedError, "slow down"                           # the detail
end
```

- The brackets take `status:`, `headers:` (name => value type), `code:` (default: the class name
without "Error", snake_case), `title:` (default: the status's reason phrase, "Conflict") and
`description:` (when it is answered, for its response in the document). `code` and `description` belong to
one class; the others are inherited, and a subclass may set them again:
`class GoneError < NotFoundError[status: 410]; end`.
- When several errors of an action share a status and one is described, the document lists them all:
"`sold_out`: Fewer items left than ordered", and the title of one without a description.
- Fields are inherited and extended. `new` takes the fields only (unknown keys are errors);
`.at(*path)`, `.with_detail` and `.with_headers` set the rest. Instances are not frozen (a frozen
exception gets no backtrace) and compare by identity, like exceptions.
- Fields carry what happened (`value`); `.at(...)` says where (an input path), so no field names
the input. The body is `{"code": "name_taken", "message": "Lamp is taken", "value": "Lamp"}`:
code, the detail as `message`, then the fields (the default renderer shows no source). Declared headers are checked when the error is answered; a
missing or undeclared one is a 500.
- Field names that are error members or `Exception` methods (`source`, `detail`, `headers`,
`meta`, `status`, `code`, `title`, `id`, `links`, `message`, `cause`, `backtrace`, ...) and two
declared errors with one `code` are build problems. A field with a `key:` is written under it
(`Field String, key: "itemNumber"`), which may not be `code` or `message`.
- `raise NameTakenError.new(value: "Lamp"), "text"` answers with the text as the detail, like
`with_detail`; a class that defines `detail` keeps its own.
- An error with a status that never has a body (204, 304) is sent and documented without one.
- `Raises NotFoundError` declares one error, `Raises [NameTakenError, RateLimitedError]` several.
`Endpoint[raises: [...]]` declares errors for every action of the class, with its own `Raises`.
- An `HTTPError` missing from `Raises` is answered all the same, with a warning in `rack.errors` in
strict mode. So is a subclass of a declared error: it has its own status and code, and the document
lists only the classes `Raises` names.
- Implicit responses: 422 for operations with any parameter or body (their dependencies'
included), 401 for protected endpoints, 500 always. Any other exception is a 500 (re-raised in
strict mode).

**Overriding a setting.** The brackets define `status`, `headers`, `code` and `title` as methods of
the class, so a class may define one itself, with `super` for the value it replaces, and its
subclasses inherit it:

```ruby
class ShopError < Adornment::API::HTTPError[status: 400]
  def self.code = "shop.#{super}"
end

class SoldOut < ShopError[status: 409]; end     # 409, "shop.sold_out"
```

What such a method returns is checked when the app is built. One error may have its own too (`def
code`, `def title`, like `detail` above): the document, which gives the class's, then says text. An
error with its own `def status` is answered with it, and strict mode warns when that is not the
status the document lists.

**Domain exceptions** stay plain Ruby; the API maps them at the boundary, with `from` on the error
class (no code) or, when the mapping needs logic or the request, with `ExceptionHandler`:

```ruby
class OutOfStock < Adornment::API::HTTPError[status: 409]
  Field String
  attr_reader :sku

  from Orders::OutOfStock                       # OutOfStock.new(sku: e.sku)
  from(Orders::Backordered) { |e| { sku: e.sku, source: [:order, :sku], detail: "back in #{e.days} days" } }
end

class AppErrorHandlers
  include Adornment::API::ErrorHandlers

  ExceptionHandler Payments::Declined, [CardDeclined, PaymentUnavailable]
  def declined(exc, request)                    # or (exc)
    exc.retryable? ? PaymentUnavailable.new : CardDeclined.new
  end
end

Raises [OutOfStock, Payments::Declined]         # a mapped exception: every error it may return

class ShopApp < Adornment::API::App[error_handlers: [AppErrorHandlers]]   # handlers are listed per app
  mount OrdersRoutes
end
```

- An app uses the `from` mappings of the error classes it declares (in a `Raises`, in
`Endpoint[raises:]`, above a dependency's `initialize`, or as a handler's return type) and of
the built-in errors, as they are when it is built, and the handlers of the classes in its
`error_handlers:` (each built once with `new`; a listed class without an `ExceptionHandler` is a
build problem); an exception is answered by the mapping of its nearest ancestor. An error class
the app never names maps nothing for it: the exception is a 500, and the log line names the
mapping. `Raises Orders::OutOfStock`, the exception itself, declares the error that maps it. One
exception mapped twice by the app's errors, a block-less `from` whose exception lacks a field's reader, and a
`Raises` entry that is neither an error nor mapped are build problems; a handler's types and
parameters are checked where it is written.
- A handler must return one of its declared types, or raise it: anything else is a 500 (strict mode raises
`UndeclaredError`). A mapping that fails is a 500 (strict mode raises). The original exception
is kept on the error (`__api_origin`) and logged with a server error it is answered with.

**Renderers**: `App[error_renderer: :default]` is the format above; `:json_api` answers with
JSON:API error documents (`application/vnd.api+json`):

```json
{ "errors": [{ "status": "409", "code": "name_taken", "title": "Name taken", "detail": "Lamp is taken",
               "source": { "pointer": "/name" }, "meta": { "value": "Lamp" } }] }
```

- One error object per error, one per failed input for a validation error (`meta`: its `type`,
`input`, `ctx`). `detail` is left out when it only repeats the title. `meta.input` repeats a
rejected input only when it is a String (the first 200 characters), a number or a boolean: not an
object or a list, nothing for a missing field, and a file as `"<file>"`.
- `source` comes from `.at(...)` (or a `from` block's `source:`): a path in the action's terms
(`[:item, :name]`: the `item:` parameter, then field names and indexes), shown only by
`:json_api`. It is shown only when
it points at an input: a `pointer` into the JSON body (only to a value the request has; under
the parameter's key for an embedded body), a query `parameter` or a `header`, wire names
(aliases) applied. Path parameters and cookies have no JSON:API source.

**Your own format** is a subclass of `Adornment::API::ErrorRenderer` with two methods: what one
error answers with, and the JSON Schema of that answer.

```ruby
class ApiErrors < Adornment::API::ErrorRenderer
  INVALID = { type: "object", properties: { field: { type: "string" }, message: { type: "string" } },
              required: %w[field message] }.freeze

  # What one error answers with.
  def body(error, _context)
    out = { error: error.code, message: error.detail, data: fields(error) }
    out[:invalid] = error.details.map { |each| { field: each.loc.join("."), message: each.msg } } if invalid?(error.class)
    out
  end

  # The JSON Schema of that answer, for one error class.
  def schema(error_class, fields)
    properties = { error: { const: error_class.code }, message: { type: "string" }, data: fields || { type: "object" } }
    properties[:invalid] = { type: "array", items: INVALID } if invalid?(error_class)
    { type: "object", properties: properties, required: %w[error message data] }
  end

  private

  def invalid?(error_class) = error_class <= Adornment::API::RequestValidationError
end

class ApiApp < Adornment::API::App[error_renderer: ApiErrors.new]
  mount ItemsRoutes
end
```

With it, the quickstart answers:

```text
GET /items/abc => 422 {"error":"validation_failed","message":"path.id: Input should be a valid integer, unable to parse string as an integer","data":{},"invalid":[{"field":"path.id","message":"Input should be a valid integer, unable to parse string as an integer"}]}
GET /items/9 => 404 {"error":"not_found","message":"Not Found","data":{}}
POST /items {} => 422 {"error":"validation_failed","message":"body.name: Field required","data":{},"invalid":[{"field":"body.name","message":"Field required"}]}
components: Error_internal_server_error, Error_not_found, Error_validation_failed
```

- `body(error, context)` is the whole body, as plain data. An error gives its `status`, `code`,
`title` and `detail`; `fields(error)` gives its own fields, in the app's casing; a validation
error has `details` instead (`loc`, `msg`, `type`, `ctx`, `input`). Build it as a Hash, not as a
model made from the error: an error repeats what a request sent, which a model may refuse.
- `schema(error_class, fields)` is the JSON Schema of that body for one error class: a Hash, its
names Symbols or Strings. `fields` is the schema of the class's own fields (nil when it has
none). A model class stands for a reference to that model's schema, anywhere in the Hash or
alone (`def schema(*) = ApiError`: one model describes every error); it is documented with
the names it declares, whatever the `casing` of the app, since the body is yours to write.
- The class does the rest: the status and the checked headers, the JSON text (a byte that is not
text or a number that is not finite never breaks it), the 500 answered when rendering fails
(the format's body for a plain 500, written when the renderer is built), a component per error
class (`Error_<code>`) and `anyOf` for the errors of one status. That `schema` describes what
`body` writes is the format's to keep: a test can validate the answers against the document.
- A format may also give its `content_type`, ask for the context of an error
(`needs_context?(error)`: where its inputs are in the request; no request pays for one it does
not read) and describe what its body has around the error (`envelope(error)`). `:default` and
`:json_api` are such subclasses (`Adornment::API::Runtime::Renderers`).
- Any object that answers `render(error, headers, context)`, `needs_context?(error)`,
`content_type`, `fallback` (a 500 built without the error), `openapi_ref(error_class, components)`
and `openapi_body(refs)` is a renderer too.

## Dependencies

A dependency is a class: `Dep[SomeClass]` is `SomeClass.new(**resolved)`. Its constructor takes no arguments, or declares its own parameters with
`Params`, exactly like an action: `include Adornment::API::Deps[]` marks the class as one that
takes injected parameters and enables `Params` and `Raises` above its `def initialize`, and
[`Around()`](#around-the-request-around). A bare
`include Adornment::API::Deps` raises; `Deps[]` takes no options.

```ruby
class Pagination
  include Adornment::API::Deps[]

  attr_reader :page, :size

  Params page: Query[Integer, default: 1, ge: 1], size: Query[Integer, default: 20, le: 100]
  def initialize(page:, size:)
    @page, @size = page, size
  end
end

class CurrentUser
  include Adornment::API::Deps[]

  attr_reader :user

  Params request: Request, users: Dep[UserRepository]
  def initialize(request:, users:)
    @user = users.find(request.session["user_id"])
  end
end

class NotesRoutes
  include Adornment::API::Endpoint

  Get "/notes"
  Output [NoteOut]
  Params pages: Dep[Pagination], current: Dep[CurrentUser], fresh: Dep[Clock, cache: false]
  def index(pages:, current:, fresh:) = ...
end
```

- Dependencies are request-scoped: one instance per request, shared by the action and every
dependency that asks for it; `cache: false` builds a fresh one for that
reference. Application scope, singletons and lifetime annotations are out of scope: shared state
lives in your own objects (a connection pool constant, ...).
- A constructor without parameters needs no `Params` (an inherited `Object#initialize` included).
A constructor with parameters needs `Params`, even when every Ruby keyword has a default; those
defaults are ignored: every declared keyword is passed, from the request or the annotation's
`default:`.
- A dependency's parameters are validated with the action's (one 422) and documented on every
operation that uses it: `?page=` and `?size=` above appear on `GET /notes`.
- `SomeClass.new(...)` called directly is plain Ruby (its own defaults apply), so dependencies stay
plain classes.
- `Raises` above a dependency's `def initialize` declares what its constructor raises. Every
operation that builds it, directly or through another dependency, may raise it (see
[Security](#security)).
- `dependencies:` on the app, the endpoint class or `Operation` builds dependencies whose values
the action does not take (see [Security](#dependencies-without-a-value-dependencies)).
- Tests replace a class in an app subclass; its constructor is
neither read nor called:
  ```ruby
  app = Class.new(ShopApp) { stub UserRepository, FakeUsers.new }.new   # unstub UserRepository
  ```
- Boot errors name the full path: `NotesRoutes#index -> CurrentUser -> UserRepository#initialize: its keyword parameters url: have no Params declaration`, and
`dependency cycle: NotesRoutes#index -> A -> B -> A` (a cycle needs a forward declaration to be
written at all: `Dep[B]` is evaluated where `Params` is written). Also: stubs nothing uses,
`Raises` in a dependency class above a method that is neither `initialize` nor its `Around()` one, and the operation-wide checks of
[Parameters](#validation-errors). `Dep[:symbol]` and `Dep[SomeModule]` are `ArgumentError`s
where they are written.

### Around the request: `Around()`

`Around()` above a method of a dependency class runs the rest of the request inside the method's `yield`:
what depends on it is built there, the action runs there, and the response is written there. The method
returns before the response is sent. A transaction commits or rolls back this way, and a connection goes
back to its pool:

```ruby
class Transaction
  include Adornment::API::Deps[]

  Around()
  def run = DB.transaction { yield }
end

class Cache
  include Adornment::API::Deps[]

  attr_reader :redis

  Around()
  def checkout
    REDIS_POOL.with do |redis|
      @redis = redis
      yield
    end
  end
end

class OrdersRoutes
  include Adornment::API::Endpoint[dependencies: [Transaction]] # around every action of the class

  Post "/orders"
  Output OrderOut, status: 201
  Raises SoldOut
  Params order: Body[OrderIn], cache: Dep[Cache]
  def create(order:, cache:) = ... # `raise SoldOut` rolls back and answers 409
end
```

- `Dep[Cache]` passes the instance, so keep in it what the others need. The method takes no parameters:
the constructor declares them. A class has one `Around()` method. A subclass that overrides it writes `Around()`
above its own too; without it, the app does not start.
- Every error raised inside comes out of the `yield`: a declared one, an unexpected one, an output that does
not fit its schema, and the 422 of the action's own parameters, which are read once the dependencies are
built. A 401 for a missing credential and an error in a dependency's parameters come before: nothing is built
or opened then.
- What the method raises itself is the answer. A commit that fails is a 500, or the error that
[maps it](#errors). `Raises` above the method documents it on every operation that uses the class.
- Several open in the order they are declared (`dependencies:`, then `Params`), each after the dependencies it
takes, and close in reverse. One instance is shared in a request; `cache: false` opens one of its own.
- The method yields once and lets the errors through. One that does not yield, yields again, or rescues an error
and raises none is a 500 with a line in the log (strict mode raises). A `raise Sequel::Rollback` or
`ActiveRecord::Rollback` in an action ends so, because the transaction block rescues it: raise a declared error.
- The response is ready when the `yield` returns: a header, a cookie or a status that the method sets on an injected
`Response` after it is a `FrozenError`, so a 500. Set them before.
- A streamed body (`Output File` with an Enumerator) is sent after the method returned: open what it reads in the
stream itself.
- A stub of the class opens nothing.

## Security

The built-in schemes cover API keys, HTTP Basic, Bearer and Digest, OAuth2, OpenID Connect and
mutual TLS. [docs/security.md](docs/security.md) has a runnable example of each. The scheme classes only **extract** credentials from
the request. They answer 401 when the credentials are missing and describe themselves in OpenAPI.
Verifying a password, a signature or a token is your code, in a dependency class.

### First steps: `OAuth2PasswordBearer`

```ruby
S = Adornment::API::Security
OAUTH2 = S::OAuth2PasswordBearer.new(token_url: "/token")    # once, in a constant

class ItemsRoutes
  include Adornment::API::Endpoint

  Get "/items"
  Output [ItemOut]
  Params token: Security[OAUTH2]
  def index(token:) = ...                   # the bearer token, a String
end
```

- Without `Authorization: Bearer ...` the request gets a 401: `{"detail": "Not authenticated"}` with `WWW-Authenticate: Bearer`.
- The document gets an `OAuth2PasswordBearer` security scheme, so Swagger UI at `/docs` shows the
Authorize button. Its password flow posts to `token_url`.
- `Dep[OAUTH2]` is the same as `Security[OAUTH2]`.

### Get the current user

Verification lives in a dependency class (here `CurrentUser`). `Raises` above its
`def initialize` declares the error it raises for every operation that uses it:

```ruby
class Unauthorized < Adornment::API::HTTPError[status: 401, headers: { "WWW-Authenticate" => String }]; end

class CurrentUser
  include Adornment::API::Deps[]

  attr_reader :user

  Raises Unauthorized
  Params token: Security[OAUTH2], users: Dep[UserRepository]
  def initialize(token:, users:)
    @user = users.find_by_token(token) or
      raise Unauthorized.new.with_detail("Invalid authentication credentials").with_headers("WWW-Authenticate" => "Bearer")
  end
end

Get "/users/me"
Output UserOut
Params current: Dep[CurrentUser]
def me(current:) = current.user.to_h
```

### Simple OAuth2 with password

`Security::OAuth2PasswordRequestForm` is a dependency class whose constructor reads the token
request form (`username`, `password`, `scope` split into `scopes`, `grant_type`, `client_id`,
`client_secret`).
`OAuth2PasswordRequestFormStrict` also requires `grant_type=password`.

```ruby
class TokenRoutes
  include Adornment::API::Endpoint

  Post "/token"
  Output TokenOut
  Raises Unauthorized
  Params form: Dep[Security::OAuth2PasswordRequestForm], users: Dep[UserRepository]
  def token(form:, users:)
    user = users.authenticate(form.username, form.password) or
      raise Unauthorized.new.with_detail("Incorrect username or password").with_headers("WWW-Authenticate" => "Bearer")
    { access_token: user.token, token_type: "bearer" }
  end
end
```

### OAuth2 with JWT and scopes

Signing tokens is app code. This uses the `jwt` gem, which is not a dependency of adornment-api,
and a password hash (`bcrypt`, say) in `UserRepository`. Scopes:
`Security[CurrentUser, scopes: [...]]` requires them, and `SecurityScopes` receives every scope
required on the way to it.

The framework declares and documents scopes; it cannot read a token, so it checks none. A
dependency that takes `SecurityScopes` must compare them with what the token grants, as
`CurrentUser` does below. Scopes that will reach no `SecurityScopes` are refused when the app is
built: `Security[OAUTH2, scopes: ["me"]]` on a scheme, or on a class when neither it nor a
dependency it builds takes `SecurityScopes`.

```ruby
require "jwt"

SECRET = ENV.fetch("JWT_SECRET")
OAUTH2 = S::OAuth2PasswordBearer.new(token_url: "/token", scopes: { "me" => "Read your profile", "items" => "Read items" })

class CurrentUser
  include Adornment::API::Deps[]

  attr_reader :user

  Raises Unauthorized
  Params token: Security[OAUTH2], security_scopes: SecurityScopes, users: Dep[UserRepository]
  def initialize(token:, security_scopes:, users:)
    challenge = security_scopes.scopes.empty? ? "Bearer" : %(Bearer scope="#{security_scopes.scope_str}")
    denied = -> { raise Unauthorized.new.with_detail("Could not validate credentials").with_headers("WWW-Authenticate" => challenge) }
    payload, = JWT.decode(token, SECRET, true, algorithm: "HS256")
    granted = payload.fetch("scopes", [])
    denied.call unless (security_scopes.scopes - granted).empty?
    @user = users.find(payload["sub"]) || denied.call
  rescue JWT::DecodeError
    denied.call
  end
end

class TokenRoutes
  include Adornment::API::Endpoint

  Post "/token"
  Output TokenOut
  Raises Unauthorized
  Params form: Dep[S::OAuth2PasswordRequestForm], users: Dep[UserRepository]
  def token(form:, users:)
    user = users.authenticate(form.username, form.password) or raise Unauthorized.new.with_headers("WWW-Authenticate" => "Bearer")
    payload = { sub: user.id.to_s, scopes: form.scopes, exp: Time.now.to_i + 1800 }
    { access_token: JWT.encode(payload, SECRET, "HS256"), token_type: "bearer" }
  end
end

class UsersRoutes
  include Adornment::API::Endpoint[prefix: "/users"]

  Get "/me"
  Output UserOut
  Params current: Security[CurrentUser, scopes: ["me"]]
  def me(current:) = current.user.to_h

  Get "/me/items"
  Output [ItemOut]
  Params current: Security[CurrentUser, scopes: %w[me items]]
  def my_items(current:) = current.user.items.map(&:to_h)
end
```

A class that takes `SecurityScopes`, itself or through its dependencies, is built once per set
of required scopes in a request. Every other dependency is built once per request. The document
lists the scopes each operation requires:
`"security": [{"OAuth2PasswordBearer": ["me", "items"]}]`.

### Sign in with Google (or another provider) from Swagger UI

When Google, GitHub or your company's identity provider signs people in, your API issues no
tokens: it names the provider's pages in a scheme, and verifies the token the provider issued.
`swagger_ui_init_oauth:` tells Swagger UI which OAuth2 client to sign in as, so the Authorize
button at `/docs` sends you to the provider and the requests you try afterwards carry its token.

```ruby
GOOGLE = S::OAuth2AuthorizationCodeBearer.new(
  authorization_url: "https://accounts.google.com/o/oauth2/v2/auth",
  token_url: "https://oauth2.googleapis.com/token",
  scopes: { "openid" => "Know who you are", "https://www.googleapis.com/auth/userinfo.email" => "See your email address" },
  scheme_name: "Google"
)

class GoogleUser
  include Adornment::API::Deps[]

  attr_reader :id, :email

  Raises Unauthorized
  Params token: Security[GOOGLE], security_scopes: SecurityScopes, tokens: Dep[GoogleTokens]
  def initialize(token:, security_scopes:, tokens:)
    info = tokens.info(token) # asks Google: POST https://oauth2.googleapis.com/tokeninfo
    # `aud` is the client the token was issued to: a token for another app is valid at Google too.
    denied = !info || info["aud"] != CLIENT_ID || !(security_scopes.scopes - info["scope"].to_s.split).empty?
    raise Unauthorized.new.with_detail("Not a Google token for this app").with_headers("WWW-Authenticate" => "Bearer") if denied

    @id = info.fetch("sub")
    @email = info["email"]
  end
end

class App < Adornment::API::App[
  swagger_ui_init_oauth: { client_id: CLIENT_ID, scopes: ["openid", "https://www.googleapis.com/auth/userinfo.email"],
                           use_pkce_with_authorization_code_grant: true }
]
  mount MeRoutes # Params user: Security[GoogleUser, scopes: ["openid", "https://www.googleapis.com/auth/userinfo.email"]]
end
```

- At the provider, allow the docs page's own redirect URI:
  `http://localhost:9292/docs/oauth2-redirect` (`swagger_ui_oauth2_redirect_url:`).
- The shop example signs in at Google (`GOOGLE_CLIENT_ID=... bundle exec rackup` in
  `examples/shop`; [`dependencies/schemes.rb`](examples/shop/dependencies/schemes.rb) has the
  steps to register it there). It then trades Google's token for its own session:
  `POST /auth/google` verifies the token and sets the session cookie, so the shop's roles and
  scopes apply to everything after it and Google's token is no credential for any other operation
  ([`dependencies/google_account.rb`](examples/shop/dependencies/google_account.rb)).
- `swagger_ui_init_oauth:` takes Swagger UI's `initOAuth` settings in snake_case: `client_id:`,
  `scopes:` (the ones ticked when the dialog opens), `use_pkce_with_authorization_code_grant:`,
  `additional_query_string_params:` (`{ access_type: "offline" }`), `app_name:`, `realm:`,
  `scope_separator:`, `use_basic_authentication_with_access_code_grant:` and `client_secret:`.
  Another key or a value of another type is an `ArgumentError`.
- Swagger UI has one client for the whole dialog: `client_id:` is filled in under every OAuth2
  scheme, the app's own password flow included (which works as before).
- The docs page is public, so everything in `swagger_ui_init_oauth:` is too. A client ID is meant
  to be. A `client_secret:` there is for a local sandbox only: otherwise type it into the
  Authorize dialog (Google asks a web client for it, also with PKCE).
- The scheme only reads the bearer token. Checking who it was issued to, what it grants and that
  it has not expired is the dependency's, as above. Scopes are compared by the names the provider
  reports for a token: Google reports `email` as `https://www.googleapis.com/auth/userinfo.email`.
- `S::OpenIdConnect.new(open_id_connect_url: "https://accounts.google.com/.well-known/openid-configuration")`
  documents every flow the provider's discovery document lists instead of one.

### OAuth2 authorization code exchange

This is the other side: for an API that is itself the authorization server and issues the tokens.


`Security::OAuth2AuthorizationCodeRequestForm` reads the token request of the authorization code
grant, where a client exchanges the code it was redirected back with for a token (RFC 6749,
section 4.1.3). It takes `grant_type` (required, `authorization_code`) and `code`, and the optional
`redirect_uri`, `client_id`, `client_secret` and PKCE `code_verifier` (43 to 128 unreserved
characters, RFC 7636). A request that breaks these is a 422, like any form.

The form only reads the request. The endpoint checks the code: that it is known, unused and
issued to this client for this `redirect_uri`, and that the verifier matches the challenge stored
with it.

```ruby
class InvalidGrant < Adornment::API::HTTPError[status: 400]; end

class TokenRoutes
  include Adornment::API::Endpoint

  Post "/token"
  Output TokenOut
  Raises InvalidGrant
  Params form: Dep[Security::OAuth2AuthorizationCodeRequestForm], codes: Dep[CodeStore]
  def token(form:, codes:)
    grant = codes.take(form.code) # removes it: a code is exchanged once
    raise InvalidGrant unless grant && grant.client_id == form.client_id && grant.redirect_uri == form.redirect_uri
    raise InvalidGrant unless form.code_verifier && grant.challenge?(form.code_verifier)

    { access_token: grant.issue_token, token_type: "bearer" }
  end
end

# S256: the challenge is the URL-safe Base64 of the verifier's SHA-256, without padding.
def challenge?(verifier)
  digest = [Digest::SHA256.digest(verifier)].pack("m0").tr("+/", "-_").delete("=")
  Rack::Utils.secure_compare(digest, code_challenge)
end
```

- A confidential client may send its id and secret in `Authorization: Basic` instead of the form:
  add `client: Security[CLIENT]` with `CLIENT = S::HTTPBasic.new(auto_error: false)` and use
  whichever was sent.
- `inspect` shows `client_id` and `redirect_uri` only. The readers return the code, the secret
  and the verifier: don't log them.
- `S::OAuth2AuthorizationCodeBearer` (below) is the other half: it reads the token this endpoint
  issued from later requests and documents the flow.

### Every scheme

Every scheme takes `scheme_name:` (its `securitySchemes` key; default: the class name),
`description:`, `auto_error:` (default `true`; `false` gives `nil` instead of a 401) and `extra:` (the
scheme's own `x-` fields in OpenAPI: `extra: { "x-gateway" => { "id" => 1 } }`).

```ruby
S::APIKeyHeader.new(name: "X-API-Key")            # => "the-key"             WWW-Authenticate: APIKey
S::APIKeyQuery.new(name: "api_key")               # => "the-key"             APIKey
S::APIKeyCookie.new(name: "session")              # => "the-cookie"          APIKey
S::HTTPBasic.new(realm: "shop")                   # => HTTPBasicCredentials(username, password)   Basic realm="shop"
S::HTTPBearer.new(bearer_format: "JWT")           # => HTTPAuthorizationCredentials(scheme, credentials)   Bearer
S::HTTPDigest.new                                 # => HTTPAuthorizationCredentials (no digest math)        Digest
S::HTTPBase.new(scheme: "custom")                 # => HTTPAuthorizationCredentials, of that scheme          Custom
S::OAuth2PasswordBearer.new(token_url: "/token", scopes: {}, refresh_url: nil)      # => the bearer token
S::OAuth2AuthorizationCodeBearer.new(authorization_url: "/authorize", token_url: "/token")  # => the bearer token
S::OAuth2.new(flows: { client_credentials: { token_url: "/token", scopes: { "admin" => "Admin" } } })  # => the Authorization header
S::OpenIdConnect.new(open_id_connect_url: "https://id.example.com/.well-known/openid-configuration")  # => the Authorization header
S::MutualTLS.new(env: "puma.peercert")            # => the client certificate, from the Rack env             MutualTLS
```

```ruby
BASIC = S::HTTPBasic.new(realm: "admin")

Get "/admin"
Output StatsOut
Params credentials: Security[BASIC], admins: Dep[AdminRepository]
def stats(credentials:, admins:) =
  admins.verify!(credentials.username, credentials.password).stats   # compare in constant time
```

- A missing credential, a blank one (`X-Key: " "`, `Authorization: Bearer` with no token), or a
wrong scheme (`Basic` sent to a bearer scheme), is a 401 with the scheme's challenge, or `nil`
with `auto_error: false`. `OAuth2` and `OpenIdConnect` give the whole header and do not compare the
scheme: your code does.
- Basic credentials are UTF-8 text (`üser:pässword`). Malformed ones (what is not Base64, no `:`,
bytes that are not UTF-8) are a 401 even with `auto_error: false`.
- A challenge is one line: a `realm:` with a line break is an `ArgumentError` when the scheme is
made.
- These 401s never need `Raises`, strict mode included. Operations with a scheme that may refuse
a request document a 401 `NotAuthenticated` response: any scheme but one with `auto_error: false`,
and Basic always (malformed credentials).
- `HTTPBasicCredentials` and `HTTPAuthorizationCredentials` hide the password and token in
`inspect`, but `to_h`, `deconstruct_keys` (pattern matching) and the readers return them. Don't
log credentials.
- Tests replace a scheme like a dependency class: `stub OAUTH2, "test-token"`.

### Either A or B: `auto_error: false`

```ruby
KEY = S::APIKeyHeader.new(name: "X-API-Key", auto_error: false)
BEARER = S::HTTPBearer.new(auto_error: false)

class Caller
  include Adornment::API::Deps[]

  attr_reader :id

  Raises Unauthorized
  Params key: Security[KEY], bearer: Security[BEARER], keys: Dep[KeyStore], tokens: Dep[TokenStore]
  def initialize(key:, bearer:, keys:, tokens:)
    @id = (key && keys.owner(key)) || (bearer && tokens.owner(bearer.credentials)) or
      raise Unauthorized.new.with_headers("WWW-Authenticate" => "Bearer")
  end
end
```

OpenAPI lists the schemes that must be sent as one `security` requirement (all of them), and each scheme
with `auto_error: false` as an alternative that adds to it: here the key, or the token. A request without
any is an alternative too (`{}`), unless the operation declares a 401 of its own, as this one does: the
document cannot tell why the 401 is raised, and takes it for the missing credential. Where that is wrong,
write the requirement yourself: `Operation extra: { security: [{}, { "HTTPBearer" => [] }] }`.

### Dependencies without a value (`dependencies:`)

Dependencies whose values the action does not take: classes, schemes or
`Security.scoped(Class, scopes: [...])`, at three levels. They run before the action, in this order: the app's, the endpoint class's, the
operation's, then the action's own `Dep`/`Security` parameters. Their values are discarded, but
they can raise, their parameters are validated, and they appear in the document.

```ruby
class ShopApp < Adornment::API::App[dependencies: [RateLimit]]                    # every operation
  mount AdminRoutes
end

class AdminRoutes
  include Adornment::API::Endpoint[prefix: "/admin", dependencies: [S.scoped(CurrentUser, scopes: ["admin"])]]

  Delete "/cache"
  Operation dependencies: [AuditLog]                                                # this operation
  Output nil, status: 204
  def clear_cache = nil
end
```

### Public routes and optional authentication

`dependencies:` on the app or the endpoint class run for **every** operation that inherits them.
For public routes, use a separate endpoint class without the auth dependency (or ask for the user
only in the actions that need it, as the shop example does with `current: Dep[RequireUser]`):

```ruby
class ItemsRoutes                         # signed-in users only
  include Adornment::API::Endpoint[prefix: "/items", dependencies: [CurrentUser]]
  ...
end

class PublicItemsRoutes                   # no auth dependency: anyone
  include Adornment::API::Endpoint[prefix: "/items"]

  Get "/{id}/permalink"
  Output Redirect, status: 301
  Params id: Path[Integer]
  def permalink(id:) = "/items/#{id}"
end
```

For routes that work with and without a user, make the scheme optional with `auto_error: false`
and let the dependency return `nil`:

```ruby
OPTIONAL_OAUTH2 = S::OAuth2PasswordBearer.new(token_url: "/token", auto_error: false)

class MaybeUser
  include Adornment::API::Deps[]

  attr_reader :user   # nil for anonymous visitors

  Params token: Security[OPTIONAL_OAUTH2], users: Dep[UserRepository]
  def initialize(token:, users:)
    @user = token && users.find_by_token(token)
  end
end

Get "/feed"
Output [PostOut]
Params viewer: Dep[MaybeUser], posts: Dep[PostRepository]
def feed(viewer:, posts:) = posts.feed_for(viewer.user).map(&:to_h)
```

### Order and errors

1. Every security scheme the operation needs is asked for its credential, in the order the

   schemes are declared, also those a dependency takes. A request without a credential is a 401
    whatever else is wrong with it: no parameter has been validated, no body parsed and no
    dependency built.
2. The dependencies' parameters are validated (one 422 with every error), path parameters

   declared by a dependency included.
3. Then dependencies are built. An error a dependency raises wins over the action's own 422.
4. Then the action's own parameters (path ones included) and the action.

A dependency's 422 comes before an error a later dependency raises in its constructor: every
parameter is validated first.
[docs/security.md](docs/security.md) explains this and the other design decisions.

## Sessions

adornment-api has no session code: an action reaches the session through `Params request: Request`
and `request.session`, which is plain `Rack::Request#session`. Configure the middleware in
`config.ru`:

```ruby
# Rack 3: gem "rack-session", ">= 2.1.2"
require "rack/session/cookie"
use Rack::Session::Cookie, key: "app.session", same_site: :lax, httponly: true,
                           secrets: ENV.fetch("SESSION_SECRET"),   # 64 random bytes
                           serialize_json: true
run ShopApp.new
```

```ruby
# Rack 2: Rack::Session::Cookie is built in
require "rack/session/cookie"
use Rack::Session::Cookie, key: "app.session", same_site: :lax, httponly: true,
                           secret: ENV.fetch("SESSION_SECRET"),
                           coder: Rack::Session::Cookie::Base64::JSON.new
run ShopApp.new
```

```ruby
Post "/login"
Output UserResponse
Raises InvalidCredentialsError
Params credentials: Body[LoginRequest], request: Request, users: Dep[UserRepository]
def login(credentials:, request:, users:)
  user = users.authenticate(credentials.email, credentials.password) or raise InvalidCredentialsError
  request.session.options[:renew] = true     # a new session id on sign-in (session fixation)
  request.session["user_id"] = user.id
  user
end

Post "/logout"
Output nil, status: 204
Params request: Request
def logout(request:)
  request.session.clear                      # not options[:drop]: with a cookie store it writes no
  request.session.options[:renew] = true     # cookie, and the browser stays signed in
  nil
end
```

Without a session middleware, Rack returns an empty Hash and writes are silently lost (Starlette
raises instead). To document the session cookie, name it as a scheme in the dependency that reads
the session. The shop example accepts a session or a bearer token, so browsers and API clients
use the same operations, and both appear in OpenAPI:

```ruby
SESSION = Adornment::API::Security::APIKeyCookie.new(name: "app.session", auto_error: false)
BEARER = Adornment::API::Security::OAuth2PasswordBearer.new(token_url: "/auth/token", auto_error: false)

class CurrentUser
  include Adornment::API::Deps[]

  attr_reader :user   # nil for anonymous visitors

  Params request: Request, users: Dep[UserRepository], _session: Security[SESSION], token: Security[BEARER]
  def initialize(request:, users:, _session:, token:)
    @user = token ? users.find_by_token(token) : users.find(request.session["user_id"])
  end
end
```

## Authorization

adornment-api authenticates (schemes and dependencies, see [Security](#security)); deciding what
a user may do is application code: a dependency that raises, or a check in the
action. From the shop example:

```ruby
class RequireUser                       # 401 unless signed in
  include Adornment::API::Deps[]

  attr_reader :user

  Raises UnauthorizedError
  Params current: Dep[CurrentUser]
  def initialize(current:)
    @user = current.user or raise UnauthorizedError.new.with_headers("WWW-Authenticate" => "Bearer")
  end
end

class RequireAdmin                      # and 403 unless an admin
  include Adornment::API::Deps[]

  Raises ForbiddenError
  Params current: Dep[RequireUser]
  def initialize(current:)
    raise ForbiddenError, "Admins only" unless current.user.admin?
  end
end

Patch "/{id}"
Output ItemResponse
Raises [NotFoundError, ForbiddenError, ConflictError]
Params id: Path[Integer, ge: 1], changes: Body[UpdateItemRequest], items: Dep[ItemRepository], current: Dep[RequireUser]
def update(id:, changes:, items:, current:)
  item = items.find!(id)
  raise ForbiddenError unless current.user.may_edit?(item)     # 403 unless yours (or you are an admin)
  items.update(item, changes.changes)
end
```

Policy libraries (ActionPolicy, Pundit) will come back as plugins; the core has no reference to
them.

## The app

```ruby
class ShopApp < Adornment::API::App[
  info: { title: "Shop API", version: "1.0.0", description: "The shop" }, # default: class name, "0.1.0"
  servers: [{ url: "https://api.example.com", description: "production" }],
  tag_docs: { "Items" => "The catalogue", "Auth" => "Signing in and out" },
  openapi_url: "/openapi.json",            # nil: no document (and no docs)
  docs_url: "/docs",                       # nil: no Swagger UI
  strict: ENV["RACK_ENV"] == "test",       # raise on violations instead of logging them (the default)
  lint: ENV["RACK_ENV"] == "test",         # adornment-core's bare-constant lint (parses sources); default: strict
  generate_unique_id: ->(route) { "#{route.tags.first}-#{route.name}" }, # default: method + path + verb
  swagger_ui_oauth2_redirect_url: "/docs/oauth2-redirect", # nil: no OAuth2 redirect page
  swagger_ui_init_oauth: { client_id: "docs-client" }, # the OAuth2 client Swagger UI signs in as (default: none)
  swagger_ui_parameters: { persist_authorization: true, doc_expansion: "none" }, # Swagger UI's own settings (default: none)
  dependencies: [RateLimit],               # built before every action
  validators: [NoBlank],                   # validation plugins (checks of their own, after the Fields')
  error_handlers: [AppErrorHandlers],      # ExceptionHandler classes the app uses (default: none)
  error_renderer: :json_api                # error responses as JSON:API error documents (default: :default)
]
  mount ItemsRoutes
  mount AdminRoutes, at: "/admin", tags: ["Admin"]
end

run ShopApp.new
```

- `App[...]` is the only place for configuration; any other key raises `ArgumentError`, and so do
invalid values. Subclasses inherit the configuration, mounts and stubs, and `ShopApp[strict: true]`
derives a class with some keys changed (handy in tests).
- `mount *endpoints, at: nil, tags: []`: `at:` replaces the classes' `prefix:` and `tags:` are added
to theirs; nothing else is overridable. Mounting one class twice under two paths is fine: the
generated `operationId`s include the path.
- `generate_unique_id:` makes the `operationId` of every route without `Operation id:`. It is called with an `Adornment::API::RouteInfo` (`endpoint`,
`name`, `verb`, `path`, `tags`) and must return a non-empty String. The default,
`Adornment::API.generate_unique_id`, is method name + full path + HTTP method, with
non-word characters replaced by `_` (`ItemsRoutes#show` on `GET /items/{id}` →
`show_items__id__get`). It also names `Body_<operationId>` components.
- `/openapi.json`, `/docs` and Swagger UI's OAuth2 redirect page `/docs/oauth2-redirect` are
served by default. A `GET` route on any of them is a boot error naming the key to
change (`docs_url: nil`, `openapi_url: nil`, `swagger_ui_oauth2_redirect_url: nil` or another
path); routes with other methods are the app's own.
- These three pages are public: `App[dependencies:]` and security schemes cover operations, not
them, so anyone who reaches the app can read the document. `openapi_url: nil` serves none of
them (`docs_url: nil` only drops Swagger UI); to keep them for some, put the app behind a
middleware that decides who gets these paths.
- The docs page loads Swagger UI from jsDelivr: one exact version of `swagger-ui-dist`, each file
with its hash (Subresource Integrity), so the browser runs only the files this release names.
- `swagger_ui_parameters:` changes how Swagger UI shows the document and sends requests. It takes
Swagger UI's settings that are plain data, in snake_case; another key or a value of another type
is an `ArgumentError`:

  | Setting | Value |
  |---|---|
  | `persist_authorization:` | `true` keeps what was entered under Authorize across reloads (in the browser's local storage) |
  | `with_credentials:` | `true` sends cookies to an API on another origin than the docs page |
  | `try_it_out_enabled:` | `true` shows Execute without pressing "Try it out" |
  | `supported_submit_methods:` | the HTTP methods "Try it out" is offered for (`[]`: for none) |
  | `doc_expansion:` | `"list"` (the default: tags open), `"full"` (operations too) or `"none"` |
  | `filter:` | `true` shows a box that filters operations by tag; a String starts with that filter |
  | `operations_sorter:`, `tags_sorter:` | `"alpha"`, and `"method"` for operations |
  | `max_displayed_tags:` | an Integer |
  | `deep_linking:` | `true` gives every tag and operation its own URL |
  | `display_operation_id:`, `display_request_duration:` | `true` shows them |
  | `show_extensions:`, `show_common_extensions:` | `true` shows `x-` fields, and constraints such as `maxLength` on parameters |
  | `default_models_expand_depth:`, `default_model_expand_depth:` | Integers (`-1` for the first hides the Schemas section) |
  | `default_model_rendering:` | `"example"` or `"model"` |
  | `syntax_highlight:` | `false`, or `{ activated:, theme: }` (agate, arta, monokai, nord, obsidian, tomorrow-night, idea) |
  | `request_snippets_enabled:` | `true` shows the request as a snippet section |
  | `validator_url:` | a String, or `nil` for no validator badge |

  The page sets `url`, `dom_id` and `oauth2RedirectUrl` itself. Settings that are JavaScript
  (`requestInterceptor`, plugins) cannot be given, and neither can `queryConfigEnabled`, which
  would let a link to the docs page change every other setting.
- `ShopApp.new` takes no arguments. It finalizes the registry and raises a single
`Adornment::API::RegistryError` whose `problems` include:
  - parameter problems (see [Parameters](#parameters)) and dependency problems (see
  [Dependencies](#dependencies));
  - a missing `Output` and the `Output` boot errors above; unknown header types; an `Output` with a
  body on a status that has none (1xx, 204, 304); `selection: true` beside a `Query` parameter
  named `include` or `fields`; one path segment declared with two types by the action and a
  dependency; `examples:`, `json_schema_extra:` and `Operation extra:` that are not plain data;
  - `Output` or `Body` values without a schema adapter; `Raises`/`raises:` entries that are
  neither `HTTPError` subclasses with a `status` nor mapped exceptions; reserved error field
  names, one error code on two declared errors, one exception mapped twice; `Operation`, `info:`
  and `servers:` values of another type than OpenAPI's (a description that is not a String);
  - duplicate method + path or `operationId`;
  - endpoint classes that define `initialize`, declare no routes or include `Endpoint[...]` twice;
  non-endpoint classes; an app that mounts nothing;
  - `Security[...]`/`Dep[...]` on something that is neither a class nor a scheme, `scopes:` that
  are not Strings or that nothing takes as `SecurityScopes`, a scope that the OAuth2 scheme's
  flows do not declare (when they declare any), invalid `Operation dependencies:`, one security
  scheme name with two definitions;
  - adornment leftovers and lint findings; routes on the OpenAPI or docs paths; one path for two of
  `openapi_url:`, `docs_url:` and `swagger_ui_oauth2_redirect_url:`.

Mounted under a prefix (`map "/api"`, Rails `mount`), routes match `PATH_INFO` and the OpenAPI
document lists the mount point as its server.

## OpenAPI

Generated only from the registry, with stable ordering, so it can be snapshot-tested:

- `parameters`: `Path`, `Query`, `Header` and `Cookie` parameters of the action and of its
dependencies, with `required` (no annotation `default:`; Path always), aliases, defaults (the
annotation's `default:` only, when it serializes to JSON; `default: nil` only for `Optional`
types, which are `type: [T, "null"]`, or `anyOf [T, null]` for a model), `title`/`description`/`examples`, `deprecated` and
constraints (`minimum`, `exclusiveMinimum`, `minLength`, `maxItems`, `pattern`, ...); a flattened
model becomes one parameter per field, whose requiredness and defaults come from the model's
schema; `include_in_schema: false` hides one (not a `Path` one: OpenAPI requires a parameter for
every `{name}` in the path), and a `Header` named `Accept`, `Content-Type` or `Authorization` is
left out, as OpenAPI ignores it there. Method signature defaults never appear. The
runtime and the generator read the same compiled parameters, so documented requiredness is what
requests get;
- `requestBody`: a single `Body` is the whole body; embedded `Body` parameters, form fields and
files are the properties of a `Body_<operationId>` component, with files as
`{"type": "string", "format": "binary"}` under `multipart/form-data`;
- `responses`: every `Output` (JSON schemas, arrays, `anyOf` for `AnyOf`, no content for `nil`,
`{"type": "string", "format": "binary"}` under the declared type for `File`, a `Location` header
for `Redirect`) with its headers, every `Raises`/`raises:` error (several with the same status
become `anyOf`, next to an `Output` of that status; a mapped exception documents every error it may
return), the `Raises` of every
dependency it builds, and the implicit 401 `NotAuthenticated` (a security scheme), 422
"Validation Error" (any parameter or body) and 500, in the renderer's format (an error with
fields is the component `Error_<code>`, its `code` a `const`);
- `security` and `components.securitySchemes`: every scheme the operation's dependencies reach
(parameters, nested dependencies, `dependencies:` at all levels), with the scopes required on
the way; no `security` on operations without a scheme;
- `paths`: routes that differ only in a parameter's name (`GET /items/{id}`, `DELETE /items/{item_id}`)
are one path, under the first one's names, as OpenAPI requires;
- operation metadata from `Operation` (`hidden: true` operations are left out, `extra:` is
merged), tags from `Endpoint[tags:]`, `mount tags:` and `Operation tags:` (the class name, without
`Routes` or `Endpoint` at its end, when there are none); top-level `info`, `servers` and `tags` (with descriptions) from `App[...]`;
- `components.schemas`: one per schema, named after the contract class or the constant that holds
the processor (else after the operation), plus `ErrorOut`, and the `ValidationError` and
`HTTPValidationError` when an operation can answer 422. Characters OpenAPI does not allow in a name become
`_`; two schemas of one name are `<Name>` and `<Name>_2`.

Models describe themselves exactly, from the declaration that validates them
(`Adornment::Model::JSONSchema`, read from the class's IR): types, `required`, literal defaults,
constraints (`in:` as `enum`, a `pattern:` as its ECMA-262 source), `Optional` fields as
`type: [T, "null"]` (`anyOf [T, null]` for a `$ref`), lists, maps, nested models as `$ref`s and
`additionalProperties: false` for input models declared `extra: :forbid`.

## Schema adapters

Every schema goes through an adapter registered for its class, so another schema library plugs
in without changing the gem:

```ruby
Adornment::API::Schema.register(MySchemaBase, MyAdapter)
# MyAdapter.handles?(schema), MyAdapter.new(schema), and instances with
# validate(input) / dump(value) => Schema::Result, json_schema, default_name, identity
```

Model classes are registered this way too (`Adornment::API::ModelAdapter`), with optional adapter
methods that a third-party adapter does not need: `for_input(:text | :json)`, `for_output`,
`serialize(value)` (render any return value, not only a Hash) and `model_fields` (which fields of a
`Query[Model]` are lists). A third-party adapter never has to return model instances.

## Error handling

| Situation | Response | Strict mode |
|---|---|---|
| Unknown path / known path, other method | 404 `{"code": "not_found", ...}` / 405 with `Allow` | same |
| Invalid or missing parameters, malformed JSON, wrong media type | 422 `{"detail": [...]}` (every error at once) | same |
| A security scheme without credentials | 401 `{"detail": "Not authenticated"}` + `WWW-Authenticate` | same |
| A declared `HTTPError` | its status, body and headers (checked) | same |
| An `HTTPError` not declared in `Raises` (a subclass of a declared one too) | its status, body and headers | the same, + a warning in `rack.errors` |
| A return value that fails its schema, a missing declared header, an `HTTPError` without a status | 500 + a line in `rack.errors` (`ResponseValidationError`) | same |
| A value JSON cannot hold in the body (`NaN`, a String that is not UTF-8, an object with no JSON form) | the same 500 | same |
| A header value, a redirect URL or a 401 challenge with a line break or a NUL | the same 500: it is never sent | same |
| A header set on `response` but not declared | the response, + a line in `rack.errors` | raises `UndeclaredHeaderError` |
| An exception mapped with `from` or `ExceptionHandler` | the error it maps to (a server error is logged with the original) | same |
| A mapping that fails, a handler returning or raising an undeclared type | 500 + a line in `rack.errors` | raised (`UndeclaredError` for the type) |
| Any other exception | 500 `{"code": "internal_server_error", ...}` + a logged backtrace | re-raised |

An exception's message is logged as one line: a line break or another control character in it (a
message often repeats what the client sent) is written as its escape, `\n`, so it cannot start a
log line of its own.

**Error trackers.** An exception the app answers with a 500 itself does not leave the app, so it is
in `env["rack.exception"]` after the call, where the Rack middleware of Sentry, Honeybadger and
Rollbar looks for one: put it around the app (`use Sentry::Rack::CaptureExceptions`). That is an
exception nothing maps, a return value that fails its schema, an error that cannot be sent and a
mapping that fails. An `HTTPError` you raise and an exception that is mapped are answers, and are not
there, whatever their status. In strict mode an exception that is re-raised reaches the middleware as
it is.

Strict mode is `App[strict: true]`, and the default when `RACK_ENV=test`. Problems in the
declarations themselves are never request-time errors: `App.new` raises one `RegistryError`.

## Extension points

- **Schema libraries**: `Adornment::API::Schema.register(SchemaClass, Adapter)`; see
[Schema adapters](#schema-adapters). Apps built afterwards use it.
- **Foreign exceptions**: `from PaymentGatewayDown` on an `HTTPError` class (the apps that declare
the class use it), or an `ExceptionHandler` method in an `Adornment::API::ErrorHandlers` class listed in
`App[error_handlers: [...]]`, answers that class and its subclasses. What the app answers itself (an `HTTPError`, a wrong return
value) and what stops the process (`SystemExit`, `Interrupt`) cannot be mapped: naming one is an
`ArgumentError`.
- **operationIds**: `App[generate_unique_id: ->(route) { ... }]` with an `Adornment::API::RouteInfo`.
- **Dependencies**: any class with a no-argument constructor, or one that includes
`Adornment::API::Deps[]` and declares its constructor with `Params`; `Raises` above its
`def initialize` declares its errors.
- **Validation**: `App[validators: [...]]` with plugins responding to `compile(parameter)` (see
[Validation ownership](#validation-ownership)).
- **Error rendering**: `App[error_renderer: :default | :json_api | renderer]`, a renderer being an
`Adornment::API::ErrorRenderer` subclass's instance (see [Errors](#errors)); actions and
dependencies may raise `Adornment::API::RequestValidationError`.
- **Security**: the scheme classes in `Adornment::API::Security` (configured, not subclassed);
verification lives in your dependency classes.
- **Test doubles**: `stub SomeClass, object` / `unstub` in an app subclass (dependency classes and
schemes).
- **Rack**: an app is a plain Rack application; middleware (sessions, CORS, logging) wraps it, and
it can be mounted under a prefix (`SCRIPT_NAME` is honored by `/openapi.json` and `/docs`).

## Public API

| | |
|---|---|
| `Adornment::API::Endpoint`, `Endpoint[prefix:, tags:, raises:, dependencies:]` | make a class an endpoint class |
| `Get`, `Post`, `Put`, `Patch`, `Delete`, `Head`, `Options`, `Route`, `Operation`, `Output`, `Raises`, `Params` | method annotations (adornment-core types: named classes; `Params` is defined by adornment-api) |
| `Path`, `Query`, `Header`, `Cookie`, `Body`, `Form`, `Upload`, `Request`, `Response`, `Dep`, `Security`, `SecurityScopes` | markers (in `Adornment::API::Parameters`) |
| `Adornment::API::Deps[]` | make a class a dependency class: `Params` and `Raises` above `def initialize`, `Around()` above a method that yields, and the markers |
| `Adornment::API::Parameters` | the markers, `Boolean`, `Optional`, `List`, `Any` and `UploadFile` as constants (include it in any module to see them; it enables nothing) |
| `Validation` (`ParameterInfo`, `Unsupported`) | validation plugins |
| `Parameter` | the base of the value parameter markers: an `Adornment::Model::Field` |
| `ErrorDetail`, `RequestValidationError` | validation errors |
| `AnyOf`, `Redirect`, `JSONAPI[...]`, `UploadFile`, `Response` | output markers, the upload value, the temporal response |
| `Boolean`, `Optional`, `List`, `Any` (adornment-model's), `ModelAdapter` | types and the model adapter |
| `Casing` (`STYLES`, `.convert`, `.words`) | key casing (`App[casing:]`, `Output ..., casing:`, `Body[..., casing:]`) |
| `JSONAPI` (`[]`, `Resource[type:, id:, id_attribute:]`, `Document`, `MEDIA_TYPE`, `Response`, `.selection`) | JSON:API documents (`Output JSONAPI[Resource]`, `Body[JSONAPI[Resource]]`) |
| `Schema.register`, `Schema.build`, `Schema::Issue`, `Schema::Result` | the adapter protocol |
| `HTTPError` (`[status:, headers:, code:, title:, description:]`, `from`; `#at`, `#with_detail`, `#with_headers`), `ErrorHandlers`, `ExceptionHandler` | declared errors and exception mappings |
| `BadRequest`, `NotFound`, `MethodNotAllowed`, `NotAcceptable`, `UnsupportedMediaType`, `InternalError` | the built-in errors (never declared) |
| `ErrorRenderer` (`body`, `schema`; `fields`, `envelope`, `content_type`, `needs_context?`) | the base class of an error format |
| `Runtime::Renderers` (`:default`, `:json_api`) | the built-in error renderers |
| `Security::*` schemes, `HTTPBasicCredentials`, `HTTPAuthorizationCredentials`, `OAuth2PasswordRequestForm(Strict)`, `OAuth2AuthorizationCodeRequestForm`, `Security.scoped`, `Security::SecurityScopes`, `Security::NotAuthenticated` | authentication |
| `App`, `App[...]`, `App.mount`, `App.stub`, `App.unstub`, `App#call`, `App#openapi`, `App#operations` | the application |
| `Adornment::API.generate_unique_id`, `.declared_endpoints`, `RouteInfo` | module functions and records |
| `RegistryError`, `SignatureError`, `ResponseValidationError`, `UndeclaredError`, `UndeclaredHeaderError` | errors |

`App#operations` returns the compiled operations (`Adornment::API::Runtime::Handler`): read
`endpoint`, `method_name`, `verb`, `path`, `operation_id`, `tags`, `metadata`, `statuses` and
`outputs`; everything else under `Runtime`, `Compiler` and `OpenAPI` is internal.

## Performance

`benchmarks/compare.rb` serves the same requests from adornment-api and from the same app
written by hand in Roda, which checks its inputs inline but skips response validation and
dependency resolution ([what it compares](docs/benchmarks.md#against-a-hand-written-roda-app)).
On Ruby 4.0.5 (Apple M5, Rack 3.2.9), adornment-api answers about twice as many `GET /ping` requests
per second, 8% more on the route with two path parameters (31% with YJIT) and 4% more on `GET /items/{id}`
(9% with YJIT). Without YJIT Roda answers 6% to 84% more on the other six cases. With YJIT the two are even
on `POST /items`, adornment-api is 4% ahead on `GET /me`, and Roda answers 20% to 48% more on the other
four. The widest gaps are the 422 for an invalid body, and `GET /search`, whose five-item
output adornment-api validates and Roda does not. adornment-api allocates 9 to 89 objects per request,
Roda 17 to 82.

### Deployment: enable YJIT after the app is built

`App.new` compiles models (generated code), which YJIT would compile again as machine code:
work that runs once. Start Ruby without `--yjit` and enable it once the app is built:

```ruby
# config.ru
require_relative "app"

app = ShopApp.new             # built by the interpreter
RubyVM::YJIT.enable if defined?(RubyVM::YJIT.enable)
run app
```

Measured on Ruby 4.0.5 (arm64), median of 3 runs each:

| | `ruby --yjit` | interpreter, then `RubyVM::YJIT.enable` |
|---|---|---|
| `App.new`, 200 endpoints | 296 ms | 129 ms |
| `App.new`, shop example (37 operations) | 349 ms | 75 ms |
| `GET /ping` afterwards | 2.00M req/s | 1.91M req/s |
| `GET /search` afterwards | 112k req/s | 114k req/s |

Steady state is the same within what one run differs from the next (YJIT compiles only request
code). Nothing in adornment-api depends on when YJIT starts.

### An add-on for JSON, in Rust

adornment-model-native reads JSON bodies and writes JSON responses in one step. It is experimental and not on
RubyGems yet. Require it before `App.new`; there is nothing else to turn on:

```ruby
# config.ru
require "adornment/model/native"
require_relative "app"

run ShopApp.new
```

The statuses, bodies and errors stay the same: what it gives up on (an invalid body, a field with a `Validates`
method, an `Any`) is read or written in Ruby, as without it. JSON:API documents, forms and queries always are.
The readers of an object it gives up on are called a second time.
Time per request on Ruby 4.0.5 (Apple M5), best of 5 processes:

| | Without | With | With YJIT, without | With YJIT, with |
|---|---|---|---|---|
| `GET`, 100 orders with 3 lines each | 329 µs | 59 µs | 154 µs | 57 µs |
| `POST`, the same 100 orders (34 KB) | 398 µs | 166 µs | 233 µs | 138 µs |
| `POST`, 1 order | 8.6 µs | 4.7 µs | 5.5 µs | 3.4 µs |
| `GET /items/{id}` | 2.9 µs | 2.3 µs | 1.5 µs | 1.3 µs |
| the 422 for an invalid body | 9.3 µs | 8.9 µs | 5.5 µs | 6.4 µs |

## Limitations

- Everything adornment-core documents (CRuby only).
- Markers are evaluated where `Params` is written: block-bodied classes resolve them lexically
(qualify them, or wrap the code in a module that includes `Adornment::API::Parameters`), and a
class named in `Dep[...]` must already exist.
- Parameter types are adornment-model types only (no dry-rb or other adapter types); flattened
models apply an extra-key policy only if their adapter does (models declared `extra: :forbid`
report unknown keys).
- JSON:API: a request document holds one resource (no lists, no atomic operations), errors are JSON:API documents only with
`App[error_renderer: :json_api]`, and `include`/`fields` are read only with `selection: true`.
- With `lint:` (on in strict mode) adornment-core's lint parses each endpoint file with Prism when
the app is built; nothing else reads source.
- A multipart upload's tempfile is released when the response body is closed: read it inside the
action, never return its `io` as the body.
- `Schema.register` is a process-wide registry; an app uses what was registered when it was
built. A `from` belongs to its error class, and counts for the apps that declare the class.
`ExceptionHandler` classes are per app (`error_handlers:`).
- No singleton (app-lifetime) dependencies, no response streaming helpers, no background tasks,
no WebSockets.

## Development

```bash
bundle install
bundle exec rspec                                        # Rack 3; UPDATE_SNAPSHOTS=1 rewrites the OpenAPI snapshots
RUBYOPT=--yjit bundle exec rspec
COVERAGE=1 bundle exec rspec                             # fails unless every line and branch of lib/ ran
BUNDLE_GEMFILE=gemfiles/rack2.gemfile BUNDLE_PATH=vendor bundle install
BUNDLE_GEMFILE=gemfiles/rack2.gemfile BUNDLE_PATH=vendor bundle exec rspec
BUNDLE_WITH=tooling bundle install
BUNDLE_WITH=tooling bundle exec rubocop
BUNDLE_WITH=tooling bundle exec rbs -I sig -I rbs_stubs validate
ruby benchmarks/compare.rb                               # requests against a hand-written Roda app
BEFORE=/scratch/adornment-api ruby benchmarks/before_after.rb # two checkouts: boot, memory, requests
```

The Gemfiles use the released adornment-core and adornment-model. More in
[docs/testing.md](docs/testing.md) and [docs/benchmarks.md](docs/benchmarks.md). To contribute, see
[CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT
