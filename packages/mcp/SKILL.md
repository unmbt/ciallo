---
name: ciallo-mcp
description: Use when building an MCP 2025-11-25 Server (Stdio or Streamable HTTP across Native, Node.js, Bun, Cloudflare Workers, Wasm), exposing ciallo App routes as MCP tools, or exporting OpenAI/Anthropic Function Calling schemas.
---

# unmbt/ciallo-mcp & unmbt/ciallo-mcp/stdio

## Key APIs
- **Server construction**:
  - `McpServer::from_app(app, info~, filter?, protocol_version?, instructions?, max_response_bytes?, page_size?)`
  - `McpServer::McpServer(info~, protocol_version?, instructions?, max_response_bytes?, page_size?)` (standalone, no HTTP `App` required)
  - `McpServer::app(self) -> @core.App?`
- **Primitives**: `register_tool`, `register_resource`, `register_resource_template` (RFC 6570 `UriTemplate`), `register_prompt`, `enable_logging`, `enable_resource_subscriptions`, `on_initialized`, `notify_resource_updated`, `send_log`, plus `set_*_enabled` / `remove_*`.
- **Handlers & Transports**:
  - Protocol dispatch: `handle_jsonrpc(msg, env?, exec_ctx?, headers?, transport?, on_notification?, request_client?)`
  - Streamable HTTP: `mount_http(target_app, path="/mcp")` (supports `MCP-Protocol-Version`, `202 Accepted`, and `Accept: text/event-stream` SSE). Serve on Node.js/Bun via `@ciallo_js.serve(http_app, port=...)` or on Cloudflare Workers via `@ciallo_js.to_fetch_handler(http_app)`.
  - Stdio (Native / Wasm / Node.js / Bun): import `unmbt/ciallo-mcp/stdio` `@mcp_stdio` and call `@mcp_stdio.serve_stdio(server, options?, env?)` or `@mcp_stdio.serve_io(server, reader, writer, options?, env?)`.
  - Bidirectional client RPC inside custom handlers: `ctx.list_roots()`, `ctx.create_message(...)`, `ctx.elicit_form(...)`, `ctx.elicit_url(...)`.
- **LLM Schema Exporters**: `export_mcp_tools(doc)`, `export_openai_tools(doc)`, `export_anthropic_tools(doc)`, `validate_tool_name(name)`.

## Critical Pitfalls & Architecture Boundaries (ADR-014 & ADR-015)
- **Keep root `unmbt/ciallo-mcp` free of `stdio`/`signal`/`ciallo-log`**: Never import `core/async/stdio`, `signal`, or `ciallo-log` in `packages/mcp/moon.pkg`; process-level Stdio belongs in `unmbt/ciallo-mcp/stdio`.
- **Zero `stdout` pollution in Stdio mode**: NEVER use `@ciallo_log.ConsoleSink` (which writes to `stdout` via `println`) when serving MCP over `stdio`. Always use `@ciallo_log.Logger::stderr()` (`StderrSink`) or `@mcp_stdio.McpLogSink` (bound via `sink.bind(server)`).
- **JS target (`--target js`) packaging for Node.js & Bun**: Compile an executable package (`pkgtype(kind: "executable")`, `link: { "js": { "format": "esm" } }`) calling `@mcp_stdio.serve_stdio(server)` for Stdio or `@ciallo_js.serve(http_app)` for Streamable HTTP, then run directly with `node app.js` or `bun app.js`.
- **Missing resources error code**: Per MCP `2025-11-25`, `resources/read` misses emit `-32602` with `data: { "uri": uri }` (`McpProtocolError::resource_not_found(uri)`).
