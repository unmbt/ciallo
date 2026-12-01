# Changelog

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
