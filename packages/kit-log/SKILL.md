---
name: ciallo-log
description: Use when adding structured JSONL/Pretty logging with trace_id propagation and automatic sensitive-key redaction to a ciallo App.
---

# unmbt/ciallo-log

## Key APIs
- `Logger::Logger(min_level~, format~, sink~, clock~)` + `app.use_bundle(LogBundle::LogBundle(logger))`.
- Retrieve request-scoped logger via `ctx.require(@ciallo_log.logger_key)`.
- Automatically redacts `password`, `secret`, `token`, `authorization`, `api_key`, `cookie`, and `Secret[T]`.

## Critical Pitfalls (ADR-014)
- **MCP Stdio `stdout` contamination**: Default `ConsoleSink` uses `println(line)` which writes to `stdout` (fd 1) and immediately breaks MCP Stdio clients. For any MCP Stdio process, NEVER use `ConsoleSink` — use a synchronous `stderr` sink (planned `StderrSink` / `Logger::stderr` per `docs/decisions/014-mcp-stdio-server-and-stderr-logging.md`) or an MCP protocol `notifications/message` sink (`McpLogSink`).
- **`LogSink::write` is synchronous**: Custom `LogSink` implementations MUST be synchronous (`fn write(Self, String) -> Unit`) and cannot await async `@stdio.stderr.write` directly.
