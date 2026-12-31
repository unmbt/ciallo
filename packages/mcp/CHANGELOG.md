# Changelog

## 0.6.0 - 2026-12-31

### Minor Changes

- [`a09cf17`](https://github.com/unmbt/ciallo/commit/a09cf171bbef65bd3b65aec1b4803bad6aa5c58e) Thanks [@Wyatex](https://github.com/Wyatex)! - Add portable MCP tool schema flattening, Windows UTF-8 BOM TOML support, and SQLite FTS5/JSON1/BLOB regression tests:
  - `unmbt/ciallo-mcp`: add 4-target `flatten_portable_schema(schema : Json) -> Json` (in `unmbt/ciallo-mcp/protocol` and re-exported from `unmbt/ciallo-mcp`) and `portable_schema~ : Bool = false` on `McpServer::register_tool` to inline `$defs`/`$ref` and simplify `anyOf`/`oneOf` into Draft-07 flat schemas compatible with strict LLM clients.
  - `unmbt/ciallo-config`: strip a leading UTF-8 BOM (`\u{FEFF}`) in `parse_toml` so TOML files generated on Windows (e.g. PowerShell 5.1) parse without syntax errors.
  - `unmbt/ciallo-driver-sqlite`: add regression test coverage for vendored SQLite FTS5 (`bm25()`), JSON1 (`json_extract()`), and `SqlValue::Bytes` BLOB round-trips.

### Patch Changes

- Updated dependencies [[`1c7e6a1`](https://github.com/unmbt/ciallo/commit/1c7e6a1b4e8873282bdc5455ae50a23b43dfa546)]:
  - unmbt/ciallo@0.6.0

## 0.5.0 - 2026-12-20

### Minor Changes

- Linked release: aligned to `0.5.0` as part of the workspace-wide Round 6 closeout (ADR-028). See `docs/decisions/028-v05-round6-release-closeout.md`.
- MCP tool export now treats `requestBody.required = false` operations as optional wrapped body arguments (omitted from `required`), and disambiguates the wrapper property name via the new `McpTool.body_wrapper_key` field when a path or query parameter is already named `body`.

## 0.3.1 - 2026-12-08

### Patch Changes

- [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c) Thanks [@Wyatex](https://github.com/Wyatex)! - Implement Sprint 2 (P1) full-stack web infrastructure, security, and codegen upgrades:
  - `unmbt/webstd`: add RFC 8439 ChaCha20-Poly1305 AEAD (`poly1305_mac`, `chacha20_poly1305_encrypt`, `chacha20_poly1305_decrypt`), FIPS 180-4 `sha512`/`sha512_hex`, and deduplicated `Headers::append_vary`.
  - `unmbt/ciallo-static`: add static asset serving and 4-target embedded VFS (`vfs/`), including path traversal & Windows NTFS/DOS device guards, MIME mapping, RFC 9110 `ETag`/`If-None-Match` (`304`), `If-Modified-Since` (`304`, IMF-fixdate/RFC 850/asctime), `Range`/`If-Range` (`206`/`416`), precompressed `.br`/`.gz` negotiation, and fingerprinted immutable cache headers.
  - `unmbt/ciallo-compress`: add streaming & buffered HTTP response compression (`CompressBundle`) with RFC 9110 `Accept-Encoding` `q=` weight negotiation (including `identity` preference), deduplicated `Vary` merging, smart skip matrix (`206`, `Content-Range`, `no-transform`, SSE, binary MIME), anti-BREACH protection, and pure MoonBit 4-target RFC 1951/1952/1950 `codec/` with incremental `Z_SYNC_FLUSH`.
  - `unmbt/ciallo-security`: add asymmetric JWT verification (`EdDSA`/Ed25519 with small-order rejection, `ES256`/P-256, `RS256`/RSA with 2048..8192-bit anti-DoS bounds), `SingleFlight` remote `JwksVerifier` with `use`/`key_ops`/`allowed_algs` enforcement and cooldowns, `aud` string/array compatibility, 2-layer Fetch Metadata + HMAC-signed `__Host-csrf` + form `_csrf` guard, and ChaCha20-Poly1305 AEAD encrypted `SessionBundle` with key rotation and fail-closed CSPRNG.
  - `unmbt/ciallo`, `unmbt/ciallo-gen`, `unmbt/ciallo-orm`, & `unmbt/ciallo-mcp`: add `SchemaNode::Union` `discriminator` support with OpenAPI 3.1 `oneOf`+`discriminator`, discriminator-aware validation/normalization in `validate_json`/`CompiledSchema`, Tagged Union ADT codegen (`#ciallo.serde(tag = "...")`, `#ciallo.rename(...)`, `eden --target ts|mbt`), ORM batch `insert_many`/`upsert` (`ON CONFLICT` / `INSERT IGNORE` + dialect parameter-cap chunking), and composite-key cursor pagination.
- [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave A security, concurrency, and protocol correctness fixes (`TASK-01`..`TASK-10`):
  - Schema (`TASK-01`): fix `AllOf + Record` response normalization bypass on both compiled (`CompiledSchema::normalize`) and uncompiled (`normalize_json`) paths so nested sensitive/undeclared fields are stripped, while restoring zero-allocation copy-on-write on clean `AllOf` objects.
  - Core (`TASK-02`): add internal `App::fetch_mounted` to share parent `locals`, inherit merged `providers` across single and nested mounts, propagate linked `TraceContext` child spans, defer parent `on_cleanup` across mounted `App::ws` upgrades, and evaluate parent `405 Method Not Allowed` before falling through to mounted sub-apps.
  - ORM & PG Driver (`TASK-03`, `TASK-04`, `TASK-07`): lower PostgreSQL `max_bind_params` conservatively to `32767` across `SqlDriver`/`SqlTx`/`SqlExecutor` and enforce upper-bound checks in `encode_parse`, `encode_bind`, and `PgConnection::run_extended`; serialize `with_rollback_db` single-connection access with `@async.Semaphore(1)` and wrap Postgres statements in implicit `SAVEPOINT` to recover from `25P02`; upgrade `expand_named_sql` with UTF-16 surrogate-safe copying, quoted identifiers, PG dollar-quotes (ignoring `$` in identifiers), dialect-accurate block comments, and PG array slice handling.
  - Resilience & Static (`TASK-05`, `TASK-06`): add `KvStore::delete_if_equals` (atomic in `MemoryKv` and Lua `EVAL` in `RedisKvStore`) and CSPRNG owner-token fencing + configurable `lock_ttl_secs` across all lock-release paths in `IdempotencyBundle`; restrict `StaticBundle` SPA fallback to explicit positive `text/html`/`application/xhtml+xml` `Accept` headers and let non-traversal special encodings pass through Stage 1 under `prefix="/"` while continuing to reject `/` and `\` `..` traversal with `400`.
  - MCP HTTP, WebSocket Adapters & WebStd (`TASK-08`, `TASK-09`, `TASK-10`): add a `defer` cancellation guard around `first_signal.get()` in `mcp/http` to prevent orphan background tool leaks; forward pipeline headers and multi-value `Set-Cookie` on 101 and rejection WS upgrades across Node/Bun/CF Workers and enforce RFC 6455 §8.1 fatal UTF-8 (`1007`) decoding in Node; track `preamble_at_line_start` across `MultipartReader` sliding discards in `webstd/http`.
- [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15) Thanks [@Wyatex](https://github.com/Wyatex)! - Native database migration CLI, multi-file strict codegen, real WASI Preview 2 Canonical ABI bindings, SSR/MCP/security protocol hardening, and data driver production fixes:
  - Migration CLI & Codegen: split out native `ciallo-migrate` CLI connecting directly to PostgreSQL and SQLite (`status|apply|down|verify|seed`, strictly read-only `--dry-run`, full SQLite/PG URL parsing) and replace mock DB execution in `ciallo-gen` with explicit `migrate verify-offline`; upgrade `ciallo-gen` to multi-file package-directory resolution, strict `#ciallo.*`/`#orm.*`/`#wire.*` directive & parameter diagnostics, OAS 3.1 safe `components.schemas` keys, `NewtypeStruct`/enum payload constraints, `JsonCol`/`Snowflake`/`version_col`/`default` (plus `DEFAULT VALUES` in ORM dialect), `wire_gen` distinct same-type parameters & raising/optional support, and `eden_ts` SSE/NDJSON stream cleanup.
  - WASI Preview 2 & Runtime Clock: implement `--target wasm` `extern "wasm"` `wasi:http@0.2.0` / `wasi:io@0.2.0` / `wasi:clocks/wall-clock@0.2.0` Canonical ABI bindings, `Int64` overflow-checked `cabi_realloc` with per-call scratch reclamation, exact `error-code` discriminants and `u8`/align-8/40B ABI layouts, 4096B write cap + poll loop + resource drop & stream cancellation guards, hop-by-hop header filtering, and pluggable Wasm `SystemClock` without `moonrun`-specific host imports.
  - SSR, MCP, Security & Adapters: harden `RabbitaAppEngine` `__rabbita_transcript` against HTML5 double-escaped script breakout; align SSR SWR `Vary` handling, key-only stable query canonicalization, detached background `Context` cleanups, and `DevProxyEngine` non-auto-redirect (`HttpClient::send_no_redirect`) + `Location` rewrite + `X-Forwarded-*` + bidirectional WS HMR proxy; enforce default fail-closed loopback Origin DNS-rebinding protection and OAuth `401`/`403` `WWW-Authenticate` passthrough in `ciallo-mcp/http`; add stable internal `_sid`, read-only `Session::peek_id()`, `Session::regenerate()`, separate `id_generator`, rightmost proxy hop origin checks in `ciallo-security`, and `Forwarded`/`X-Forwarded-Proto` URL scheme normalization in `ciallo-native`/`ciallo-js`.
  - Data Drivers: add `?statement_cache_size=0`/`pgbouncer=true`/`prepare_statements=false`/`connect_timeout` unnamed statements, `26000`/`0A000` eviction + backend `Close` + bounded single retry, unsigned `read_u16_be`, `CachedStmt.col_index`, and JS `rowMode: "array"` + OID typing in `ciallo-driver-pg`; adopt `stmt.raw({ columnNames: true })`, BLOB decoding, `res.success` checks, savepoint reuse, and read-only `WITH` CTEs in `ciallo-driver-d1`; fix `acquire_tx_lock` monotonic timeout + sticky-cancellation signal handoff, C FFI `sqlite3_stmt_readonly`, lexer-aware `is_read_only_sql`, and JS `busy_timeout = 0` async backoff + positional array row mode + `bun:sqlite` statement finalization in `ciallo-driver-sqlite`.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/webstd@0.3.0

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

- Updated dependencies [[`de94225`](https://github.com/unmbt/ciallo/commit/de94225bfe2be2dbba0cf5fa7fed0ec7f96dffd4), [`689887e`](https://github.com/unmbt/ciallo/commit/689887e846c657782a44446b2ed5a02edfc5c0f0), [`69e6b1c`](https://github.com/unmbt/ciallo/commit/69e6b1c66e31df7b6e00ba7ed096b7c88f928e28), [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d)]:
  - unmbt/ciallo@0.3.0
  - unmbt/webstd@0.2.0
  - unmbt/ciallo-log@0.3.0

## 0.2.0 - 2026-12-01

### Minor Changes

- [`1477b64`](https://github.com/unmbt/ciallo/commit/1477b64359dd80a71619569c5a71cae9f2b5f979) Thanks [@Wyatex](https://github.com/Wyatex)! - Upgrade to full MCP 2025-11-25 + server/discover protocol (standalone McpServer, Resources, RFC 6570 UriTemplate, Subscriptions, Prompts, Completions, RFC-5424 Logging, Pagination, multimodal ContentBlock, ToolAnnotations, outputSchema, bidirectional Server->Client RPC, Streamable HTTP SSE) and add unmbt/ciallo-mcp/stdio production Stdio transport across Native, Wasm, Node.js, and Bun.
- [`e7bda03`](https://github.com/unmbt/ciallo/commit/e7bda034eec235bc6ac3b5c4cf6bfed4f8819466) Thanks [@Wyatex](https://github.com/Wyatex)! - Add full MCP 2026-07-28 dual-era protocol stack (ADR-016), refactor `unmbt/ciallo-mcp` into a 4-target `wasm-gc` pure core (`unmbt/ciallo-mcp/protocol`) + zero-async root engine + symmetric `http` & `stdio` transport subpackages, annotate all public enums/suberrors with `#non_exhaustive`, and harden security/concurrency across Native, JS, Wasm, and Wasm-GC (cursor overflow DoS fix, Origin scheme/RFC 6454 fix, Native unshielded SSE keepalive & SIGTERM shutdown, Stdio signal-safe drain & reliable terminal frames, and JS all-runtime SSE disconnect cancellation).

  **Breaking (0.1.x -> 0.2.0)**:
  - `McpServer::mount_http(app, ...)` has moved to the dedicated `unmbt/ciallo-mcp/http` subpackage as `@mcp_http.mount_http(server, app, ...)` so root `unmbt/ciallo-mcp` remains free of `core/async` / `aqueue` production dependencies.
  - All public MCP enums and suberrors are now `#non_exhaustive`; external pattern matches should include a `TypeName::..` wildcard arm.

### Patch Changes

- Updated dependencies [[`1477b64`](https://github.com/unmbt/ciallo/commit/1477b64359dd80a71619569c5a71cae9f2b5f979)]:
  - unmbt/ciallo-log@0.2.0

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
