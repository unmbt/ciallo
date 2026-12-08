# Changelog

## 0.2.1 - 2026-12-08

### Patch Changes

- [`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave 0 P0 security, data integrity, and stability hotfixes:
  - Core & Router (`CORE-01`..`CORE-04`): collapse leading slashes in `strict_trailing_slash_redirect` to block `308` open redirects; fix Track 2 `Union` normalization & `FieldMask` projection so extra sensitive fields are stripped rather than leaked; bound consecutive `\r` bytes in `NdjsonDecoder` and discard unterminated EOF events in `SseDecoder::finish` per WHATWG §9.2.6; reject encoded `%2F` inside wildcard segments and support empty-suffix wildcard matching.
  - Native & JS Adapters (`ADAPT-01`..`ADAPT-04`): serialize `NativeWsConn::send` with a semaphore, enforce 125-byte ping & bounded receive limits; enforce `body_read_timeout_ms`, `max_url_bytes` (`414`), `max_header_bytes` (`431`), and RFC 9112 `TE`+`CL` rejection (`400`); add `ProxyHeaderStrategy` (default `XForwardedOnly`), `trusted_proxy_cidrs`, and strict IPv4/IPv6 validation; propagate `Request.signal` cancellation, guard `1xx`/`204`/`205`/`304`/`HEAD` null bodies, and enable Node `Readable.toWeb` backpressure & lazy stream reading in `adapter-js`.
  - Data Suite & Redis (`DATA-01`..`DATA-05`): poison and close interrupted `RedisClient` pipelines to wake followers and prevent cross-request RESP data bleed (with auto-reconnect on `connect()`), block stateful commands on multiplexed clients, and add `RespDecoder` bulk/depth caps; implement dedicated-client `acquire_advisory_lock` on `JsPgDriver`; pool `PgDriver::begin_tx` connections and reject `25P02` aborted commits; block write/RETURNING queries in `D1Tx::query_rows` and enforce Cloudflare D1's 100 bind-parameter cap in ORM batching/preloading; bind SQLite `PRAGMA foreign_keys = OFF/ON` to a single writer connection, assert `PRAGMA foreign_key_check` rows, and emit destructive change warnings in `diff_schemas`.
  - Enterprise Kits, SSR, Codegen & Release (`KIT-01`..`KIT-04`, `SSR-01`..`SSR-02`, `GEN-02`..`GEN-04`, `GOV-01`): replace `xorshift64*` with RFC 8439 ChaCha20 CSPRNG and explicit Wasm entropy registration in `ciallo-id`; bound `MemoryKv` with LRU eviction and add atomic `KvStore::put_if_absent` (`SET NX`) distributed locking to `IdempotencyBundle`; persist `attempts` + lease tokens in `RedisJobQueue` Lua scripts with DLQ reaping and add retry backoff/DLQ isolation to `OutboxQueue`; mount `StaticBundle` SPA fallback on `App::fallback` instead of Stage 1; propagate internal `Set-Cookie` headers and strip `accept-encoding`/hop-by-hop headers in SSR `loopback_fetch`; preserve `QjsWorker.slice_timed_out` across `reset_request_state`; add cycle guards to `contains_dynamic_or_sensitive`, generate matching `ToJson`/`FromJson` for custom tagged/renamed enums, generate `*_by_pk` CRUD for composite primary keys, and guard `moonset-release.yml` publish against already-tagged `release-state.json`.
- [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave C hot-path and high-concurrency performance optimizations (`TASK-12`..`TASK-16`):
  - Redis & Redis Plugin (`TASK-12`, `TASK-13`): add dedicated background auto-pipeline flusher (`RedisClient::run_flusher`, `attach_flusher`, `connect_with_group`, and `RedisLifecycle::run_background`) so cancelling a single timed-out caller no longer poisons or closes the shared socket for concurrent pipelined peers; add `RedisClient::evalsha_cached` / `evalsha_cached` and `redis_eval_lua(client)` (`EVALSHA` with `NOSCRIPT` fallback) and upgrade `RedisKvStore::delete_if_equals` to `EVALSHA`.
  - Resilience & Redis Queue (`TASK-13`, `TASK-15`): replace `RateLimiter::SlidingWindow` timestamp arrays with an $O(1)$ dual-window weighted counter (< 128 bytes KV payload regardless of limit); upgrade all 4 `RedisJobQueue` Lua scripts (`poll`/`ack`/`nack`/`requeue_processing`) to `EVALSHA` with automatic `NOSCRIPT` fallback; add `IdempotencyBundle::skip_multipart_body_hash` (default `true`) so streaming `multipart/form-data` uploads bypass full `ctx.bytes()` buffering.
  - Security (`TASK-15`): add `CsrfOptions::allow_multipart_form_field` (default `false`) and `max_multipart_csrf_bytes` (default `65536`) so `CsrfBundle` does not buffer streaming `multipart/form-data` bodies into memory.
  - Actuator (`TASK-14`): replace `MetricsRegistry::phase_durations` map with a 9-slot `FixedArray[HistogramData?]` indexed by `LifecyclePhase`, switch `http_requests`/`http_durations` to structured keys with canonicalized HTTP methods and cached pre-escaped Prometheus labels (privatizing internal `http_requests`/`http_durations`/`phase_durations` storage fields and `HistogramData`), and eliminate per-request closure/string allocations on `record_trace`.
  - Core & Router (`TASK-16`): split `Context` into a compact 12-field hot struct with lazily allocated `ColdContext?` and zero-copy route plan lookups; replace `RouteNode.handlers` `Map` with a 9-slot `FixedArray` + `UInt32` method bitmask (with optional `custom_handlers` overflow) for $O(1)$ dispatch and bitmask `allowed_methods`.
- [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave A security, concurrency, and protocol correctness fixes (`TASK-01`..`TASK-10`):
  - Schema (`TASK-01`): fix `AllOf + Record` response normalization bypass on both compiled (`CompiledSchema::normalize`) and uncompiled (`normalize_json`) paths so nested sensitive/undeclared fields are stripped, while restoring zero-allocation copy-on-write on clean `AllOf` objects.
  - Core (`TASK-02`): add internal `App::fetch_mounted` to share parent `locals`, inherit merged `providers` across single and nested mounts, propagate linked `TraceContext` child spans, defer parent `on_cleanup` across mounted `App::ws` upgrades, and evaluate parent `405 Method Not Allowed` before falling through to mounted sub-apps.
  - ORM & PG Driver (`TASK-03`, `TASK-04`, `TASK-07`): lower PostgreSQL `max_bind_params` conservatively to `32767` across `SqlDriver`/`SqlTx`/`SqlExecutor` and enforce upper-bound checks in `encode_parse`, `encode_bind`, and `PgConnection::run_extended`; serialize `with_rollback_db` single-connection access with `@async.Semaphore(1)` and wrap Postgres statements in implicit `SAVEPOINT` to recover from `25P02`; upgrade `expand_named_sql` with UTF-16 surrogate-safe copying, quoted identifiers, PG dollar-quotes (ignoring `$` in identifiers), dialect-accurate block comments, and PG array slice handling.
  - Resilience & Static (`TASK-05`, `TASK-06`): add `KvStore::delete_if_equals` (atomic in `MemoryKv` and Lua `EVAL` in `RedisKvStore`) and CSPRNG owner-token fencing + configurable `lock_ttl_secs` across all lock-release paths in `IdempotencyBundle`; restrict `StaticBundle` SPA fallback to explicit positive `text/html`/`application/xhtml+xml` `Accept` headers and let non-traversal special encodings pass through Stage 1 under `prefix="/"` while continuing to reject `/` and `\` `..` traversal with `400`.
  - MCP HTTP, WebSocket Adapters & WebStd (`TASK-08`, `TASK-09`, `TASK-10`): add a `defer` cancellation guard around `first_signal.get()` in `mcp/http` to prevent orphan background tool leaks; forward pipeline headers and multi-value `Set-Cookie` on 101 and rejection WS upgrades across Node/Bun/CF Workers and enforce RFC 6455 §8.1 fatal UTF-8 (`1007`) decoding in Node; track `preamble_at_line_start` across `MultipartReader` sliding discards in `webstd/http`.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/webstd@0.3.0
  - unmbt/ciallo-data@0.2.1
  - unmbt/ciallo-redis@0.2.1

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
  - unmbt/ciallo@0.3.0
  - unmbt/webstd@0.2.0
  - unmbt/ciallo-data@0.2.0
  - unmbt/ciallo-redis@0.2.0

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
- Updated dependencies [[`e423cc5`](https://github.com/unmbt/ciallo/commit/e423cc50fb067239573ab191a3a26856d8766792), [`92257a9`](https://github.com/unmbt/ciallo/commit/92257a9d4d9ce71061057aed18cb8dede74f3b12), [`06bbc22`](https://github.com/unmbt/ciallo/commit/06bbc22788d3c3ca61005f43395036efac84fd53)]:
  - unmbt/ciallo@0.1.1
  - unmbt/webstd@0.1.1
  - unmbt/ciallo-data@0.1.1
  - unmbt/ciallo-redis@0.1.1
