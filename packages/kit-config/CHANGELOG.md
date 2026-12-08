# Changelog

## 0.3.1 - 2026-12-08

### Patch Changes

- [`809d0e8`](https://github.com/unmbt/ciallo/commit/809d0e8de604e8e0aaa3069ca8aa591a0b3f86e0) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave B release governance and CI alignment (TASK-11): add initial CHANGELOG.md files for unmbt/ciallo-ssr, unmbt/ciallo-ssr-rabbita, unmbt/ciallo-ssr-qjs, unmbt/ciallo-queue-redis, and unmbt/ciallo-queue-outbox; align unmbt/ciallo-config supported_targets changeset coverage with its linked kit group.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/webstd@0.3.0

## 0.3.0 - 2026-12-03

### Patch Changes

- [`e6828e9`](https://github.com/unmbt/ciallo/commit/e6828e99cd9a17e92f7172bc2e5431b0f69e420d) Thanks [@Wyatex](https://github.com/Wyatex)! - Fix ciallo-gen eden_mbt/orm_gen/wire_gen emitted code and moon fmt compliance, add hot-path moon bench suites across router/schema/core/crypto/resp, expand CI with full codegen --check/migrate verify/Bun/Wasmtime/benchmark jobs, sync workspace SDD docs to ADR-016 and .moonset/release-state.json lifecycle conventions, and realign all linked release group baselines.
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
