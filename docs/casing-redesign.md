# Wire names: who decides how JSON keys look

Status: approved 2026-12-21 with the recommended answers; Phase 1 spike done; Phase 2 (casing variants in adornment-model) done 2026-12-21, uncommitted (below). Phase 3 (the API on the variants) done 2026-12-21, uncommitted (below). Phase 4 (README polish, benchmarks doc) next. Affects adornment-model and adornment-api.

## Question

Ruby fields are snake_case. Some clients want `fullName`, `full-name` or `FullName` in their JSON.
Who decides that: the model class, or the API that puts the model on the wire?

Today both decide, through two mechanisms that grew separately.

## Current approach

### 1. Model wire names (adornment-model)

Added after 0.1.0; uncommitted and unreleased (`CHANGELOG.md`, Unreleased).

- `Field String, key: "services.id"`: one field's name outside Ruby.
- `include Adornment::Model[names: :dashed]`: every field of the class (inherited) as
  `office-name`. Only `:declared` and `:dashed` exist. A field's own `key:` wins.
- `IR.build` resolves both into `field[:key]` (`ir.rb`, `field_entries`). That key is baked into
  everything the engines compile:

| Consumer | Where |
|---|---|
| String-keyed input (validate, validate_to_h) | codegen `compiler.rb` (`IR.key`), plain `interpreter.rb` |
| Error paths (`IR.step`) | `errors.rb`, engines |
| `to_wire`, `to_json` | `shared/wire.rb` (generic Ruby walk, not compiled) |
| JSON Schema | `json_schema.rb` |
| Duplicate-name check | `ir.rb` `check_keys!` |
| Conformance | `rspec/conformance/names.rb` |

Readers, `new`, Symbol-keyed input and `to_h` keep the Ruby names. Map keys are never renamed.
The native engine reads IR v6 and has no wire names at all (it is behind on IR v8 anyway).

### 2. API casing (adornment-api, built this week)

- `App[casing: :camel]`, `Output X, casing:`, `Body[X, casing:]`. Values `:declared`, `:snake`,
  `:camel`, `:pascal`, `:kebab`.
- Implemented as a runtime rewrite around the model (`casing.rb`, 383 lines: `Style`, `Table`,
  `Plan` with Reading/Writing). Input Hashes are renamed into Ruby names before the model
  validates. Output is dumped, then renamed again. Error paths are mapped back to the keys as
  sent. `AnyOf` members are picked by a heuristic. Map key collisions are detected in Ruby.
- Covers JSON bodies and responses only. Not query, header, cookie or form names, not JSON:API
  documents, not error bodies.
- Cost: under YJIT, rendering a model instance goes from 0.15 µs (declared) to 1.13 µs (camel),
  and a Hash from 1.15 to 2.15 µs. The model's compiled fast path is skipped whenever a style
  renames something.

### 3. Where the API uses model wire names

| API feature | Uses |
|---|---|
| Body/response read and write (`ModelAdapter`, `@renamed` → `Wire.dump`) | `IR.key` |
| Output reader (objects and Hashes → model input) | `IR.key` (`model.rb` `Reader`, `Plan`) |
| Flattened query/form models (`q[is-active][eq]`, `per-page`) | `model_fields` → `IR.key` |
| 422 locations | `runtime/locations.rb` → `IR.key` |
| JSON:API member names (`created-at`) | `json_api.rb`, `json_api/*.rb` → `IR.key` |
| Casing exceptions (own `key:` wins, `dashed` loses) | `casing.rb` `own_key?` |

The JSON:API request spec relies on `names: :dashed` for both the document members and the
query model (`q[is-active][eq]=true&q[services.id]=4&per-page=3`).

## Problems

1. **Two sources of truth.** The class says `dashed`, the app says `camel`. Precedence rules
   decide (own `key:` wins, `dashed` loses), and the reader has to know them.
2. **A convention on a data class.** `names: :dashed` ties one wire format to the class. Serving
   the same class to two clients in two formats needs the runtime rewrite on top.
3. **Two renaming passes.** The model compiles keys, then the API renames them again in Ruby:
   slower (above), and about 380 lines of renaming, locating and `AnyOf` guessing that the model's
   engines already do correctly for their own keys.
