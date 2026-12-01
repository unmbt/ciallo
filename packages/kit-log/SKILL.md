---
name: ciallo-log
description: Use when adding structured JSONL/Pretty logging with trace_id propagation, automatic sensitive-key redaction, and stderr zero-stdout-pollution logging to a ciallo App or MCP Stdio server.
---

# unmbt/ciallo-log

## Key APIs
- `Logger::Logger(min_level~, format~, sink~, clock~)` + `app.use_bundle(LogBundle::LogBundle(logger))`.
- `Logger::stderr(min_level~, format~, clock~, extra_sensitive_keys~)` / `StderrSink::StderrSink()` — synchronous cross-target `stderr` sink (Native C `fwrite`+`fflush(stderr)`, JS `console.error`, Wasm safe no-op that never writes to `stdout`).
- Retrieve request-scoped logger via `ctx.require(@ciallo_log.logger_key)`.
- Automatically redacts `password`, `secret`, `token`, `authorization`, `api_key`, `cookie`, and `Secret[T]`.

## Critical Pitfalls (ADR-014)
- **MCP Stdio `stdout` contamination**: Default `ConsoleSink` uses `println(line)` which writes to `stdout` (fd 1) and immediately breaks MCP Stdio clients. For any MCP Stdio process (Native, Node.js, Bun, Wasm), NEVER use `ConsoleSink` — always use `Logger::stderr()` (`StderrSink`) or `@mcp_stdio.McpLogSink`.
- **`LogSink::write` is synchronous**: Custom `LogSink` implementations MUST be synchronous (`fn write(Self, String) -> Unit`) and cannot await async I/O directly.
