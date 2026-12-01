# unmbt/ciallo-mcp

Full **Model Context Protocol (MCP `2026-07-28` + `2025-11-25` dual-era)** Server & LLM Function Calling exporter for `unmbt/ciallo`.

Supports both **zero-extra-code `App` wrapping** (`McpServer::from_app` — reusing the 9-stage pipeline, Schema validation, RBAC guards, and RFC 9457 error contracts) and **standalone programmatic MCP Servers** (`McpServer::McpServer`).

## Protocol Coverage (ADR-014, ADR-015 & ADR-016)

- **Dual-Era Lifecycle & Discovery**: Full `2026-07-28` stateless `server/discover` + `_meta` envelope validation, SEP-2243 standard & `Mcp-Param-*` headers, SEP-1865 `subscriptions/listen`, SEP-2106 non-object `outputSchema`/`structuredContent`, SEP-2322 `InputRequired` multi-round-trip + `RequestStateCodec` (HMAC-SHA256), SEP-2549 `CacheHint`, plus full `2025-11-25` backwards compatibility (`initialize` negotiation, bidirectional Server→Client RPC, and transparent legacy `input_required` shim).
- **Tools**: Auto-exported `App` routes (inferred `ToolAnnotations`, `outputSchema`, `image/*`/`audio/*` Base64 `ContentBlock`, SSE/NDJSON `notifications/progress`, `max_response_bytes` cap) + programmatic `register_tool` / `set_tool_enabled` / `remove_tool`, overflow-safe pagination, and SEP-986 `validate_tool_name`.
- **Resources & Templates**: Static resources, pure MoonBit RFC 6570 `UriTemplate`, dynamic `list_callback`, `resources/read`, `resources/subscribe` / `unsubscribe`, and `notify_resource_updated`.
- **Prompts, Completions & Logging**: `prompts/list`, `prompts/get`, `completion/complete` (100-item cap), RFC-5424 8-level logging, and `McpRequestContext::{require_input, list_roots, create_message, elicit_form, elicit_url}`.

## 4-Package Layering & Multi-Target Matrix (`native` / `js` / `wasm` / `wasm-gc`)

- **`unmbt/ciallo-mcp/protocol`** (**all 4 targets including `wasm-gc`**, zero `core/async`, zero `ciallo/core`/`runtime`): Pure synchronous protocol DTOs, `#non_exhaustive` enums/errors, `UriTemplate`, LLM Schema exporters (`export_mcp_tools` / `export_openai_tools` / `export_anthropic_tools`), `RequestStateCodec`, `SubscriptionFilter`, and `2026-07-28` validation / Origin / Host DNS rebinding protection.
- **`unmbt/ciallo-mcp`** (root package, 3 targets `-all+native+js+wasm`, **zero production `core/async`/`aqueue`/`stdio`/`signal`/`ciallo-log` deps**): `McpServer` dispatch engine, `McpRequestContext`, `mcp_transport_key`, and full `pub using` re-exports of `protocol`.
- **`unmbt/ciallo-mcp/http`** (symmetric Streamable HTTP + SSE transport subpackage, 3 targets): `@mcp_http.mount_http(server, app, path="/mcp", options?)` — real-time concurrent SSE upgrade (deferred response header commit preserving 404/400 status codes), `subscriptions/listen` SSE streams with `: keepalive` heartbeats, client-disconnect cancellation, and bounded queues. Pair with `@ciallo_native.serve` (Native), `@ciallo_js.serve` (Node.js & Bun), or `@ciallo_js.to_fetch_handler` (Cloudflare Workers).
- **`unmbt/ciallo-mcp/stdio`** (symmetric Stdio transport subpackage, 3 targets): `@mcp_stdio.serve_io` & `@mcp_stdio.serve_stdio` across **Native**, **Wasm** (with native `core/async/signal`), **Node.js 18+**, and **Bun 1.x**, featuring 3-stage concurrency, bounded line framing, `notifications/cancelled`, reliable terminal frame delivery, and ADR-012 signal-safe graceful draining.

> [!CAUTION]
> **MCP Stdio `stdout` zero-pollution rule**: When running an MCP Stdio Server, `stdout` (fd 1) MUST ONLY emit newline-delimited JSON-RPC 2.0 messages. NEVER mount `@ciallo_log.ConsoleSink` (which writes via `println` to `stdout`); always use `@ciallo_log.StderrSink` (`Logger::stderr()`) or `@mcp_stdio.McpLogSink`.
