# Testing

Run these commands from `adornment-api/`:

```sh
bundle install
bundle exec rspec
RUBYOPT=--yjit bundle exec rspec
```

The second command repeats the suite with YJIT enabled. Rack 2 has its own Gemfile:

```sh
BUNDLE_GEMFILE=gemfiles/rack2.gemfile BUNDLE_PATH=vendor bundle install
BUNDLE_GEMFILE=gemfiles/rack2.gemfile BUNDLE_PATH=vendor bundle exec rspec
```

With `COVERAGE=1` the run fails unless every line and branch of `lib/` was executed (`.simplecov`; the report
is `coverage/index.html`). It counts the whole suite, so do not set it for a single file:

```sh
COVERAGE=1 bundle exec rspec
```

Lint and type signatures need the optional tooling group:

```sh
BUNDLE_WITH=tooling bundle install
BUNDLE_WITH=tooling bundle exec rubocop
BUNDLE_WITH=tooling bundle exec rbs -I sig -I rbs_stubs validate
```

CI (`.github/workflows/ci.yml`) runs the suite on Ruby 3.3, 3.4, 4.0 and 4.1 (with YJIT on 3.4, 4.0 and 4.1,
Rack 2 on 3.3 and 4.0, `COVERAGE=1` on 4.0), RuboCop and RBS, and checks the built gem once installed (it serves `/ping` and `/docs`).
The Gemfiles use the released adornment-core and adornment-model.

`.rubocop_todo.yml` lists the files still over RuboCop's Metrics limits. `rbs_stubs/` holds
minimal signatures for the gems `sig/` refers to; it is not packaged.

## The suite

Everything is under `spec/api/`, with fixtures in `spec/fixtures/`:

- **Behavior**: routing, parameters (every source, coercion, constraints, uploads and tempfile
  release, declaration checks), dependencies, security (`security/`), outputs, response headers,
  errors and renderers, models, dry-rb, schema adapters, builders and the registry's boot errors.
- **JSON:API**: `json_api_spec.rb` (documents an app answers with), `json_api_resource_spec.rb` (what a
  resource class may declare), `json_api_identity_spec.rb` (a resource that stands in a document more than
  once), `json_api_selection_spec.rb` (`include` and `fields`), `json_api_serialize_spec.rb` (documents
  written outside an app), `json_api_request_spec.rb` (request bodies).
- **Where an error points**: `error_sources_spec.rb` (`HTTPError#at`, for every source of a parameter) and
  `json_api_request_pointers_spec.rb` (the place in the JSON:API document the client sent).
- **The guides**: `security/guide_spec.rb` runs [security.md](security.md) and `errors_guide_spec.rb` runs
  [errors.md](errors.md): the Ruby blocks, the `curl` lines against the answers shown, and the JSON against
  the generated document (`spec/support/guide.rb`). They fail when a scheme, an option, an error setting, a
  built-in error or a method of an error format has no mention there.
- **OpenAPI snapshots**: the shop example and the parameter, operation, error and security
  fixtures are compared with stored documents, key order included (`UPDATE_SNAPSHOTS=1` rewrites
  them); the generated documents are validated as OpenAPI 3.1 with json_schemer.
- **Architecture**: `architecture_spec.rb` checks that no adornment-core, compiler or OpenAPI code
  runs during requests, that compiled objects are frozen and that the query string is parsed once.
  `allocation_spec.rb` pins allocations per request. `loading_spec.rb` loads the package without
  Bundler, Prism or dry-rb. `concurrency_spec.rb` serves requests on 8 threads.
  `adapter_cache_spec.rb` checks that parameters that validate alike share one adapter per app.
  `request_text_spec.rb` checks that a query is decoded as Rack decodes it, errors included, on random text.
  `output_reading_spec.rb` checks what output adapters give for objects, Hashes and instances (how
  they are read is adornment-model's, and tested there).
- **The document against the app**: `response_contract_spec.rb` asks every operation of the
  fixture apps the way its document says to, and holds each answer against the document: the
  status and media type are listed, the body matches the schema, the required headers are there.
- **Hostile requests**: `hostile_requests_spec.rb` sends about 14 000 requests no honest client
  sends (text that is not text, deep, wide and cut-short bodies) to every operation of the fixture
  apps, without and with credentials. The app must answer each with a status its document lists,
  log nothing as unhandled, and answer within a time that does not grow with what was sent.
  `json_api_request_limits_spec.rb` pins what bounds a JSON:API request body, and
  `request_text_spec.rb` that paths, headers and credentials sent as bytes are read as UTF-8.
- **Example and README**: `shop_example_spec.rb` runs `examples/shop`'s own suite (a spec file per
  endpoint, through its `config.ru`; it fails if an operation has no spec) on this package's
  bundle; `readme_spec.rb` runs the README's quickstart, and the README's error format on that
  app, and compares what they answer with the output the README shows.
- **The `adorn` command**: `cli_spec.rb` writes apps into a temporary folder and runs their own specs
  (a new app with resources that have every type of field, and a resource added to a copy of the
  shop), and compares what `adorn routes` and `adorn endpoint` print.
