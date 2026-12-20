# Changelog

## 0.5.0 - 2026-12-20

### Minor Changes

- [`aa6f4bc`](https://github.com/unmbt/ciallo/commit/aa6f4bc52b0535eef18e20067c3c01d5fce77a56) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 4 Wave 4 (ORM query DSL, unified `DistributedLock` contract & atomic `KvStore` CAS, and `CronRunner` lease renewal — ADR-027):
  - `unmbt/ciallo-orm` (`orm/ast`, `orm/query`, `orm/plugin`, and root facade):
    - Add lightweight zero-reflection `Expr` DSL builders (`col`, `val`, `Expr::{eq, ne, gt, ge, lt, le, like, ilike, in_, not_in, is_null, is_not_null, eq_expr, asc, desc}`, `and_opt`, `or_opt`) plus `escape_like_literal` and `like_contains` aligned with the dialect compiler's `ESCAPE` clauses (re-exported from `unmbt/ciallo-orm`).
    - Add optional `now_ms? : Int64` to `QueryContext::QueryContext` (`now_micros` takes precedence when both are supplied), and document clearly on `raw_query` / `raw_exec` that they bypass `QueryHook`s (`SoftDeleteHook`, `TenantHook`, `AuditHook`, `BlockAttackHook`).
    - Add `SqlLeaseLock` and `SqlLeaseLockLease` in `unmbt/ciallo-orm/plugin` implementing `@runtime.DistributedLock` across PostgreSQL, MySQL (5.7/8.0), and SQLite lease tables (with `create_table_sql` / `ensure_table`, optional `seed?`, and `raw_exec` hook bypass).
  - `unmbt/ciallo` (`ciallo/runtime` and root facade):
    - Add backwards-compatible default methods `KvStore::compare_and_swap` and `KvStore::expire_if_equals` (implemented atomically before `@async.pause()` in `MemoryKv`, with non-positive `ttl_sec` deleting on match).
    - Define and re-export `DistributedLock`, `DistributedLockLease`, `KvDistributedLock`, `KvDistributedLockLease`, `acquire_distributed_lock`, and cancel-safe `with_distributed_lock` (releasing via a bounded non-shielded child task inside `defer @async.protect_from_cancel`).
  - `unmbt/ciallo-redis-plugin`:
    - Implement atomic `RedisKvStore::compare_and_swap` and `expire_if_equals` using cached `EVALSHA` Lua scripts (Redis 2.6.12+ compatible; `ttl_sec <= 0` delegates to `delete_if_equals`).
    - Add `RedisDistributedLock`, `RedisDistributedLockLease`, and `distributed_lock_key` (registered alongside `lock_key` in `bundle_client`), keeping `unmbt/ciallo-redis` free of `unmbt/ciallo` dependencies.
  - `unmbt/ciallo-queue`:
    - Expose `CronExpr::parse_auto` dispatching 5-field and 6-field expressions by whitespace-delimited field count.
    - Add optional `extend_fn?`, `CronLockGuard::extend_ttl`, and `CronLockGuard::from_lease(&@runtime.DistributedLockLease, ttl_ms~)`.
    - Add optional `lock_renew_interval_ms?` to `CronRunner` for periodic background lease renewal that stops cleanly on completion, error, cancellation, or `extend_fn` returning `false`, and harden lock release inside `defer @async.protect_from_cancel` with a bounded non-shielded child task.
- [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 3 Wave 3–Wave 5 (ADR-023, ADR-024, ADR-025):
  - `ciallo-security` (ADR-023): add stateful `&@runtime.KvStore`-backed `TokenSessionManager`/`TokenSessionBundle` (SHA-256 token key isolation, sliding TTL, `ConcurrentLoginPolicy`, `revoke_subject`, atomic `grant_safe_token`/`consume_safe_token`), fine-grained guards (`require_authenticated`, `require_permission*`, `require_safe_once` returning 403 `SAFE_AUTH_REQUIRED`), `CorsOptions` (`reject_disallowed_preflight`, `allow_localhost_any_port`), multi-key `AeadKeyRing` with AAD envelope rotation, and Unicode code-point-safe `mask_*` helpers.
  - `ciallo-resilience` & `ciallo-config` (ADR-023): add `default_concurrency_bypass`, `concurrency_limit_guard` (503 + `X-Trace-Id` + CORS preservation), atomic `repeat_submit_guard`, and `parse_dotenv` / `ConfigLoader::with_dotenv`.
  - `ciallo-redis` & `ciallo-redis-plugin` (ADR-024): default `RedisConfig.protocol_version` to RESP2 for Redis 3.0+ compatibility (with RESP3→RESP2 fallback), add `RedisLock`/`RedisLockLease` (`try_acquire`, `acquire`, `with_lock`, atomic Lua `extend_ttl`/`release`), align `RedisKvStore` with full `@runtime.KvStore` semantics, and inject `lock_key`.
  - `ciallo-queue` (ADR-024): add 6-field `CronExpr::parse_with_seconds`, pure-calendar `next_run_ms`/`next_n_runs_ms` with `tz_offset_mins`, and resident `@runtime.Lifecycle` `CronRunner` with dynamic job management, concurrency/reentrancy guards, lock/audit hooks, and bounded graceful drain.
  - `webstd`, `ciallo`, `ciallo-native`, `ciallo-js`, `ciallo-blob`, `ciallo-data`, `ciallo-compress` (ADR-025): add RFC 9110 `ByteRange`/`parse_byte_range` and `filter_hop_by_hop_headers`, `HttpSendOptions`/`HttpClient::send_with_options` with true bidirectional streaming across Native and JS (`ReadableStream` + `duplex: "half"`, `idle_read_timeout_ms`, `max_response_bytes`, `decompress`), `Context::etag_matches`/`stream_file_response` (200/206/304/416), `BlobStore` streaming extensions (`head`/`put_stream`/`get_stream`), pure MoonBit AWS SigV4 `S3BlobStore` and `BlobRegistry`, byte-weighted LRU+`SingleFlight` `WeightedCache[K, V]`, and zip-bomb-protected streaming `InflateStreamDecoder`.

### Patch Changes

- Updated dependencies [[`b878ab3`](https://github.com/unmbt/ciallo/commit/b878ab398175992b343a9a2a8f9f447dc133115e), [`aa6f4bc`](https://github.com/unmbt/ciallo/commit/aa6f4bc52b0535eef18e20067c3c01d5fce77a56), [`4ec41aa`](https://github.com/unmbt/ciallo/commit/4ec41aaa8c9f61b79d2cb6827b9aadb31d6fa1f5), [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae), [`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb), [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca)]:
  - unmbt/ciallo@0.5.0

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

- [`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave 0 P0 security, data integrity, and stability hotfixes:
  - Core & Router (`CORE-01`..`CORE-04`): collapse leading slashes in `strict_trailing_slash_redirect` to block `308` open redirects; fix Track 2 `Union` normalization & `FieldMask` projection so extra sensitive fields are stripped rather than leaked; bound consecutive `\r` bytes in `NdjsonDecoder` and discard unterminated EOF events in `SseDecoder::finish` per WHATWG §9.2.6; reject encoded `%2F` inside wildcard segments and support empty-suffix wildcard matching.
  - Native & JS Adapters (`ADAPT-01`..`ADAPT-04`): serialize `NativeWsConn::send` with a semaphore, enforce 125-byte ping & bounded receive limits; enforce `body_read_timeout_ms`, `max_url_bytes` (`414`), `max_header_bytes` (`431`), and RFC 9112 `TE`+`CL` rejection (`400`); add `ProxyHeaderStrategy` (default `XForwardedOnly`), `trusted_proxy_cidrs`, and strict IPv4/IPv6 validation; propagate `Request.signal` cancellation, guard `1xx`/`204`/`205`/`304`/`HEAD` null bodies, and enable Node `Readable.toWeb` backpressure & lazy stream reading in `adapter-js`.
  - Data Suite & Redis (`DATA-01`..`DATA-05`): poison and close interrupted `RedisClient` pipelines to wake followers and prevent cross-request RESP data bleed (with auto-reconnect on `connect()`), block stateful commands on multiplexed clients, and add `RespDecoder` bulk/depth caps; implement dedicated-client `acquire_advisory_lock` on `JsPgDriver`; pool `PgDriver::begin_tx` connections and reject `25P02` aborted commits; block write/RETURNING queries in `D1Tx::query_rows` and enforce Cloudflare D1's 100 bind-parameter cap in ORM batching/preloading; bind SQLite `PRAGMA foreign_keys = OFF/ON` to a single writer connection, assert `PRAGMA foreign_key_check` rows, and emit destructive change warnings in `diff_schemas`.
  - Enterprise Kits, SSR, Codegen & Release (`KIT-01`..`KIT-04`, `SSR-01`..`SSR-02`, `GEN-02`..`GEN-04`, `GOV-01`): replace `xorshift64*` with RFC 8439 ChaCha20 CSPRNG and explicit Wasm entropy registration in `ciallo-id`; bound `MemoryKv` with LRU eviction and add atomic `KvStore::put_if_absent` (`SET NX`) distributed locking to `IdempotencyBundle`; persist `attempts` + lease tokens in `RedisJobQueue` Lua scripts with DLQ reaping and add retry backoff/DLQ isolation to `OutboxQueue`; mount `StaticBundle` SPA fallback on `App::fallback` instead of Stage 1; propagate internal `Set-Cookie` headers and strip `accept-encoding`/hop-by-hop headers in SSR `loopback_fetch`; preserve `QjsWorker.slice_timed_out` across `reset_request_state`; add cycle guards to `contains_dynamic_or_sensitive`, generate matching `ToJson`/`FromJson` for custom tagged/renamed enums, generate `*_by_pk` CRUD for composite primary keys, and guard `moonset-release.yml` publish against already-tagged `release-state.json`.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0

## 0.3.0 - 2026-12-03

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

### Patch Changes

- Updated dependencies [[`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4), [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0), [`69e6b1c`](https://github.com/unmbt/ciallo/commit/69e6b1c66e31df7b6e00ba7ed096b7c88f928e28), [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d)]:
  - unmbt/ciallo@0.3.0
  - unmbt/webstd@0.2.0
  - unmbt/ciallo-id@0.3.0
  - unmbt/ciallo-orm@0.2.0
  - unmbt/ciallo-data@0.2.0
  - unmbt/ciallo-redis@0.2.0

## 0.1.1 - 2026-11-27

### Patch Changes

- [`06bbc22`](https://github.com/unmbt/ciallo/commit/06bbc22788d3c3ca61005f43395036efac84fd53) Thanks [@Wyatex](https://github.com/Wyatex)! - Phase 10 enterprise kit micro-packages, routes-as-MCP-Server, WASI HTTP adapter, first-class WebSocket bridges, and `unmbt/webstd` WinterTC extensions (staying on `0.1.x` patch track):
  - `unmbt/webstd`: 4-target `UrlPattern`, `FormData` (urlencoded & multipart), `TransformStream`, WebSocket protocol primitives (`WsMessage`/`WsCloseCode`/`WsError`), and pure 4-target `webstd/crypto` (SHA-256, HMAC-SHA256, BLAKE2b, PBKDF2, ChaCha20/XChaCha20, Base64URL, constant-time compare).
  - `unmbt/ciallo`: fix `App::use_plugin` double-prefix join when mounting sub-apps/`guard_group` with `prefix`.
  - `unmbt/ciallo-id` & `unmbt/ciallo-config`: 4-target RFC 9562 UUIDv7, Crockford ULID, Snowflake IDs, layered Defaults/TOML/JSON/Env/Binding `ConfigLoader` with `SchemaNode` Fail-Fast validation, and always-redacted `Secret[T]`.
  - `unmbt/ciallo-problem` & `unmbt/ciallo-log`: RFC 9457 `ProblemBuilder` with `#callsite` causal error chains and structured JSONL/Pretty `Logger` (`LogBundle`) with automatic `trace_id`/`request_id` inheritance and sensitive-key redaction.
  - `unmbt/ciallo-security` & `unmbt/ciallo-resilience`: JWT HS256, PASETO v4.local, pure MoonBit Argon2id/PBKDF2, CORS, Helmet, CSRF, RBAC/ABAC guards, `KvStore` RateLimiter, concurrent-coalescing Stripe `IdempotencyBundle`, CircuitBreaker, ConcurrencyLimiter, Timeout, Retry with Jitter, and `ResilientHttpClient`.
  - `unmbt/ciallo-actuator`, `unmbt/ciallo-otel` & `unmbt/ciallo-queue`: `/healthz`, parallel timeout-guarded `/readyz`, OpenMetrics `/metrics` (9-phase `LifecyclePhase` histograms + pool gauges), W3C `TracingHttpClient` + `OtlpBatchExporter`, `MemoryJobQueue`, `RedisJobQueue`, ORM transactional `OutboxQueue`, Cron `Scheduler`, and Cloudflare Queues/Cron bridges.
  - `unmbt/ciallo-mcp`: zero-extra-code MCP JSON-RPC 2.0 Server (`tools/list`, `tools/call` reusing full 9-stage pipeline, Streamable HTTP `mount_http`) and OpenAI/Anthropic Function Calling schema export.
  - `unmbt/ciallo-wasi`, `unmbt/ciallo-native` & `unmbt/ciallo-js`: WASI Preview 2 `wasi:http/incoming-handler@0.2.0` adapter + `wit/world.wit`, Native `serve_with_ws` over `core/async/websocket`, and Cloudflare Workers `WebSocketPair` bridge.
- Updated dependencies [[`e423cc5`](https://github.com/unmbt/ciallo/commit/e423cc50fb067239573ab191a3a26856d8766792), [`92257a9`](https://github.com/unmbt/ciallo/commit/92257a9d4d9ce71061057aed18cb8dede74f3b12), [`06bbc22`](https://github.com/unmbt/ciallo/commit/06bbc22788d3c3ca61005f43395036efac84fd53)]:
  - unmbt/ciallo@0.1.1
  - unmbt/webstd@0.1.1
  - unmbt/ciallo-orm@0.1.1
  - unmbt/ciallo-data@0.1.1
  - unmbt/ciallo-redis@0.1.1
