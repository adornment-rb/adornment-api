# Changelog

## 0.1.5 (2026-12-26)

- Needs adornment-core 0.1.3 and adornment-model 0.2.3.
- Ruby 4.1 is supported: the specs pass on it and CI runs them.
- `adorn`, a command that writes and reads apps (the README's "The adorn command"). `adorn new shop`
  writes an app that runs, with its first spec. `adorn generate resource book title:String 'price:Float, gt: 0'`
  adds `BooksRoutes` with its models, error, in-memory repository and specs, and mounts it;
  `adorn generate model` adds a model. `adorn routes` lists the operations of an app, and
  `adorn endpoint books` what each one of an endpoint takes, answers, fails with and requires.
- `Around()` above a method of a `Deps[]` class: the rest of the request runs inside the method's `yield`, and the
  method returns before the response is sent. It commits or rolls back a transaction, and gives a connection back
  to its pool: `def run = DB.transaction { yield }`. Every error of the action and of its output comes out of the
  `yield`, and what the method raises, a commit that fails, is the answer. `Raises` may stand above it. The
  response is written inside the `yield`: setting a header, a cookie or the status after it raises. See the
  README's "Around the request".
- Changed: an operation without tags is tagged with its class's name without `Routes` at the end, as it is
  without `Endpoint`: `Items` for `ItemsRoutes` (it was `ItemsRoutes`).
- Changed: a field of a type its source cannot carry is a boot error in a `Form`, `Header`, `Cookie` or `Query` model: a
  nested model or a `Map` (a query reads both), a list of them, a list in a cookie, an `AnyOf` without a
  `String` (or, in a query, a model or a `Map`), and what is not a `String` in a `mode: :strict` model, which
  converts no text. The app started, the document offered the field, and every value of it was a 422. Take an
  optional one out of the model, drop `mode: :strict`, or read the model from a `Body`. A model with a `validate` of
  its own is not checked: it may take any text.
- Removed: `JSONAPI.errors(errors, meta:)`, which put a list of Hashes in `{ errors: [...], meta: ... }` and
  was not used by the gem. Write that Hash where you called it.
- Fixed: a `mode: :strict` model in a JSON body refused every `Time` and `Date`, and the keys of a `Map` that are not
  Strings, though JSON has only text for them. The API reads them now as the model's `validate_json` does, in
  a `Body`, in a list of them, in a model inside another and in a JSON:API document. A class with a `validate` of
  its own is still read by that one.
- Fixed: infinity (`1e400`) and text that is not UTF-8 reached the action through an `Any`: a `Body[Any]`, an `Any`
  field of a model, a JSON:API attribute, a form field, a query. An action that answered with it ended in a 500. They
  are the 422 a typed value gives (`finite_number`, `string_unicode`), located at the first one.
- Fixed: a file sent to an `Any` of a form (`Form[Any]`, a list of them, a form model's field) reached the action as
  Rack's Hash of the part. It is a 422 `string_type`, as for a `String` field; files are an `Upload`.
- Fixed: a `Tempfile` in an `Any` field of an output was written as `"#<File:0x000...>"`. It is the 500 every object
  without a JSON form is.
- Fixed: an operation that reads a JSON:API `Body` and answers with something else served a `Content-Type` of
  `application/vnd.api+json` with parameters. It is a 415, as where the answer is JSON:API, and the document lists it;
  `App[json_api_negotiation: false]` turns it off.
- Fixed: the pointer of an error in a JSON:API request. A `null` among the links of a to-many
  relationship is named with its place (`/data/relationships/tags/data/1`, it was
  `/data/relationships/tags`), and an error about a whole related resource points at the resource
  (`/included/0`, or its link when only the link was sent), not at its `attributes`.
- Fixed: `Body[List[ItemIn]]` with an `ItemIn` that does not compile is reported with the model's own
  problem at boot, as `Body[ItemIn]` is.
- Fixed: a JSON body with many numbers just short of the limit of 10 000 digits kept a server busy for
  seconds: the search for a longer one started again at every digit (80 KB took 1.2 s). It now takes as long as
  the text is. With json 2, which reads comments, a quote in one hid a number over the limit.
- JSON bodies and responses can be read and written in one step by an add-on, when it is loaded before `App.new`:
  through adornment-model's `json_reader` and `json_writer`. What the add-on
  gives up on is read or written as before, with the same errors. adornment-model-native is one, in Rust.
- Faster: a query and a URL-encoded form are decoded in C, and a part with nothing to decode is not copied;
  a scalar parameter is validated by the method adornment-model generates for its type; a JSON body of more
  than 10 KB is looked through for overlong numbers in a few microseconds.
- Faster: the 422 for a request that does not fit. Its error is built without validating the details the
  app has just collected.

## 0.1.4 (2026-12-24)

An error's settings go in brackets, an error format of your own is a small class, and the OpenAPI
document has the descriptions of models, fields, responses and errors. Security has mutual TLS, a form
for the OAuth2 authorization code grant, sign-in from Swagger UI and `x-` fields on every scheme, and
refuses credentials it took before: another scheme than the one an `HTTPBase` names, and a NUL byte.

Two changes break an app that uses them: `Output OneOf[A, B]` is `Output AnyOf[A, B]`, and `status 404`
in the body of an error class is `HTTPError[status: 404]`. The other entries marked "Changed", and the
new errors at boot, can need a change too.

- Needs adornment-model 0.2.2 or later (it was 0.2.0).
- `App[swagger_ui_parameters:]`: Swagger UI's own settings that are plain data, in snake_case
  (`persist_authorization:`, `with_credentials:`, `doc_expansion:`, `filter:`, `try_it_out_enabled:`
  and fifteen more; the README lists them). Another key or a value of another type is an
  `ArgumentError`.
- `App[swagger_ui_init_oauth:]`: the OAuth2 client Swagger UI signs in as (`client_id:`, `scopes:`,
  `use_pkce_with_authorization_code_grant:` and Swagger UI's other `initOAuth` settings, in
  snake_case). With an `OAuth2AuthorizationCodeBearer` scheme that names a provider's pages, the
  Authorize button at `/docs` signs you in at Google or another provider.
  The shop example signs in at Google with `POST /auth/google`, which trades Google's token for the
  shop's session.
- `Security::OAuth2AuthorizationCodeRequestForm`: a dependency class that reads the token request
  of the OAuth2 authorization code grant (`grant_type`, `code`, `redirect_uri`, `client_id`,
  `client_secret` and PKCE `code_verifier`). `grant_type` must be `authorization_code`, and a
  `code_verifier` that is sent is 43 to 128 unreserved characters. Checking the code and the
  verifier stays with the application.
- Changed: `Output OneOf[A, B]` is `Output AnyOf[A, B]`. The body fits one of the schemas or more,
  and the document has said `anyOf` since 0.1.3. `AnyOf` is adornment-model's own
  (`Adornment::API::AnyOf` is `Adornment::Model::AnyOf`), so an output and a model field say it the
  same way. `OneOf` is removed: an endpoint that says it raises `NameError` when its class loads.
  A keyword in it (`AnyOf[A, B, in: [...]]`) is a boot error.
- Changed: an error's `status`, `headers`, `code` and `title` are given in brackets, as an app's and an
  endpoint's settings are: `class NotFoundError < Adornment::API::HTTPError[status: 404]; end`. The lines
  `status 404`, `headers ...`, `code ...` and `title ...` in the class body are gone: one is an
  `ArgumentError` ("given 1, expected 0") when the class loads. `from` stays in the body. A subclass sets
  them again the same way (`NotFoundError[status: 410]`). `HTTPError.headers_spec` is `HTTPError.headers`.
- An error class may override each of them, for all its errors (`def self.title = ...`, with `super`) or
  for one (`def title = ...`). What a class method returns is checked when the app is built. A `code` or
  `title` of an error's own is documented as text (the document gave the class's, which the body did not
  fit), and strict mode warns of a status of its own.
- `Output ..., description:` and `HTTPError[..., description:]`: what the OpenAPI document says of the
  response, instead of the status's reason phrase. When several errors share a status and one of them is
  described, it is a list of them by code; an `Output` and the errors of one status are both described.
- What a model's fields say of themselves is where OpenAPI looks for it (adornment-model has `title:`,
  `description:`, `examples:` and `deprecated:` on a `Field`, and `Adornment::Model[description:]`, since 0.2.2):
  a query, header or cookie model's `description` and `deprecated` are on each parameter; a JSON:API
  resource, its id and its relationships have theirs, as its attributes did; a form that one model is has
  the model's description. The description of a `Body[...]` is on the request body too, not in its schema
  alone.
  The shop example describes its models, fields, responses and errors this way.
