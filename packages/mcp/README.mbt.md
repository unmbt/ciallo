# unmbt/ciallo-mcp

Zero-extra-code **Model Context Protocol (MCP)** Server & LLM Tool Calling exporter for `unmbt/ciallo`.
Reads your `App`'s `OpenApiDocument` (`operation_id`, `SchemaNode`, `summary`) and executes `tools/call` through `app.fetch(...)`, reusing the full 9-stage lifecycle, Schema validation, RBAC guards, and RFC 9457 error contracts.

## Package Layering & Stdio Transport (ADR-014)

- **Root package (`unmbt/ciallo-mcp`)**: stays free of `core/async/stdio` and OS signal dependencies (`-all+native+js+wasm`), remaining lightweight and tree-shakable on Cloudflare Workers / Edge / WASI.
- **Planned Stdio subpackage (`unmbt/ciallo-mcp/stdio`, ADR-014 / Phase 10.5)**: provides `serve_io(&@io.BinaryReader, &@io.BinaryWriter)` (3-target abstract stream loop for `@io.memory_pipe()` tests and custom JS adapters) and `serve_stdio()` (`native`/`wasm` real stdio + `native` signal graceful drain), with single-writer `@aqueue.Queue[Bytes]` framing, `notifications/cancelled` cancellation propagation, and `Lifecycle` start/stop management.

> [!CAUTION]
> **MCP Stdio `stdout` zero-pollution rule**: When running an MCP Stdio Server, `stdout` (fd 1) MUST ONLY emit newline-delimited JSON-RPC 2.0 messages. NEVER mount `@ciallo_log.ConsoleSink` (which writes via `println` to `stdout`); always configure a `stderr`-writing `LogSink` (ADR-014 `StderrSink` or `McpLogSink`).
