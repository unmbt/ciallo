---
"moonbit:unmbt/webstd": minor
"moonbit:unmbt/ciallo": minor
"moonbit:unmbt/ciallo-native": minor
"moonbit:unmbt/ciallo-orm": minor
"moonbit:unmbt/ciallo-driver-pg": minor
"moonbit:unmbt/ciallo-driver-sqlite": minor
"moonbit:unmbt/ciallo-driver-d1": minor
"moonbit:unmbt/ciallo-redis": minor
"moonbit:unmbt/ciallo-security": minor
"moonbit:unmbt/ciallo-mcp": minor
"moonbit:unmbt/ciallo-gen": minor
---

Optimize full-stack hot paths across core pipeline, Radix router, compiled schemas, native server concurrency, ORM row decoding, RESP cursor buffer, zero-allocation cryptography, and MCP server caching & batch dispatch:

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
