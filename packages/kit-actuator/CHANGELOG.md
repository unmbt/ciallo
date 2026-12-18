# Changelog

## 0.4.0 - 2026-12-18

### Minor Changes

- [`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 4 Wave 1 (security encapsulation & foundational helpers):
  - `unmbt/ciallo-config`: make `Secret[T].value` private (requiring explicit `.expose()`); enhance `coerce_env_json` to trim `Boolean`/`Integer`/`Number` strings, split CSV strings into `Array(String)` for `.env`/process env layers, and treat blank `.env`/env strings as omitted for optional fields or `null` for required `Nullable` fields while preserving required non-empty `String` checks.
  - `unmbt/ciallo-actuator`, `unmbt/ciallo-orm`, `unmbt/ciallo-redis-plugin`: deduplicate readiness probes in `run_readiness_probes` / `/readyz` by `check_name()` (last-registered wins, preserving first-seen order); export built-in `SqlHealthCheck` (recording dialect and `elapsed_micros`) and `RedisHealthCheck`.
  - `unmbt/webstd`: add incremental streaming `Sha256State` and `Sha512State` (`Sha256State`/`Sha512State`, `update`, `finalize`, `finalize_hex`, `reset`, `clone`) aligned with `Poly1305State`.
  - `unmbt/ciallo-problem` & `unmbt/ciallo-redis`: add `#callsite`-annotated HTTP status builders (`bad_request`, `unauthorized`, `forbidden`, `not_found`, `unprocessable_entity`, `too_many_requests`, `internal`); add `RedisConfig::from_url` supporting `redis://`/`rediss://`, percent-encoded credentials via `unmbt/webstd/url`, bracketed IPv6 hosts, `/db`, and default RESP2 (`protocol_version = 2`).

### Patch Changes

- Updated dependencies [[`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8), [`b878ab3`](https://github.com/unmbt/ciallo/commit/b878ab398175992b343a9a2a8f9f447dc133115e), [`aa6f4bc`](https://github.com/unmbt/ciallo/commit/aa6f4bc52b0535eef18e20067c3c01d5fce77a56), [`4ec41aa`](https://github.com/unmbt/ciallo/commit/4ec41aaa8c9f61b79d2cb6827b9aadb31d6fa1f5), [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae), [`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb), [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca)]:
  - unmbt/ciallo@0.5.0
  - unmbt/webstd@0.4.0

## 0.3.1 - 2026-12-08

### Patch Changes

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
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/webstd@0.3.0

## 0.3.0 - 2026-12-03

### Patch Changes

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
- Updated dependencies [[`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4), [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0), [`69e6b1c`](https://github.com/unmbt/ciallo/commit/69e6b1c66e31df7b6e00ba7ed096b7c88f928e28), [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d)]:
  - unmbt/ciallo@0.3.0
  - unmbt/webstd@0.2.0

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
