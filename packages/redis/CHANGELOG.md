# Changelog

## 0.4.0 - 2026-12-20

### Minor Changes

- [`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 4 Wave 1 (security encapsulation & foundational helpers):
  - `unmbt/ciallo-config`: make `Secret[T].value` private (requiring explicit `.expose()`); enhance `coerce_env_json` to trim `Boolean`/`Integer`/`Number` strings, split CSV strings into `Array(String)` for `.env`/process env layers, and treat blank `.env`/env strings as omitted for optional fields or `null` for required `Nullable` fields while preserving required non-empty `String` checks.
  - `unmbt/ciallo-actuator`, `unmbt/ciallo-orm`, `unmbt/ciallo-redis-plugin`: deduplicate readiness probes in `run_readiness_probes` / `/readyz` by `check_name()` (last-registered wins, preserving first-seen order); export built-in `SqlHealthCheck` (recording dialect and `elapsed_micros`) and `RedisHealthCheck`.
  - `unmbt/webstd`: add incremental streaming `Sha256State` and `Sha512State` (`Sha256State`/`Sha512State`, `update`, `finalize`, `finalize_hex`, `reset`, `clone`) aligned with `Poly1305State`.
  - `unmbt/ciallo-problem` & `unmbt/ciallo-redis`: add `#callsite`-annotated HTTP status builders (`bad_request`, `unauthorized`, `forbidden`, `not_found`, `unprocessable_entity`, `too_many_requests`, `internal`); add `RedisConfig::from_url` supporting `redis://`/`rediss://`, percent-encoded credentials via `unmbt/webstd/url`, bracketed IPv6 hosts, `/db`, and default RESP2 (`protocol_version = 2`).
- [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 3 Wave 3–Wave 5 (ADR-023, ADR-024, ADR-025):
  - `ciallo-security` (ADR-023): add stateful `&@runtime.KvStore`-backed `TokenSessionManager`/`TokenSessionBundle` (SHA-256 token key isolation, sliding TTL, `ConcurrentLoginPolicy`, `revoke_subject`, atomic `grant_safe_token`/`consume_safe_token`), fine-grained guards (`require_authenticated`, `require_permission*`, `require_safe_once` returning 403 `SAFE_AUTH_REQUIRED`), `CorsOptions` (`reject_disallowed_preflight`, `allow_localhost_any_port`), multi-key `AeadKeyRing` with AAD envelope rotation, and Unicode code-point-safe `mask_*` helpers.
  - `ciallo-resilience` & `ciallo-config` (ADR-023): add `default_concurrency_bypass`, `concurrency_limit_guard` (503 + `X-Trace-Id` + CORS preservation), atomic `repeat_submit_guard`, and `parse_dotenv` / `ConfigLoader::with_dotenv`.
  - `ciallo-redis` & `ciallo-redis-plugin` (ADR-024): default `RedisConfig.protocol_version` to RESP2 for Redis 3.0+ compatibility (with RESP3→RESP2 fallback), add `RedisLock`/`RedisLockLease` (`try_acquire`, `acquire`, `with_lock`, atomic Lua `extend_ttl`/`release`), align `RedisKvStore` with full `@runtime.KvStore` semantics, and inject `lock_key`.
  - `ciallo-queue` (ADR-024): add 6-field `CronExpr::parse_with_seconds`, pure-calendar `next_run_ms`/`next_n_runs_ms` with `tz_offset_mins`, and resident `@runtime.Lifecycle` `CronRunner` with dynamic job management, concurrency/reentrancy guards, lock/audit hooks, and bounded graceful drain.
  - `webstd`, `ciallo`, `ciallo-native`, `ciallo-js`, `ciallo-blob`, `ciallo-data`, `ciallo-compress` (ADR-025): add RFC 9110 `ByteRange`/`parse_byte_range` and `filter_hop_by_hop_headers`, `HttpSendOptions`/`HttpClient::send_with_options` with true bidirectional streaming across Native and JS (`ReadableStream` + `duplex: "half"`, `idle_read_timeout_ms`, `max_response_bytes`, `decompress`), `Context::etag_matches`/`stream_file_response` (200/206/304/416), `BlobStore` streaming extensions (`head`/`put_stream`/`get_stream`), pure MoonBit AWS SigV4 `S3BlobStore` and `BlobRegistry`, byte-weighted LRU+`SingleFlight` `WeightedCache[K, V]`, and zip-bomb-protected streaming `InflateStreamDecoder`.

### Patch Changes

- Updated dependencies [[`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8), [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96), [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae)]:
  - unmbt/webstd@0.4.0
  - unmbt/ciallo-data@0.4.0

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
- [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc) Thanks [@Wyatex](https://github.com/Wyatex)! - Harden P0 correctness and security boundaries across the workspace:
  - `unmbt/ciallo-redis`: upgrade Native `tls=true` over `@tls.Tls` (explicitly rejecting `tls=true` on Wasm raw sockets), add ACL `username` authentication for RESP3 `HELLO 3 AUTH` and RESP2 `AUTH`, and isolate out-of-band RESP3 `Push` frames in Auto-Pipelining with an optional `on_push` callback.
  - `unmbt/ciallo-native` & `unmbt/ciallo-js`: acquire connection semaphore before `server.accept()` to prevent FD leaks at `max_connections`, add `header_timeout_ms` / `keep_alive_timeout_ms` (Slowloris defense) with clean idle task cancellation on shutdown, and harden `trust_proxy` client IP extraction with right-to-left `trusted_proxy_hops` and highest-priority `real_ip_header` (plus `JsServeOptions`).
  - `unmbt/ciallo-otel` & `unmbt/ciallo`: propagate Stage 1 `on_request` hooks through `use_bundle` so `OtelBundle` measures full end-to-end durations including 404/400/422 spans; add bounded `max_queue_size` + `dropped_count`, transient failure re-queueing, `Lifecycle::run_background` periodic `flush_interval_ms` timer flushing, and single-backoff retry on `on_stop`.
  - `unmbt/ciallo-actuator`: negotiate OpenMetrics 1.0 vs Prometheus Text 0.0.4 via `Accept` header (fixing `# TYPE` naming and `# EOF` handling) and emit per-route low-cardinality `ciallo_http_request_duration_seconds` histograms.
  - `unmbt/ciallo-migrate`, `unmbt/ciallo-orm`, & `unmbt/ciallo-driver-pg`: add dedicated-session PostgreSQL advisory locking (`pg_advisory_lock`/`pg_advisory_unlock`) for `apply_migrations` and `rollback_migrations` and upgrade `split_sql_statements` to support named `$tag$...$tag$` dollar-quoted blocks.
  - `unmbt/webstd`: enforce RFC 6265bis case-insensitive `__Host-` / `__Secure-` cookie prefix rules and RFC 9110 token name validation in both serialization and `Set-Cookie` parsing.
- [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e) Thanks [@Wyatex](https://github.com/Wyatex)! - Architecture evolution, streaming multipart, advanced ORM/OpenAPI/Eden capabilities, module dependency decoupling, and live-infrastructure CI gating:

  - `unmbt/ciallo`: deferred root `Scope::Global` hook merging in `App::freeze()`, zero-overhead `AroundHook` (`App::on_around` / `RouteOptions.around`), segment-scoped `guard_group` `on_request`, `App::mount(prefix, child)`, hardened `App::ws` (`hide_from_openapi`, `501` without slot, deferred cleanups), lock-free `ContextKey[T]` with O(1) immutable `Env::with_binding` overlays, unified 3-tier `Context::get_state`, and OpenAPI 3.1 multi-auth (`SecurityScheme`), multi-media (`RequestBodySpec`), and `AllOf`/`OneOf`/`AnyOf` schema composition.
  - `unmbt/webstd`: zero-full-buffering streaming `MultipartReader` / `MultipartPart`, `sanitize_filename`, and quote-aware multipart boundary parsing.
  - `unmbt/ciallo-orm`: `Db`/`DbTx` `insert_returning`/`update_returning`/`delete_returning` decoders, CTE (`WITH`/`WITH RECURSIVE`), `Exists`/`InSubquery`/`ScalarSubquery`, `Window` functions, `LockMode` (`FOR UPDATE SKIP LOCKED`), partial unique index `OnConflict.target_where`, quote-aware `Expr::Raw`, and `unmbt/ciallo-orm/testing` (`with_rollback_tx` + single-connection `SAVEPOINT` proxy `with_rollback_db`).
  - `unmbt/ciallo-testing`: decoupled from ORM dependencies, added in-memory duplex `TestClient::ws`, RFC 6265 Cookie Jar (`Path`/`Domain`/`Secure`/empty values), and ESM `node:fs/promises`.
  - `unmbt/ciallo-id`, `unmbt/ciallo-queue`, `unmbt/ciallo-queue-redis`, `unmbt/ciallo-queue-outbox`: decoupled `ciallo-id` to zero-dependency Tier 0, split Redis and Outbox backends out of `ciallo-queue`, and refined `.changeset/config.json` linked groups into a cycle-free unidirectional DAG.
  - `unmbt/ciallo-gen`: preserved strongly-typed path/query parameters (`Int32`/`Double`/`Bool`/`Array[T]`) in `eden_mbt` and added `allOf`/`FormData`/`URLSearchParams` support in `eden_ts`.
- Updated dependencies [[`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815)]:
  - unmbt/ciallo-data@0.2.1

## 0.2.0 - 2026-12-03

### Minor Changes

- [`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4) Thanks [@Wyatex](https://github.com/Wyatex)! - Harden core pipeline, Web standards, HTTP adapters, data/ORM/Redis layer, enterprise kits, and MCP across Native, JS, Wasm, and Wasm-GC:

  - **Core, Schema & OpenAPI (`unmbt/ciallo`)**:
    - Contain sparse-fields query errors inside Stage 3 (`App::fetch` total-function guarantee) and support envelope-aware `FieldMask` projection (`Page[T]` / `CursorPage[T]` + nested `items(id,name)` syntax).
    - Fix IEEE-754 `2^63` saturation, `NaN`/`Inf` number validation, `uint64` `Int64String` bounds, and add zero-backtracking format validators + linear-time Thompson NFA `pattern` validation.
    - Apply Track 2 `normalize_json` redaction to all typed streaming routes (`get_sse_typed`, `post_sse_typed`, `post_ndjson_typed`), add `App::get_ndjson_typed`, cancel blocked SSE producers on disconnect or `HEAD`/`204`/`304`/`1xx` body strip, and add safe Scalar inline `<style>`/`<script>` escaping.
    - Add 3-target `SystemClock` (default for `App`, `Logger`, `JwtGuard`, `Queue`) and fix `MemoryKv` TTL expiration & full periodic sweep.
  - **Web Standards & Adapters (`unmbt/webstd`, `unmbt/ciallo-native`, `unmbt/ciallo-js`)**:
    - Split IPv6 `hostname`/`port` in `Url` & `UrlPattern`, add `Headers::try_set`/`try_append` and CRLF/NUL sanitization, enforce bounded SSE/NDJSON buffers (including multi-line SSE `data:` accumulation), persistent WHATWG `lastEventId`, and UTF-8 BOM stripping.
    - Harden `FormData` multipart boundary collision avoidance, bounded header scanning (`max_parts`, `max_part_headers_bytes`), quote-aware `Content-Disposition` parsing, and RFC 5987 `filename*`.
    - Align `adapter-native` and `adapter-js` `trust_proxy` client IP extraction (stripping socket ephemeral ports), RFC 9110 `1xx`/`204`/`304`/`HEAD` handling, and JS graceful shutdown drain.
  - **Data, ORM, D1 & Redis (`unmbt/ciallo-data`, `unmbt/ciallo-orm`, `unmbt/ciallo-gen`, `unmbt/ciallo-driver-d1`, `unmbt/ciallo-redis`)**:
    - Enforce `QueryHook` across `JOIN`, `preload_*`, `orm_gen`, reversed `[SoftDeleteHook, TenantHook]` ordering, and cross-tenant `INSERT` validation; complete `DbTx` CRUD/pagination methods, subquery `COUNT(*)`, LIKE escaping, and low-cardinality SQLCommenter tracing.
    - Fix `driver-d1` 64-bit `Int64` safe binding/decoding and Cloudflare D1 Buffered Batch transaction semantics (rejecting interactive reads and optimistic locks inside batch transactions and checking per-statement `success: false`).
    - Unify `Pool` timeout budgets, eliminate `Reused` slot leaks on timeout/cancel, add `Pool::warm_up` / bounded `min_idle` replenishment, add RESP3 `!`/`=`/`(`/ `|` frames, and isolate `RedisPubSub` with ADR-012 bounded unsubscribe drain.
  - **Enterprise Kits & MCP (`unmbt/ciallo-id`, `unmbt/ciallo-log`, `unmbt/ciallo-security`, `unmbt/ciallo-resilience`, `unmbt/ciallo-actuator`, `unmbt/ciallo-otel`, `unmbt/ciallo-queue`, `unmbt/ciallo-mcp`)**:
    - Spawn W3C child server spans, honor `sampled == false` in `OtelBundle`/`TracingHttpClient`, collapse unmatched `/metrics` routes to `<unmatched>` with `max_series` cap and OpenMetrics `# TYPE` compliance.
    - Reject CORS `allow_credentials + "*"` at mount time, enforce JWT expiration via `SystemClock`, fix RFC 9106 Argon2id address-block indexing & PHC standard Base64 (verified bit-for-bit against OpenSSL `p=1`/`p=2` vectors) + DoS caps, and seed `kit-id` from host CSPRNG.
    - Add `RedisRateLimiter` + `redis_rate_limit_guard`, isolate `IdempotencyBundle` keys by auth scope, skip `5xx` caching, guarantee cancellation-safe unlock, and cap `CircuitBreaker` `HalfOpen` probes via `half_open_max_calls`.
    - Refactor `RedisJobQueue` with UUIDv7 IDs, Cluster hash-tagged keys, atomic Lua `poll`/`ack`/`nack`, lease-aware expired-job reaping, and DLQ; harden `OutboxQueue` with composite index DDL, `FOR UPDATE SKIP LOCKED`, stale-lock reclamation, and cancellation-safe batch release.
    - Isolate concurrent MCP connections with `McpSessionState` + notification fanout, support top-level array/scalar `outputSchema` and self-contained `SchemaRef`/`#/$defs` export + runtime validation, exclude self-mounted HTTP paths, and bound Stdio reverse RPC with `client_request_timeout_ms`.

  **Notes / Minor API updates**:
  - `unmbt/webstd`: `SseDecoder::feed` now raises `StreamError` (`PayloadTooLarge`) when `max_buffer_bytes` is exceeded.
  - `unmbt/ciallo-orm`, `unmbt/ciallo-resilience`, `unmbt/ciallo-mcp`: added defaulted fields on `SelectAst` (`join_metas`), `CircuitBreakerConfig` (`half_open_max_calls`), and `StdioServerOptions` (`client_request_timeout_ms`); all constructors remain backward compatible via defaulted optional parameters.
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
- [`69e6b1c`](https://github.com/unmbt/ciallo/commit/69e6b1c66e31df7b6e00ba7ed096b7c88f928e28) Thanks [@Wyatex](https://github.com/Wyatex)! - Optimize full-stack hot paths across core pipeline, Radix router, compiled schemas, native server concurrency, ORM row decoding, RESP cursor buffer, zero-allocation cryptography, and MCP server caching & batch dispatch:

  - **Core Pipeline, Radix Router & Compiled Schema (`unmbt/ciallo`)**:
    - Replaced $O(R^2)$ route registration rebuilds with incremental `validate_router` conflict checks (with atomic rollback in `App::use_plugin`) and single-pass `CompiledRoutePlan` freezing with per-route stage bitmasks, frozen hook snapshots, lazy `Context::trace_ctx`, and zero-observation short-circuiting when no trace listeners are mounted.
    - Upgraded `Router` to zero-copy `StringView` cursor traversal and sorted first-code-unit static child edge dispatch (binary search for fanout > 4) across `match_route` and `allowed_methods`.
    - Added lazy single-evaluation memoization to `SchemaRef::resolve`, introduced cycle-safe `CompiledSchema` (`validate`/`normalize`), and added Stage 5 Track 2 JSON AST passthrough (with `physical_equal` fallback when `AfterHandle` mutates response bodies) to eliminate double JSON stringify/parse roundtrips.
  - **Native Server Coroutine Slimming (`unmbt/ciallo-native`)**:
    - Reduced per-request coroutine hierarchy from 3 coroutines / 2 `TaskGroup`s down to 1 single `TaskGroup` + 1 non-shielded child coroutine, driven by a server-level `active_request_cancels` registry and single server-wide shutdown reaper while preserving ADR-012 non-shielded timeout/SSE keepalive guarantees.
  - **ORM Row Indexing, In-Place Headers & RESP Cursor Buffer (`unmbt/ciallo-orm`, `unmbt/ciallo-driver-pg`, `unmbt/ciallo-driver-sqlite`, `unmbt/ciallo-driver-d1`, `unmbt/ciallo-gen`, `unmbt/webstd`, `unmbt/ciallo-redis`)**:
    - Added shared immutable `ColumnIndex` and `SqlRow::with_index` / `SqlRow::matches_columns` for $O(1)$ column lookup across result sets (note: `SqlRow` is now an opaque `pub struct` constructed via `SqlRow::SqlRow` or `SqlRow::with_index`), updated PostgreSQL/SQLite/D1 drivers to share `ColumnIndex` per query, and updated `ciallo-gen orm` `FromRow` codegen to take a positional `decode_at` fast path when column order matches.
    - Added zero-allocation case-insensitive `Headers` lookup (`key_matches_ci`), `ascii_lower` fast path, single-value `Headers::get` fast path, and in-place two-pointer `set`/`try_set`/`remove` with `truncate`.
    - Replaced `RespDecoder` per-frame slice copying with an amortized $O(N)$ cursor buffer (`buf` + `head` + in-place compaction) and fast-fail wire-length bounds before aggregate allocation.
  - **Zero-Allocation Cryptography Hot Paths (`unmbt/webstd`, `unmbt/ciallo-security`)**:
    - Refactored `sha256` and `hmac_sha256` to stream input blocks zero-copy, and refactored `pbkdf2_hmac_sha256` to precompute `ipad`/`opad` midstates with zero heap allocations inside the iteration loop.
    - Refactored `blake2b` to stream full 128-byte blocks zero-copy with preallocated `m`/`v` scratchpads.
    - Refactored `Argon2idHasher` block compression (`argon2_compress_block_into`) and address-block generation to reuse preallocated scratchpads with zero inner-loop heap allocations.
  - **MCP Server Caching & Concurrent Legacy Batch (`unmbt/ciallo-mcp`)**:
    - Added `CompiledXMcpHeaders` (`compile_x_mcp_headers` / `validate_mcp_param_headers_compiled`) cached per tool at registration / `from_app` time to eliminate per-call `inputSchema` traversal on Gate D.
    - Cached modern and legacy `tools/list` JSON payloads on `McpServer` with automatic invalidation on tool registration, enable/disable, removal, and path exclusion.
    - Parallelized Legacy JSON-RPC Batch dispatch in `mount_http` with bounded concurrency (`Semaphore(16)`) while preserving exact response order.

### Patch Changes

- [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d) Thanks [@Wyatex](https://github.com/Wyatex)! - Fix ciallo-gen eden_mbt/orm_gen/wire_gen emitted code and moon fmt compliance, add hot-path moon bench suites across router/schema/core/crypto/resp, expand CI with full codegen --check/migrate verify/Bun/Wasmtime/benchmark jobs, sync workspace SDD docs to ADR-016 and .moonset/release-state.json lifecycle conventions, and realign all linked release group baselines.
- Updated dependencies [[`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4), [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0)]:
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
  - unmbt/ciallo-data@0.1.1