- `Adornment::API::ErrorRenderer`, the base class of an error format. A subclass says what one
  error answers with (`body(error, context)`) and gives the JSON Schema of that answer
  (`schema(error_class, fields)`: a Hash, or a model class); the class does the rest of a
  renderer: status and headers, the JSON text, the 500 of a failed rendering, the components of
  the OpenAPI document and the app's casing. `App[error_renderer: ApiErrors.new]`; an example is
  in the README ("Your own format").
- The built-in renderers, `:default` and `:json_api`, are subclasses of it. What they answer and
  what they document is unchanged. Changed for a subclass of one of them: their private `body`
  takes the context too (`body(error, context)`), and `with_casing` copies the renderer instead
  of building a new one, so a subclass keeps its own settings.
- `Security::MutualTLS`: OpenAPI's fifth scheme type, `mutualTLS`. `env:` names the Rack env key the
  server puts the client's certificate under (`"puma.peercert"`); a request without one is a 401.
- `extra:` on every security scheme: its own `x-` fields in the OpenAPI document, such as
  `x-amazon-apigateway-authorizer`.
- Changed: `Security::HTTPBase` takes only the `scheme:` it names, in any case. It gave the action the
  credentials of any `Authorization` scheme; another one is a 401 now (`nil` with `auto_error: false`),
  as `HTTPBearer` and `HTTPDigest` do. To take several schemes, make one for each, with
  `auto_error: false`: an operation that requires two `Authorization` schemes can never be satisfied. A
  `scheme:` that is not one word (`"My Token"`) could match no request, and is an `ArgumentError`.
