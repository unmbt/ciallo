# unmbt/ciallo-log

Structured JSONL / ANSI Pretty logger for `unmbt/ciallo` with automatic `request_id`/`trace_id`/`span_id` inheritance, `Secret[T]` / sensitive-key redaction, and synchronous cross-target `StderrSink` (`Logger::stderr`).

> [!WARNING]
> **`stdout` Warning for MCP Stdio Servers (ADR-014)**: The default `ConsoleSink` prints via `println` directly to `stdout` (fd 1). In MCP Stdio Server processes (where `stdout` is exclusively reserved for JSON-RPC 2.0 frames), **never use `ConsoleSink`** — use `Logger::stderr(...)` (`StderrSink`, writing to `stderr` fd 2 on Native/Node.js/Bun and safe no-op on standalone Wasm) or `@mcp_stdio.McpLogSink`.
