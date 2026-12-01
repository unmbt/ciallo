# unmbt/ciallo-mcp

Full **Model Context Protocol (MCP `2025-11-25` + `2026-07-28` `server/discover`)** Server & LLM Function Calling exporter for `unmbt/ciallo`.

Supports both **zero-extra-code `App` wrapping** (`McpServer::from_app` — reusing the 9-stage pipeline, Schema validation, RBAC guards, and RFC 9457 error contracts) and **standalone programmatic MCP Servers** (`McpServer::McpServer`).

## Protocol Coverage (ADR-014 & ADR-015)

- **Lifecycle & Discovery**: `initialize` multi-version negotiation (`2025-11-25` / `2025-06-18` / `2025-03-26` / `2024-11-05`), rich `serverInfo`, `instructions`, `notifications/initialized`, and stateless `server/discover` (`2026-07-28`).
- **Tools**: Auto-exported `App` routes (inferred `ToolAnnotations`, object `outputSchema`, `image/*`/`audio/*` Base64 `ContentBlock`, SSE/NDJSON `notifications/progress`, `max_response_bytes` cap, default skip of unbounded `GET` streams) + programmatic `register_tool` / `set_tool_enabled` / `remove_tool`, pagination, and SEP-986 `validate_tool_name`.
- **Resources & Templates**: Static resources, pure MoonBit RFC 6570 `UriTemplate`, dynamic `list_callback`, `resources/read` (`Text` / `Blob` Base64, `-32602 { uri }` on miss), `resources/subscribe` / `unsubscribe`, and `notify_resource_updated`.
- **Prompts & Completions**: `prompts/list`, `prompts/get` (required arg checks), and `completion/complete` (`ref/prompt` & `ref/resource`, 100-item cap + `total` / `hasMore`).
- **Logging & Bidirectional RPC**: RFC-5424 8-level `logging/setLevel`, `notifications/message`, and `McpRequestContext::{list_roots, create_message, elicit_form, elicit_url}`.

## Package Layering & Multi-Runtime Transports

- **Root package (`unmbt/ciallo-mcp`)**: 3-target pure protocol core (`-all+native+js+wasm`), strictly free of `stdio`, `signal`, and `ciallo-log` — works on Cloudflare Workers, Edge, WASI, Node.js, Bun, and Native.
- **Stdio subpackage (`unmbt/ciallo-mcp/stdio`)**:
  - `serve_io(&@io.BinaryReader, &@io.BinaryWriter)` — 3-stage concurrent engine (bounded framing, non-blocking `max_pending` `-32000`, `notifications/cancelled` cancellation, bidirectional client RPC, single-writer `@aqueue.Queue[Bytes]`, ADR-012 graceful drain + reverse `stop_lifecycles()`).
  - `serve_stdio(server, options?, env?)` — works natively on **Native**, **Wasm**, **Node.js 18+**, and **Bun 1.x** (`--target js` bridges `process.stdin`/`process.stdout`/`SIGINT`/`SIGTERM` directly without `core/async/stdio` polyfill errors).
- **Streamable HTTP (`mount_http`)**: Sets `MCP-Protocol-Version`, returns `202 Accepted` for notifications, and streams `Accept: text/event-stream` SSE notifications + final response. Pair with `@ciallo_native.serve` (Native), `@ciallo_js.serve` (Node.js & Bun), or `@ciallo_js.to_fetch_handler` (Cloudflare Workers).

> [!CAUTION]
> **MCP Stdio `stdout` zero-pollution rule**: When running an MCP Stdio Server, `stdout` (fd 1) MUST ONLY emit newline-delimited JSON-RPC 2.0 messages. NEVER mount `@ciallo_log.ConsoleSink` (which writes via `println` to `stdout`); always use `@ciallo_log.StderrSink` (`Logger::stderr()`) or `@mcp_stdio.McpLogSink`.
