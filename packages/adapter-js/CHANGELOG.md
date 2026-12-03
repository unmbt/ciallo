# Changelog

## 0.3.0 - 2026-12-03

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

## 0.2.0 - 2026-12-01

### Minor Changes

- [`1477b64`](https://github.com/unmbt/ciallo/commit/1477b64359dd80a71619569c5a71cae9f2b5f979) Thanks [@Wyatex](https://github.com/Wyatex)! - Add @ciallo_js.serve() and JsHttpServer with automatic Bun.serve / dynamic node:http detection, chunked SSE streaming, and Lifecycle start/stop while keeping Cloudflare Workers bundles free of static node:* imports.

### Patch Changes

- [`e7bda03`](https://github.com/unmbt/ciallo/commit/e7bda034eec235bc6ac3b5c4cf6bfed4f8819466) Thanks [@Wyatex](https://github.com/Wyatex)! - Add full MCP 2026-07-28 dual-era protocol stack (ADR-016), refactor `unmbt/ciallo-mcp` into a 4-target `wasm-gc` pure core (`unmbt/ciallo-mcp/protocol`) + zero-async root engine + symmetric `http` & `stdio` transport subpackages, annotate all public enums/suberrors with `#non_exhaustive`, and harden security/concurrency across Native, JS, Wasm, and Wasm-GC (cursor overflow DoS fix, Origin scheme/RFC 6454 fix, Native unshielded SSE keepalive & SIGTERM shutdown, Stdio signal-safe drain & reliable terminal frames, and JS all-runtime SSE disconnect cancellation).

  **Breaking (0.1.x -> 0.2.0)**:
  - `McpServer::mount_http(app, ...)` has moved to the dedicated `unmbt/ciallo-mcp/http` subpackage as `@mcp_http.mount_http(server, app, ...)` so root `unmbt/ciallo-mcp` remains free of `core/async` / `aqueue` production dependencies.
  - All public MCP enums and suberrors are now `#non_exhaustive`; external pattern matches should include a `TypeName::..` wildcard arm.

## 0.1.1 - 2026-11-27

### Patch Changes

- [`e423cc5`](https://github.com/unmbt/ciallo/commit/e423cc50fb067239573ab191a3a26856d8766792) Thanks [@Wyatex](https://github.com/Wyatex)! - Initial v0.1 Web Launch release across the `ciallo` workspace:
  - `unmbt/webstd`: 4-target WinterTC Web Standards primitives (`Url`, `Method`, `status_reason`, `Headers`, structured `Cookie`, `Body`, `ByteStream`, `Request`, `Response`, sync `SseDecoder`/`NdjsonDecoder`).
  - `unmbt/ciallo`: Radix router, 9-stage lifecycle pipeline, scoped plugins & `CapabilityBundle`, `ContextKey[T]`, read-only `Env`, `Nullable[T]`/`Base64Bytes`/`SchemaRef`/`Int64String`, RFC 9457 `ProblemDetails`, OpenAPI 3.1 + Scalar UI, and queue-isolated SSE heartbeats.
  - `unmbt/ciallo-native` & `unmbt/ciallo-js`: pure `native` graceful-drain server and `js` Web Fetch adapter.
  - `unmbt/ciallo-gen` & `unmbt/ciallo-testing`: `#ciallo.schema` canonical-spelling generator, OpenAPI-driven `ciallo-eden` MoonBit/TypeScript RPC SDKs, and fluent `TestClient` + `sync_openapi`.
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
