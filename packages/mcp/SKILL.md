---
name: ciallo-mcp
description: Use when exposing a ciallo App as an MCP (Model Context Protocol) Server or exporting OpenAI/Anthropic LLM Function Calling JSON Schemas.
---

# unmbt/ciallo-mcp

## Key APIs
- `McpServer::from_app(app, info~, filter?)` -> `handle_jsonrpc(msg, env?, exec_ctx?, headers?)` or `mount_http(target_app, path="/mcp")`.
- `export_mcp_tools(doc)`, `export_openai_tools(doc)`, `export_anthropic_tools(doc)`.

## Critical Pitfalls & Architecture Boundaries (ADR-014)
- **Keep root `unmbt/ciallo-mcp` free of `stdio`/`signal`**: Process-level Stdio transport belongs in the planned subpackage `unmbt/ciallo-mcp/stdio` (`serve_io` / `serve_stdio`, see `docs/decisions/014-mcp-stdio-server-and-stderr-logging.md`), preserving Edge / Cloudflare Workers / WASI portability.
- **Zero `stdout` pollution in Stdio mode**: NEVER use `@ciallo_log.ConsoleSink` (which calls `println` -> `stdout`) when serving MCP over `stdio` — any non-JSON-RPC byte on `stdout` immediately breaks the MCP client connection. Always route logs to `stderr` (planned `@ciallo_log.StderrSink` or `McpLogSink`).
- **Drain background tasks**: When calling `handle_jsonrpc` outside an HTTP host adapter, pass a scheduled `ExecutionContext` or ensure `exec_ctx.drain_background()` runs so `AfterResponse` / `wait_until` hooks are not dropped.
