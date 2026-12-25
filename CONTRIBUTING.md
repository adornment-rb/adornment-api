# Contributing to adornment-api

Thank you for helping. Bug reports, documentation fixes, examples and code are all welcome.

## Before you start

- **Bugs:** open an issue with the smallest endpoint that shows the problem, what you expected,
  and what happened (status, body, or the `RegistryError` text). Include your Ruby and Rack
  versions.
- **Ideas and bigger changes:** open an issue first and describe the use case. A short
  discussion before the code saves rework, especially for anything that adds public API.
- **First contribution:** issues labelled
  [good first issue](https://github.com/adornment-rb/adornment-api/labels/good%20first%20issue)
  are small and self-contained, and say which files to touch.

## Setup

Ruby 3.3 or newer. The Gemfiles use the released adornment-core and adornment-model.

```sh
git clone https://github.com/adornment-rb/adornment-api.git
cd adornment-api
bundle install
bundle exec rspec
```

The suite also runs the example app's own suite (`examples/shop`).

## Checks a pull request must pass

CI runs these on Ruby 3.3, 3.4 and 4.0; run the first two locally before you push:

```sh
bundle exec rspec                                   # Rack 3
COVERAGE=1 bundle exec rspec                        # fails unless every line and branch of lib/ ran
BUNDLE_WITH=tooling bundle install
BUNDLE_WITH=tooling bundle exec rubocop             # fix offenses by hand, without -a
BUNDLE_WITH=tooling bundle exec rbs -I sig -I rbs_stubs validate
BUNDLE_GEMFILE=gemfiles/rack2.gemfile BUNDLE_PATH=vendor bundle install
BUNDLE_GEMFILE=gemfiles/rack2.gemfile BUNDLE_PATH=vendor bundle exec rspec   # Rack 2
```

- A change to the generated OpenAPI changes the stored snapshots: rerun with
  `UPDATE_SNAPSHOTS=1 bundle exec rspec` and check the diff of `spec/fixtures/*_openapi.json`
  and `spec/fixtures/security/openapi.json`.
- A change to a public method updates its signature in `sig/`.
- [docs/testing.md](docs/testing.md) explains what each part of the suite covers.

## How the code is meant to work

[docs/architecture.md](docs/architecture.md) is the map. A few rules hold everywhere:

- **Annotations never wrap user methods**, and the gem never hooks `method_added` or prepends
  modules to user classes: declarations are read, checked and compiled when the app is built.
- **Requests run only compiled objects.** No adornment-core reflection, compilation or OpenAPI
  work happens per request (`spec/api/architecture_spec.rb` checks this, and
  `spec/api/allocation_spec.rb` caps allocations per request).
- **Every declaration mistake is found at boot**, reported in one `RegistryError` that names the
  class and method.
- **The OpenAPI 3.1 document describes what the app does**: if a request can get a response, the
  document says so.

## Pull requests

- One topic per pull request, with a spec that fails without the change.
- Describe the change in `CHANGELOG.md` under an "Unreleased" heading when users will notice it.
- Keep comments and docs about this project's own behavior.

By contributing you agree that your work is released under the [MIT License](LICENSE).