- Fixed: an API key in a header or a cookie, Basic credentials and a token with a NUL byte were taken as
  they were, where a parameter refuses one. They are a 401 now, like a key in the query was.
- Fixed: an error's field with a `key:` of its own (also in a model it holds) was sent under its Ruby name
  in an app without `casing:`, while the document had the key. It is sent under the key now, and
  `HTTPError#meta` has it. The keys `code` and `message` replaced the error's own under a `casing:`: a
  field that has one is a boot error.
- Fixed: an error whose detail is text in the binary encoding was a 500; it is written as UTF-8. An
  exception nothing maps, with a message in the binary encoding, UTF-16 or Latin-1, raised `NoMethodError`
  out of the app while it was logged; it is logged, and answered with a 500.
- Fixed: `raise OutOfStock.new(sku: "A-1"), "text"` ignored the text. It is the detail now.
- Fixed: an `HTTPError` without a status was sent with none (`HTTP/1.1 0` from Puma). It is a 500, with a
  line in the log.
- Fixed: an error with a status that never has a body (204, 304) was sent with a content type and
  documented with a body.
- New errors at boot, where a declaration had no effect or failed on a request: an `ExceptionHandler` that
  returns an error without a status or with a header of an unknown type; `from` and `ExceptionHandler` for
  what no mapping ever answers (an `HTTPError`, `ResponseValidationError`, `SystemExit`, a class that is
  not an exception).
- An exception the app answers with a 500 itself is in `env["rack.exception"]`, where the middleware of
  Sentry, Honeybadger and Rollbar looks for one; they saw none before. An `HTTPError` that is raised and
  an exception that is mapped are not there.
- An `ExceptionHandler` method may raise its declared error; it had to return it, and a raised one was a 500.
- Changed: strict mode warns of a subclass of a declared error, which the document does not list. It is
  answered as before; name it in `Raises` to document it.
- `docs/errors.md`: a guide to declaring, raising, handling and rendering errors, and to a format of your own.
- `docs/security.md` is a guide with a runnable example of every scheme, option and combination, and a
  table of OpenAPI's fields. The specs run it.

## 0.1.3 (2026-12-23)

Outputs are read by adornment-model, requests and responses are bounded and checked more
strictly, and the OpenAPI document is corrected. Entries marked "Changed" and the new boot
errors can need a change in an app that ran on 0.1.0.

What an endpoint returns.

- Requires adornment-model 0.2, which now reads what an endpoint returns (`validate_attributes`): an
  object or a Hash is read, validated and written in one pass, where adornment-api used to copy it
  into a Hash first. Valid responses are the same, and faster, most of all long lists.
  `App.new` takes longer, mostly because each output model gets its reading code when the app is
  built: 75 ms for the shop example where it was 62, 128 ms for 200 endpoint classes where it was
  110 (Ruby 4.0.5 without YJIT).
- Changed, for outputs only:
  - A Hash with a field under both its Symbol and its String key gives the Symbol's value (it was the
    String's).
  - `Unset` under one of a Hash's keys means the key is not there, so the field's other key is tried.
  - An invalid output's `input` is read from the returned object again when it is asked for.

What a request can make the server do.

- A JSON:API request body is read in time that grows with its size. A body whose resources link
  to each other along more chains than its size allows is a 422 (`too_many_resources`, at
  `included`): a resource is read once for every chain of relationships that leads to it, and
  nine people who are all friends of each other took 27 seconds. The allowance is 10 000 reads and
  4 more for each included resource; a body that was read in reasonable time is read as before.
  A chain of included resources deeper than the class's `max_depth` is the model's
  `depth_exceeded` at any length, where a long one overflowed the stack.