4. **Uneven coverage.** `dashed` applies everywhere (bodies, query models, JSON:API, errors);
   `casing:` applies to JSON bodies only. Two words for one idea: `names:` and `casing:`.
5. **Engines disagree.** codegen and plain honour `key:`; native ignores it.

## Proposal

Principle: **the model declares data; the place that puts it on the wire chooses the casing.**
The model keeps only exceptions that are part of a contract.

### Model (adornment-model)

1. **Keep `key:`** for single names Ruby cannot spell or a contract fixes (`"ID"`,
   `"services.id"`, `"@type"`). An explicit `key:` always wins over any casing.
2. **Remove `Model[names: :dashed]`.** `:kebab` casing replaces it.
3. **Casing becomes a compile-time parameter, not a runtime rewrite.** The IR stays casing-free
   (only explicit `key:` in `field[:key]`). An engine compiles a *variant* of a class per casing
   it is asked for, with the cased key literals in the generated code:
   - variants are cached per (class, casing); nested classes get the same casing;
   - `:declared` is today's code, unchanged and still the default;
   - map keys: written in the casing and read back as snake_case, with a `key_conflict` error from
     the engine when two keys become one;
   - error paths come out in the casing as sent, because the engine reads by those keys;
   - two fields that become one key under a casing (`line_1`, `line1`) raise a DefinitionError
     when that variant compiles (a boot error in the API).
4. **Public entry point: `TypeAdapter`**, which already exists:
   `TypeAdapter[UserIn, casing: :camel]` → `validate`, `validate_to_h`, `dump`, `json_schema`.
   `Model#to_json` and `to_wire` stay declared; `to_wire(casing: :camel)` is optional.
5. **Move `Casing.convert`, `words`, `STYLES` and `PATTERNS`** from adornment-api into
   adornment-model (`Adornment::Model::Casing`), since the engines need them.
6. JSON Schema: `Generator.new(casing:)` replaces the `renames:` hook.
7. Native engine: declares no casing support. A non-declared casing on a native class raises
   `NotImplementedError` (the existing `check_supported!` path) until native catches up with IR v8.

### API (adornment-api)

1. `casing:` stays the option name: `App[casing:]` default, overridden by `Output X, casing:`,
   `Body[X, casing:]` and (new) `JSONAPI[X, casing:]`.
2. `ModelAdapter` and `Caster` hold a `TypeAdapter` variant instead of a `Casing::Plan`. The
   runtime rewrite (`Table`, `Plan`, Reading, Writing, the `AnyOf` heuristic) is deleted. The
   fast path is the only path.
