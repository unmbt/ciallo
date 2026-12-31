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
- Updated dependencies [[`5fcf9ac`](https://github.com/unmbt/ciallo/commit/5fcf9ac461fb695d75db29a3e89bc050e09aa5d2), [`1c7e6a1`](https://github.com/unmbt/ciallo/commit/1c7e6a1b4e8873282bdc5455ae50a23b43dfa546)]:
  - unmbt/ciallo@0.6.0
  - unmbt/ciallo-id@0.5.1

## 0.5.0 - 2026-12-20

### Minor Changes

- Linked release: aligned to `0.5.0` as part of the workspace-wide Round 6 closeout (ADR-028); no package-specific breaking changes. See `docs/decisions/028-v05-round6-release-closeout.md`.

## 0.4.0 - 2026-12-08

### Minor Changes

- [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave D ecosystem completeness features (`TASK-17`..`TASK-20`):
  - Codegen (`TASK-17`): extend `eden_mbt` to emit strongly-typed DTOs/enums for `allOf`, untagged `oneOf`, multi-branch `anyOf`, inline object schemas, and `multipart/form-data` / `application/x-www-form-urlencoded` `@http.FormData` request bodies; extend `wire_gen` to preserve external optional parameters (`param? : Type` forwarded via `param?=param`), detect normalized `WiredContainer` field name collisions with file/line diagnostics, and generate `WiredContainer::lifecycles()` / `WiredContainer::health_checks()` collection helpers.
  - SSR (`TASK-18`): add On-Demand ISR to `SsrBundle` (`revalidate_path` and `revalidate_tag`) with bounded `path -> cache_keys` and `X-Ciallo-Cache-Tag` reverse indexes, optional `KvStore` index persistence (`SsrOptions::persist_isr_index`), and epoch-based invalidation guards preventing stale in-flight `SingleFlight` writebacks.
  - WASI Preview 2 (`TASK-19`): import `wasi:random/random@0.2.0` and `wasi:http/outgoing-handler@0.2.0` in `world.wit`; add `wasi_get_random_bytes` and `install_wasi_random()` wiring `@ciallo_id` and `@security` Wasm CSPRNG hooks (`ciallo-security::set_wasm_entropy_source`); add `WasiOutgoingHost` and streaming `WasiHttpClient` implementing `@runtime.HttpClient` with WASI `request-options` timeouts and `wasi:io/poll` polling.
  - Core WebSocket & Compression (`TASK-20`): add `App::ws_typed` / `TypedWsPeer[InMsg, OutMsg]` with compiled schema inbound validation and outbound `CompiledSchema::normalize` redaction, plus bounded-queue room/topic `WsHub` / `WsHubConn` with slow-consumer overflow and send-timeout eviction; add `max_ratio` and `CompressError::OutputLimitExceeded` zip-bomb guards to `inflate_raw` / `gzip_decompress` / `zlib_decompress`, `Context::replace_request_body`, and Stage 1 `RequestDecompressBundle` / `RequestDecompressOptions`.

### Patch Changes

- [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15) Thanks [@Wyatex](https://github.com/Wyatex)! - Native database migration CLI, multi-file strict codegen, real WASI Preview 2 Canonical ABI bindings, SSR/MCP/security protocol hardening, and data driver production fixes:
  - Migration CLI & Codegen: split out native `ciallo-migrate` CLI connecting directly to PostgreSQL and SQLite (`status|apply|down|verify|seed`, strictly read-only `--dry-run`, full SQLite/PG URL parsing) and replace mock DB execution in `ciallo-gen` with explicit `migrate verify-offline`; upgrade `ciallo-gen` to multi-file package-directory resolution, strict `#ciallo.*`/`#orm.*`/`#wire.*` directive & parameter diagnostics, OAS 3.1 safe `components.schemas` keys, `NewtypeStruct`/enum payload constraints, `JsonCol`/`Snowflake`/`version_col`/`default` (plus `DEFAULT VALUES` in ORM dialect), `wire_gen` distinct same-type parameters & raising/optional support, and `eden_ts` SSE/NDJSON stream cleanup.
  - WASI Preview 2 & Runtime Clock: implement `--target wasm` `extern "wasm"` `wasi:http@0.2.0` / `wasi:io@0.2.0` / `wasi:clocks/wall-clock@0.2.0` Canonical ABI bindings, `Int64` overflow-checked `cabi_realloc` with per-call scratch reclamation, exact `error-code` discriminants and `u8`/align-8/40B ABI layouts, 4096B write cap + poll loop + resource drop & stream cancellation guards, hop-by-hop header filtering, and pluggable Wasm `SystemClock` without `moonrun`-specific host imports.
  - SSR, MCP, Security & Adapters: harden `RabbitaAppEngine` `__rabbita_transcript` against HTML5 double-escaped script breakout; align SSR SWR `Vary` handling, key-only stable query canonicalization, detached background `Context` cleanups, and `DevProxyEngine` non-auto-redirect (`HttpClient::send_no_redirect`) + `Location` rewrite + `X-Forwarded-*` + bidirectional WS HMR proxy; enforce default fail-closed loopback Origin DNS-rebinding protection and OAuth `401`/`403` `WWW-Authenticate` passthrough in `ciallo-mcp/http`; add stable internal `_sid`, read-only `Session::peek_id()`, `Session::regenerate()`, separate `id_generator`, rightmost proxy hop origin checks in `ciallo-security`, and `Forwarded`/`X-Forwarded-Proto` URL scheme normalization in `ciallo-native`/`ciallo-js`.
  - Data Drivers: add `?statement_cache_size=0`/`pgbouncer=true`/`prepare_statements=false`/`connect_timeout` unnamed statements, `26000`/`0A000` eviction + backend `Close` + bounded single retry, unsigned `read_u16_be`, `CachedStmt.col_index`, and JS `rowMode: "array"` + OID typing in `ciallo-driver-pg`; adopt `stmt.raw({ columnNames: true })`, BLOB decoding, `res.success` checks, savepoint reuse, and read-only `WITH` CTEs in `ciallo-driver-d1`; fix `acquire_tx_lock` monotonic timeout + sticky-cancellation signal handoff, C FFI `sqlite3_stmt_readonly`, lexer-aware `is_read_only_sql`, and JS `busy_timeout = 0` async backoff + positional array row mode + `bun:sqlite` statement finalization in `ciallo-driver-sqlite`.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/webstd@0.3.0
  - unmbt/ciallo-id@0.4.0
  - unmbt/ciallo-security@0.4.0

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