- `include` follows at most 64 relationships in one path and lists at most 256 paths; more is the
  400 of an unknown relationship. A long path overflowed the stack. `include` and `fields[TYPE]`
  that are not UTF-8 text are that 400 too (they were a 500).
- A path value, a route with letters outside ASCII, a header value and a scheme's credential are
  UTF-8 text when a server passes them as bytes: `/caf%C3%A9` reaches a
  `Path[String]` and the route `/café`, where both were refused (422 `string_unicode`, 404).
  Bytes that are not UTF-8 are still refused.
- Changed: every security scheme an operation needs is asked for its credential before any
  parameter is validated, any body parsed or any dependency built, also a scheme that only a
  dependency takes or that is listed after a dependency. A request without credentials is a 401
  whatever else is wrong with it; it was a 422 when a dependency's parameter was invalid too.
  Requests with credentials are answered as before.
- An action or a dependency that raises a `ScriptError` (`NotImplementedError`, `LoadError`) or
  overflows the stack is answered and logged like any other unhandled exception (raised in
  strict mode); it used to reach the server. Signals, `exit` and `NoMemoryError` still pass.
- `error_renderer: :json_api`: a validation error for input with a number JSON cannot write
  (`1e400` is read as infinity) is the 422, with the number as `"Infinity"` in `meta.input`; it
  was a 500.
- Changed: `error_renderer: :json_api` repeats a rejected input in `meta.input` only when it is a
  String (its first 200 characters), a number or a boolean. An object or a list is not repeated (a
  whole request body came back in the error), a missing field repeats nothing, and an uploaded
  file is `"<file>"`, where the part's headers and a Ruby object were written. The document says
  so: `meta.input` is a string, a number or a boolean.
- A JSON number of more than 10 000 digits is a 422 `json_invalid` before the body is parsed: a
  megabyte of digits took the parser 0.2 seconds, two thousand times what the same size of text
  takes. The same digits inside a JSON String are text, as before.
