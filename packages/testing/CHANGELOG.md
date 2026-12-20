# Changelog

## 0.5.0 - 2026-12-20

### Minor Changes

- v0.5.0 Round 6 release closeout (ADR-028):

  - Unify all 34 public packages on version `0.5.0` (including `unmbt/ciallo-driver-mysql` and `unmbt/ciallo-blob` leaving `0.0.0`) and refresh internal dependency pins; unify `.changeset` package ID prefixes.
  - `unmbt/ciallo`:
    - Align `Context::get` / `require` / `get_state` / `state` on the `locals -> providers -> env` lookup chain and remove duplicate `ContextKey::new` (keep `ContextKey::ContextKey`).
    - Add `AppBuildError::{OpenApi, MissingLifecycleDependency}` and unify extractor contracts (`param_as`, `query_as`, `json_as`, `json_as_opt`, `bytes`, `text`, `json`, `json_opt`) on `raise HttpError` with 422/400/415 ProblemDetails.
    - Validate optional request bodies (`delete_typed_opt_body` / `delete_no_content_opt_body`) in Stage 3 via `STAGE_BODY_OPTIONAL` before `BeforeHandle`; remove redundant NoContent `catch` fallback.
    - Remove `RouteOptions.bearer_auth` / `OperationSpec.bearer_auth` / `guard_group(bearer_auth?)`; `security` is the sole source of truth and `bearer_security()` is re-exported from `unmbt/ciallo`.
    - Converge route builder names: `delete_typed_opt_body`, `delete_no_content_opt_body`, `post/put/patch_no_content_typed` (typed body), `post/put/patch/delete_no_content` (bodyless).
  - `unmbt/ciallo-native` & `unmbt/ciallo-js`: align HTTP client factories (`native_http_client(follow_redirects?)`, `fetch_http_client(max_response_bytes?)`, `max_redirects` default `5`) and rename `JsServeOptions.idle_timeout_seconds` to `keep_alive_timeout_ms` (default 65_000 ms).
  - `unmbt/ciallo-static`: add `--target js` subpackage `unmbt/ciallo-static/cf` hosting `CfAssetsSource` (moved out of `unmbt/ciallo-js`); `adapter-js` drops its reverse dependency on `ciallo-static`.
  - `unmbt/ciallo-gen`: extract the static Eden TS runtime into `eden_ts_runtime.mbt` with unchanged output.
  - `unmbt/ciallo-migrate`, `unmbt/ciallo-ssr-qjs`: CLIs write errors to `stderr` and exit non-zero instead of `abort()`.
  - `unmbt/ciallo-testing`: `TestClient::{get, delete, post_json, put_json, patch_json, ws}` propagate controlled `Error` (invalid URLs surface `@url.UrlError`) instead of `abort()`.

  Migration guide: `docs/decisions/028-v05-round6-release-closeout.md`.

## 0.4.0 - 2026-12-08

### Minor Changes

