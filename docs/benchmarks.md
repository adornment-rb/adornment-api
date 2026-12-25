# Benchmarks

Run from `adornment-api/` after `bundle install`, with `ruby --yjit` for YJIT:

```sh
ruby benchmarks/compare.rb                                     # adornment-api and a hand-written Roda app: requests
BEFORE=/scratch/adornment-api ruby benchmarks/before_after.rb  # two checkouts: boot, memory, requests
```

Every measurement runs in a process of its own, the two sides in turn, and the report shows medians. Its
"change" is the second side against the first: more requests per second are better, and less of everything
else. Within 3 % it says `~same`.

Reports are kept in `benchmarks/results/` (git-ignored), or in the folder `RESULTS` names. `REQUEST_RUNS` (3)
and `BOOT_RUNS` (11) set the processes per side, `TIME` (3) and `WARMUP` (1) the seconds per request case.

| File | What it is |
|---|---|
| `compare.rb`, `before_after.rb` | the drivers: what is measured against what, and the report |
| `driver.rb` | what the drivers share: running workers, medians, tables |
| `requests.rb`, `boot.rb` | the workers: one app, one process, one JSON line |
| `worker.rb` | what the workers share: loading an app, the versions measured |
| `cases.rb` | the requests that are measured |
| `apps.rb`, `roda_app.rb` | the app they go to, in adornment-api and by hand in Roda |

`spec/api/benchmarks_spec.rb` runs the workers for a moment, so a change that breaks them fails the suite.

## Against a hand-written Roda app

`roda_app.rb` is the app of `apps.rb` written by hand in Roda (`hash_branches`, `slash_path_empty`, `head`,
`error_handler`): the same routes, and in each route the same checks: integer path segments, the query
(`limit` with `le: 100`, `tags` from repeated keys), the header and cookie, the JSON body's media type, parse
errors and field casts with the same 422 details, the bearer token and API key with their 401 challenges, the
declared 404, 405 with `Allow`, and 500 for unknown tokens. `spec/api/roda_benchmark_spec.rb` checks that it
answers 47 requests exactly like the adornment-api app, and `compare.rb` refuses to report when a measured
request is answered differently.

The Roda app reads the query with `Rack::Utils.parse_query` (the parser adornment-api uses), not
`r.GET`: Rack's nested parser keeps only the last of repeated keys (`tags=a&tags=c` => `"c"`), so
`GET /search` would answer differently.

What it does not do that adornment-api does: response validation (adornment-api checks every
output against its declared model), the context and dependency resolution machinery, and the
generic parameter readers. That is the cost these numbers measure.

Ruby 4.0.5, three processes per side, one second per request case (`TIME=1`):

- adornment-api: rack 3.2.9, adornment-core 0.1.2, adornment-model 0.2.2, adornment-api 0.1.4
- Roda: rack 3.2.9, roda 3.111.0

### Without YJIT

Measured 2026-12-25 11:34 UTC on Apple M5, load averages 2.79 3.37 3.61.

| request | adornment-api, req/s | Roda, req/s | change | adornment-api, objects/req | Roda, objects/req |
| --- | --- | --- | --- | --- | --- |
| GET /ping (no parameters) | 1022380 | 506932 | -50% | 9.0 | 17.0 |
| GET /items/{id} (path + Dep) | 334895 | 322958 | -4% | 17.0 | 23.0 |
| GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes) | 291898 | 270701 | -7% | 19.0 | 29.0 |
| GET /search (query list, header, cookie, list output) | 60684 | 111183 | +83% | 89.0 | 82.0 |
| POST /items (JSON body model) | 227093 | 244318 | +8% | 29.0 | 38.0 |
| GET /me (scheme + dependency class) | 399054 | 422035 | +6% | 23.0 | 24.0 |
| GET /scoped (SecurityScopes + dependencies:) | 308676 | 430008 | +39% | 23.0 | 22.0 |
| POST /items invalid (422, 5 errors) | 104527 | 192340 | +84% | 60.0 | 47.0 |
| GET /items/{id} missing (declared 404) | 231068 | 281986 | +22% | 23.0 | 24.0 |

### With YJIT

Measured 2026-12-25 11:36 UTC on Apple M5, load averages 2.95 3.25 3.53.

| request | adornment-api, req/s | Roda, req/s | change | adornment-api, objects/req | Roda, objects/req |
| --- | --- | --- | --- | --- | --- |
| GET /ping (no parameters) | 2032621 | 1024438 | -50% | 9.0 | 17.0 |
| GET /items/{id} (path + Dep) | 672355 | 616571 | -8% | 17.0 | 24.0 |
| GET /service-name/offices/{o}/services/{s} (2 path params, 57 routes) | 632234 | 482060 | -24% | 19.0 | 31.0 |
| GET /search (query list, header, cookie, list output) | 123672 | 163549 | +32% | 89.0 | 82.0 |
| POST /items (JSON body model) | 373938 | 379117 | ~same | 29.0 | 38.0 |
| GET /me (scheme + dependency class) | 797819 | 766072 | -4% | 23.0 | 24.0 |
| GET /scoped (SecurityScopes + dependencies:) | 617233 | 756707 | +23% | 23.0 | 22.0 |
| POST /items invalid (422, 5 errors) | 186792 | 276209 | +48% | 60.0 | 47.0 |
| GET /items/{id} missing (declared 404) | 391145 | 470610 | +20% | 23.0 | 25.0 |

The widest gaps: the 422 builds its details from adornment-model's errors, and `GET /search`
validates its output (a `SearchOut` holding five `ItemOut` models, read and written by
adornment-model in one pass), which the Roda app does not do at all.

## Boot

`boot.rb` measures one app per process: `require`, class definition, `App.new`, the objects and bytes that
stay, and RSS. `BOOT_APP=shop` is `examples/shop`; `BOOT_APP=endpoints-200` is 200 endpoint classes with a
Path, a Query and a Header parameter each. `before_after.rb` runs it for two checkouts:

```sh
mkdir -p /scratch/adornment-api && git archive main | tar -x -C /scratch/adornment-api
```

A checkout uses the adornment-core and adornment-model folders beside it, or else the installed gems. The
report names the versions: to compare the api alone, both sides need the same ones. For the effect of
starting YJIT after the app is built, see the README's
[deployment note](../README.md#deployment-enable-yjit-after-the-app-is-built).