- A NUL byte in a path value, a header value, the query string, the `Cookie` header or a form body
  (an uploaded file's name too) is a 422; it reached the action. JSON text is not touched.
- JSON:API request bodies: a second `included` resource with the type and id of an earlier one is
  a 422 (`duplicate_resource`, one error for a resource however often it is repeated); the first
  one was read and the second ignored. A lenient document
  still reads the first. A resource identifier without an id finds no included resource; it used
  to find an included resource without an id.
- Basic authentication takes UTF-8 credentials (`üser:pässword` was a 401) and refuses what is
  not Base64 (`dTpw!!@@` was read as `u:p`). A credential of spaces, and `Authorization: Bearer`
  with no token, is a missing credential: a 401, or `nil` with `auto_error: false`
  (`OAuth2PasswordBearer` gave the action an empty token). So is a credential that is not UTF-8
  text.
- A `multipart/form-data` part that Rack's parser cannot read (one without a name) is a 422
  `form_invalid`; it was a 500.

What a response can carry.

- A header value with a line break or a NUL is never sent: a declared or undeclared header, an
  error's header, the URL of an `Output Redirect` and the challenge of a `NotAuthenticated` are a
  500 with a line in `rack.errors` instead (a server would read what follows the line break as
  another header). A scheme whose challenge is not one line (`HTTPBasic.new(realm: "a\nb")`) is
  an `ArgumentError`.
- An `Any` output field with a value JSON cannot hold is a 500 that names the operation
  (`ResponseValidationError`): `NaN`, a String that is not UTF-8 text, and an object that was
  written as its `to_s` (`"#<Order:0x000...>"` in a 200). Plain data, numbers, Symbols, Times,
  Dates, model instances and objects with a `to_json` of their own are written as before.
- `Output File` takes a String, an IO, a list of Strings or another Rack body. A Hash, a list of
  other things, a Range, a Set and a Struct were handed to the server as the body; they are a 500.
- The message of a logged exception is one line: a line break or another control character in it
  is written as its escape, so a message that repeats what a client sent cannot start a log line.

Declarations.

- Changed: `scopes:` that nothing can check are a boot problem. `Security[SCHEME, scopes: [...]]`
  on a scheme itself (a scheme reads the credential, it compares nothing), and scopes on a
  dependency that does not take `SecurityScopes`, and builds none that does, documented a
  requirement no code enforced. Declare them on a dependency that takes `SecurityScopes` and
  compares them with what the token grants. Scopes on a `StubDep` are left alone.
- Changed: a `from` mapping belongs to the apps that use its error class: the errors an app's
  operations and dependencies declare, the return types of its handlers and the built-in ones.
  It used to convert for every app in the process, so one app's error class changed what another
  app answered, and two apps could not map one exception differently. An exception whose mapping
  is on a class the app does not declare is now an unhandled exception (a 500; raised in strict
  mode), and the log line names the mapping that was left out. `Raises SomeException` still
  finds its mapping wherever it is declared.
- `Output X, headers: "X-Total"` (anything but a Hash of name => type) is a boot problem with its
  place; it was a `TypeError` from inside the compiler. A header name must be one HTTP allows.
- The docs page loads one exact version of Swagger UI (`swagger-ui-dist@5.36.0`), each file with
  its Subresource Integrity hash; it loaded whatever `@5` was that day, to run on the API's own
  origin. The README says that `/docs`, `/openapi.json` and the OAuth2 redirect page are public
  whatever the app's dependencies require, and how to turn them off.
- How a path is matched (decoded segments, empty ones skipped) is documented, with what that means
  for a proxy rule that compares the raw path.
- The shop example bounds its page numbers (`le: 100_000`): `?page=` with twenty digits was a 500
  from the action's arithmetic.

The OpenAPI document. It describes the same API as before, more exactly; some names in it change, so a client
generated from it may too.

- Component names: a model that reads and writes alike is one component, used as an input and an output, not two
  (`Address` and `Address_6`). `<Name>Input` and `<Name>Output` also when only a model nested in it differs, and for
  models of errors, of JSON:API meta and of query parameters. Two schemas of one name are `<Name>` and `<Name>_2`.
  Characters OpenAPI does not allow in a name are `_`, where the `$ref`s to it were broken.
- Fixed: building the document could loop for ever when a schema's name was already taken.
- Fixed: an error with the status of an `Output` replaced the output's description. Both are documented.
- Several errors of one status are `anyOf`, not `oneOf`, which refused a body that fits two of them. An error of the
  app's with a built-in error's code no longer takes its component (JSON:API error renderer).
- `security`: schemes that must all be sent are one requirement, not alternatives. A scheme with
  `auto_error: false` is optional, and documents no 401 (Basic does: it refuses malformed credentials).
- `GET /items/{id}` and `DELETE /items/{item_id}` are one path, as OpenAPI requires. A path parameter with
  `include_in_schema: false` is documented all the same.
- Fixed: a form model with a model nested in it had `$ref`s to nothing.
- Defaults are shown as a request sends them, in the body's casing, and those of Date and Time parameters too.
- The 406 and 415 that JSON:API operations may answer are documented, both on every operation with a JSON:API
  `Output`: the 415 answers the `Content-Type` header, also where no body is read.
- `Output OneOf[A, B]` is `anyOf`, not `oneOf`, which refused a body that fits two of the schemas: a model with
  fewer fields takes what one with more writes. The shop example's `GET /users/{id}` answered a body its own
  document refused.
- An endpoint class named `Endpoint` is tagged `Endpoint`, not with an empty name. `OneOf[A, A]` is `A`.
- `Operation id:` on a method with several verbs (`Route %i[put patch]`) gets the verb, `save_put` and
  `save_patch`, as generated ids do; it was a "duplicate operationId" boot error.
- A header parameter named `Accept`, `Content-Type` or `Authorization` is left out of the document, which OpenAPI
  tells a reader to ignore there. The action reads it as before.
- A JSON:API request's relationship says which linked resources must be in `included`: those of a class with
  required fields, which a 422 asks for when only the identifier is sent.
- Boot errors, each for a declaration that was accepted and then documented wrongly or not served as declared:
  - `examples:`, `json_schema_extra:` and `Operation extra:` values that are not plain data (an object was written
    as `"#<Object:0x…>"`, differently on every boot);
  - `Output selection: true` together with a `Query` parameter named `include`, `fields` or `fields[...]`, which
    both read the same text;
  - one path segment declared with two types, by the action and by a dependency (`Path[Integer]` and
    `Path[String, max_length: 3]`): the document describes it once;
  - an `Output` with a body on a status that has none in HTTP (1xx, 204, 304): the body was sent after a 204;
  - a required scope that the OAuth2 scheme's flows do not declare. A scheme that declares no scopes is left alone.
- Boot errors: `Operation`, `info:` and `servers:` values that OpenAPI cannot hold (a description that is not a
  String), and one path for two of `openapi_url:`, `docs_url:` and `swagger_ui_oauth2_redirect_url:`, where one page
  replaced the other. A scheme's `scheme_name: ""` is an `ArgumentError`: it was an empty key in the document.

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