- [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e) Thanks [@Wyatex](https://github.com/Wyatex)! - Architecture evolution, streaming multipart, advanced ORM/OpenAPI/Eden capabilities, module dependency decoupling, and live-infrastructure CI gating:

  - `unmbt/ciallo`: deferred root `Scope::Global` hook merging in `App::freeze()`, zero-overhead `AroundHook` (`App::on_around` / `RouteOptions.around`), segment-scoped `guard_group` `on_request`, `App::mount(prefix, child)`, hardened `App::ws` (`hide_from_openapi`, `501` without slot, deferred cleanups), lock-free `ContextKey[T]` with O(1) immutable `Env::with_binding` overlays, unified 3-tier `Context::get_state`, and OpenAPI 3.1 multi-auth (`SecurityScheme`), multi-media (`RequestBodySpec`), and `AllOf`/`OneOf`/`AnyOf` schema composition.
  - `unmbt/webstd`: zero-full-buffering streaming `MultipartReader` / `MultipartPart`, `sanitize_filename`, and quote-aware multipart boundary parsing.
  - `unmbt/ciallo-orm`: `Db`/`DbTx` `insert_returning`/`update_returning`/`delete_returning` decoders, CTE (`WITH`/`WITH RECURSIVE`), `Exists`/`InSubquery`/`ScalarSubquery`, `Window` functions, `LockMode` (`FOR UPDATE SKIP LOCKED`), partial unique index `OnConflict.target_where`, quote-aware `Expr::Raw`, and `unmbt/ciallo-orm/testing` (`with_rollback_tx` + single-connection `SAVEPOINT` proxy `with_rollback_db`).
  - `unmbt/ciallo-testing`: decoupled from ORM dependencies, added in-memory duplex `TestClient::ws`, RFC 6265 Cookie Jar (`Path`/`Domain`/`Secure`/empty values), and ESM `node:fs/promises`.
  - `unmbt/ciallo-id`, `unmbt/ciallo-queue`, `unmbt/ciallo-queue-redis`, `unmbt/ciallo-queue-outbox`: decoupled `ciallo-id` to zero-dependency Tier 0, split Redis and Outbox backends out of `ciallo-queue`, and refined `.changeset/config.json` linked groups into a cycle-free unidirectional DAG.
  - `unmbt/ciallo-gen`: preserved strongly-typed path/query parameters (`Int32`/`Double`/`Bool`/`Array[T]`) in `eden_mbt` and added `allOf`/`FormData`/`URLSearchParams` support in `eden_ts`.

### Patch Changes

- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/webstd@0.3.0

## 0.3.0 - 2026-12-03

### Patch Changes

- [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d) Thanks [@Wyatex](https://github.com/Wyatex)! - Fix ciallo-gen eden_mbt/orm_gen/wire_gen emitted code and moon fmt compliance, add hot-path moon bench suites across router/schema/core/crypto/resp, expand CI with full codegen --check/migrate verify/Bun/Wasmtime/benchmark jobs, sync workspace SDD docs to ADR-016 and .moonset/release-state.json lifecycle conventions, and realign all linked release group baselines.
- Updated dependencies [[`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4), [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0), [`69e6b1c`](https://github.com/unmbt/ciallo/commit/69e6b1c66e31df7b6e00ba7ed096b7c88f928e28), [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d)]:
  - unmbt/ciallo@0.3.0
  - unmbt/webstd@0.2.0
  - unmbt/ciallo-orm@0.2.0
  - unmbt/ciallo-data@0.2.0

## 0.1.1 - 2026-11-27

### Patch Changes

- [`e423cc5`](https://github.com/unmbt/ciallo/commit/e423cc50fb067239573ab191a3a26856d8766792) Thanks [@Wyatex](https://github.com/Wyatex)! - Initial v0.1 Web Launch release across the `ciallo` workspace:
  - `unmbt/webstd`: 4-target WinterTC Web Standards primitives (`Url`, `Method`, `status_reason`, `Headers`, structured `Cookie`, `Body`, `ByteStream`, `Request`, `Response`, sync `SseDecoder`/`NdjsonDecoder`).
  - `unmbt/ciallo`: Radix router, 9-stage lifecycle pipeline, scoped plugins & `CapabilityBundle`, `ContextKey[T]`, read-only `Env`, `Nullable[T]`/`Base64Bytes`/`SchemaRef`/`Int64String`, RFC 9457 `ProblemDetails`, OpenAPI 3.1 + Scalar UI, and queue-isolated SSE heartbeats.
  - `unmbt/ciallo-native` & `unmbt/ciallo-js`: pure `native` graceful-drain server and `js` Web Fetch adapter.
  - `unmbt/ciallo-gen` & `unmbt/ciallo-testing`: `#ciallo.schema` canonical-spelling generator, OpenAPI-driven `ciallo-eden` MoonBit/TypeScript RPC SDKs, and fluent `TestClient` + `sync_openapi`.
- [`92257a9`](https://github.com/unmbt/ciallo/commit/92257a9d4d9ce71061057aed18cb8dede74f3b12) Thanks [@Wyatex](https://github.com/Wyatex)! - Phase 7–9 full-stack data suite additions (staying on `0.1.x` patch track):
  - `unmbt/ciallo-data`: 4-target `DataError`, cancel-safe `Pool[Conn]` with `Lease::mark_tainted`, `SingleFlight[V]`, `QuerySpan` + SQLCommenter.
  - `unmbt/ciallo-orm`: 4-target `SqlValue`/`Col`/`Patch`/`TableRef`/`Expr` + Postgres & SQLite/D1 compilers, closure `SAVEPOINT` transactions, `select1`/`select2`/`select3`, `raw_query`, `SoftDeleteHook`/`TenantHook`/`AuditHook`, anti-N+1 `preload_has_many`/`preload_belongs_to`, and RFC 9457 `CapabilityBundle` (`plugin`).
  - `unmbt/ciallo-migrate` & `unmbt/ciallo-gen`: pure-MoonBit SHA-256 drift detection (`_ciallo_migrations`), `diff_schemas`, idempotent seeds, `#orm.*` / `#orm.sql` codegen, DB-first introspect, and compile-time `wire` DI with cycle detection.
  - `unmbt/ciallo`: `FieldMask` sparse field projection (`FieldMask ∩ response_schema`, opt-in `allow_sparse_fields`).
  - `unmbt/ciallo-driver-d1`: Cloudflare D1 JS FFI `SqlDriver` bridge.
  - `unmbt/ciallo-redis` & `unmbt/ciallo-redis-plugin`: standalone RESP2/3 codec & cooperative Auto-Pipelining `RedisClient`, `pipe2`/`pipe3` (`MULTI/EXEC`), SHA-1 `LuaScript`, cancel-safe `subscribe`, stateless `RedisKey[K, V]`, plus `RedisKvStore` + `CapabilityBundle`.
  - `unmbt/ciallo-testing`: per-test auto-rollback ORM fixture `with_rollback_tx`.
- Updated dependencies [[`e423cc5`](https://github.com/unmbt/ciallo/commit/e423cc50fb067239573ab191a3a26856d8766792), [`92257a9`](https://github.com/unmbt/ciallo/commit/92257a9d4d9ce71061057aed18cb8dede74f3b12), [`06bbc22`](https://github.com/unmbt/ciallo/commit/06bbc22788d3c3ca61005f43395036efac84fd53)]:
  - unmbt/ciallo@0.1.1
  - unmbt/webstd@0.1.1
  - unmbt/ciallo-orm@0.1.1
  - unmbt/ciallo-data@0.1.1
