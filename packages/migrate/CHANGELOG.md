# Changelog

## 0.6.0 - 2026-12-31

### Minor Changes

- [`5fcf9ac`](https://github.com/unmbt/ciallo/commit/5fcf9ac461fb695d75db29a3e89bc050e09aa5d2) Thanks [@Wyatex](https://github.com/Wyatex)! - Add live MySQL support to `ciallo-migrate` CLI, Cloudflare KV adapter in `ciallo-js`, and non-breaking HTTP/R2/doc improvements:
  - `unmbt/ciallo-migrate`: add `unmbt/ciallo-driver-mysql` integration to the native `ciallo-migrate` CLI (`mysql://` DSN parsing, dialect-aware backtick quoting and MySQL missing-table detection `1146`/`42S02` for read-only `--dry-run`, updated CLI help/error messages, and unit + live MySQL tests).
  - `unmbt/ciallo-js`: add `JsKvNamespace`, `CfKvStore` (implementing `@runtime.KvStore` with Cloudflare KV 60s minimum TTL clamping and non-atomic CAS marker), `CfKvStore::from_env`, and `JsEnv::get_kv`.
  - `unmbt/ciallo-resilience`, `unmbt/ciallo-otel`, `unmbt/ciallo-wasi`: implement `@runtime.HttpClient::send_with_options` and `send_no_redirect` on `ResilientHttpClient`, `TracingHttpClient`, and `WasiHttpClient` so per-request `HttpSendOptions` are forwarded instead of silently dropped; bump `packages/adapter-wasi/wit/world.wit` package version to `0.5.0`.
  - `unmbt/ciallo-blob`: stream `R2BlobStore::get_stream` directly from `R2ObjectBody.body` (`ReadableStream`) with native R2 `range` pushdown and `ByteStream::with_cleanup` reader cancellation (falling back to `arrayBuffer()` when `.body` is absent), and document `put_stream` buffering semantics.
  - `unmbt/ciallo-id`: document clearly in `Ulid` / `UlidGenerator` docstrings that monotonic ULIDs increment the random payload within the same millisecond and must not be used as security/session/invite tokens.
  - `unmbt/ciallo-gen`: include `mysql://...` in the live `ciallo-migrate` CLI hint and fix the stale `#ciallo.schema` unsupported-construct message to include tagged enums.

### Patch Changes

- [`504878b`](https://github.com/unmbt/ciallo/commit/504878b7eb7fa5d2024e682e0b00211fd3456ddc) Thanks [@Wyatex](https://github.com/Wyatex)! - Extract shared WinterTC SSR runtime layer (`unmbt/ciallo-ssr-wintertc`) and introduce native V8 SSR engine (`packages/ssr-v8` / `unmbt/ciallo-ssr-v8`, ADR-029):
  - `unmbt/ciallo-ssr-wintertc` (new package): engine-neutral WinterTC two-phase JS bootstrap (V8 Heap Snapshot & QuickJS bytecode compatible), unified OS CSPRNG entropy stub (`ciallo_wintertc_random_fill`), WHATWG URL resolution utilities, and concurrent sub-fetch HTTP bridge.
  - `unmbt/ciallo-ssr-qjs`: refactor to depend on `unmbt/ciallo-ssr-wintertc` with zero public API changes, align `unmbt/cac` to `0.1.2`, and add SSR render latency benchmarks (`light_html` & `tree_500_nodes`).
  - `packages/ssr-v8` (`unmbt/ciallo-ssr-v8`, standalone `moon.work` + dedicated 3-OS CI): native V8 15.9 WinterTC SSR engine backed by `unmbt/v8@0.1.0` with process-local WinterTC Heap Snapshot warm-up, ESM Module Code Cache, native TypeScript execution with 1:1 stack lines, embedded ICU `Intl`, `WebAssembly`, virtual `node:async_hooks` (`AsyncLocalStorage`), concurrent `TaskGroup` fetch pump, streaming `Body::stream_with_cleanup`, and dual-layer CPU/wall timeout + OOM self-healing. (Release note: when `moonset version` opens the Release PR and bumps `unmbt/ciallo-ssr-wintertc`, `scripts/lint-workflows.mbtx` automatically enforces syncing `packages/ssr-v8/moon.mod` + `packages/ssr-v8/CHANGELOG.md` before merge, and `unmbt/ciallo-ssr-v8` is published immediately after `unmbt/ciallo-ssr-wintertc` lands on mooncakes.io.)
  - `unmbt/ciallo-gen` & `unmbt/ciallo-migrate`: align `unmbt/cac` dependency to `0.1.2`.
- Updated dependencies [[`a09cf17`](https://github.com/unmbt/ciallo/commit/a09cf171bbef65bd3b65aec1b4803bad6aa5c58e)]:
  - unmbt/ciallo-driver-sqlite@0.5.1

## 0.5.0 - 2026-12-20

### Minor Changes

- [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96) - v0.5 Round 3 Wave 1 & Wave 2 (ADR-022):
  - `ciallo-gen`: add struct `#ciallo.serde(rename_all="camelCase"|"snake_case"|"kebab-case"|"PascalCase")` and field-level `#ciallo.rename(...)` generating matching `Schema`, `ToJson`, and `FromJson`; enhance `eden --target ts --with-runtime` with `CialloOperations` / `OpParams` / `OpQuery` / `OpBody` / `OpResponse`, OpenAPI tag-grouped namespaces, `getAuthToken`, `filterQueryValue`, `timeoutMs`, `meta`, `onError`, and `shouldRetry`.
  - `@unmbt/ciallo-cli`: add multi-app Monorepo `apps` configuration, `gen.eden` array targets, and `--app <name>` filtering.
  - `ciallo-driver-mysql`: add official MySQL 5.7/8.0 pure MoonBit wire protocol driver across Native, Node.js/Bun (zero-npm dynamic `node:net`/`node:tls` + optional `JsMysqlDriver` `mysql2` bridge), and Wasm.
  - `ciallo-orm`, `ciallo-migrate`, `ciallo-queue-outbox`, `ciallo-data`: complete MySQL production DDL/diff/advisory-lock/outbox support, add `DataError::{ConstraintViolation, QueryRejected}`, extend `AuditHook` with `created_by_col`/`updated_by_col`/`TimestampUnit`, add `BlockAttackHook`, and extend `SoftDeleteHook` with `SoftDeleteStrategy::ZeroOrId`.
- [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca) - v0.5 Round 2 fullstack DX enhancements (`TASK-01`..`TASK-05`):
  - `unmbt/ciallo-gen` (`TASK-01`): enhance `generate_eden_ts(..., with_runtime=true)` with `ApiResult<T>` & `client.safe.<op>(...)` Result-style callers, `ClientOptions.{csrfEndpoint, csrfTokenField}` concurrent-deduplicated auto-fetch + `setCachedCsrfToken`, and binary/non-JSON (`Promise<Response>`) + `FormData` / binary body support while keeping `with_runtime=false` backwards-compatible.
  - `unmbt/ciallo-security` (`TASK-02`): add `CsrfIssuer`, `csrf_issuer_key`, `ensure_csrf`, `rotate_csrf`, and `CsrfOptions.{cookie_secure, cookie_same_site}` wired automatically by `CsrfBundle::install`; add `derive_session_key` and `host_cookie_name` helpers.
  - `unmbt/ciallo` (`TASK-03`): add `Context::require_param`, `UploadedFile` + `Context::read_uploaded_file`, `Context::attachment_response`, and `require_key_guard` (exported from `unmbt/ciallo/core` and re-exported at `unmbt/ciallo`).
  - `unmbt/ciallo-orm` (`TASK-04`): add `to_sql_values`, `named_in_params`, and `named_in_chunks` to `unmbt/ciallo-orm/query` (re-exported at `unmbt/ciallo-orm`).
  - `unmbt/ciallo-ssr` & `unmbt/ciallo-migrate` (`TASK-05`): add cross-target `MockSsrEngine::{from_fn, static_html}` to `unmbt/ciallo-ssr` and Native/JS `with_memory_migrated_db` test fixture helper to `unmbt/ciallo-migrate`.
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

## 0.2.1 - 2026-12-08

### Patch Changes

- [`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave 0 P0 security, data integrity, and stability hotfixes:
  - Core & Router (`CORE-01`..`CORE-04`): collapse leading slashes in `strict_trailing_slash_redirect` to block `308` open redirects; fix Track 2 `Union` normalization & `FieldMask` projection so extra sensitive fields are stripped rather than leaked; bound consecutive `\r` bytes in `NdjsonDecoder` and discard unterminated EOF events in `SseDecoder::finish` per WHATWG §9.2.6; reject encoded `%2F` inside wildcard segments and support empty-suffix wildcard matching.
  - Native & JS Adapters (`ADAPT-01`..`ADAPT-04`): serialize `NativeWsConn::send` with a semaphore, enforce 125-byte ping & bounded receive limits; enforce `body_read_timeout_ms`, `max_url_bytes` (`414`), `max_header_bytes` (`431`), and RFC 9112 `TE`+`CL` rejection (`400`); add `ProxyHeaderStrategy` (default `XForwardedOnly`), `trusted_proxy_cidrs`, and strict IPv4/IPv6 validation; propagate `Request.signal` cancellation, guard `1xx`/`204`/`205`/`304`/`HEAD` null bodies, and enable Node `Readable.toWeb` backpressure & lazy stream reading in `adapter-js`.
  - Data Suite & Redis (`DATA-01`..`DATA-05`): poison and close interrupted `RedisClient` pipelines to wake followers and prevent cross-request RESP data bleed (with auto-reconnect on `connect()`), block stateful commands on multiplexed clients, and add `RespDecoder` bulk/depth caps; implement dedicated-client `acquire_advisory_lock` on `JsPgDriver`; pool `PgDriver::begin_tx` connections and reject `25P02` aborted commits; block write/RETURNING queries in `D1Tx::query_rows` and enforce Cloudflare D1's 100 bind-parameter cap in ORM batching/preloading; bind SQLite `PRAGMA foreign_keys = OFF/ON` to a single writer connection, assert `PRAGMA foreign_key_check` rows, and emit destructive change warnings in `diff_schemas`.
  - Enterprise Kits, SSR, Codegen & Release (`KIT-01`..`KIT-04`, `SSR-01`..`SSR-02`, `GEN-02`..`GEN-04`, `GOV-01`): replace `xorshift64*` with RFC 8439 ChaCha20 CSPRNG and explicit Wasm entropy registration in `ciallo-id`; bound `MemoryKv` with LRU eviction and add atomic `KvStore::put_if_absent` (`SET NX`) distributed locking to `IdempotencyBundle`; persist `attempts` + lease tokens in `RedisJobQueue` Lua scripts with DLQ reaping and add retry backoff/DLQ isolation to `OutboxQueue`; mount `StaticBundle` SPA fallback on `App::fallback` instead of Stage 1; propagate internal `Set-Cookie` headers and strip `accept-encoding`/hop-by-hop headers in SSR `loopback_fetch`; preserve `QjsWorker.slice_timed_out` across `reset_request_state`; add cycle guards to `contains_dynamic_or_sensitive`, generate matching `ToJson`/`FromJson` for custom tagged/renamed enums, generate `*_by_pk` CRUD for composite primary keys, and guard `moonset-release.yml` publish against already-tagged `release-state.json`.
- [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc) Thanks [@Wyatex](https://github.com/Wyatex)! - Harden P0 correctness and security boundaries across the workspace:
  - `unmbt/ciallo-redis`: upgrade Native `tls=true` over `@tls.Tls` (explicitly rejecting `tls=true` on Wasm raw sockets), add ACL `username` authentication for RESP3 `HELLO 3 AUTH` and RESP2 `AUTH`, and isolate out-of-band RESP3 `Push` frames in Auto-Pipelining with an optional `on_push` callback.
  - `unmbt/ciallo-native` & `unmbt/ciallo-js`: acquire connection semaphore before `server.accept()` to prevent FD leaks at `max_connections`, add `header_timeout_ms` / `keep_alive_timeout_ms` (Slowloris defense) with clean idle task cancellation on shutdown, and harden `trust_proxy` client IP extraction with right-to-left `trusted_proxy_hops` and highest-priority `real_ip_header` (plus `JsServeOptions`).
  - `unmbt/ciallo-otel` & `unmbt/ciallo`: propagate Stage 1 `on_request` hooks through `use_bundle` so `OtelBundle` measures full end-to-end durations including 404/400/422 spans; add bounded `max_queue_size` + `dropped_count`, transient failure re-queueing, `Lifecycle::run_background` periodic `flush_interval_ms` timer flushing, and single-backoff retry on `on_stop`.
  - `unmbt/ciallo-actuator`: negotiate OpenMetrics 1.0 vs Prometheus Text 0.0.4 via `Accept` header (fixing `# TYPE` naming and `# EOF` handling) and emit per-route low-cardinality `ciallo_http_request_duration_seconds` histograms.
  - `unmbt/ciallo-migrate`, `unmbt/ciallo-orm`, & `unmbt/ciallo-driver-pg`: add dedicated-session PostgreSQL advisory locking (`pg_advisory_lock`/`pg_advisory_unlock`) for `apply_migrations` and `rollback_migrations` and upgrade `split_sql_statements` to support named `$tag$...$tag$` dollar-quoted blocks.
  - `unmbt/webstd`: enforce RFC 6265bis case-insensitive `__Host-` / `__Secure-` cookie prefix rules and RFC 9110 token name validation in both serialization and `Set-Cookie` parsing.
- [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15) Thanks [@Wyatex](https://github.com/Wyatex)! - Native database migration CLI, multi-file strict codegen, real WASI Preview 2 Canonical ABI bindings, SSR/MCP/security protocol hardening, and data driver production fixes:
  - Migration CLI & Codegen: split out native `ciallo-migrate` CLI connecting directly to PostgreSQL and SQLite (`status|apply|down|verify|seed`, strictly read-only `--dry-run`, full SQLite/PG URL parsing) and replace mock DB execution in `ciallo-gen` with explicit `migrate verify-offline`; upgrade `ciallo-gen` to multi-file package-directory resolution, strict `#ciallo.*`/`#orm.*`/`#wire.*` directive & parameter diagnostics, OAS 3.1 safe `components.schemas` keys, `NewtypeStruct`/enum payload constraints, `JsonCol`/`Snowflake`/`version_col`/`default` (plus `DEFAULT VALUES` in ORM dialect), `wire_gen` distinct same-type parameters & raising/optional support, and `eden_ts` SSE/NDJSON stream cleanup.
  - WASI Preview 2 & Runtime Clock: implement `--target wasm` `extern "wasm"` `wasi:http@0.2.0` / `wasi:io@0.2.0` / `wasi:clocks/wall-clock@0.2.0` Canonical ABI bindings, `Int64` overflow-checked `cabi_realloc` with per-call scratch reclamation, exact `error-code` discriminants and `u8`/align-8/40B ABI layouts, 4096B write cap + poll loop + resource drop & stream cancellation guards, hop-by-hop header filtering, and pluggable Wasm `SystemClock` without `moonrun`-specific host imports.
  - SSR, MCP, Security & Adapters: harden `RabbitaAppEngine` `__rabbita_transcript` against HTML5 double-escaped script breakout; align SSR SWR `Vary` handling, key-only stable query canonicalization, detached background `Context` cleanups, and `DevProxyEngine` non-auto-redirect (`HttpClient::send_no_redirect`) + `Location` rewrite + `X-Forwarded-*` + bidirectional WS HMR proxy; enforce default fail-closed loopback Origin DNS-rebinding protection and OAuth `401`/`403` `WWW-Authenticate` passthrough in `ciallo-mcp/http`; add stable internal `_sid`, read-only `Session::peek_id()`, `Session::regenerate()`, separate `id_generator`, rightmost proxy hop origin checks in `ciallo-security`, and `Forwarded`/`X-Forwarded-Proto` URL scheme normalization in `ciallo-native`/`ciallo-js`.
  - Data Drivers: add `?statement_cache_size=0`/`pgbouncer=true`/`prepare_statements=false`/`connect_timeout` unnamed statements, `26000`/`0A000` eviction + backend `Close` + bounded single retry, unsigned `read_u16_be`, `CachedStmt.col_index`, and JS `rowMode: "array"` + OID typing in `ciallo-driver-pg`; adopt `stmt.raw({ columnNames: true })`, BLOB decoding, `res.success` checks, savepoint reuse, and read-only `WITH` CTEs in `ciallo-driver-d1`; fix `acquire_tx_lock` monotonic timeout + sticky-cancellation signal handoff, C FFI `sqlite3_stmt_readonly`, lexer-aware `is_read_only_sql`, and JS `busy_timeout = 0` async backoff + positional array row mode + `bun:sqlite` statement finalization in `ciallo-driver-sqlite`.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/webstd@0.3.0
  - unmbt/ciallo-orm@0.3.0
  - unmbt/ciallo-data@0.2.1
  - unmbt/ciallo-driver-pg@0.2.1
  - unmbt/ciallo-driver-sqlite@0.2.1

## 0.2.0 - 2026-12-03

### Minor Changes

- [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0) Thanks [@Wyatex](https://github.com/Wyatex)! - Add production SQL drivers, cross-platform HTTP/Redis transports, WASI HTTP v0.2 streaming, first-class WebSocket routes, Cloudflare Worker handlers, official AST codegen, and migration/ID ecosystem completions:

  - **SQL Drivers (`unmbt/ciallo-driver-pg`, `unmbt/ciallo-driver-sqlite`, `unmbt/ciallo-data`)**:
    - Added pure MoonBit PostgreSQL Wire v3 driver (`proto/` 4-target pure) with OS/Web Crypto CSPRNG SCRAM-SHA-256 authentication, LRU prepared statement caching, out-of-band `CancelRequest` + `Lease::mark_tainted` cancellation propagation, TLS, bounded transaction concurrency, `DataError::SerializationFailure`, and JS serverless (`pg` / Neon / Hyperdrive) bridge.
    - Added SQLite driver with vendored `sqlite3.c` WAL C FFI on Native, auto-detected `bun:sqlite` / `node:sqlite` (`DatabaseSync`) on JS, `1 Writer + N Readers` pool splitting, and extended error code mapping.
  - **Cross-Platform `@runtime.HttpClient` & Multi-Runtime Redis (`unmbt/ciallo-native`, `unmbt/ciallo-js`, `unmbt/ciallo-redis`, `unmbt/ciallo-redis-plugin`, `unmbt/webstd`)**:
    - Added `native_http_client` (`core/async/http` with timeout, cancellation, bounded redirects, response size limits, and streaming SSE/NDJSON) and `fetch_http_client` (Web `fetch` + `AbortController` covering headers and body read).
    - Added `Url::href` / `Url::to_string` in `unmbt/webstd/url`.
    - Added Node.js / Bun `node:net` + `node:tls` TCP transport and Edge `UpstashHttpTransport` (`/pipeline` batching) in `ciallo-redis`, plus `upstash_transport` bridge in `ciallo-redis-plugin`.
  - **WASI Preview 2, First-Class `App::ws`, and Cloudflare Workers (`unmbt/ciallo`, `unmbt/ciallo-wasi`, `unmbt/ciallo-native`, `unmbt/ciallo-js`)**:
    - Upgraded `adapter-wasi` to `wasi:http@0.2.0` / `wasi:io/streams@0.2.0` / `wasi:io/poll@0.2.0` streaming Component Model bridge (`WasiStreamHost`, `handle_wasi_component_request`, and `--target wasm` Canonical ABI helpers).
    - Added platform-neutral `WsPeer` contract in `ciallo/runtime` and first-class `App::ws` routes running full middleware/auth guards before upgrade across `adapter-native` and `adapter-js` (Cloudflare `WebSocketPair`, Bun `ServerWebSocket`, and RFC 6455 Node.js upgrade framing).
    - Added Cloudflare Queues (`to_queue_handler`) and Cron Triggers (`to_scheduled_handler`) exporters in `adapter-js`.
  - **Official AST Codegen, Eden SDK, Migrate & Full-Stack ID Traits (`unmbt/ciallo-gen`, `unmbt/ciallo-migrate`, `unmbt/ciallo-id`)**:
    - Refactored `schema_gen`, `orm_gen`, and `wire_gen` to use official `moonbitlang/parser@0.4.9` AST with nested generics, multi-line attributes, `Nullable[Array[T]]`, doc descriptions, and labelled DI parameters.
    - Upgraded `eden --target mbt` to emit full strongly-typed DTOs, `EdenApiError`, and SSE/NDJSON `EdenStream[T]`; enhanced `eden --target ts` with CRLF SSE framing, hyphenated identifiers, `AbortSignal`, and custom headers.
    - Completed `orm_gen` CRUD, soft/hard delete, offset/cursor pagination, custom PK/FK/table relations, and `#orm.sql` on `fn`; extended `migrate` with indexes, FKs, composite PKs, SQLite 12-step rebuild, `rollback_migrations`, `@crypto.sha256_hex`, and 6 CLI subcommands (`diff|status|apply|down|verify|seed`).
    - Added `ToJson`, `FromJson`, `Schema`, `FromParam`, `ToSqlValue`, and `FromSqlValue` for `Uuid`, `Ulid`, and `Snowflake` in `kit-id` (preserving 4-target purity).

### Patch Changes

- Updated dependencies [[`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4), [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0), [`69e6b1c`](https://github.com/unmbt/ciallo/commit/69e6b1c66e31df7b6e00ba7ed096b7c88f928e28), [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d)]:
  - unmbt/webstd@0.2.0
  - unmbt/ciallo-orm@0.2.0
  - unmbt/ciallo-data@0.2.0

## 0.1.1 - 2026-11-27

### Patch Changes

- [`92257a9`](https://github.com/unmbt/ciallo/commit/92257a9d4d9ce71061057aed18cb8dede74f3b12) Thanks [@Wyatex](https://github.com/Wyatex)! - Phase 7–9 full-stack data suite additions (staying on `0.1.x` patch track):
  - `unmbt/ciallo-data`: 4-target `DataError`, cancel-safe `Pool[Conn]` with `Lease::mark_tainted`, `SingleFlight[V]`, `QuerySpan` + SQLCommenter.
  - `unmbt/ciallo-orm`: 4-target `SqlValue`/`Col`/`Patch`/`TableRef`/`Expr` + Postgres & SQLite/D1 compilers, closure `SAVEPOINT` transactions, `select1`/`select2`/`select3`, `raw_query`, `SoftDeleteHook`/`TenantHook`/`AuditHook`, anti-N+1 `preload_has_many`/`preload_belongs_to`, and RFC 9457 `CapabilityBundle` (`plugin`).
  - `unmbt/ciallo-migrate` & `unmbt/ciallo-gen`: pure-MoonBit SHA-256 drift detection (`_ciallo_migrations`), `diff_schemas`, idempotent seeds, `#orm.*` / `#orm.sql` codegen, DB-first introspect, and compile-time `wire` DI with cycle detection.
  - `unmbt/ciallo`: `FieldMask` sparse field projection (`FieldMask ∩ response_schema`, opt-in `allow_sparse_fields`).
  - `unmbt/ciallo-driver-d1`: Cloudflare D1 JS FFI `SqlDriver` bridge.
  - `unmbt/ciallo-redis` & `unmbt/ciallo-redis-plugin`: standalone RESP2/3 codec & cooperative Auto-Pipelining `RedisClient`, `pipe2`/`pipe3` (`MULTI/EXEC`), SHA-1 `LuaScript`, cancel-safe `subscribe`, stateless `RedisKey[K, V]`, plus `RedisKvStore` + `CapabilityBundle`.
  - `unmbt/ciallo-testing`: per-test auto-rollback ORM fixture `with_rollback_tx`.
- Updated dependencies [[`92257a9`](https://github.com/unmbt/ciallo/commit/92257a9d4d9ce71061057aed18cb8dede74f3b12)]:
  - unmbt/ciallo-orm@0.1.1
  - unmbt/ciallo-data@0.1.1
