# adornment-api architecture

Read this when contributing to the HTTP layer or investigating how a request is handled.
For building an application, start with the [API guide](../README.md). See also
[testing](testing.md), [errors](errors.md), [security](security.md) and [benchmarks](benchmarks.md).

There are three stages: Ruby loads your declarations, `App.new` checks and prepares them,
and each request uses the prepared application. A **compiled** object here is an ordinary
Ruby object with its routing or validation decisions already made.

adornment-api turns annotated Ruby classes into a Rack application. It is organized by **when
code runs**: declaration (class bodies), build (`App.new`) and request (`App#call`). Everything
that can be decided before the first request is decided at build time, so the request path only
runs objects the compiler built, never reflection or adornment-core.

## Layout

```text
lib/adornment/api.rb                   entry point: requires, module functions (generate_unique_id, ...)
lib/adornment/api/
  builder_options.rb                   the checks of `Endpoint[...]`, `App[...]` and `HTTPError[...]`
  version.rb, http.rb, errors.rb       constants, Headers, reason phrases, error classes, HTTPError (a model) and the built-in errors
  error_handlers.rb                    ExceptionHandler (annotation), ErrorHandlers (handler classes)
  error_renderer.rb                    ErrorRenderer: the base class of an error format (body, schema), which answers the renderer interface
  types.rb                             Boolean, Optional, List, Any: adornment-model's types under adornment-api names
  schema.rb, model.rb, dry.rb          the schema adapter protocol; ModelAdapter and Caster (parameters through Model::TypeAdapter); the optional dry-rb adapters
  json_api.rb, json_api/               JSON:API documents: resources (JSONAPI::Resource), responses (Writer), requests (RequestAdapter), their OpenAPI components (Schema), media type rules, request selection, JSONAPI::Response
  annotations.rb                       method annotation types (Get ... Route, Operation, Output, Raises), AnyOf, Redirect
  marker.rb                            shared construction, equality, and freezing for parameter markers
  signatures.rb                        reads Params and checks Ruby method signatures
  parameters.rb                        Parameter (value markers' Field base), markers (Path ... SecurityScopes), their shared value rules (Rules), Parameters, UploadFile, Params
  deps.rb                              Deps, Deps[] (dependency classes: Params and Raises above def initialize), Around
  validation.rb                        the validation plugin protocol
  security.rb, security/               Security (annotation + namespace), the schemes (one file per kind)
  endpoint.rb                          Endpoint, Endpoint[...]
  response.rb                          the temporal Response (injected for `Response`)
  app.rb, app/config.rb                App: mounts, stubs, build, call; App::Config (the `App[...]` keys and their checks)
  app/swagger_ui.rb                    App::SwaggerUI: the Swagger UI settings `App[...]` takes (`swagger_ui_parameters:`, `swagger_ui_init_oauth:`) and their checks
  compiler.rb, compiler/               build time: routes, parameters (adapters.rb: one TypeAdapter per distinct validation), dependencies, outputs, checks
  openapi.rb                           build time: the OpenAPI document
  cli.rb, cli/                         the `adorn` command (exe/adorn), which `adornment/api` does not load
    generator.rb, templates/           `adorn new` and `adorn generate`: every file is made, then written
    field.rb                           a field on the command line, declared in a model class to check it
    app_file.rb                        finds the app class by reading the source (Prism), and mounts the routes in it
    inspector.rb, schema_text.rb       `adorn routes` and `adorn endpoint`: the built app's operations, from their OpenAPI document
  runtime/                             request time
    router.rb                          RouteTemplate (also used by the compiler), Router
    scan.rb                            Scan: decodes the parts of a query, finds what is refused in request text before it is parsed (NUL bytes, numbers too long to read), and in an `Any`
    sources.rb                         request sources: flat query/form parsing, JSON body, multipart (FlatParams), tempfile release (Tempfiles)
    context.rb                         per-request state
    params.rb                          compiled parameter readers, Plan (the two phases)
    nodes.rb                           compiled dependency nodes
    outputs.rb                         response bodies, the JSON writer, header checks, declared errors (ErrorSpec)
    locations.rb                       Location, PointerResolver (an error's source => wire location), ErrorContext
    errors.rb                          ErrorRegistry (from + ExceptionHandler), Renderers (:default, :json_api: two ErrorRenderer subclasses)
    handler.rb                         Handler (one operation), Reporter (strict vs logging, exception conversion, error rendering)
    docs.rb                            Docs: the OpenAPI document, Swagger UI and OAuth2 redirect pages, and their reserved paths
```

