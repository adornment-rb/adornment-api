# Changelog

## 0.1.0 (2026-12-22)

First release of `adornment-api`: typed HTTP APIs for Rack, declared with adornment-core
annotations.

- **Endpoints** are plain classes that include `Adornment::API::Endpoint` (or
  `Endpoint[prefix:, tags:, raises:, dependencies:]`). Routes (`Get`, `Post`, `Put`, `Patch`,
  `Delete`, `Head`, `Options`, `Route`), `Operation(...)` metadata, `Output` and `Raises` are
  method annotations above `def`. Annotations never wrap methods: the framework calls them.
- **Parameters** are declared once per method with `Params`: `Path`, `Query`, `Header`, `Cookie`,
  `Body`, `Form` and `Upload` markers, `Request`, `Response`, `Security[...]`, `SecurityScopes` and
  `Dep[...]`. Value markers are adornment-model `Field`s, so types, coercion (lax
  mode), constraints, defaults and their JSON Schema come from one declaration; models can be
  flattened into query, header, cookie and form parameters, and bodies can be embedded. Ruby
  signature defaults stay plain Ruby, and every keyword must be declared.
- **Models** are adornment-model classes; dry-validation contracts, dry-schema processors
  (`require "adornment/api/dry"`) and custom schema adapters (`Schema.register`) work too.
  Outputs are validated before they are sent and may be model instances, Hashes or any object
  with the declared readers. `OneOf[...]`, lists, files, redirects and `Output nil` are supported.
- **Key casing**: `App[casing: :camel]` (or `:snake`, `:pascal`, `:kebab`) names the fields
  and map keys of JSON bodies, responses, JSON:API documents and error bodies in that casing,
  both ways; `Output ..., casing:` and `Body[..., casing:]` change one place, and
  `Query[Model, casing:]` names a query model's parameters. Model classes keep their Ruby names:
  adornment-model compiles each casing used (`Model.cased`) when the app is built, so a cased
  body costs what a declared one does. Errors locate the input as sent (two map keys that are
  one in Ruby: `duplicate_key`), and OpenAPI documents the casing (renamed properties,
  `propertyNames` for map keys, one component per casing).
- **JSON:API** outputs: `include Adornment::API::JSONAPI::Resource[type:, id:]` in a model and
  `Output JSONAPI[Resource]`, with relationships, compound documents and optional
  `include`/`fields` selection (OpenAPI documents `fields` with one property per resource type the
  document may hold, with an empty example so Swagger UI narrows nothing by default), and declared meta: `JSONAPI[[X], meta: PageMeta]` for the document,
  `Resource[type:, meta: XMeta]` for every resource of a type, each a Model class whose fields are
  required, validated, cased and documented (other keys are written as given); undeclared meta is
  a server error, and relationships carry none. No `links` yet: none is written or documented,
  and a request document's are ignored. `OneOf[JSONAPI[A], JSONAPI[B]]` answers whichever
  document fits.
- **JSON:API** request documents: `Body[JSONAPI[Resource]]` reads `data` and `included` into a resource
  instance, with errors located in the document (also an error the action raises at a relationship
  or one entry of its linkage: `.at(:item, :accessories, 1)`); ids are documented as Strings,
  whatever the field reads them into; `included` is documented with the related resources that
  carry data (not those only linked by id), and a resource linked twice fails once.
  `lenient: true` reads documents that bend the specification; `App[json_api_negotiation: false]`
  turns off its media type rules.
- **Errors** are `HTTPError` model classes (`status`, `headers`, `code`, `title`, fields).
  Domain exceptions are mapped with `from` or `ExceptionHandler` methods in
  `App[error_handlers: [...]]`. `App[error_renderer: :default | :json_api | renderer]` renders
  them and documents them in OpenAPI. Validation failures are one 422 listing every failed input.
  A class a code reloader replaced (rack-unreloader, Zeitwerk) no longer maps its exceptions.
- **Dependencies** are classes (`Dep[SomeClass]`) built per request and cached within it;
  `include Adornment::API::Deps[]` lets a constructor declare `Params` and `Raises`.
  `dependencies:` runs value-less dependencies at the app, endpoint or operation level.
- **Security**: API keys, HTTP Basic, Bearer and Digest,
  OAuth2 (password bearer, authorization code, flows, scopes), OpenID Connect, and
  `OAuth2PasswordRequestForm`.
- **The app** is `Adornment::API::App[...]` with `mount`, `stub` and `unstub`. `App.new` checks
  every declaration and raises one `RegistryError` listing every problem. It then compiles and
  freezes everything: a request runs only compiled objects and never calls adornment-core.
  Strict mode (`App[strict: true]`, the default with `RACK_ENV=test`) raises what production logs.
- **OpenAPI 3.1** is generated from the same declarations and served at `/openapi.json`, with
  Swagger UI at `/docs`. Both honor `SCRIPT_NAME`.
- **Times and dates**: `Path[Date]`, `Query[Time]`, `Header[Time, format: :httpdate]`, `Body`/`Form`
  fields and outputs take Ruby's own `Time` and `Date` (adornment-model's types and `format:`);
  unreadable text is a 422 `datetime_parsing` / `date_parsing` naming the formats, OpenAPI shows
  `format: date-time` / `date` (or the formats with examples), and every response and error body is
  written by `Adornment::Model::JSONOutput`, so Times and Dates are ISO 8601.
- CRuby >= 3.3, Rack 2.2 or 3. Runtime dependencies: `adornment-core`, `adornment-model`, `rack`.
