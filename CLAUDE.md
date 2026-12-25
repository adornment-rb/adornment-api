# adornment-api

Typed HTTP APIs for Rack 2.2 and 3: routes, parameters, outputs and errors are annotations above plain methods, checked
and compiled by `App.new`, documented as OpenAPI 3.1. Depends on adornment-core, adornment-model and rack.

Read [docs/architecture.md](docs/architecture.md) before changing the compiler or the runtime: it has the full file map.
[CONTRIBUTING.md](CONTRIBUTING.md) has the pull request rules, [docs/plan.md](docs/plan.md) the open points.

## The three stages

| Stage | When | Code |
|---|---|---|
| Declaration | a class body loads | `annotations.rb`, `parameters.rb`, `marker.rb`, `deps.rb`, `errors.rb`, `security/` |
| Build | `App.new` | `compiler.rb`, `compiler/`, `signatures.rb`, `openapi.rb` |
| Request | `App#call` | `runtime/` |

`runtime/` knows nothing of the compiler or OpenAPI. The compiler builds runtime objects, and OpenAPI reads them.

## Commands

```sh
bundle exec rspec spec/api/routing_spec.rb       # one file while you work
bundle exec rspec                                # everything, the shop example included
COVERAGE=1 bundle exec rspec                     # fails unless every line and branch of lib/ ran, as in CI
UPDATE_SNAPSHOTS=1 bundle exec rspec             # rewrite the OpenAPI snapshots, then read their diff
BUNDLE_WITH=tooling bundle exec rubocop          # fix by hand, never -a
BUNDLE_WITH=tooling bundle exec rbs -I sig -I rbs_stubs validate
BUNDLE_GEMFILE=gemfiles/rack2.gemfile BUNDLE_PATH=vendor bundle exec rspec
```

These use the released core and model. If Bundler cannot find a version the gemspec asks for, that version is not
released yet: use a Gemfile elsewhere that adds the local checkouts as `path:` gems. Do not lower the requirement.

## What must stay true

- A request runs only compiled, frozen objects: no reflection, no compilation, no OpenAPI work
  (`spec/api/architecture_spec.rb`). `spec/api/allocation_spec.rb` caps the objects a request allocates.
- User methods are never wrapped, and this gem adds no definition hooks: check a declaration in the annotation's
  `validate(site)`, or in the compiler.
- Every declaration mistake is found by `App.new` and collected into one `RegistryError` naming class and method. Do not
  raise at the first one.
- The document says what the app does: a response a request can get is in it (`spec/api/response_contract_spec.rb`).
  Change the runtime and `openapi.rb` together.
- No request gets an unhandled 500 (`spec/api/hostile_requests_spec.rb`), and time follows the size of the input.
- Types, coercion, constraints and their messages are adornment-model's. `Path`, `Query`, `Header`, `Cookie`, `Body` and
  `Form` are `Model::Field`s: do not validate a value here that the model can validate.

## A change usually also needs

| You changed | Update |
|---|---|
| a public method or class | `sig/`, and the README's "Public API" table |
| the generated document | the snapshots in `spec/fixtures/` (check the diff) |
| a security scheme or option | `docs/security.md`: `spec/api/security/guide_spec.rb` runs it and looks for each one |
| how errors are declared, handled or rendered | `docs/errors.md`: `spec/api/errors_guide_spec.rb` runs it |
| the README's quickstart or its output | `spec/api/readme_spec.rb` runs it |
| an operation of `examples/shop` | its spec there: the shop's suite fails for an operation without one |
| what users notice | `CHANGELOG.md`, under "Unreleased" |

## Style

- Settings given once go in brackets (`App[...]`, `Endpoint[...]`, `HTTPError[status: 404]`); capitalized calls above a
  method are annotations (`Get "/items"`); markers take the type positionally (`Query[Integer, ge: 1]`).
- `.rubocop_todo.yml` lists files already over the size limits. Do not add to it to make a new offense pass.
- `Gemfile.lock` and `tmp/` are not tracked.
