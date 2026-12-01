---
name: ciallo-mcp
description: Use when building an MCP 2026-07-28 / 2025-11-25 Server (Stdio or Streamable HTTP across Native, Node.js, Bun, Cloudflare Workers, Wasm), using 4-target wasm-gc MCP protocol/schema primitives, exposing ciallo App routes as MCP tools, or exporting OpenAI/Anthropic Function Calling schemas.
---

# unmbt/ciallo-mcp (`protocol` / root / `http` / `stdio`)

## Package Selection
- **`unmbt/ciallo-mcp/protocol`** (`native`, `js`, `wasm`, **`wasm-gc`**): Pure protocol types, RFC 6570 `UriTemplate`, `RequestStateCodec`, `SubscriptionFilter`, `validate_origin_header`/`validate_host_header`, SEP-2106/2243 validation, and LLM Schema exporters (`export_mcp_tools`, `export_openai_tools`, `export_anthropic_tools`, `validate_tool_name`). Zero `core/async` or `ciallo/core` dependencies.
- **`unmbt/ciallo-mcp`** (`native`, `js`, `wasm`): `McpServer::McpServer` / `McpServer::from_app`, `McpRequestContext`, `handle_jsonrpc` / `handle_jsonrpc_detailed`, plus `pub using` re-exports of `protocol`. Zero production `core/async`/`aqueue`/`stdio`/`signal`/`ciallo-log` dependencies.
- **`unmbt/ciallo-mcp/http`** (`native`, `js`, `wasm`): `@mcp_http.mount_http(server, target_app, path="/mcp", options?)` for Streamable HTTP + live SSE upgrade + SEP-1865 `subscriptions/listen`. Pair with `@ciallo_native.serve`, `@ciallo_js.serve`, or `@ciallo_js.to_fetch_handler`.
- **`unmbt/ciallo-mcp/stdio`** (`native`, `js`, `wasm`): `@mcp_stdio.serve_stdio(server, options?, env?)`, `@mcp_stdio.serve_io(server, reader, writer, options?, env?)`, and `@mcp_stdio.McpLogSink`.

## Key APIs
- **Server construction**: `McpServer::from_app(app, info~, ...)` or standalone `McpServer::McpServer(info~, ...)`.
- **Primitives**: `register_tool`, `register_resource`, `register_resource_template`, `register_prompt`, `enable_logging`, `enable_resource_subscriptions`, `set_max_subscriptions`, `set_cache_hint`, `set_request_state_verifier`, `notify_resource_updated`, `send_log`, `set_*_enabled`, `remove_*`.
- **Multi-round-trip & Client RPC**: `ctx.require_input(input_requests~, request_state?, meta?)` (2026 `InputRequired` + automatic 2025 legacy shim), `RequestStateCodec::from_secret(...).mint(..., now_seconds=...)` / `.verify(..., now_seconds=...)`, and 2025 bidirectional `ctx.{list_roots, create_message, elicit_form, elicit_url}`.

## Critical Pitfalls & Architecture Boundaries (ADR-014, ADR-015 & ADR-016)
- **Keep `protocol` 4-target (`wasm-gc`) and root `ciallo-mcp` free of `core/async`/`stdio`/`signal`/`ciallo-log`**: Never import async queues or transport code into `protocol` or root `packages/mcp/moon.pkg`; HTTP transport lives in `packages/mcp/http` and Stdio transport lives in `packages/mcp/stdio`.
- **Zero `stdout` pollution in Stdio mode**: NEVER use `@ciallo_log.ConsoleSink` when serving MCP over `stdio`. Always use `@ciallo_log.Logger::stderr()` (`StderrSink`) or `@mcp_stdio.McpLogSink`.
- **`#non_exhaustive` matching**: All public MCP enums and suberrors are `#non_exhaustive`; always include a `TypeName::..` wildcard arm when matching across package boundaries.
- **`RequestStateCodec` timestamps**: Always pass explicit real Unix timestamps to `now_seconds~` in `mint()` and `verify()` so TTL expiration is enforced.
