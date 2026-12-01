# unmbt/ciallo-log

Structured JSONL / ANSI Pretty logger for `unmbt/ciallo` with automatic `request_id`/`trace_id`/`span_id` inheritance and automatic `Secret[T]` / sensitive-key redaction.

> [!WARNING]
> **`stdout` Warning for MCP Stdio Servers (ADR-014)**: The default `ConsoleSink` prints via `println` directly to `stdout` (fd 1). In MCP Stdio Server processes (where `stdout` is exclusively reserved for JSON-RPC 2.0 frames), **never use `ConsoleSink`** — use a `stderr`-writing `LogSink` (planned synchronous `StderrSink` / `Logger::stderr` per ADR-014, or `McpLogSink`).
