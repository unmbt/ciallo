# Changelog

## 0.5.1 - 2026-12-31

### Patch Changes

- [`5fcf9ac`](https://github.com/unmbt/ciallo/commit/5fcf9ac461fb695d75db29a3e89bc050e09aa5d2) Thanks [@Wyatex](https://github.com/Wyatex)! - Add live MySQL support to `ciallo-migrate` CLI, Cloudflare KV adapter in `ciallo-js`, and non-breaking HTTP/R2/doc improvements:
  - `unmbt/ciallo-migrate`: add `unmbt/ciallo-driver-mysql` integration to the native `ciallo-migrate` CLI (`mysql://` DSN parsing, dialect-aware backtick quoting and MySQL missing-table detection `1146`/`42S02` for read-only `--dry-run`, updated CLI help/error messages, and unit + live MySQL tests).
  - `unmbt/ciallo-js`: add `JsKvNamespace`, `CfKvStore` (implementing `@runtime.KvStore` with Cloudflare KV 60s minimum TTL clamping and non-atomic CAS marker), `CfKvStore::from_env`, and `JsEnv::get_kv`.
  - `unmbt/ciallo-resilience`, `unmbt/ciallo-otel`, `unmbt/ciallo-wasi`: implement `@runtime.HttpClient::send_with_options` and `send_no_redirect` on `ResilientHttpClient`, `TracingHttpClient`, and `WasiHttpClient` so per-request `HttpSendOptions` are forwarded instead of silently dropped; bump `packages/adapter-wasi/wit/world.wit` package version to `0.5.0`.
  - `unmbt/ciallo-blob`: stream `R2BlobStore::get_stream` directly from `R2ObjectBody.body` (`ReadableStream`) with native R2 `range` pushdown and `ByteStream::with_cleanup` reader cancellation (falling back to `arrayBuffer()` when `.body` is absent), and document `put_stream` buffering semantics.
  - `unmbt/ciallo-id`: document clearly in `Ulid` / `UlidGenerator` docstrings that monotonic ULIDs increment the random payload within the same millisecond and must not be used as security/session/invite tokens.
  - `unmbt/ciallo-gen`: include `mysql://...` in the live `ciallo-migrate` CLI hint and fix the stale `#ciallo.schema` unsupported-construct message to include tagged enums.
- Updated dependencies [[`1c7e6a1`](https://github.com/unmbt/ciallo/commit/1c7e6a1b4e8873282bdc5455ae50a23b43dfa546)]:
  - unmbt/ciallo@0.6.0

## 0.5.0 - 2026-12-20

### Minor Changes

- Linked release: aligned to `0.5.0` as part of the workspace-wide Round 6 closeout (ADR-028); no package-specific breaking changes. See `docs/decisions/028-v05-round6-release-closeout.md`.

## 0.3.1 - 2026-12-08

### Patch Changes

- [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc) Thanks [@Wyatex](https://github.com/Wyatex)! - Harden P0 correctness and security boundaries across the workspace:
  - `unmbt/ciallo-redis`: upgrade Native `tls=true` over `@tls.Tls` (explicitly rejecting `tls=true` on Wasm raw sockets), add ACL `username` authentication for RESP3 `HELLO 3 AUTH` and RESP2 `AUTH`, and isolate out-of-band RESP3 `Push` frames in Auto-Pipelining with an optional `on_push` callback.
  - `unmbt/ciallo-native` & `unmbt/ciallo-js`: acquire connection semaphore before `server.accept()` to prevent FD leaks at `max_connections`, add `header_timeout_ms` / `keep_alive_timeout_ms` (Slowloris defense) with clean idle task cancellation on shutdown, and harden `trust_proxy` client IP extraction with right-to-left `trusted_proxy_hops` and highest-priority `real_ip_header` (plus `JsServeOptions`).
  - `unmbt/ciallo-otel` & `unmbt/ciallo`: propagate Stage 1 `on_request` hooks through `use_bundle` so `OtelBundle` measures full end-to-end durations including 404/400/422 spans; add bounded `max_queue_size` + `dropped_count`, transient failure re-queueing, `Lifecycle::run_background` periodic `flush_interval_ms` timer flushing, and single-backoff retry on `on_stop`.
  - `unmbt/ciallo-actuator`: negotiate OpenMetrics 1.0 vs Prometheus Text 0.0.4 via `Accept` header (fixing `# TYPE` naming and `# EOF` handling) and emit per-route low-cardinality `ciallo_http_request_duration_seconds` histograms.
  - `unmbt/ciallo-migrate`, `unmbt/ciallo-orm`, & `unmbt/ciallo-driver-pg`: add dedicated-session PostgreSQL advisory locking (`pg_advisory_lock`/`pg_advisory_unlock`) for `apply_migrations` and `rollback_migrations` and upgrade `split_sql_statements` to support named `$tag$...$tag$` dollar-quoted blocks.
  - `unmbt/webstd`: enforce RFC 6265bis case-insensitive `__Host-` / `__Secure-` cookie prefix rules and RFC 9110 token name validation in both serialization and `Set-Cookie` parsing.
- [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815) Thanks [@Wyatex](https://github.com/Wyatex)! - Hot-path zero-allocation optimizations and single-threaded async event-loop decoupling:
  - WebStd Crypto & URL: replace `BigInt` Poly1305 with constant-time 5x26-bit `UInt64` streaming `Poly1305State` and streaming AEAD MAC computation; add pure-ASCII fast path in `percent_decode`/`decode_query_component`, direct cursor scan with strict full-query validation parity in `Url::query_first`, and constructor-time segment precompilation in `UrlPattern`.
  - Core Pipeline & Schema: precompile `params_schema` and `query_schema` in `CompiledRoutePlan`; add ref-safe bounded `CompiledSchema::compile_cached` for `Context::json_as()`/`query_as()`; optimize `CompiledSchema::normalize` with copy-on-write clean-tree reuse and object-field deduplication; switch `FieldMask` to sorted binary-search `StringView` lookup with depth caps; add ASCII fast path and `^`-anchored early exit in `CompiledPattern::matches`; compute `HEAD` `Content-Length` via zero-allocation `utf8_byte_length`.
  - Streaming Compression & Static Filesystem: reuse a persistent 64 KiB LZ77 sliding window and 128 KiB hash table inside `GzipStreamEncoder`/`ZlibStreamEncoder`; add `stat`-first `AssetSource::serve_asset` on `FsAssetSource` with metadata-derived ETags for selected variants, zero-read `304`/`416`/`HEAD`, chunked async streaming on Native (`@fs.open` + `file.at`) and JS (`node:fs/promises` + `Readable.toWeb`), and Windows verbatim/case-insensitive root containment.
  - Data Pool, SQLCommenter & SingleFlight: add top-level SQL-aware `strip_sql_commenter_traceparent` used by `PgConnection` and `SqliteConn` to restore 100% prepared-statement cache hits; decouple `Pool` `min_idle` replenishment and LIFO idle expiry sweeping into `Pool::run_background`/`start_background` wired through `SqlDriver::run_background` -> `Db::run_background` -> `OrmLifecycle`, protect full teardown loops against sticky cancellation, and preserve healthy connections on pre-health-check deadline expiration; promote surviving `SingleFlight` followers on leader cancellation.
  - OTel & QuickJS SSR Runtime: convert `OtlpBatchExporter` to an O(1) bounded circular ring queue with synchronous non-blocking `record()`, bounded `export_timeout_ms`, single-site background flushing with mandatory failure backoff, non-shielded shutdown draining, and Edge `wait_until` fallback; add periodic `rt.run_gc()` (`gc_interval_requests`) and smooth `max_requests_per_worker` worker rotation to `QjsSsrEngine`, clean up `MessagePort`/`AbortSignal.any` references in QuickJS bootstrap, and exclude `.js.map`/`.mjs.map`/`.cjs.map`/`.css.map` source maps from `ciallo-qjs-pack`.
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
