# Errors

How an application says that something went wrong: [declare](#declare) an error, [raise](#raise) it,
[handle](#handle) the exceptions of your own code, choose what the client [receives](#render), and
write a [format of your own](#your-own-format).

- [In short](#in-short)
- [Declare](#declare): [settings](#settings), [fields](#fields), [share and override settings](#share-and-override-settings)
- [Raise](#raise): [detail, place and headers](#detail-place-and-headers), [what an action raises](#what-an-action-raises),
  [refuse the input yourself](#refuse-the-input-yourself)
- [Handle](#handle): [`from`](#from), [`ExceptionHandler`](#exceptionhandler), [which mapping answers](#which-mapping-answers),
  [everything else](#everything-else)
- [Render](#render): [the default format](#the-default-format), [JSON:API](#jsonapi), [built-in errors](#built-in-errors)
- [Your own format](#your-own-format): [body and schema](#body-and-schema), [where the error is](#where-the-error-is),
  [one model for every error](#one-model-for-every-error), [what the class does](#what-the-class-does)
- [In the document](#in-the-document)
- [Strict mode and the log](#strict-mode-and-the-log), [checks when the app is built](#checks-when-the-app-is-built), [tests](#tests)

## In short

| You want to | Write |
|---|---|
| answer 404, 409, ... from an action | `class SoldOut < Adornment::API::HTTPError[status: 409]; end`, `Raises SoldOut`, `raise SoldOut` |
| give the client data about it | a field of the error: `Field String` above `attr_reader :sku` |
| answer an exception of your own code | `from Warehouse::Empty` in the error class |
| the same, with a condition or the request | an `ExceptionHandler` method, in a class of `App[error_handlers:]` |
| answer in JSON:API | `App[error_renderer: :json_api]` |
| answer in your own format | `App[error_renderer: MyFormat.new]`, a subclass of `Adornment::API::ErrorRenderer` |

The examples run as they are, in this order (`spec/api/errors_guide_spec.rb` does it), on these
models:

```ruby
require "adornment/api"

class ItemIn
  include Adornment::Model[]

  Field String, min_length: 1
  attr_reader :name

  Field Integer, ge: 1, default: 1
  attr_reader :quantity
end

class ItemOut
  include Adornment::Model[]

  Field String
  attr_reader :name
end
```

## Declare

An error is a class with a status. `Raises` names it above the action, which puts it in the OpenAPI
document, and `raise` answers with it:

```ruby
class ItemNotFound < Adornment::API::HTTPError[status: 404]; end

class NameTaken < Adornment::API::HTTPError[status: 409, title: "Name taken", description: "Another item has this name"]
  Field String
  attr_reader :value

  def detail = "#{value} is taken"
end

class ItemsRoutes
  include Adornment::API::Endpoint

  Get "/items/{name}"
  Output ItemOut
  Raises ItemNotFound
  Params name: Path[String]
  def show(name:)
    raise ItemNotFound unless name == "lamp"

    { name: name }
  end

  Post "/items"
  Output ItemOut, status: 201
  Raises NameTaken
  Params item: Body[ItemIn]
  def create(item:)
    raise NameTaken.new(value: item.name) if item.name == "lamp"

    { name: item.name }
  end
end
```

```bash
curl localhost:9292/items/lamp                          # 200  {"name":"lamp"}
curl localhost:9292/items/desk                          # 404  {"code":"item_not_found","message":"Not Found"}
curl --json '{"name":"lamp"}' localhost:9292/items
# 409  {"code":"name_taken","message":"lamp is taken","value":"lamp"}
```

```json
{
  "POST /items 409": {
    "description": "Another item has this name",
    "content": { "application/json": { "schema": { "$ref": "#/components/schemas/Error_name_taken" } } }
  },
  "Error_name_taken": {
    "type": "object",
    "title": "NameTaken",
    "properties": {
      "code": { "const": "name_taken" },
      "message": { "type": "string" },
      "value": { "type": "string", "title": "Value" }
    },
    "required": ["code", "message", "value"]
  }
}
```

### Settings

What is set once goes in the brackets:

| Setting | What it is | Default | In a subclass |
|---|---|---|---|
| `status:` | the HTTP status, 100 to 599 | none: an error needs one | inherited |
| `headers:` | the response headers it carries: name => `String`, `Integer` or `Float` | none | inherited |
| `code:` | what a program compares | the class name: `NameTaken` is `name_taken`, `RateLimitError` is `rate_limit` | its own |
| `title:` | the kind of error, the same text each time | the status's: "Conflict" | inherited |
| `description:` | when it is answered, for the reader of the document (Markdown) | none | its own |

`detail` is the text about one error, what the default format calls `message`. It is a method, not a
setting: the title, unless the class defines it (`NameTaken` above) or the raise gives one.

### Fields

An error is an [adornment-model](../README.md#models-adornment-model) class too, so its fields are declared like any
model's, with types and constraints, and are in the body and the document. They are inherited.

- `new` takes the fields only, by name, and checks them. A wrong or unknown one is a mistake in your code, so
  it is a 500, never sent to the client.
- A field with a `key:` is written under it (`Field String, key: "itemNumber"`); the others follow
  `App[casing:]`.
- These names are the error's own, and a field cannot have them: `source`, `detail`, `headers`, `meta`, `status`,
  `code`, `title`, `id`, `links`, and an exception's `message`, `cause`, `backtrace`, `backtrace_locations`,
  `full_message`, `exception`, `set_backtrace`, `detailed_message`.

Let a field say what happened (`value`), not which input it is about: that is [`at`](#detail-place-and-headers).

### Share and override settings

A setting is a method of the class, so a class may define it itself, with `super` for the value it
replaces. A family of errors gets a prefix, a field or a header this way:

```ruby
class ShopError < Adornment::API::HTTPError[status: 400]
  def self.code = "shop.#{super}"
end

class SoldOut < ShopError[status: 409]
  Field Integer
  attr_reader :left

  def title = left.zero? ? "Sold out" : "Nearly sold out" # of one error
end

class StockRoutes
  include Adornment::API::Endpoint

  Get "/stock/{left}"
  Output nil, status: 204
  Raises SoldOut
  Params left: Path[Integer]
  def show(left:) = raise(SoldOut.new(left: left))
end
```

```bash
curl localhost:9292/stock/0   # 409  {"code":"shop.sold_out","message":"Sold out","left":0}
curl localhost:9292/stock/2   # 409  {"code":"shop.sold_out","message":"Nearly sold out","left":2}
```

`def self.title` is the class's, and the document shows it. `def title` (or `def code`) is one error's:
the document then says only that it is text.

## Raise

| Write | `message` |
|---|---|
| `raise ItemNotFound` | "Not Found", the title |
| `raise ItemNotFound, "no lamp here"` | "no lamp here" |
| `raise NameTaken.new(value: "lamp")` | "lamp is taken", what the class's `detail` says |

A class that defines `detail`, as `NameTaken` does, keeps its own text: `with_detail` and
`raise error, "text"` set what the inherited `detail` returns.

### Detail, place and headers

| On an error | Sets |
|---|---|
| `.with_detail("text")` | its detail, as `raise error, "text"` does |
| `.at(:item, :name)` | the input it is about: a parameter of the action, then field names and indexes. The default format does not show it, [JSON:API](#jsonapi) does |
| `.with_headers("Retry-After" => 30)` | the values of the headers its class declares |

Each returns the error, so they chain. A header the class declares must be set, and one it does not declare
must not: either is a 500, with the reason in the log.

```ruby
class TooManyOrders < Adornment::API::HTTPError[status: 429, headers: { "Retry-After" => Integer }]; end

class QuotaRoutes
  include Adornment::API::Endpoint

  Post "/quota"
  Output nil, status: 204
  Raises TooManyOrders
  Params item: Body[ItemIn]
  def create(item:)
    raise TooManyOrders.new.with_detail("one order a minute").at(:item, :quantity).with_headers("Retry-After" => 60)
  end
end
```

```bash
curl --json '{"name":"lamp"}' localhost:9292/quota   # 429  Retry-After: 60
curl --json '{"name":"lamp"}' localhost:9292/quota   # 429  {"code":"too_many_orders","message":"one order a minute"}
```

### What an action raises

`Raises` takes one error, or several in a list. It goes where the error is raised:

| Where | What it covers |
|---|---|
| `Raises NameTaken` above an action | that action |
| `Raises Unauthorized` above `def initialize` of a [dependency](../README.md#dependencies) | every action that builds the dependency |
| `Raises Unavailable` above its [`Around()`](../README.md#around-the-request-around) method | the same actions |
| `include Adornment::API::Endpoint[raises: [NameTaken]]` | every action of the class |

It is documentation that is checked, not a filter: an `HTTPError` that no `Raises` names is answered all
the same, and [strict mode](#strict-mode-and-the-log) warns about it. Name the class itself: for a subclass of a
declared error the document has neither its status nor its code. The [built-in errors](#built-in-errors) need no `Raises`.

### Refuse the input yourself

Parameters are checked before the action runs. For a rule only the action can check, raise the same 422, and
the client has one kind of answer to read:

```ruby
class RenamesRoutes
  include Adornment::API::Endpoint

  Post "/renames"
  Output nil, status: 204
  Params item: Body[ItemIn]
  def create(item:)
    return unless item.name == "lamp"

    raise Adornment::API::RequestValidationError.new(details: [
      Adornment::API::ErrorDetail.new(type: "name_reserved", loc: %w[body name], msg: "This name is reserved")
    ])
  end
end
```

```bash
curl --json '{"name":"lamp"}' localhost:9292/renames
# 422  {"detail":[{"loc":["body","name"],"msg":"This name is reserved","type":"name_reserved"}]}
curl --json '{"name":""}' localhost:9292/renames
# 422  {"detail":[{"loc":["body","name"],"msg":"String should have at least 1 character","type":"string_too_short","ctx":{"min_length":1}}]}
```

## Handle

Your own code should not know HTTP: it raises plain exceptions, and the API says what each one
answers with.

```ruby
module Warehouse
  class Empty < StandardError
    attr_reader :sku

    def initialize(sku)
      @sku = sku
      super("no #{sku} left")
    end
  end

  class Late < StandardError
    attr_reader :days

    def initialize(days)
      @days = days
      super("#{days} days late")
    end
  end

  def self.take(sku)
    raise Empty, sku if sku == "lamp"
    raise Late, 3 if sku == "desk"
  end
end
```

### from

`from` in an error class is enough when the error can be made from the exception alone:

```ruby
class OutOfStock < Adornment::API::HTTPError[status: 409, title: "Out of stock"]
  Field Adornment::Model::Optional[String], default: nil
  attr_reader :sku

  from Warehouse::Empty # OutOfStock.new(sku: exception.sku)
  from(Warehouse::Late) { |exception| { detail: "Back in #{exception.days} days", source: [:item, :name] } }
end

class PicksRoutes
  include Adornment::API::Endpoint

  Post "/picks"
  Output nil, status: 204
  Raises OutOfStock
  Params item: Body[ItemIn]
  def create(item:) = Warehouse.take(item.name)
end
```

```bash
curl --json '{"name":"lamp"}' localhost:9292/picks   # 409  {"code":"out_of_stock","message":"Out of stock","sku":"lamp"}
curl --json '{"name":"desk"}' localhost:9292/picks   # 409  {"code":"out_of_stock","message":"Back in 3 days","sku":null}
curl --json '{"name":"sofa"}' localhost:9292/picks   # 204
```

- Without a block, each field is read from the exception's method of the same name.
- A block gives the fields as a Hash, and may add `detail:` and `source:` (what [`at`](#detail-place-and-headers) sets).
- `Raises Warehouse::Empty` works too, and declares the error that answers it.

### ExceptionHandler

When the answer depends on something, or needs the request, write a method. Its annotation names the
exception, then every error it may return:

```ruby
module Payments
  class Declined < StandardError
    def initialize(retryable:)
      @retryable = retryable
      super("declined")
    end

    def retryable? = @retryable
  end
end

class CardDeclined < Adornment::API::HTTPError[status: 402, title: "Card declined"]; end
class PaymentUnavailable < Adornment::API::HTTPError[status: 503, headers: { "Retry-After" => Integer }]; end

class PaymentErrors
  include Adornment::API::ErrorHandlers

  ExceptionHandler Payments::Declined, [CardDeclined, PaymentUnavailable]
  def declined(exception, request) # or (exception)
    return PaymentUnavailable.new.with_headers("Retry-After" => 30) if exception.retryable?

    CardDeclined.new.with_detail("Declined for #{request.params['card']}")
  end
end

class PaymentsRoutes
  include Adornment::API::Endpoint

  Post "/payments"
  Output nil, status: 204
  Raises Payments::Declined
  Params card: Query[String]
  def create(card:) = raise(Payments::Declined.new(retryable: card == "slow"))
end

class PaymentsApp < Adornment::API::App[error_handlers: [PaymentErrors]]
  mount PaymentsRoutes
end
```

```bash
curl -X POST "localhost:9292/payments?card=gold"   # 402  {"code":"card_declined","message":"Declined for gold"}
curl -X POST "localhost:9292/payments?card=slow"   # 503  Retry-After: 30
```

`request` is a `Rack::Request`. The class is built once, with `new`, when the app is, so it keeps nothing about a
request. A handler may also raise one of its errors instead of returning it.

### Which mapping answers

- The nearest one: a mapping of the exception's class, or else of its superclass, and so on. `from StandardError`
  is a last resort, used when nothing nearer fits.
- An app uses the `from` of the errors it names: in a `Raises`, in `Endpoint[raises:]`, or as what a handler returns. It
  uses the handlers of the classes in its `error_handlers:`.
- One exception has one mapping per app. A second is a problem when the app is built.

### Everything else

An exception that nothing maps is a 500 that tells the client nothing about it:
`{"code":"internal_server_error","message":"Internal Server Error"}`. The log has its class, its message and
where it was raised, and `env["rack.exception"]` has the exception itself, which is where the Rack middleware of
error trackers looks for it.

## Render

The same error, in the two formats that are built in.

### The default format

`application/json`, as in the examples above:

| Error | Body |
|---|---|
| any `HTTPError` | `code`, `message` (its detail), then its fields |
| a refused input (422) | `detail`, a list: `loc` (where), `msg`, `type`, and `ctx` when the rule has values |
| no credential (401) | `detail`: "Not authenticated" |

### JSON:API

`App[error_renderer: :json_api]` answers with JSON:API error documents, `application/vnd.api+json`:

```ruby
class DuplicateItem < Adornment::API::HTTPError[status: 409, title: "Duplicate item"]
  Field String
  attr_reader :value
end

class CatalogRoutes
  include Adornment::API::Endpoint

  Post "/catalog"
  Output nil, status: 204
  Raises DuplicateItem
  Params item: Body[ItemIn]
  def create(item:) = raise(DuplicateItem.new(value: item.name).with_detail("#{item.name} is there").at(:item, :name))
end

class CatalogApp < Adornment::API::App[error_renderer: :json_api]
  mount CatalogRoutes
end
```

```bash
curl --json '{"name":"lamp"}' localhost:9292/catalog
# 409  {"errors":[{"status":"409","code":"duplicate_item","title":"Duplicate item","detail":"lamp is there","source":{"pointer":"/name"},"meta":{"value":"lamp"}}]}
curl --json '{"name":"lamp","quantity":0}' localhost:9292/catalog
# 422  {"errors":[{"status":"422","code":"validation_failed","title":"Unprocessable Content","detail":"Input should be greater than or equal to 1","source":{"pointer":"/quantity"},"meta":{"type":"greater_than_equal","input":0,"ctx":{"ge":1}}}]}
```

- One object per error, and one per refused input.
- `source` is what `at` said, in the request's own names: a `pointer` into the JSON body, a query
  `parameter` or a `header`. It is left out for a value the request does not have.
- `detail` is left out when it only repeats the title. The fields are the `meta`.
- `meta.input` repeats a refused input only when it is text (its first 200 characters), a number, true or false.

### Built-in errors

The framework raises these itself. They need no `Raises`, and follow the app's format:

| Status | Class (`Adornment::API::`) | When |
|---|---|---|
| 400 | `BadRequest` | an `include` or `fields` that does not fit (JSON:API outputs with `selection: true`) |
| 401 | `Security::NotAuthenticated` | a [security scheme](security.md) finds no credential |
| 404 | `NotFound` | no route has this path |
| 405 | `MethodNotAllowed` | the path has a route, but not for this method; `Allow` lists the ones it has |
| 406 | `NotAcceptable` | JSON:API: every `Accept` of its media type has parameters |
| 415 | `UnsupportedMediaType` | JSON:API: its media type is sent with parameters |
| 422 | `RequestValidationError` | parameters or a body that do not fit |
| 500 | `InternalError` | [everything else](#everything-else), and an answer that is not what the action declares |

## Your own format

A format is a subclass of `Adornment::API::ErrorRenderer` with two methods, so that what is sent and what is
documented are written side by side.

### body and schema

`body(error, context)` is what one error answers with, as plain data. `schema(error_class, fields)` is the JSON
Schema of that answer. This is Problem Details, [RFC 9457](https://www.rfc-editor.org/rfc/rfc9457):

```ruby
class ProblemDetails < Adornment::API::ErrorRenderer
  INVALID = { type: "object", properties: { loc: { type: "array" }, detail: { type: "string" } }, required: %w[loc detail] }.freeze

  def content_type = "application/problem+json"

  # What one error answers with.
  def body(error, _context)
    out = { type: type(error.class), title: error.title, status: error.status, detail: error.detail, **fields(error) }
    out[:errors] = error.details.map { |each| { loc: each.loc, detail: each.msg } } if invalid?(error.class)
    out
  end

  # The JSON Schema of that answer, for one error class.
  def schema(error_class, fields)
    own = { type: { const: type(error_class) }, title: { type: "string" }, status: { const: error_class.status }, detail: { type: "string" } }
    own[:errors] = { type: "array", items: INVALID } if invalid?(error_class)
    { type: "object", properties: { **own, **(fields ? fields["properties"] : {}) }, required: %w[type title status detail] }
  end

  private

  def type(error_class) = "https://shop.example/errors/#{error_class.code}"
  def invalid?(error_class) = error_class <= Adornment::API::RequestValidationError
end

class ShelvesRoutes
  include Adornment::API::Endpoint

  Post "/shelves"
  Output nil, status: 204
  Raises NameTaken
  Params item: Body[ItemIn]
  def create(item:) = raise(NameTaken.new(value: item.name))
end

class ShelvesApp < Adornment::API::App[error_renderer: ProblemDetails.new]
  mount ShelvesRoutes
end
```

```bash
curl --json '{"name":"lamp"}' localhost:9292/shelves
# 409  {"type":"https://shop.example/errors/name_taken","title":"Name taken","status":409,"detail":"lamp is taken","value":"lamp"}
curl --json '{"name":""}' localhost:9292/shelves
# 422  {"type":"https://shop.example/errors/validation_failed","title":"Unprocessable Content","status":422,"detail":"body.name: String should have at least 1 character","errors":[{"loc":["body","name"],"detail":"String should have at least 1 character"}]}
curl localhost:9292/nowhere
# 404  {"type":"https://shop.example/errors/not_found","title":"Not Found","status":404,"detail":"Not Found"}
```

| In `body` | Gives |
|---|---|
| `error.status`, `.code`, `.title`, `.detail` | what the class and the raise say |
| `fields(error)` | the error's own fields, in the app's casing (a Hash with Symbol keys) |
| `error.details` | of a `RequestValidationError`: each refused input's `loc`, `msg`, `type`, `ctx` and `input` |

In `schema`, `fields` is the JSON Schema of the class's own fields, or nil when it has none (and for a
`RequestValidationError`). Names may be Symbols or Strings. A model class, anywhere in the Hash, stands for a reference to its schema.

Build the body as a Hash, not as a model made from the error: an error repeats what a request sent, which a model may
refuse. That `schema` describes what `body` writes is yours to keep: see [Tests](#tests).

### Where the error is

A format that shows what `at` said asks for the context of such an error. `envelope` describes what the body has
around the error, here a list:

```ruby
class ErrorList < Adornment::API::ErrorRenderer
  def needs_context?(error) = !error.source.nil?

  def body(error, context)
    where = context&.location(error.source)
    { errors: [{ code: error.code, text: error.detail, in: where&.in, path: where&.path }.compact] }
  end

  def schema(error_class, _fields)
    { type: "object", required: %w[code text],
      properties: { code: { const: error_class.code }, text: { type: "string" }, in: { type: "string" }, path: { type: "array" } } }
  end

  def envelope(error) = { type: "object", properties: { errors: { type: "array", items: error } }, required: %w[errors] }
end

class BinsRoutes
  include Adornment::API::Endpoint

  Post "/bins"
  Output nil, status: 204
  Raises ItemNotFound
  Params item: Body[ItemIn]
  def create(item:) = raise(ItemNotFound.new.at(:item, :name))
end

class BinsApp < Adornment::API::App[error_renderer: ErrorList.new]
  mount BinsRoutes
end
```

```bash
curl --json '{"name":"lamp"}' localhost:9292/bins
# 404  {"errors":[{"code":"item_not_found","text":"Not Found","in":"body","path":["name"]}]}
```

```json
{
  "POST /bins 404": {
    "description": "Not Found",
    "content": {
      "application/json": {
        "schema": {
          "type": "object",
          "properties": { "errors": { "type": "array", "items": { "$ref": "#/components/schemas/Error_item_not_found" } } },
          "required": ["errors"]
        }
      }
    }
  }
}
```

### One model for every error

When every error has the same shape, `schema` can be a model, and the document has one component:

```ruby
class ErrorOut
  include Adornment::Model[description: "What every error answers with"]

  Field String
  attr_reader :error

  Field String
  attr_reader :reason
end

class PlainErrors < Adornment::API::ErrorRenderer
  def body(error, _context) = { error: error.code, reason: error.detail }
  def schema(*) = ErrorOut
end

class PlainRoutes
  include Adornment::API::Endpoint

  Get "/plain"
  Output nil, status: 204
  Raises ItemNotFound
  def show = raise(ItemNotFound, "nothing here")
end

class PlainApp < Adornment::API::App[error_renderer: PlainErrors.new]
  mount PlainRoutes
end
```

```bash
curl localhost:9292/plain   # 404  {"error":"item_not_found","reason":"nothing here"}
```

### What the class does

`ErrorRenderer` does the rest, so a format does not have to:

- the status, and the headers checked against the ones the error declares;
- the JSON text: a byte that is not text, or a number that is not finite, never breaks it;
- the 500 when `body` fails, in your format too, written when the renderer is built;
- one component per error class, `Error_<code>`, and `anyOf` for the errors of one status.

| Method | Default | Define it to |
|---|---|---|
| `body(error, context)` | none | say what one error answers with |
| `schema(error_class, fields)` | none | describe it |
| `content_type` | `application/json` | send another media type |
| `envelope(error)` | the error itself | describe what the body has around it |
| `needs_context?(error)` | false | get a `context` in `body` for this error |
| `fallback_body` | the body of a plain 500 | answer something else when `body` fails |

A format with settings of its own takes them in `initialize` and calls `super` last: a renderer is frozen once built.

An object that is no `ErrorRenderer` can be one as well, if it answers `render(error, headers, context)`,
`needs_context?(error)`, `content_type`, `fallback`, `openapi_ref(error_class, components)` and `openapi_body(refs)`.

## In the document

- Every error of `Raises` is a response of the operation, under its status. The 422 is there when the operation has
  parameters, the 401 when a scheme may answer it, and the 500 always.
- A response is described by the `description:` of its error, or else by its status ("Conflict").
- Errors that share a status share a response: its schema is `anyOf` of theirs and, when one of them has a
  description, its text lists them all.

```ruby
class LampBroken < Adornment::API::HTTPError[status: 409, description: "It has no bulb"]; end
class LampSold < Adornment::API::HTTPError[status: 409, title: "Already sold"]; end

class LampsRoutes
  include Adornment::API::Endpoint

  Delete "/lamp"
  Output nil, status: 204
  Raises [LampBroken, LampSold]
  def destroy = raise(LampBroken)
end
```

```json
{
  "DELETE /lamp 409": {
    "description": "- `lamp_broken`: It has no bulb\n- `lamp_sold`: Already sold",
    "content": { "application/json": { "schema": { "$ref": "#/components/schemas/ErrorOut" } } }
  }
}
```

(In the default format, errors without fields have one schema, `ErrorOut`.)

## Strict mode and the log

`App[strict: true]` is the default when `RACK_ENV` is `test`. It makes a mistake in your code fail where you see it:

| What happens | In production | In strict mode |
|---|---|---|
| an exception that nothing maps | 500 | raised |
| a handler returns an error it does not declare | 500 | `UndeclaredError` |
| a `from` block or a handler fails | 500 | raised |
| an `HTTPError` that no `Raises` names | answered | answered, with a warning in the log |
| an error without a status, or without a header it declares | 500 | 500 |
| your format's `body` fails | 500 | 500 |
| a mapped exception is answered with a 5xx | answered | answered |

Each of these 500s, and the last row, is a line in `rack.errors`. The exception behind a 500 the app answers itself is in
`env["rack.exception"]`; an error you map to a 5xx is an answer you chose, so it is only logged.

## Checks when the app is built

These are found before the first request, together, in one `Adornment::API::RegistryError`:

- a `Raises` of something that is neither an error with a status nor a mapped exception;
- two declared errors with one `code`;
- a field with a [name that is taken](#fields), or with the `key:` `code` or `message`;
- a header type other than `String`, `Integer` and `Float`;
- a setting of a wrong kind returned by a class method (`def self.code = nil`);
- one exception mapped twice, and a `from` without a block whose exception lacks a method it reads;
- a class of `error_handlers:` that has no `ExceptionHandler`, or that `new` cannot build.

A wrong value in the brackets, and an `ExceptionHandler` above a method that cannot be one, fail earlier, on their own line.

## Tests

An action is a method, so a test may call it and expect the error. A request through the app shows what the
client gets:

```ruby
begin
  ItemsRoutes.new.show(name: "desk")
rescue ItemNotFound => e
  [e.status, e.code, e.detail] # => [404, "item_not_found", "Not Found"]
end
```

For a [format of your own](#your-own-format), check that an answer fits its schema in the document, here with the
`json_schemer` gem:

```ruby
app = ShelvesApp.new
answer = Rack::MockRequest.new(app).post("/shelves", input: '{"name":"lamp"}', "CONTENT_TYPE" => "application/json")
schema = JSONSchemer.openapi(app.openapi).ref("#/components/schemas/Error_name_taken")
schema.validate(JSON.parse(answer.body)).map { |problem| problem["error"] } # => []
```
