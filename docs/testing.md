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

Lint and type signatures need the optional tooling group:

```sh
BUNDLE_WITH=tooling bundle install
BUNDLE_WITH=tooling bundle exec rubocop
BUNDLE_WITH=tooling bundle exec rbs -I sig -I rbs_stubs validate
```

CI (`.github/workflows/ci.yml`) runs the suite on Ruby 3.3, 3.4 and 4.0 (with YJIT on 3.4 and 4.0,
Rack 2 on 3.3 and 4.0), RuboCop and RBS, and checks the built gem once installed (it serves `/ping` and `/docs`).
The Gemfiles use the released adornment-core and adornment-model.

`.rubocop_todo.yml` lists the files still over RuboCop's Metrics limits. `rbs_stubs/` holds
minimal signatures for the gems `sig/` refers to; it is not packaged.

## The suite

Everything is under `spec/api/`, with fixtures in `spec/fixtures/`:

- **Behavior**: routing, parameters (every source, coercion, constraints, uploads and tempfile
  release, declaration checks), dependencies, security (`security/`), outputs, errors and
  renderers, JSON:API, models, dry-rb, schema adapters, builders and the registry's boot errors.
- **OpenAPI snapshots**: the shop example and the parameter, operation, error and security
  fixtures are compared with stored documents, key order included (`UPDATE_SNAPSHOTS=1` rewrites
  them); the generated documents are validated as OpenAPI 3.1 with json_schemer.
- **Architecture**: `architecture_spec.rb` checks that no adornment-core, compiler or OpenAPI code
  runs during requests, that compiled objects are frozen and that the query string is parsed once.
  `allocation_spec.rb` pins allocations per request. `loading_spec.rb` loads the package without
  Bundler, Prism or dry-rb. `concurrency_spec.rb` serves requests on 8 threads.
  `adapter_cache_spec.rb` checks that parameters that validate alike share one adapter per app.
  `caster_spec.rb` checks the parameter fast path (`Caster#try`) against adornment-model's
  `TypeAdapter` on fixed and random inputs: whatever it decides, the adapter returns as well.
  `reader_spec.rb` checks that output adapters' compiled `Reader::Plan` reads return values as
  `Reader.read` does.
- **Example and README**: `shop_example_spec.rb` runs `examples/shop`'s own suite (a spec file per
  endpoint, through its `config.ru`; it fails if an operation has no spec) on this package's
  bundle; `readme_spec.rb` runs the README's quickstart and compares what it answers with the
  output the README shows.
- **Benchmark apps**: `roda_benchmark_spec.rb` checks that `benchmarks/roda_app.rb` answers like
  the adornment-api request app, so the [benchmark](benchmarks.md) compares equal work.

`spec/spec_helper.rb` aborts the run unless `Adornment::API` was loaded from this package's
`lib/`, and points `TMPDIR` at `tmp/` (git-ignored), so uploads and generated files stay inside
the package.

## Latest check

2026-12-22 (version 0.1.0), as CI runs it: only the files git would commit, the released gems
(adornment-core 0.1.1 and adornment-model 0.1.0 from RubyGems), no lockfile, so the newest
dependencies (json 3.3.1, Rack 3.2.9 and 2.2.26). Docker images `ruby:3.3` (3.3.14), `ruby:3.4`
(3.4.13) and `ruby:4.0` (4.0.10), linux/arm64.

| Run | Result |
|---|---|
| `bundle exec rspec` on Ruby 3.3, 3.4 and 4.0, Rack 3 and Rack 2 (`gemfiles/rack2.gemfile`), without and with YJIT | 472 examples, 0 failures each (12 runs); 9 pending on 3.3 and 3.4, which have no allocation baseline |
| `rubocop` and `rbs -I sig -I rbs_stubs validate`, Ruby 4.0 | no offenses; valid |
| the gem built with `--strict`, installed with `gem install` (core, model and rack from RubyGems), then CI's installed-gem check without Bundler | serves `/ping` and `/docs`; all 99 adornment files load from the installed gems |
| the same suite locally, CRuby 4.0 (arm64-darwin25), the checkouts of core and model | 472 examples, 0 failures on Rack 3 (with and without YJIT) and Rack 2 |

### Manual checks, 2026-12-21 (CRuby 4.0.5)

| Run | Result |
|---|---|
| core, model and api built as gems and installed, then CI's installed-gem check without Bundler or `-I` | serves `/ping` and `/docs`; every adornment file loads from the installed gems |
| `examples/shop` on its own bundle (`bundle install`, `bundle exec rackup`, Puma 8.2.0, development), `adornment` from the local checkout | sign-in by cookie and token, an admin category tree, an order, a JSON:API document, a search in EUR and `/docs` answer over HTTP |
| `bundle exec rspec` in `examples/shop` on its own bundle (`adornment` from the local checkout) | 112 examples, 0 failures; a run with an operation's group renamed fails (exit 1) |
| `Shop::LOADER` with `RACK_ENV=development`, on a copy of the shop | edited endpoint, DTO, domain, dependency, validator and error files take effect on the next request (OpenAPI too); the store keeps its data; a syntax error answers 500 until fixed |
