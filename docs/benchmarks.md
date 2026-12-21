# Benchmarks

Two drivers, both run from `adornment-api/` after `bundle install`. Every measurement runs in
its own process; the two sides are interleaved and the reported numbers are medians. Higher
requests per second are better; fewer allocations are better.

```sh
ruby benchmarks/compare.rb                    # adornment-api vs a hand-written Roda app, requests
RUBYOPT=--yjit ruby benchmarks/compare.rb
BEFORE=/scratch/before ruby benchmarks/before_after.rb [--yjit]   # two checkouts: boot, memory, requests
```

Reports go to `benchmarks/results/` (git-ignored; set `RESULTS=/tmp/api-benchmarks`
to keep exploratory runs elsewhere), as Markdown and JSON. `REQUEST_RUNS`, `BOOT_RUNS` (before_after.rb), `TIME` and `WARMUP`
tune the run counts and the benchmark-ips time per case.

## Against a hand-written Roda app

`benchmarks/roda_app.rb` is the request app (`benchmarks/apps.rb`) written by hand in Roda
(`hash_branches`, `slash_path_empty`, `head`, `error_handler`): the same routes, and in each
route the same checks written inline: integer path segments, the query (`limit` with `le: 100`,
`tags` from repeated keys), the header and cookie, the JSON body's media type, parse errors and
field casts with the same 422 details, the bearer token and API key with their 401 challenges,
the declared 404, 405 with `Allow`, and 500 for unknown tokens. `spec/api/roda_benchmark_spec.rb`
checks that it answers 46 requests exactly like the adornment-api app, and `compare.rb` checks
the benchmarked responses by digest again before it reports.

The Roda app reads the query with `Rack::Utils.parse_query` (the parser adornment-api uses), not
`r.GET`: Rack's nested parser keeps only the last of repeated keys (`tags=a&tags=c` => `"c"`), so
`GET /search` would answer differently.

What it does not do that adornment-api does: response validation (adornment-api checks every
output against its declared model), the context and dependency resolution machinery, and the
generic parameter readers. That is the cost these numbers measure. "change" is Roda against
adornment-api: "faster" means the hand-written Roda app is faster.

Ruby 4.0.5 on an Apple M5, Rack 3.2.7, Roda 3.108.0; three processes per cell, interleaved.

### Without YJIT

Measured 2026-10-24 18:31 UTC on Apple M5 (load average: 1.72 1.74 2.09). Both answer every request case identically (checked by digest before reporting).

| case | new req/s | roda req/s | change | new alloc/req | roda alloc/req |
|---|---|---|---|---|---|
| GET /ping (no parameters) | 790510 | 515023 | -35% slower | 11.0 | 17.0 |
| GET /items/{id} (path + Dep) | 263094 | 331087 | +26% faster | 22.0 | 23.0 |
| GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes) | 297776 | 275452 | -7% slower | 21.0 | 29.0 |
| GET /search (query list, header, cookie, list output) | 48744 | 114348 | +135% faster | 123.0 | 87.0 |
| POST /items (JSON body model) | 195542 | 243433 | +24% faster | 32.0 | 38.0 |
| GET /me (scheme + dependency class) | 356038 | 432378 | +21% faster | 26.0 | 24.0 |
| GET /scoped (SecurityScopes + dependencies:) | 296067 | 428920 | +45% faster | 25.0 | 22.0 |
| POST /items invalid (422, 4 errors) | 90875 | 183645 | +102% faster | 64.0 | 56.0 |
| GET /items/{id} missing (declared 404) | 216193 | 282986 | +31% faster | 23.0 | 24.0 |

### With YJIT

Measured 2026-10-24 18:35 UTC on Apple M5 (load average: 1.89 1.88 2.07). Both answer every request case identically (checked by digest before reporting).

| case | new req/s | roda req/s | change | new alloc/req | roda alloc/req |
|---|---|---|---|---|---|
| GET /ping (no parameters) | 1580896 | 983599 | -38% slower | 11.0 | 17.0 |
| GET /items/{id} (path + Dep) | 467529 | 598940 | +28% faster | 22.0 | 24.0 |
| GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes) | 531819 | 481567 | -9% slower | 21.0 | 31.0 |
| GET /search (query list, header, cookie, list output) | 85885 | 155173 | +81% faster | 123.0 | 87.0 |
| POST /items (JSON body model) | 316652 | 370401 | +17% faster | 32.0 | 38.0 |
| GET /me (scheme + dependency class) | 621967 | 773994 | +24% faster | 26.0 | 24.0 |
| GET /scoped (SecurityScopes + dependencies:) | 552312 | 765420 | +39% faster | 25.0 | 22.0 |
| POST /items invalid (422, 4 errors) | 186911 | 260191 | +39% faster | 64.0 | 56.0 |
| GET /items/{id} missing (declared 404) | 358571 | 470009 | +31% faster | 23.0 | 25.0 |

The widest gaps: `GET /search` validates its output (a `SearchOut` holding five `ItemOut` models,
each built and dumped by adornment-model), which the Roda app does not do at all; the 422 builds
its details from adornment-model's errors.

## Boot

`benchmarks/boot.rb` measures one app per process: `require`, class definition, `App.new`, retained
objects and memory, RSS. `BOOT_APP=shop` is `examples/shop`; `BOOT_APP=endpoints-200` is 200
endpoint classes with a Path, a Query and a Header parameter each. `before_after.rb` runs it for
two checkouts. For the effect of starting YJIT after the app is built, see the README's
[deployment note](../README.md#deployment-enable-yjit-after-the-app-is-built).