3. JSON:API documents follow the casing (today: always the model's names).
4. The output `Reader` reads objects by Ruby names and Hashes by Ruby or cased names, then
   validates through the variant.
5. 422 locations and OpenAPI components come from the variant (one component per casing used,
   suffixed only when a model is served in several casings, as now).

### Migration

- `include Adornment::Model[names: :dashed]` → remove it, and use `App[casing: :kebab]` or
  `JSONAPI[X, casing: :kebab]` where the class is served.
- The JSON:API request spec and the model's `names.rb` conformance move to casing.
- Nothing is released, so no deprecation period.

## Open questions

1. **Query, form and header models.** Does `App[casing:]` also rename flattened query and form
   models (`per-page`, `q[is-active]`)? Options:
   - (a) JSON only (bodies, responses, JSON:API). Query and form names stay declared unless
     `Query[X, casing:]` / `Form[X, casing:]` says so. Scalar keyword parameters keep `alias:`.
     *Recommended:* query conventions often differ from JSON ones.
   - (b) every model on the wire, scalar keyword parameters included.
2. **Error bodies** (`HTTPError` models): follow the app casing, or stay declared as today?
   Recommended: follow it, since clients parse them like any response.
3. **Standalone `to_json`:** declared only, or `to_json(casing:)`? Recommended: declared only;
   `TypeAdapter[X, casing:]` is the explicit way.
4. **Keep `:snake` as a casing**, distinct from `:declared`? It only differs for map keys and
   explicit `key:`. Recommended: keep it (it normalises incoming map keys).

## Plan

Each phase ends green: model, native, api (Rack 3 ± YJIT, Rack 2), shop, umbrella, RuboCop, RBS.
Every behaviour fix gets a regression spec that fails when the fix is reverted.

| Phase | Gem | Work | Done when |
|---|---|---|---|
| 0 | both | Answer the open questions | approved |
| 1 | model | Spike: one casing variant in the codegen engine for a flat class (key literals, error paths); measure validate and dump against declared | variant within ~10% of declared; approach confirmed or revised |
| 2 | model | `Model::Casing` (moved), variants in codegen and plain (nested, lists, maps, `AnyOf`, `Unset`, `extra: :forbid`), `key_conflict`, per-variant duplicate check, `TypeAdapter[..., casing:]`, `Generator.new(casing:)`; remove `names: :dashed`; conformance `names.rb` → `casing.rb`, run for every engine; native refuses casings | model suite green; conformance covers each casing |
| 3 | api | `ModelAdapter`/`Caster` on variants; delete the runtime rewrite; JSON:API and query models per question 1; locations and OpenAPI from variants; migrate the specs | api + shop green, `casing_spec` unchanged in behaviour |
| 4 | both | README, CHANGELOGs, RBS; benchmark camel vs declared render | numbers recorded in `docs/benchmarks.md` |

## Phase 1 spike results (2026-12-21)

Approved with the recommended answers to the open questions. The spike is a throwaway script
outside the gems (scratchpad `casing/spike.rb`, `check.rb`, `bench.rb`, `boot.rb`). It subclasses
the codegen `Compiler`, gives it the IR with cased keys, and installs the result as methods of
their own: `__model_validate_str_camel`, `__model_json_str_camel`,
`__model_validate_to_h_str_camel` (with table `MODEL_T_CAMEL` / `MODEL_TD_CAMEL`), plus a cased
`__model_dump_camel`. Nested classes get their own variant, called by method name.

**Correctness** (codegen engine, flat class with a nested class and a list, one run):
- reads `fullName`, `homeAddress.lineOne`; `to_h` keeps Ruby names;
- `validate_to_h` and the instance dump write cased String keys at every level;
- error paths come out cased, nested ones included (`[:homeAddress, :lineOne]`);
- the Ruby name (`full_name`) is an undeclared key: ignored, or `extra_forbidden` under
  `extra: :forbid`;
- an explicit `key: "ID"` is kept under `:kebab`.

**Speed** (µs per call, best of 5 × 200k, Ruby 4.0.5, one machine):

| | declared | variant (camel) | today's runtime rewrite (camel) |
|---|---|---|---|
| validate, String keys → instance | 1.01 | 1.01 | 2.76 |
| YJIT | 0.36 | 0.37 | 1.61 |
| validate_to_h, Hash → wire Hash | 0.73 | 0.74 | n/a |
| YJIT | 0.23 | 0.24 | n/a |
| dump an instance | 0.24 | 0.24 | 1.94 |
| YJIT | 0.15 | 0.16 | 1.11 |

The variant costs the same as the declared code (within ~5%, inside the noise), and is 3–7×
faster than the runtime rewrite. The target (within ~10% of declared) is met.

**Boot** (300 classes, 5 fields each): declared compile 1.18 ms/class, `validate_to_h` install
0.57 ms/class, a camel variant (all four methods) 0.86 ms/class. So each casing a class is served
in adds about half its compile cost, once.

**What the spike did not do** (all Phase 2 work):
- map keys (written cased, read back as snake_case, `key_conflict`);
- the plain engine;
- `AnyOf`, `Any`, `Unset`, custom validators on containers, and recursive classes (depth
  parameter);
- `Failure#input` for list and map steps in a casing (the spike handles dto steps only), and the
  generated-source safety check, which must also allow the cased String keys of the dumped Hash
  (`"fullName" => v0`); the spike skipped it;
- lazy installation (stubs, as `validate_to_h` does) so unused variants cost nothing.

**Decision:** Phase 1 confirms the approach. Phase 2 builds variants into the model gem's
`Compiler` (a `casing:` parameter, suffixed method and table names) and `Shared::Dumper`, rather
than as a subclass.

## Phase 2 results (2026-12-21)

Built into adornment-model, every item the spike left out included:

- `Klass.cased(casing)` returns a frozen `Casing::Variant`, cached per (class, casing). It has
  `validate`, `validate!`, `validate_json`, `to_wire`, `validate_to_wire` and `json_schema`.
- `Casing.ir` gives the cased IR. Two fields that the casing names alike raise
  `DefinitionError`.
- codegen and plain each compile `__model_validate_str_<c>` and `__model_json_str_<c>` from that
  IR. Nested classes are called by the suffixed method names.
- `Shared::Dumper` writes `__model_to_wire_<c>` for every engine.
- codegen compiles `__model_validate_to_wire_<c>` lazily, behind a stub, as one pass. Other
  engines get validate then dump.
- String map keys are read into snake_case before their checks, so two keys that become one fail
  as `duplicate_key`. They are written in the casing after validation; two that would become one
  raise `Casing::KeyConflict`.
- `Locate.input` reads cased keys, so each error carries the input it refers to.
- `JSONSchema::Generator.new(casing:)` replaces the `renames:` hook and takes over the map-pattern
  and enum logic from the API's `Style#map`. The API's two call sites now pass `casing:`.
- `TypeAdapter[type, casing:]` and `#with_casing` cover the classes inside a type. The adapter's
  own `value` field is exempt from the casing.
- `AnyOf` members follow the casing.
- `safe_source?` accepts a written key only as the key of the result Hash: `{ "<key>" => vN`.
- `keys: :symbol` classes are refused, and so is an engine without `install_casing` (the native
  engine): `Engine::Unsupported`.

Tests:

- A new conformance topic, "key casing (cased)", with 13 examples per engine. It runs against
  codegen, plain and the `validate_to_h` differential.
- spec/casing_spec.rb (7 examples) and 3 new examples in the codegen safety spec.
- The golden file was re-recorded only for the new spec classes. The existing classes were
  byte-identical before re-recording.

Runs (Ruby 4.0.5):

| Suite | Result |
|---|---|
| model | 1350/0 |
| model, YJIT | 1350/0 |
| api, Rack 3 | 460/0 |
| api, Rack 3, YJIT | 460/0 |
| api, Rack 2 | 460/0 |
| shop, gem bundle | 112/0 |
| shop, Rack 2 | 112/0 |
| umbrella | 8/0 |
| api RuboCop | no offenses |
| api RBS (`-I sig -I rbs_stubs`) | exit 0 |

Controls: undoing any of these fails its spec, and restoring it passes:

- `Locate`'s casing lookup;
- codegen's map-key read;
- plain's map-key read;
- the generator's cased map;
- the written-key position in `safe_source?`.

Speed, µs per call, best of 5 × 200k, on a 5-field class with a nested class and a list:

| Operation | codegen | codegen, YJIT | plain | plain, YJIT |
|---|---|---|---|---|
| `validate`, declared | 0.95 | 0.35 | 2.98 | 0.90 |
| `validate`, camel | 0.98 | 0.36 | 2.97 | 0.93 |
| `validate_to_h`, declared | 0.70 | 0.21 | 3.21 | 1.07 |
| `validate_to_wire`, camel | 0.75 | 0.25 | 3.24 | 1.07 |
| `user.to_wire`, declared | 1.78 | 1.06 | 1.75 | 1.03 |
| `camel.to_wire(user)` | 0.26 | 0.17 | 0.26 | 0.17 |

The YJIT `validate_to_h` figure is the one measured first in a fresh process. Measured after
`validate` in the same process it reads 0.55 with or without a variant, an artefact of the
benchmark's shared timing block. The declared `to_wire` is the generic, uncompiled one.

Not done (Phase 3): the API still uses its runtime rewrite; `names: :dashed` still exists. Not
measured: boot cost of the real implementation (the spike's figure stands).

## Phase 3 results (2026-12-21)

The API runs on the model's variants; its runtime rewrite is gone.

- `Casing` is a thin module (STYLES, PATTERNS, `convert`, `problem`, `resolve`); `Casing::Plan`,
  `Table` and `Style` are deleted. A casing is a Symbol (nil for declared) everywhere.
- `ModelAdapter` holds the variant (`ModelAdapter.cased`, which turns `Engine::Unsupported` into a
  definition problem). Bodies are read by `variant.validate`, responses written by `to_wire` /
  `validate_to_wire`, schemas from `variant.json_schema`. A `Casing::KeyConflict` in a response is
  a `ResponseValidationError`. Output casings compile their one-pass dump at build
  (`Variant#compile_wire!`).
- `Caster` passes `casing:` to `TypeAdapter`. Error locations (`PointerResolver`) name fields and
  map keys with `Model::Casing.key` / `write_key`.
- JSON:API follows the casing: `Definition` per (class, casing) with `keys`; writer, request
  reader, `include`/`fields` and the OpenAPI documents use it. **Deviation from the plan:** no
  `JSONAPI[X, casing:]`. A document takes the casing of its `Output`/`Body` (else the app's), which
  already covers one-place overrides.
- `Query[Model, casing:]` (query models stay declared unless asked); `casing:` on a non-model query
  is a definition problem.
- Error bodies: the error's own fields follow `App[casing:]` in both renderers
  (`Renderers.meta`, `with_casing`), documented in OpenAPI; each error class's casing is compiled at
  build. Members the renderer defines (`code`, `message`, `detail`, `loc`) keep their names.
- adornment-model: `names: :dashed` removed (config, IR, conformance topic now "names outside Ruby
  (key:)" with explicit `key:`). The declared variant's `to_wire` / `validate_to_wire` now give
  String keys as `Model#to_wire` does.
- Map keys: the conversion had two regex `gsub`s, a split, a reject and two maps per key
  (~1 µs, 17–19 allocations). It now has fast paths (snake in any casing; kebab and simple
  camel/Pascal into snake), checked against the general split on 5000 random names per casing, and
  a bounded per-casing cache.

Tests: casing_spec 23 examples (JSON:API, action-raised locations, Query casing, error fields,
definition problems, response map-key clash); json_api_request_spec migrated to `casing: :kebab`;
model casing_spec 10 examples (fast-path equivalence, cache bound, `compile_wire!`).

Runs (Ruby 4.0.5):

| Suite | Result |
|---|---|
| model | 1353/0 |
| model, YJIT | 1353/0 |
| api, Rack 3 / Rack 3 YJIT / Rack 2 | 465/0 each |
| shop, gem bundle / Rack 2 | 112/0 each |
| umbrella | 8/0 |
| api RuboCop | no offenses |
| api RBS | exit 0 |

The api, shop and umbrella runs were before the last model fix (the cache's length bound for
Symbol keys); the model suites were after it.

Controls, each undone then restored (fails, then passes): locations casing, JSON:API writer
casing, JSON:API request reader, `Query` casing, error-body casing, response map-key clash, body
fast path, KeyConflict message, declared variant String keys, fast path equivalence (two
breakages), cache size bound, cache length bound.

Speed through `App#call`, a POST with a 5-field body (a list, a 2-key map of a nested class)
echoed back; best of 5 × 50k, allocations per request, Ruby 4.0.5:

| casing | interp | YJIT | allocs |
|---|---|---|---|
| declared | 10.07 µs | 5.71 µs | 69 |
| camel | 10.89 µs | 6.39 µs | 69 |
| kebab | 10.91 µs | 6.10 µs | 69 |

Before the fast paths and cache: camel 15.93 / 11.39 µs and 137 allocations. Fields cost nothing
to rename (validate with no map: 0.94 vs 0.95 µs); what remains is the map writer (`to_wire` with
2 map keys 0.91 µs vs `__model_dump` 0.53 µs). App build with a casing: +0.03–0.13 ms.

## Risks

- **Engine work is the bulk.** Compiled methods live on the class itself and call nested classes
  by method name, so a variant needs its own method names per casing (or hidden holder objects).
  Phase 1 exists to settle this before the rest.
- **Boot time:** one extra compilation per (class, casing) actually used. Most apps use one
  casing, so the same count as today.
- **Generated-source safety:** cased keys must still pass `Field::KEY` and `safe_source?`. The
  casings only produce letters, digits, `_` and `-`, which pass.
- **Native** stays unable to serve non-declared casings until its IR catches up.
