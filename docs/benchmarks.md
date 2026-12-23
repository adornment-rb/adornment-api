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

Version 0.1.3 with adornment-core 0.1.2 and adornment-model 0.2.1, Ruby 4.0.5 on an Apple M5,
Rack 3.2.9, Roda 3.111.0; three processes per cell, interleaved.

### Without YJIT

Measured 2026-12-23 07:14 UTC on Apple M5 (load average: 3.96 3.16 2.78). Both answer every request case identically (checked by digest before reporting).

| case | new req/s | roda req/s | change | new alloc/req | roda alloc/req |
|---|---|---|---|---|---|
| GET /ping (no parameters) | 1019874 | 476970 | -53% slower | 9.0 | 17.0 |
| GET /items/{id} (path + Dep) | 326561 | 326117 | -0% (~same) | 17.0 | 23.0 |
| GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes) | 296452 | 271598 | -8% slower | 19.0 | 29.0 |
| GET /search (query list, header, cookie, list output) | 62846 | 102177 | +63% faster | 89.0 | 82.0 |
| POST /items (JSON body model) | 223122 | 241863 | +8% faster | 29.0 | 38.0 |
| GET /me (scheme + dependency class) | 403039 | 425776 | +6% faster | 23.0 | 24.0 |
| GET /scoped (SecurityScopes + dependencies:) | 290099 | 377375 | +30% faster | 23.0 | 22.0 |
| POST /items invalid (422, 4 errors) | 84073 | 164797 | +96% faster | 64.0 | 56.0 |
| GET /items/{id} missing (declared 404) | 204368 | 276740 | +35% faster | 23.0 | 24.0 |

### With YJIT

Measured 2026-12-23 07:17 UTC on Apple M5 (load average: 2.86 2.84 2.71). Both answer every request case identically (checked by digest before reporting).

| case | new req/s | roda req/s | change | new alloc/req | roda alloc/req |
|---|---|---|---|---|---|
| GET /ping (no parameters) | 1974806 | 1016577 | -49% slower | 9.0 | 17.0 |
| GET /items/{id} (path + Dep) | 691875 | 616868 | -11% slower | 17.0 | 24.0 |
| GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes) | 646217 | 476964 | -26% slower | 19.0 | 31.0 |
| GET /search (query list, header, cookie, list output) | 117063 | 159361 | +36% faster | 89.0 | 82.0 |
| POST /items (JSON body model) | 379942 | 366248 | -4% slower | 29.0 | 38.0 |
| GET /me (scheme + dependency class) | 809593 | 757503 | -6% slower | 23.0 | 24.0 |
| GET /scoped (SecurityScopes + dependencies:) | 617150 | 759309 | +23% faster | 23.0 | 22.0 |
| POST /items invalid (422, 4 errors) | 165231 | 256647 | +55% faster | 64.0 | 56.0 |
| GET /items/{id} missing (declared 404) | 344292 | 463388 | +35% faster | 23.0 | 25.0 |

The widest gaps: the 422 builds its details from adornment-model's errors, and `GET /search`
validates its output (a `SearchOut` holding five `ItemOut` models, read and written by
adornment-model in one pass), which the Roda app does not do at all.

The run before this one (2026-10-24, before 0.1.0, Rack 3.2.7): `GET /search` allocated 123 objects
a request and answered 86 000 a second with YJIT, and the Roda app was the faster one on seven of
the nine cases with YJIT, where it is on four now.

## Boot

`benchmarks/boot.rb` measures one app per process: `require`, class definition, `App.new`, retained
objects and memory, RSS. `BOOT_APP=shop` is `examples/shop`; `BOOT_APP=endpoints-200` is 200
endpoint classes with a Path, a Query and a Header parameter each. `before_after.rb` runs it for
two checkouts. For the effect of starting YJIT after the app is built, see the README's
[deployment note](../README.md#deployment-enable-yjit-after-the-app-is-built).
