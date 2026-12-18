# Changelog

## 0.3.0 - 2026-12-18

### Minor Changes

- [`027153a`](https://github.com/unmbt/ciallo/commit/027153aebbab9d936090e312779ad758cc151ddb) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Wave 1 fullstack DX enhancements (`TASK-01`..`TASK-06`):
  - `unmbt/ciallo-ssr` (`TASK-01`, `TASK-05`): add idempotent `AsyncLocalStorage`-scoped `globalThis.fetch` loopback interception to `JsNativeModuleEngine::from_esm_handler(patch_global_fetch~ = true)` with clean outer ALS restoration; add optional `lifecycle` / `health_check` auto-registration and per-request `asset_source_key` support to `SsrBundle`.
  - `unmbt/ciallo-ssr-qjs` (`TASK-05`): add `QjsSsrEngine::ssr_bundle(...)` convenience helper wiring `SsrEngine`, `Lifecycle`, and `HealthCheck` in one call.
  - `unmbt/ciallo-orm` (`TASK-02`, `TASK-03`, `TASK-06`): add `D1GuardDriver` to `unmbt/ciallo-orm/testing` enforcing Cloudflare D1's 100 bind-parameter cap, buffered-batch transactions, no write/RETURNING queries in tx, no interactive write-then-read, and savepoint watermark rollback; extend `unmbt/ciallo-orm/plugin` with dual-mode `OrmBundle` (`bundle`, `bundle_per_request`, `actor_id_extractor`) supporting both singleton DB and per-request Cloudflare D1 `Env` bindings; add `chunk_by_bind_limit` and `sql_placeholders` to `unmbt/ciallo-orm/query` (re-exported at root).
  - `unmbt/ciallo-js` & `unmbt/ciallo-driver-d1` (`TASK-04`): add `JsEnv::{has, get_var, copy_vars, get_fetcher, get_binding_raw}`, `JsFetcher`, and `CfAssetsSource` (`impl @static.AssetSource`) to `unmbt/ciallo-js`; add zero-dependency `D1Database::from_env` and `D1Driver::from_env` to `unmbt/ciallo-driver-d1`.
  - `unmbt/ciallo-driver-sqlite` (`TASK-06`): add `SqliteConfig::create_parent_dirs` (default `true`) and `sqlite_parent_dir` to automatically create missing parent directories for file-backed SQLite databases on Native and JS (Node/Bun).

### Patch Changes

- Updated dependencies [[`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8), [`aa6f4bc`](https://github.com/unmbt/ciallo/commit/aa6f4bc52b0535eef18e20067c3c01d5fce77a56), [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96), [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae), [`027153a`](https://github.com/unmbt/ciallo/commit/027153aebbab9d936090e312779ad758cc151ddb), [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca)]:
  - unmbt/ciallo-orm@0.4.0
  - unmbt/ciallo-data@0.3.0

## 0.2.1 - 2026-12-08

### Patch Changes

- [`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave 0 P0 security, data integrity, and stability hotfixes:
  - Core & Router (`CORE-01`..`CORE-04`): collapse leading slashes in `strict_trailing_slash_redirect` to block `308` open redirects; fix Track 2 `Union` normalization & `FieldMask` projection so extra sensitive fields are stripped rather than leaked; bound consecutive `\r` bytes in `NdjsonDecoder` and discard unterminated EOF events in `SseDecoder::finish` per WHATWG §9.2.6; reject encoded `%2F` inside wildcard segments and support empty-suffix wildcard matching.
  - Native & JS Adapters (`ADAPT-01`..`ADAPT-04`): serialize `NativeWsConn::send` with a semaphore, enforce 125-byte ping & bounded receive limits; enforce `body_read_timeout_ms`, `max_url_bytes` (`414`), `max_header_bytes` (`431`), and RFC 9112 `TE`+`CL` rejection (`400`); add `ProxyHeaderStrategy` (default `XForwardedOnly`), `trusted_proxy_cidrs`, and strict IPv4/IPv6 validation; propagate `Request.signal` cancellation, guard `1xx`/`204`/`205`/`304`/`HEAD` null bodies, and enable Node `Readable.toWeb` backpressure & lazy stream reading in `adapter-js`.
  - Data Suite & Redis (`DATA-01`..`DATA-05`): poison and close interrupted `RedisClient` pipelines to wake followers and prevent cross-request RESP data bleed (with auto-reconnect on `connect()`), block stateful commands on multiplexed clients, and add `RespDecoder` bulk/depth caps; implement dedicated-client `acquire_advisory_lock` on `JsPgDriver`; pool `PgDriver::begin_tx` connections and reject `25P02` aborted commits; block write/RETURNING queries in `D1Tx::query_rows` and enforce Cloudflare D1's 100 bind-parameter cap in ORM batching/preloading; bind SQLite `PRAGMA foreign_keys = OFF/ON` to a single writer connection, assert `PRAGMA foreign_key_check` rows, and emit destructive change warnings in `diff_schemas`.
  - Enterprise Kits, SSR, Codegen & Release (`KIT-01`..`KIT-04`, `SSR-01`..`SSR-02`, `GEN-02`..`GEN-04`, `GOV-01`): replace `xorshift64*` with RFC 8439 ChaCha20 CSPRNG and explicit Wasm entropy registration in `ciallo-id`; bound `MemoryKv` with LRU eviction and add atomic `KvStore::put_if_absent` (`SET NX`) distributed locking to `IdempotencyBundle`; persist `attempts` + lease tokens in `RedisJobQueue` Lua scripts with DLQ reaping and add retry backoff/DLQ isolation to `OutboxQueue`; mount `StaticBundle` SPA fallback on `App::fallback` instead of Stage 1; propagate internal `Set-Cookie` headers and strip `accept-encoding`/hop-by-hop headers in SSR `loopback_fetch`; preserve `QjsWorker.slice_timed_out` across `reset_request_state`; add cycle guards to `contains_dynamic_or_sensitive`, generate matching `ToJson`/`FromJson` for custom tagged/renamed enums, generate `*_by_pk` CRUD for composite primary keys, and guard `moonset-release.yml` publish against already-tagged `release-state.json`.
- [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15) Thanks [@Wyatex](https://github.com/Wyatex)! - Native database migration CLI, multi-file strict codegen, real WASI Preview 2 Canonical ABI bindings, SSR/MCP/security protocol hardening, and data driver production fixes:
  - Migration CLI & Codegen: split out native `ciallo-migrate` CLI connecting directly to PostgreSQL and SQLite (`status|apply|down|verify|seed`, strictly read-only `--dry-run`, full SQLite/PG URL parsing) and replace mock DB execution in `ciallo-gen` with explicit `migrate verify-offline`; upgrade `ciallo-gen` to multi-file package-directory resolution, strict `#ciallo.*`/`#orm.*`/`#wire.*` directive & parameter diagnostics, OAS 3.1 safe `components.schemas` keys, `NewtypeStruct`/enum payload constraints, `JsonCol`/`Snowflake`/`version_col`/`default` (plus `DEFAULT VALUES` in ORM dialect), `wire_gen` distinct same-type parameters & raising/optional support, and `eden_ts` SSE/NDJSON stream cleanup.
  - WASI Preview 2 & Runtime Clock: implement `--target wasm` `extern "wasm"` `wasi:http@0.2.0` / `wasi:io@0.2.0` / `wasi:clocks/wall-clock@0.2.0` Canonical ABI bindings, `Int64` overflow-checked `cabi_realloc` with per-call scratch reclamation, exact `error-code` discriminants and `u8`/align-8/40B ABI layouts, 4096B write cap + poll loop + resource drop & stream cancellation guards, hop-by-hop header filtering, and pluggable Wasm `SystemClock` without `moonrun`-specific host imports.
  - SSR, MCP, Security & Adapters: harden `RabbitaAppEngine` `__rabbita_transcript` against HTML5 double-escaped script breakout; align SSR SWR `Vary` handling, key-only stable query canonicalization, detached background `Context` cleanups, and `DevProxyEngine` non-auto-redirect (`HttpClient::send_no_redirect`) + `Location` rewrite + `X-Forwarded-*` + bidirectional WS HMR proxy; enforce default fail-closed loopback Origin DNS-rebinding protection and OAuth `401`/`403` `WWW-Authenticate` passthrough in `ciallo-mcp/http`; add stable internal `_sid`, read-only `Session::peek_id()`, `Session::regenerate()`, separate `id_generator`, rightmost proxy hop origin checks in `ciallo-security`, and `Forwarded`/`X-Forwarded-Proto` URL scheme normalization in `ciallo-native`/`ciallo-js`.
  - Data Drivers: add `?statement_cache_size=0`/`pgbouncer=true`/`prepare_statements=false`/`connect_timeout` unnamed statements, `26000`/`0A000` eviction + backend `Close` + bounded single retry, unsigned `read_u16_be`, `CachedStmt.col_index`, and JS `rowMode: "array"` + OID typing in `ciallo-driver-pg`; adopt `stmt.raw({ columnNames: true })`, BLOB decoding, `res.success` checks, savepoint reuse, and read-only `WITH` CTEs in `ciallo-driver-d1`; fix `acquire_tx_lock` monotonic timeout + sticky-cancellation signal handoff, C FFI `sqlite3_stmt_readonly`, lexer-aware `is_read_only_sql`, and JS `busy_timeout = 0` async backoff + positional array row mode + `bun:sqlite` statement finalization in `ciallo-driver-sqlite`.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo-orm@0.3.0
  - unmbt/ciallo-data@0.2.1

## 0.2.0 - 2026-12-03

### Minor Changes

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
- Updated dependencies [[`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4), [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0), [`69e6b1c`](https://github.com/unmbt/ciallo/commit/69e6b1c66e31df7b6e00ba7ed096b7c88f928e28)]:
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