- **Benchmarks**: `roda_benchmark_spec.rb` checks that `benchmarks/roda_app.rb` answers like
  the adornment-api request app, so the [benchmark](benchmarks.md) compares equal work;
  `benchmarks_spec.rb` runs the benchmark scripts for a moment, so they keep working.

`spec/spec_helper.rb` aborts the run unless `Adornment::API` was loaded from this package's
`lib/`, and points `TMPDIR` at `tmp/` (git-ignored), so uploads and generated files stay inside
the package.

## Latest check

2026-12-26 (version 0.1.5), on adornment-core 0.1.3 and adornment-model 0.2.3 from their folders: neither was on
RubyGems yet. macOS (Ruby 4.0.5), and Docker, linux/arm64: `ruby:3.3` (3.3.14), `ruby:3.4` (3.4.13), `ruby:4.0`
(4.0.10), and Ruby 4.1.0 built from source.

| Run | Result |
|---|---|
| `bundle exec rspec` on Ruby 3.3, 3.4, 4.0 and 4.1 in Docker and on 4.0.5: Rack 3, Rack 3 with YJIT, and Rack 2 | 812 examples, 0 failures each (15 runs); 9 pending on 3.3, 3.4 and 4.1, which have no allocation baseline |
| the same three on 4.1.0-preview2 (`ruby:4.1-rc`) | 812 examples, 0 failures each; 9 pending |
| `COVERAGE=1 bundle exec rspec`, Ruby 4.0.5 | 4772 of 4772 lines, 2122 of 2122 branches |
| `rubocop` and `rbs -I sig -I rbs_stubs validate`, Ruby 4.0.5 | no offenses; valid |
| core, model and api built with `--strict` and installed, then CI's installed-gem check without Bundler | serves `/ping` and `/docs`; all 144 adornment files load from the installed gems; the installed `adorn` writes an app and a resource |
| the spec files on the `lib/` of 0.1.4 (control; without the hostile requests, the shop and the benchmarks) | 13 of 56 files fail, two of them because `Around` and the `adorn` command are not there to load |

## Check of 2026-12-24

Version 0.1.4, the jobs CI runs, on only the files git would commit and without a lockfile, so on the
newest dependencies (adornment-core 0.1.2, json 3.3.2, Rack 3.2.9 and 2.2.26). adornment-model 0.2.2 came from its
folder: it was not on RubyGems yet. Docker images `ruby:3.3` (3.3.14), `ruby:3.4` (3.4.13) and `ruby:4.0` (4.0.10),
linux/arm64.

| Run | Result |
|---|---|
| `bundle exec rspec` on Ruby 3.3, 3.4 and 4.0, Rack 3 and Rack 2 (`gemfiles/rack2.gemfile`), without and with YJIT | 641 examples, 0 failures each (12 runs); 9 pending on 3.3 and 3.4, which have no allocation baseline |
| the same on Ruby 4.0 with the oldest adornment-core the gemspec allows (0.1.0) | 641 examples, 0 failures |
| `rubocop` and `rbs -I sig -I rbs_stubs validate`, Ruby 4.0 | no offenses; valid |
| the gem built with `--strict`, installed with `gem install`, then CI's installed-gem check without Bundler | serves `/ping` and `/docs`; all 144 adornment files load from the installed gems |
| the spec files on the `lib/` of 0.1.3 (control; without the four that load the package their own way) | 29 of 46 files fail: 26 that this version adds or changes, and three that use its fixtures or benchmark apps |

### After 0.1.4, 2026-12-25

The working tree with the local adornment-core 0.1.2 and adornment-model 0.2.2, on macOS (Ruby 4.0.5) and in the Docker
images `ruby:3.3` and `ruby:3.4`:

| Run | Result |
|---|---|
| `bundle exec rspec` on Ruby 4.0.5 with Rack 3, with Rack 3 and YJIT, and with Rack 2 | 750 examples, 0 failures each |
| the same on Ruby 3.3 and 3.4, Rack 3 | 750 examples, 0 failures each; 9 pending, which have no allocation baseline |
| `COVERAGE=1 bundle exec rspec`, Ruby 4.0.5 | 4283 of 4283 lines, 1888 of 1888 branches |
| `rubocop` and `rbs -I sig -I rbs_stubs validate` | no offenses; valid |

### Manual checks, 2026-12-21 (CRuby 4.0.5)

| Run | Result |
|---|---|
| core, model and api built as gems and installed, then CI's installed-gem check without Bundler or `-I` | serves `/ping` and `/docs`; every adornment file loads from the installed gems |
| `examples/shop` on its own bundle (`bundle install`, `bundle exec rackup`, Puma 8.2.0, development), `adornment` from the local checkout | sign-in by cookie and token, an admin category tree, an order, a JSON:API document, a search in EUR and `/docs` answer over HTTP |
| `bundle exec rspec` in `examples/shop` on its own bundle (`adornment` from the local checkout) | 112 examples, 0 failures; a run with an operation's group renamed fails (exit 1) |
| `Shop::LOADER` with `RACK_ENV=development`, on a copy of the shop | edited endpoint, DTO, domain, dependency, validator and error files take effect on the next request (OpenAPI too); the store keeps its data; a syntax error answers 500 until fixed |
