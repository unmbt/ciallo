---
"moonbit:unmbt/ciallo-mcp": minor
"moonbit:unmbt/ciallo-native": patch
"moonbit:unmbt/ciallo-js": patch
---

Add full MCP 2026-07-28 dual-era protocol stack (ADR-016), refactor unmbt/ciallo-mcp into 4-target wasm-gc pure core (unmbt/ciallo-mcp/protocol) + zero-async root engine + symmetric http & stdio transport subpackages, annotate all public enums/suberrors with #non_exhaustive, and harden security/concurrency across Native, JS, Wasm, and Wasm-GC (cursor overflow DoS fix, Origin scheme/RFC 6454 fix, Native unshielded SSE keepalive & SIGTERM shutdown, Stdio signal-safe drain & reliable terminal frames, and JS all-runtime SSE disconnect cancellation).
