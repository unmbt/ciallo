---
"moonbit:unmbt/ciallo-mcp": minor
"moonbit:unmbt/ciallo-native": patch
"moonbit:unmbt/ciallo-js": patch
---

Add full MCP 2026-07-28 dual-era protocol stack (ADR-016), refactor `unmbt/ciallo-mcp` into a 4-target `wasm-gc` pure core (`unmbt/ciallo-mcp/protocol`) + zero-async root engine + symmetric `http` & `stdio` transport subpackages, annotate all public enums/suberrors with `#non_exhaustive`, and harden security/concurrency across Native, JS, Wasm, and Wasm-GC (cursor overflow DoS fix, Origin scheme/RFC 6454 fix, Native unshielded SSE keepalive & SIGTERM shutdown, Stdio signal-safe drain & reliable terminal frames, and JS all-runtime SSE disconnect cancellation).

**Breaking (0.1.x -> 0.2.0)**:
- `McpServer::mount_http(app, ...)` has moved to the dedicated `unmbt/ciallo-mcp/http` subpackage as `@mcp_http.mount_http(server, app, ...)` so root `unmbt/ciallo-mcp` remains free of `core/async` / `aqueue` production dependencies.
- All public MCP enums and suberrors are now `#non_exhaustive`; external pattern matches should include a `TypeName::..` wildcard arm.
