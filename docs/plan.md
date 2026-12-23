# Plan: bugs found by the audits of 2026-12-23

What two audits found and what has to be true when each item is fixed.

Status, 2026-12-23: the items are done and in version 0.1.3, but for what is listed below as left
open. R1 to R11 and L1 to L11: D1 to D8
were taken as suggested, and the limits are internal, in `lib/adornment/api/limits.rb`. O1 to O16
were fixed and reviewed (`reports/adornment-api-openapi-fix-review.md`). S1 to S12: S3, S4, S5, S7
and S8 are boot errors for declarations that were accepted before; S10 is a sentence in the
relationship's description, because a schema cannot tie an identifier to an included resource.

Left open in the runtime items:

- L1: a model instance in an `Any` output field is still written whole. The model dumps it
  before the api's writer sees it, and `spec/api/casing_spec.rb` describes it as wanted.
- L6: no limit on the size of a body. A number nobody can change either breaks an application
  or protects nothing; a number somebody can change is an `App[...]` option, which D2 leaves to
  a decision. The README says the server sets it. The digits of a JSON number are limited
  (10 000); an Integer read from a form body is not (the conversion is the model's).
- The note under R8: `Body[Any]` still passes infinity and invalid UTF-8 to the action.

Left open in the document:

- A JSON:API `Body` without a JSON:API `Output` does not negotiate, so it answers no 415.
- An optional scheme on an operation that declares a 401 of its own is documented as required:
  the framework cannot tell why the 401 is raised. `Operation extra: { security: }` overrides it.

The two closing specs exist:

- `spec/api/hostile_requests_spec.rb`: about 14 000 requests to every operation of the five
  fixture apps. It found four more defects, all fixed: a credential or a header list that is not
  UTF-8 was a 500, a multipart part without a name was a 500 (from Rack's parser), and a resource
  included 50 000 times took 0.9 seconds and got an answer three times the size of the request.
  The shop example's page number had no upper bound (a 500).
- `spec/api/response_contract_spec.rb`: every operation asked the way its document says, every
  answer held against the document. It found two more: `Output OneOf[A, B]` was `oneOf`, which
  refused what the shop's own `GET /users/{id}` answers (now `anyOf`), and a JSON:API operation
  without a body answers a 415 its document did not list.

What was run on the release is in [testing.md](testing.md#latest-check).

- The runtime audit covered everything that runs per request: routing, request reading, security,
  dependencies, errors, responses, JSON:API. Items R1 to R11 and L1 to L11.
- The OpenAPI audit covered the generated document. Items O1 to O16 and S1 to S12.
- Measured on Ruby 4.0.5 without YJIT, Rack 3.2.9, Puma 8.2.0, adornment-model 0.2.0,
  adornment-core 0.1.1, on the working tree of branch `read-output-through-model`.
- The full reports and the probe scripts are in the monorepo's `reports/` folder, outside this
  repository: `adornment-api-audit.md`, `adornment-api-openapi-bugs.md` and
  `adornment-api-audit-probes/`.

Each item says what happens today, what is wanted, and when it is done. It does not say how.

## Rules for every item

- The user API does not change: no declaration that works today stops working, unless the item
  says so under "Decide first".
- Each fix has a spec that fails when the fix is reverted.
- Specs pass on Ruby 3.3, 3.4 and 4.0, each with and without YJIT, and on Rack 2 and Rack 3.
- The allocation spec and the benchmarks of the request path show no slower case, or the cost is
  stated.
- Items marked "read only" were found by reading the code and not run. Reproduce them first.

## What must hold when the plan is done

These six statements are the point of the plan. Every item below is a place where one of them
does not hold today.

1. **No request makes `App#call` raise in non-strict mode.** Every answer comes from the app's
   renderer and has a status and a shape the document lists.
2. **Every String an action receives is UTF-8 text.** Bytes that are not valid text are refused
   once, with a 422 (a 400 for `include` and `fields`), wherever they arrive: path, query, header,
   cookie, body.
3. **The work for a request is bounded by its size.** Time grows linearly with the request, and
   depth is limited before the stack is.
4. **A request without credentials gets a 401** before anything about its content is reported.
5. **An app behaves by what it declares.** A class the app never names does not change its
   answers or stop it from booting.
6. **The document says what the runtime does.** Every status an operation can answer is in the
   document, and every real body fits the schema the document gives for it.

## Order

1. R1 and R2: a client can stop the server with one small request.
2. R3: ordinary production requests fail.
3. R4, R5, R8, R9: the exception boundary, authentication first, two 500s a client can cause.
4. R6, R7, R10, R11 and L1 to L11.
5. O1 to O16 and S1 to S12. O1, O2 and O3 go together.

## Decide first

These change behaviour somebody may rely on, or need a number. Each names the item it blocks.

| # | Question | Blocks | Suggested |
|---|---|---|---|
| D1 | The limits: include path depth, number of include paths, resource expansions per JSON:API body | R1, R2 | depth 64 (the model's own limit), and numbers far above any real document |
| D2 | Are the limits internal, or an `App[...]` option? An option is an addition to the API | R1, R2, L6 | internal first |
| D3 | A `from` mapping on an error class no operation declares: does it still convert? Today it does, for every app in the process | R7 | no; the exception becomes a 500, as the strict-mode warning about undeclared errors already implies |
| D4 | `scopes:` that nothing checks: a boot problem always, or only under `lint`? | R6 | always |
| D5 | The JSON:API error renderer's `meta.input`: restrict it, or remove it? | R10, R8 | restrict to JSON scalars |
| D6 | Are `/docs` and `/openapi.json` public when the app has app-level security? | R11 | stay public, and say so in the README |
| D7 | Refuse NUL bytes in text from the path, query, headers and cookies? | L5 | yes |
| D8 | Should a non-canonical path (`//admin/users`, `/%61dmin/users`) still match? | L7 | keep matching, and document it |
| D9 | Security in the document when an operation needs two schemes: the runtime needs both, the document says either (open since the October audit) | O7 | document what the runtime does |

## Runtime, high

### R1. JSON:API request bodies: the work grows factorially with `included`

Today, for `Body[JSONAPI[Person]]` where `Person` has `friends: List[Person]`, and a body with
*n* people in `included`, each a friend of all the others:

| People | Request | Time |
|---|---|---|
| 7 | 2.1 KB | 0.22 s |
| 8 | 2.6 KB | 2.1 s |
| 9 | 3.1 KB | 27 s |

Two types that list each other do the same (`Article.tags` and `Tag.articles`, 5 of each,
2.3 KB: 0.7 s). `JSONAPI[X, lenient: true]` needs no linkage at all: 9 included people and no
relationships, 554 bytes, 8.5 s. The reader expands a linked resource again on every path that
reaches it.

Wanted:
- The time to read a body grows linearly with its size, or the body is refused with a 422 when
  its expansion would pass a limit (D1).
- What the action receives for a body that is accepted does not change.
- Lenient mode has the same bound.

Done when the three documents above answer in under 100 ms each, the specs of JSON:API requests
pass unchanged, and a spec with a time budget fails on today's code.

### R2. Deep input overflows the stack

Today, both raise `SystemStackError`, which leaves the app:

- `GET /people/1?include=boss.boss.boss...` with 500 segments (2.5 KB), on an operation with
  `selection: true` whose resource links to its own type.
- A body for `Body[JSONAPI[Person]]` with 1000 `included` people, each the `boss` of the next
  (90 KB). With 200 or 500 the model answers a 422 `depth_exceeded` (limit 64); with 1000 the
  stack overflows before the model sees it.

Puma answers with its own page, in development mode with the message and the backtrace.

Wanted:
- An include path longer than the limit, or more paths than the limit, is the 400 that an unknown
  relationship gets today.
- A chain of included resources deeper than the model's limit is the same 422 at any length.

Done when both requests get those answers at 10 000 segments and 10 000 resources, inside a
thread with a small stack as a server uses.

### R3. Non-ASCII path values and header values are rejected

Today, under Puma (rack-test and `Rack::MockRequest` behave the same):

```
GET /raw/plain        -> 200, the action receives "plain" in ASCII-8BIT encoding
GET /raw/caf%C3%A9    -> 422 "unable to parse raw data as a unicode string"
GET /caf%C3%A9/1      -> 404   (the route is Get "/café/{id}")
X-Name: café          -> 422 for Header[String]
```

Servers pass the path and header values as binary Strings. Query strings, cookies and JSON bodies
are fine.

Wanted:
- A percent-encoded or raw UTF-8 path value reaches `Path[String]` as UTF-8 text.
- A route template with a non-ASCII static segment matches.
- A UTF-8 header value reaches `Header[String]`, and a security scheme, as UTF-8 text.
- Every String from the path and from headers has UTF-8 encoding, ASCII ones too.
- Bytes that are not valid UTF-8 are still a 422 (`string_unicode`).

Done when specs cover `café` as a path value, as a static segment and as a header value, with the
env Strings in binary encoding as a server passes them.

## Runtime, medium

### R4. Exceptions that are not `StandardError` leave the app

Today `raise NotImplementedError` in an action goes to the server. Puma answers with the message
and the backtrace in development mode, and with an empty 500 and no content type in production
mode. Nothing is logged by the app. `SystemStackError` does the same.

Wanted: `ScriptError` and `SystemStackError` are answered and logged like any unhandled
exception: the renderer's 500 in non-strict mode, raised in strict mode. `Interrupt`,
`SystemExit`, `SignalException` and `NoMemoryError` still pass through. Multipart temp files are
still removed.

Done when a spec shows the 500 body and the log line for both classes, and one shows that
`Interrupt` passes.

### R5. Validation runs before authentication when a dependency parameter is invalid

Today, for an operation with `pager: Dep[Pager]` (which reads `page: Query[Integer, ge: 1]`) and
`user: Dep[User]` (which reads a bearer token), with no credentials sent:

```
POST /order/1         {"n": 1}      -> 401
POST /order/x?page=0  {"n": "zz"}   -> 422, with the errors of page, of the path id and of the body
```

In the first request the `Pager` constructor also runs before the 401.

Wanted: every security scheme the operation needs is checked before any parameter is validated
and before any dependency is built. A request without credentials is a 401 whatever else is wrong
with it, and its body is not parsed.

Done when both requests above are a 401 and no dependency constructor has run, and the order of
errors for authenticated requests has not changed.

### R6. `scopes:` are not enforced unless a dependency reads `SecurityScopes`

Today both of these answer 200 to any bearer token, and the document says `admin` is required:

```ruby
Params token: Security[OAUTH, scopes: ["admin"]]
Params user: Security[Plain, scopes: ["admin"]]   # Plain takes the token, not SecurityScopes
```

The framework cannot check a token, so it cannot enforce scopes itself. It can know at boot that
nothing will.

Wanted: scopes declared on a target whose dependency chain never takes `SecurityScopes` are a
boot problem that names the operation and the scopes (D4). The README says who checks scopes.

Done when both declarations above are refused at boot, the README's JWT example still boots, and
the README section on scopes says that a dependency must compare them.

### R7. `from` mappings are global to the process

Today:

- A class `Unrelated < HTTPError` with `from ZeroDivisionError` makes an app that never names it
  answer `402 {"code":"unrelated"}` when an action divides by zero. The 402 is not in its
  document.
- A second class with `from` for the same exception makes `App.new` fail for every app in the
  process, also for apps that use neither: `SharedBoom mapped 2 times`.

Wanted: an app's mappings come from the error classes it declares (`Raises`, `raises:`, a
dependency's `Raises`, the return types of its `error_handlers`). A class it does not declare
neither converts an exception for it nor stops it from booting (D3). Two apps in one process may
map the same exception to different errors.

Done when both cases above are specs, and no spec needs to define fresh exception classes to stay
clear of other specs.

### R8. JSON:API error renderer: a non-finite number in the input gives a 500

Today, with `error_renderer: :json_api` and the body `{"n": 1, "f": 1e400}` for a `Float` field,
the answer is a 500 (`Infinity not allowed in JSON`); the default renderer answers the correct
422. `{"n": {"a": 1e400}}` and `[1e400]` do the same. The JSON parser reads `1e400` as infinity
and the renderer echoes the input.

Related: `Body[Any]` passes infinity and invalid UTF-8 to the action, and returning them in an
`Any` output field is a 500.

Wanted: a validation error is a 422 under every renderer, whatever the input was.

Done when the three bodies above are a 422 under both renderers.

### R9. `include=%ff` and `fields[people]=%ff` give a 500

Wanted: the 400 that an unknown relationship or field gets. Done when both are specs.

### R10. JSON:API error renderer echoes input it should not

Today `meta.input` carries:

- for a missing field, the whole parent object: `{"password": "hunter2"}` without `n` answers
  `"meta":{"type":"missing","input":{"password":"hunter2"}}`;
- for a file part sent to a `Form[String]` field, Rack's part Hash:
  `"tempfile":"#<File:0x00000001253784a0>","head":"Content-Disposition: ..."`;
- strings of any length (100 KB in, 100 KB out).

The default renderer echoes no input.

Wanted (D5): nothing is echoed for a missing field; only JSON scalars are echoed; long strings
are cut; a file is named as a file, without the object or the part headers. The document's schema
for `meta.input` says the same.

Done when the three cases are specs and the documented schema matches the answers.

### R11. Docs page: unpinned CDN scripts, and the docs ignore the app's security

Today:

- The docs page and the OAuth2 redirect page load `swagger-ui-dist@5` from a CDN: a floating
  version, no integrity hash. That script runs on the API's own origin.
- `App[dependencies: [KEY]]` does not cover `/docs` and `/openapi.json`: without a key an
  operation is a 401 and both pages are a 200. Both are on by default.

Wanted:
- The three tags name an exact version and carry an integrity hash.
- The README says the docs pages are public and how to turn them off (D6).

Done when a spec pins the version and the hashes in the page, and the README has the sentence.

## Runtime, low

Each is done when a spec shows the wanted behaviour.

| # | Today | Wanted |
|---|---|---|
| L1 | An `Any` output field given a model instance writes all of it, fields a typed output would drop included; an arbitrary object is written as its `to_s`; `NaN` or a binary String is a 500 | a value that is not a JSON value is a response validation error with the operation's label |
| L2 | CR, LF and NUL pass in response header values, in an `Output Redirect` URL and in a `NotAuthenticated` challenge. Puma mangles them; another server may not. In non-strict mode an undeclared header is logged and still sent | such a value is a response validation error |
| L3 | Basic auth answers 401 to non-ASCII credentials (`üser:pässword`), and ignores junk inside the Base64 (`dTpw!!@@` is `u:p`) | valid UTF-8 credentials are accepted; malformed Base64 is a 401 |
| L4 | `X-Key: " "` counts as a key | a blank value is a 401 |
| L5 | NUL bytes pass String validation in the path (`%00`), query, cookies, JSON and upload file names | D7 |
| L6 | No limit of the framework's own on the body size, on the digits of an `Integer` (1 000 000 digits: 0.2 s) or on `included` | D2 |
| L7 | `//admin/users`, `/admin//users`, `/admin/users//` and `/%61dmin/users` reach `Get "/admin/users"`; `%2F` inside a value becomes `/` | D8 |
| L8 | `Output File` accepts anything with `each`: a Hash or `[1, 2]` becomes the body | a String, an IO or a body of Strings; anything else is a response validation error |
| L9 | `Output X, headers: "X-Total"` is a raw `TypeError` at boot | a boot problem with the place |
| L10 | Duplicate `included` resources are accepted. Read only: the first one wins, and an identifier without an id binds to the first included resource without an id | duplicates are a 422; a missing id matches nothing |
| L11 | Read only: an exception message with a line break forges lines in `rack.errors` | control characters in the message are escaped |

## OpenAPI, high

### O1. One model as input and output gets two components

Today a model used as `Body[Same]` and `Output Same`, with equal schemas in both directions, is
`Same` and `Same_6`. The number is the count of components so far, so an unrelated operation
renames it. This is in the released 0.1.0 too.

Wanted: one component when the two schemas are equal; `SameInput` and `SameOutput` when they
differ. A name never depends on other operations.

### O2. The input/output split misses nested, error and meta models

Today:

- `Outer` has a field `Inner`, and `Inner` differs by direction. `Inner` is split correctly, but
  `Outer` is `Outer` and `Outer_1`.
- A model that is a field of an `HTTPError` and also a `Body` is `Nested` and `Nested_7`. A
  JSON:API document's `meta:` model likewise (read only).
- A model used as `Query[Filters]` and `Output Filters` gives only `FiltersOutput`.

Wanted: a model is split when its schema, nested models included, differs by direction, wherever
it is used. A name ends in `Input` or `Output` only when both exist.

O1 and O2 are fixed together: reusing one name for O1 alone would make `Outer` point at
`InnerInput` in responses.

### O3. `App.new` can hang

Today a `Thing` used as body and output, plus a class named `Thing_3` in the same operation,
makes `App.new` loop forever: the name it retries is already taken.

Wanted: naming always ends, and two classes never share a component.

O1 to O3 are done when no component name has a counter in it for the fixture apps and the shop
example, every `$ref` resolves, and the three cases are specs.

### O4. An error response replaces a declared `Output` of the same status

Today `Output Problem, status: 422` on an operation with parameters documents only the validation
error; `Problem` is not in the document. Same for `status: 500`; read only for 401 and for a
status a `Raises` error has.

Wanted: the document lists every body the status can have. Done when the real bodies of both
kinds fit the documented 422.

### O5. `oneOf` for several errors at one status rejects real responses

Today, with the default renderer, a custom 422 with fields on an operation with parameters fails
its own documented schema, because the schemas for an error without fields and for the validation
error also match it. A 409 shared by an error with fields and one without fails the same way.

Wanted: every real error body fits the schema documented for its status. Done when a spec sends
each error of a shared status and validates its body against the document.

### O6. JSON:API renderer: an error code equal to a built-in one

Today a declared error whose code is `validation_failed` is documented as the built-in validation
error. Read only for `bad_request` and `not_authenticated`.

Wanted: either such a class is a boot problem, or both are documented.

### O7. Security in the document contradicts the runtime

Today:

- Two required schemes are documented as "either one"; the runtime answers 401 unless both are
  sent.
- A scheme with `auto_error: false` is documented as required, with a 401; the runtime answers
  200 without it.

Wanted (D9): the document says what the runtime does.

## OpenAPI, medium

| # | Today | Wanted |
|---|---|---|
| O8 | `Get "/items/{id}"` and `Put "/items/{item_id}"` give two path items for one path | one path item, or a boot problem |
| O9 | `Path[String, include_in_schema: false]` leaves a template variable without a parameter | a boot problem, or the parameter is documented |
| O10 | Component names and `$ref`s take an `Operation id:`, a non-ASCII method or path name, an error `code` and a `scheme_name` as they are: `Body_my op/1 é`, `Error_out of stock/1` | every key matches `^[a-zA-Z0-9._-]+$` and every `$ref` resolves, or the declaration is a boot problem |
| O11 | `Form[Model]` with a nested model leaves a `#/$defs/...` reference that resolves to nothing | every `$ref` resolves |
| O12 | Under `casing: :camel` a `Body[Model, default: ...]` default is written in declared names next to a camelCase schema. A model field's default has the same problem in adornment-model, and a map default breaks its own `propertyNames` | a documented default fits the schema beside it. The second half is adornment-model's |
| O13 | `Operation summary: 123`, `deprecated: "yes"`, `tags: [1]`, `info: { summary: 1 }` and `servers: [{ description: nil }]` give an invalid document; `tags: "x"` is a raw `TypeError` | each is a boot problem with the place |
| O14 | `docs_url` equal to `openapi_url` (or the redirect URL equal to `docs_url`) silently replaces one page with the other | a boot problem |
| O15 | `pattern: /\Aab\h+\z/` is written as `^ab\h+$`, which is not a valid pattern; `/i`, `/x` and `/m` are dropped. In adornment-model | a pattern that cannot be written for the document is left out or refused; never a wrong one. adornment-model's |
| O16 | The 406 and 415 of JSON:API negotiation are not in `responses` | both are documented where the operation can answer them |

O4 to O16 are done when each is a spec and the document of every fixture app is valid OpenAPI
3.1 with no unresolved reference.

## OpenAPI, small

| # | Today | Wanted |
|---|---|---|
| S1 | An endpoint class named `Endpoint` gets the tag `""` | no empty tag |
| S2 | `Query[Date, default: ...]` documents no default; a `Body[Model, default: ...]` holding a Date loses its whole default | the default is documented |
| S3 | `examples: [Object.new]` and `Operation extra:` values are written with `to_s`, so the document differs on every boot | a value that is not a JSON value is a boot problem |
| S4 | `selection: true` with the action's own `include` or `fields` query parameter drops the JSON:API parameters without a word | a boot problem |
| S5 | A path parameter declared by the action and by a dependency with different types: both are validated, the first is documented | a boot problem, or one documented type that is true |
| S6 | `OneOf[A, A]` is a `oneOf` no value satisfies | a boot problem |
| S7 | `Output Out, status: 204` documents a body and the runtime sends one; same for 304 and 1xx | a boot problem |
| S8 | `Security[OAUTH, scopes: ["write"]]` is accepted when the flow declares only `read` | a boot problem |
| S9 | `Operation id:` on a multi-verb `Route` is always a duplicate operationId | such a route can have ids |
| S10 | The request schema accepts a relationship as `{type, id}` alone; the runtime answers 422 when the related class has required attributes and is not in `included` | the schema and the runtime agree |
| S11 | Names from counters: `ArticleCollectionDocument_8`, `Model1`, `AAGet2032` | names that do not depend on order (with O1 to O3) |
| S12 | `accept`, `content-type` and `authorization` header parameters are documented, though tools ignore them | a boot problem, or left out of the document |

## Two specs that keep this fixed

They are part of the plan, not an extra. Each would have caught a group of the items above.

- **Hostile requests.** A set of requests run against the fixture apps: bad encodings, non-finite
  numbers, deep and wide JSON:API bodies, long include paths, file parts in text fields. For each:
  `App#call` does not raise, the status is one the document lists, and the request ends within a
  time budget. Covers statements 1 to 3: R1 to R4, R8, R9.
- **Contract.** Every response of the fixture apps is validated against the schema the document
  gives for it, and every document against OpenAPI 3.1, with a schema validator as a development
  dependency. Covers statement 6: O4, O5, O10, O11, O16, R10.

## Not checked by the audits

Ruby 3.3 and 3.4, YJIT, Rack 2, servers other than Puma, the dry integration at runtime,
validation plugins, custom error renderers, file and streaming bodies under a server, class
reloading, memory use. The gem's own spec suite was not run during the audits.