Dependencies point one way: runtime objects know nothing about the compiler or OpenAPI; the
compiler builds runtime objects; OpenAPI reads them. adornment-core is used only by declaration
(types, activation, `pending_adornments`) and build (reflection,
`verify_adornments!`, `lint`, `activated?`, `annotated_with`, `immutable_copy`), all through its
documented public API.

## Declaration

- Method annotations are named classes on adornment-core's `Adornment::Annotation[...]`
  (annotations.rb): one explicit class per type with an ordinary `initialize`, which takes the
  required fields positionally and the optional ones as keywords: `Output ItemOut, status: 201`
  (a positional status is Ruby's `wrong number of arguments`). `Route` validates its methods in
  its `initialize`, so a typo fails on its own line; core then freezes the normalized list.
  Reflection is strict: an endpoint subclass that overrides an action without annotations does
  not inherit its route.
- The value markers (`Path`, `Query`, `Header`, `Cookie`, `Body`, `Form`) are adornment-model
  Fields: `Adornment::API::Parameter < Adornment::Model::Field` (parameters.rb). `Field#initialize`
  checks the type, `default:` and the constraints where the marker is written (its errors name
  that line: `Parameter.own_frames` skips parameters.rb, and `attaches? = false` keeps no location,
  since a parameter lives in `Params`, never above a reader); `Parameter` adds `alias:`, the
  documentation options (and `embed:` for `Body`), makes `default:` Ractor-shareable, and answers
  `parameter_kind`, `provided?`, `options` and `inspect`. Core's annotation `new` freezes it. The
  compiler hands the built Field to `Adornment::Model::TypeAdapter` as it is (`Caster.new(field)`),
  so a parameter's coercion, constraints, messages and JSON Schema are the model's.
- The other markers are named classes that include the internal `Marker` module (marker.rb, parameters.rb):
  ordinary immutable value objects of adornment-api; adornment-core knows nothing about them.
  Each class is written out in full: `self.parameter_kind`, its fields declared explicitly as
  `ARGUMENTS` (positional, in order) and `OPTIONS` (stored keywords, in order) with readers for
  both, and an initializer that lists every option it takes as a keyword defaulting to
  `Marker::ABSENT` (`type = UploadFile` for `Upload`, no type for `Request`, `Response` and
  `SecurityScopes`). Ruby rejects unknown keywords (`unknown keyword: :colour`); an option a
  marker refuses for a reason (`Path` and `default:`/`alias:`, injected markers and dependencies
  and `default:`) is a keyword that raises with that reason. The initializer copies `default:`
  with `Ractor.make_shareable(value, copy: true)`, checks the option values through the plain
  functions in `Rules`, and assigns every declared field.
  `Marker`'s `new` then removes the options left at `ABSENT`, copies and deep-freezes the other
  fields with `Adornment.immutable_copy` (the caller's objects are never frozen) and freezes the
  marker, so `provided?` and `options` see exactly what was written (an explicit `nil` or `false`
  included). `Marker` also gives `[]` (= `new`), `==`/`eql?`/`hash` over the class and supplied
  fields, and `inspect` as written; it reads only the declared field lists, never
  `initialize.parameters`. Whether a value parameter's type suits its kind (a flattened model, a
  list of scalars), and whether its source can carry each field of a flattened model, is checked at build
  time.
- `Params` is defined here, not in core: a named annotation class whose `initialize(**parameters)`
  takes the mapping as keywords (`Params id: Path[Integer]`), normalizes bare markers through
  their `new` and runs `Params.check!` (every value a `Marker` whose `parameter_kind` is one of
  `Rules::KINDS`, the same protocol the compiler reads, Body xor Form/Upload,
  one wire name per source, flattened fields against flat names when the model's adapter is
  registered). Core stores it like any method annotation.
- `Params#validate(site)`, core's attachment-time validation, compares the mapping with
  `site.method.parameters` (`Signatures.problems`) and raises `Adornment::API::SignatureError`,
  which core wraps in `Adornment::DefinitionError` at the `def`. adornment-api installs no
  definition hooks of its own. Definitions that take no `Params` (unannotated redefinitions
  included) are not checked there; the build re-checks every action.
- `include Deps[]` activates a dependency class for `Raises`, `Params` and `Around`; the compiler reads
  `Raises` and `Around` only from classes that include it. A class with a parameterless constructor needs
  no declarations and is built with `new`. Constructors with parameters must declare them
  with `Params`; leaving out `Deps[]` does not bypass signature checks. `Parameters` itself
  only holds constants.
- `include Endpoint` activates the method annotation types, `Params` included. The module
  defines no methods and only the constants an endpoint body needs (`AnyOf`, `Redirect`, `JSONAPI` and,
  through `Parameters`, the markers, `Boolean`, `Optional`, `List`, `Any` and `UploadFile`); configuration
  constants live in `EndpointConfig`, because every constant of an included module is visible in
  the class body.

## Build

`App.new` builds the `Runtime::ErrorRegistry` (the `from` declarations of the `HTTPError` classes
the app uses, and the `ExceptionHandler` methods of its `error_handlers:` classes, each built once),
creates a `Runtime::Reporter` (strict mode, the registry, the error renderer), runs the
`Compiler`, then compiles and checks the error classes the app uses (reserved field names,
duplicate codes):

1. **Routes.** For each mount, `annotated_with` per route type finds the routed methods and
   `annotations_for` reads each one once; every route of a method shares that result. The class
   is verified (`verify_adornments!`) and its configuration (`Endpoint[...]`) read.
2. **Parameters.** (Value parameters that validate alike, the same type, constraints and
   default, share one `TypeAdapter`, cached per app build in `Compiler::Adapters`.)
   `Signatures.read` reads every action's `Params` in one call, then the
   constructors of the classes named by `Dep[...]`, `Security[...]` and `dependencies:` level by
   level (breadth first, one call per level). It is reflection on registered metadata
   (`Method#parameters` and core's strict `annotation(name, Params)` on the resolved method): no
   source file is read, and signature
   defaults are never touched. A method with keyword parameters but no `Params` is a problem.
3. **Compilation.** Each parameter becomes a `Runtime::Param` subclass chosen by where its value
   comes from (path, a keyed source, a model read field by field, the whole body). That one
   representation carries requiredness (the annotation's `default:` only), the frozen default,
   nilability, compiled validation plugins and the documentation options, and both the runtime and
   the OpenAPI generator read it. Each dependency declaration becomes a node whose class (stub,
   scheme, class) is decided here; outputs become body objects per status; declared errors become
   error responses. The operation-wide rules (Body xor Form across dependencies, embedding,
   wire-name collisions with each dependency class counted once, template names, the names a
   flattened model's adapter must not receive) are applied to the whole operation.
4. **App-wide checks.** Lint (when enabled), duplicate routes and operationIds, one definition per
   security scheme name, reserved docs paths. Every problem is collected; `App.new` raises one
   `RegistryError` if there is any.
5. **Router and OpenAPI.** The router tables and the OpenAPI document are built once; the app is
   frozen.

The compiler object and the parameter reports are dropped when `App.new` returns. Compiled
parameters keep a compact copy
of the options they need, not the annotation (core's annotations hold Hashes sized for every
declared option; keeping them retained ~0.5 MB more in a 200-route app).

## Errors

- **Declaration.** An `HTTPError` subclass is an exception and an adornment-model class
  (`Adornment::Model[frozen: false, extra: :forbid, engine: :plain]`: cold code, so the
  interpreting engine, which builds an app faster than generated code): fields are validated by `new`; the class
  settings are class methods (`status`, `headers`, `code`, `title`): `HTTPError[status: 404]` is a
  subclass that defines them, so inheritance and overrides are Ruby's; `from` records a mapping on the class. `ExceptionHandler` is a method annotation, checked when it attaches
  (`validate(site)`: types and arity), in classes that include `ErrorHandlers`.
- **Build.** `ErrorRegistry.build` reads the `ExceptionHandler` methods of the
  `App[error_handlers:]` classes; `close`, once the operations are compiled, adds the `from`
  mappings of the error classes the app uses (built-in, declared, handlers' return types). One
  entry per exception class, each with its converter (a block, the exception's readers, or a bound
  handler method called through a frozen arity table). `Raises` of an exception class resolves
  while the registry is open, among every `from` of the live `HTTPError` subclasses (`declared`),
  and so declares the error that maps it. A class the app does not use maps nothing for it. The errors the app answers with (built-in, declared, what declared exceptions map
  to, handler return types) are compiled then; other error classes are not. The router's 404 and
  405 responses are rendered then too (a request copies the response Array and the headers).
- **Request.** Only on the error path: an `HTTPError` is rendered; anything else is resolved by
  walking its class's ancestors in the registry, converted (an `HTTPError` the converter raises counts
  as returned), checked against the entry's declared types (the original kept as `__api_origin`), and
  rendered; nothing resolves: `InternalError` (strict mode re-raises). What the app answers with its own
  500 is left in `env["rack.exception"]` for a middleware. Rendering checks that the error has a status and its declared headers, then
  (unless the status never has a body) calls the renderer
  with an `ErrorContext` (the operation's frozen `PointerResolver`, the env) only when the renderer
  reads one (`needs_context?`: never for `:default`); a renderer failure is
  answered with the renderer's fixed 500. The success path is unchanged (the rescue clauses cost
  nothing; `spec/api/allocation_spec.rb` pins the allocations of `/ping` and of the other request
  shapes).
- **Renderers** own the envelope and its OpenAPI description (`openapi_ref`, `openapi_body`), so
  the document and the wire come from one object. `ErrorRenderer` answers that interface for a
  format that states two things, its `body` and its `schema`: it writes the JSON, keeps the 500
  of a failed rendering (written when the renderer is built, from the format's body for a plain
  `InternalError`), names the components (`Error_<code>`) and applies the app's casing to the
  errors' own fields. The built-in renderers are two such formats; their 500s are written from
  the class's settings, so loading the gem builds no error.

## Request

```text
App#call ─ docs pages (/openapi.json, /docs) ──── Router#match ─ Handler#call
                                                                  ├─ Context (only if needed)
                                                                  ├─ Plan#call: credentials (every scheme: may answer 401)
                                                                  │             phase 1 (dependencies' parameters)
                                                                  │             nodes (dependencies)
                                                                  │             phase 2 (the action's parameters)
                                                                  │             injected values
                                                                  ├─ Invoker: endpoint.new.action(id: kwargs[:id], ...)
                                                                  └─ render (Outputs) / errors (Reporter: registry, renderer)
```

- **Routing.** Routes without parameters are in an exact `verb => path => [handler, []]` table
  (one Hash lookup, no allocation). The rest walk a frozen segment trie, static children first,
  with backtracking. HEAD → GET is resolved when the router is built; the 405 `Allow` list only
  after a miss.
- **Credentials, then two phases.** Every security scheme the operation's dependency graph
  reaches is asked for its credential before anything of the request is parsed (the list is
  compiled with the plan; a scheme a dependency takes leaves its value in the request cache).
  Then the dependencies' parameters are validated (all of them, one 422), then the dependencies
  are built, then the action's own parameters. If phase 1 fails, phase 2 is still read so the 422 has every error.
  Dependencies are not validated one by one; see
  [security design decisions](security.md#design-decisions).
- **Sources.** Query strings and URL-encoded forms are parsed flat with Rack's query parser,
  keeping repeated keys in wire order. Multipart bodies go through Rack's multipart parser with
  `Sources::FlatParams`, a query-parser adapter that collects repeated plain part names (it answers
  both Rack 2's four-argument and Rack 3's three-argument `normalize_params`) and a tempfile factory
  that records every file in the env; `Handler#call` releases them when the response body closes
  (`Rack::BodyProxy`), or at once when the request raises (`Sources::Tempfiles`). A source that
  holds a NUL byte, and a JSON body with a number of more than `Limits::NUMBER_DIGITS` digits, is a
  `Sources::Failure` before it is parsed (`Runtime::Scan`); a path or header value with one is
  refused by its parameter (`PathParam`, `HeaderParam`). Rack splits a query and a URL-encoded form and
  applies its limits; `Scan::UNESCAPE` decodes the parts for it.
- **Readers.** Each `Param` subclass reads its raw value and validates it in `accept`: absent
  values (the frozen default, or a `missing` error), explicit null for `Optional`, scalars and
  lists (a `Caster`: adornment-model's `TypeAdapter` of the declared type), uploads, models
  (adapters), then, for a type with an `Any` in it (`holds_any`, decided at build), `Scan.unfit`, then the
  validation plugins. A source that cannot be read (malformed JSON, wrong
  media type, a parser limit) is reported once per request by the phase that reads it first.
  Errors are `ErrorDetail`s until the app's error formatter renders them; one built from an
  adornment-model error reads its `input` from the request only when asked.
- **Calling the action.** Each handler compiles, when the app is built, a call that spells out
  the keywords its plan fills (`Invoker`), so `**kwargs` is not copied per request; method or
  keyword names that cannot be spelled out (operators, setters) use `public_send`.
- **Dependencies.** A node resolves to its cached instance (per-request cache keyed by
  identity), or builds it: a stub returns its object, a scheme extracts from the request, a class
  is instantiated with its validated parameters, injected values and its own dependencies. A
  cache key that only one node of the operation reaches is resolved at most once per request
  anyway, so that node is compiled without the cache (no cache Hash for the request).
- **Around.** For an operation with a dependency that has an `Around()` method, the plan compiles the order in
  which its dependencies are built into a list of `Step`s, and `Plan#around` takes them one by one: a step that
  opens calls the method and takes the steps after it in the method's block, the last one the action and
  `render`. An error unwinds through the methods. Every dependency of such an operation is in the request cache,
  one with `cache: false` under a key of its own, so all are built once and in the order they are declared.
  `AroundNode#open` checks that the method ran its block once and let its error through, and `Context#close`
  freezes the injected `Response` when the answer is written. The rescue clauses of `Handler#dispatch` are outside: what a method raises is answered as an action's
  error is. Every other operation takes `Plan#call`.
- **Rendering.** The status is the first `Output`'s, or the one set on the injected `Response` (only declared
  ones are accepted). The body object validates and filters the value; declared headers are
  required and stringified.

## Per-request state, caches and their lifetimes

| State | Owner | Lifetime | Invalidation |
|---|---|---|---|
| `Runtime::Context`: request object, response, parsed body/form, dependency frames and cache | the request (a local in `Handler#call`) | one request | dropped with the request |
| multipart tempfiles (`adornment.api.tempfiles`) | the Rack env | one request | closed and unlinked when the response body closes, or when the request raises |
| annotation defaults | the compiled parameters | the app | deep-frozen once at declaration and shared by every request; never copied per request |
| parsed query string, raw body text | the Rack env (`adornment.api.query`, `adornment.api.body`) | one request | dropped with the env; shared with security schemes, which receive only the Rack request, and with Rack (`request.body` reads the copy) |
| dependency cache keys (`[class, scopes]` Arrays) | the compiled nodes | the app | interned at build, because the request cache compares identity |
| `SecurityScopes` values per node | the compiled nodes | the app | built at build; frozen |
| compiled handlers, readers, nodes, bodies, router, OpenAPI document | the app | the app | none: the app is frozen; build a new app to change anything |
| component constant index and names (`OpenAPI::Components`) | one document generation | `App.new` | dropped after the document is built |
| `Schema.adapters`, `from` mappings, `ExceptionHandler` methods | the process (explicit registries; mappings on their error classes) | the process | replaced copy-on-write by `register`/`from`; an app snapshots what exists when it is built (its own frozen `ErrorRegistry`, with the mappings of the error classes it uses) |

There is no other cache. Nothing is memoized across requests, and nothing at request time
depends on mutable global state.

## Why the non-obvious mechanisms exist

- **A separate per-request `Context`** instead of state on the endpoint instance: actions get a plain object, the state
  has one owner and lifetime, and operations that read only path values skip it entirely
  (`/items/{id}` with `Path[Integer]` allocates no context).
- **Models through the adapter boundary, types from adornment-model.** Model classes are
  registered like any schema library (`ModelAdapter`, on `Adornment::Model::InstanceMethods`); the
  compiler asks an adapter for its input variant (`for_input(:text | :json)`) and its output
  variant (`for_output`). A Model class validates every source with its own configuration (lax by
  default). Parameters that are not models (scalars, lists, `Optional`) are compiled into an
  `Adornment::Model::TypeAdapter` (`Caster`): one anonymous Model class with one field, so each
  type, coercion, error type and message has one implementation, in a method generated for the
  type. Model bodies are validated by the model class itself (no `Schema::Result`), and model
  outputs are rendered by `ModelAdapter#render`. Outputs go through
  `serialize(value)` when the adapter has it: a returned instance is dumped without being
  validated again; a Hash or an application object is read, validated and dumped by the model in
  one pass (`validate_attributes_to_h`, or a casing's `validate_attributes_to_wire`; only declared
  readers are called). The JSON:API writer takes the instance (`validate_attributes`). These
  methods are generated when the app is built, so requests compile nothing. Third-party adapters
  keep the Hash-based `validate`/`dump` protocol. Model fields read from flat sources come from
  `model_fields`, not from JSON Schema (which remains the fallback for adapters without it).
  JSON Schemas come from `Adornment::Model::JSONSchema::Generator`, whose namer places nested
  models in OpenAPI components. Components are named last: a `$ref` holds a placeholder until every
  use of a model is known, because whether it needs `<Name>Input` and `<Name>Output` depends on all of them.
- **JSON in one step, when a gem offers it.** `ModelAdapter#text` asks adornment-model's `json_reader` or
  `json_writer` (nil without adornment-model-native) for what reads the whole body to an instance, or writes an
  output to text, in the adapter's casing. The handler and the output body ask once, at build. A nil from it, at
  build or for one text or output, means the way above, which gives every error: `Sources.body` checks the media
  type first, and a body read in one step is not looked through for overlong numbers, since the reader takes none.
- **JSON:API at the HTTP edge.** A resource is a Model class with a `JSONAPI::Resource[type:]`
  declaration; its relationships are the fields whose type is a resource (read from the IR into a
  frozen `JSONAPI::Definition`, once per class). adornment-api applies the 1.0 media type rules
  before the action, reads `include`/`fields` when an `Output` declares `selection: true`
  (validating them against the resource graph before the action runs), builds the document
  (`JSONAPI::Writer`, from validated instances) and documents it. The representation is part of
  the schema (`Output JSONAPI[Resource]`, a `JSONAPI::Document` value), not an `Output` option: the
  compiler turns it into a `JSONAPIBody`, which the handler, the serializer and OpenAPI recognize.
  `Body[JSONAPI[Resource]]` is the same value on the way in: `Body` unwraps it, and the compiler gives the
  parameter a `JSONAPI::RequestAdapter`, which flattens the document into the resource class's input and
  maps each error path back to its place in the document.
- **Parameter classes per source shape** (`PathParam`, `KeyedParam`, `ModelParam`, `BodyParam`)
  and a frozen table of pickers per source: the request path never branches on parameter kind.
- **Nodes per target kind** (`StubNode`, `SchemeNode`, `ClassNode`): stubs and schemes are
  decided at build time instead of a `stubs.key?` and `is_a?` check per resolution.
- **The query string memoized in the env**: parameters and `APIKeyQuery` schemes read it; the env
  is the one object both see (a scheme's public `call(request)` takes only the Rack request).
- **Compact options in `Param`**: see Build.
- **Plain-class annotation types**: each type has an ordinary Ruby initializer. Ruby checks
  positional and keyword arguments; core attaches and freezes the resulting value.

## Concurrency

The framework's compiled app is frozen; its per-request state is in the context and the env.
Application objects, such as a shared repository or a stub, are still the application's
responsibility: freezing the app does not make those objects safe for concurrent mutation. `spec/api/concurrency_spec.rb` serves concurrent requests on 8 threads.
Building apps concurrently is not supported (declarations are per fiber), and nothing needs it.

## Argument syntax

Markers take the type positionally: write `Query[Integer]`, not `Query[type: Integer]`.
Their explicit Ruby initializers reject unknown options. Method annotations use calls
(`Get "/items"`), while parameter markers use brackets (`Path[Integer]`).
