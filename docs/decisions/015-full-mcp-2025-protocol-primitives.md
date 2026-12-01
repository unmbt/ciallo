# ADR-015：完整 MCP 2025-11-25 协议原语、纯独立 `McpServer` 与 Node.js / Bun JS 全端 Stdio & HTTP 交付

- **状态**：Accepted
- **日期**：2026-12-01
- **关联文档**：[ADR-014](014-mcp-stdio-server-and-stderr-logging.md)、[需求矩阵](../spec/requirements.md)、[路线与验收](../spec/roadmap-and-acceptance.md)

## 1. 背景与决策动机

在落地 [ADR-014](014-mcp-stdio-server-and-stderr-logging.md)（生产级 MCP Stdio Server 与 `ciallo-log` `StderrSink`）的过程中，对照官方 `@modelcontextprotocol/typescript-sdk`（`2025-11-25` 完整规范 + `2026-07-28` `server/discover`）以及面向 **Node.js / Bun 直接运行 JS 打包产物**的工程需求，识别出三项需要正式拍板的增量架构扩展（不覆写已冻结的 ADR-014）：

1. **原语完备度缺口**：原有 `unmbt/ciallo-mcp` 仅暴露基于 `App` 导出的基础 `tools/list` / `tools/call`，缺少现代 MCP 协议必需的 **Resources & RFC 6570 Resource Templates & Subscriptions**、**Prompts**、**Completions（`completion/complete`）**、**Logging（RFC-5424 8 级）**、**Pagination（`cursor` / `nextCursor`）**、**多模态 `ContentBlock`**、**`ToolAnnotations`**、**`server/discover`** 以及 **双向 Server→Client RPC（`roots/list`、`sampling/createMessage`、`elicitation/create`）**。
2. **纯独立 MCP Server 构造与 `McpServer::app(self)` 返回类型**：ADR-014 假定 `McpServer` 总是包裹 `@core.App`（`McpServer::app(self) -> @core.App`）。为支持不依赖任何 HTTP 路由的纯编程式 MCP Server（仅注册 Tool / Resource / Prompt），需要同时提供 `McpServer::McpServer(info~)` 与 `McpServer::from_app(app, info~)`，将内部持有调整为 `app_opt : @core.App?` 并公开 `McpServer::app(self) -> @core.App?`。
3. **JS 目标（`--target js`）一等公民运行于 Node.js & Bun**：
   - 标准库 `moonbitlang/core/async/stdio` 在 `js` 目标编译 `polyfill.mbt`（运行时直接抛错），必须通过 `#cfg` 拆分 `stdio_native.mbt`（`native`/`wasm`）与 `stdio_js.mbt`（`js` 原生桥接 `process.stdin`/`process.stdout`/`SIGINT`/`SIGTERM`），使同一份 `serve_stdio(server)` 代码在 Native / Wasm / Node.js / Bun 开箱即用；
   - `unmbt/ciallo-js` 需在保留 Cloudflare Workers `to_fetch_handler` 零破坏兼容的前提下，新增自动探测 `Bun.serve` / 动态 `await import("node:http")` 的 `serve(app, host~, port~, ...)`，令 MCP Streamable HTTP（含 `Accept: text/event-stream` SSE 进度流）无需手写胶水 JS 即可直接打包运行于 Node.js 18+ 与 Bun 1.x。

## 2. 架构决策

### 2.1 `unmbt/ciallo-mcp`（根包保持三目标零 `stdio`/`signal`/`ciallo-log` 纯核）

- **纯协议类型与工具链**：
  - `types.mbt`：完整定义 `latest_protocol_version = "2025-11-25"`、`supported_protocol_versions`、`modern_protocol_versions = ["2026-07-28"]`、`McpProtocolError`（`resources/read` 未命中严格遵循规范发射 `-32602` + `data: { "uri": uri }`）、`McpTransport` / `mcp_transport_key`、`McpImplementation`、`ToolAnnotations`、`ResourceContents`（`Text` / `Blob` Base64）、`ContentBlock` 五态、`CallToolResult`、`PromptArgument` / `PromptMessage` / `GetPromptResult`、`CompleteContext` / `CompleteResult`（100 项截断 + `total` + `hasMore`）、`McpLogLevel`（RFC-5424 8 级）、双向 RPC 类型与 `McpRequestContext`。
  - `uri_template.mbt`：零正则、防 ReDoS 的纯 MoonBit RFC 6570 `UriTemplate` 解析/展开/匹配引擎。
  - `schema_export.mbt`：新增 `McpFilter::include_streaming = false`（默认跳过无界 `GET` SSE/NDJSON）、自动推导 HTTP 方法 `ToolAnnotations`、提取主 `2xx` 对象根 `outputSchema` 与 SEP-986 `validate_tool_name`。
  - `server.mbt`：双模式构造（`McpServer::McpServer` + `McpServer::from_app`）、`McpServer::app(self) -> @core.App?`、全原语动态注册/启停/移除与 `list_changed` 通知、`handle_jsonrpc` 全方法分发（含二进制 `image/*`/`audio/*` 转 Base64 ContentBlock、SSE/NDJSON `notifications/progress` 桥接、W3C `traceparent` 透传与无调度器 `exec_ctx.drain_background()`），以及增强的 Streamable HTTP `mount_http`（`MCP-Protocol-Version` 头、Notification 返回 `202 Accepted`、`Accept: text/event-stream` SSE 推送）。
- **依赖红线**：`packages/mcp/moon.mod` 新增 `"unmbt/ciallo-log@0.1.1"` 仅由子包 `packages/mcp/stdio/moon.pkg`（`McpLogSink`）使用；根包 `packages/mcp/moon.pkg` 与 `pkg.generated.mbti` 严格保持零 `stdio` / `signal` / `ciallo-log` 依赖。

### 2.2 `unmbt/ciallo-mcp/stdio`（全端含 Node.js & Bun 的 Stdio 传输子包）

- `moon.pkg` 条件导入：`#cfg(any(target = "native", target = "wasm"))` 导入 `"moonbitlang/core/async/stdio" @async_stdio`；`#cfg(target = "native")` 导入 `signal`；`#cfg(target = "js")` 导入 `js_async`（彻底绕开会抛错的 `stdio` JS polyfill）。
- `stdio_js.mbt`：将 `process.stdin` 封装为标准 Web `ReadableStream`（零 `require("node:*")`，ESM/CJS 均通）交由 `@js_async.ReadableStream::from_js` 实现可取消 `@io.BinaryReader`；实现处理 `drain` 背压、同步回调防 TDZ（适配 Bun 同步 `stdout.write` 回调）与 `EPIPE` 的 `JsStdoutWriter`；挂载 `process.once("SIGINT" / "SIGTERM")` 驱动优雅停机。
- `transport.mbt`：在 ADR-014 三段式并发引擎基础上，Reader 识别入站 JSON-RPC Response（含 `id` 无 `method`）并按 `pending_client_requests` 唤醒等待中的 Worker，实现单管道双向 Server→Client RPC（`roots/list`、`sampling/createMessage`、`elicitation/create`）。

### 2.3 `unmbt/ciallo-js`（Node.js & Bun 原生 HTTP/SSE 监听入口）

- 新增 `packages/adapter-js/server.mbt`，暴露 `serve(app, host~, port~, env_mapper?, on_listen?) -> JsHttpServer` 与 `JsHttpServer::{port, close}`：
  - Bun 环境自动走原生 `Bun.serve`；
  - Node.js 18+ 动态执行 `await import("node:http")` 桥接 Web `Request`/`Response`（含多值 `Set-Cookie` 与逐块 `res.write` 实时 SSE 流式推送）；
  - 零顶层 `node:*` 静态导入，Cloudflare Workers 项目仅使用 `to_fetch_handler` 时 `serve` 完全 Tree-shake 零开销。

### 2.4 `packages/kit-log/stderr_wasm.mbt` 与实验性 `tasks/*`

- `moon test --target wasm` 运行于 `moonrun`（非完整 WASI preview1 宿主），`stderr_wasm.mbt` 采用安全无操作实现（**绝不回落至 `println`/`stdout`**），确保三目标测试零导入失败且零 `stdout` 污染。
- 官方 TypeScript SDK 已将 `2025-11-25` 实验性 `tasks/*` 标记为 `@deprecated 2025-11-25 wire vocabulary with no SDK runtime`，本版本不实现 `tasks/*` 运行时。

## 3. 验证证据

- `unmbt/ciallo-log`、`unmbt/ciallo-mcp`、`unmbt/ciallo-mcp/stdio` 在 `native` / `js` / `wasm` 三目标通过 `moon check --deny-warn` 与 `moon test`；
- `unmbt/ciallo-js` 在 `js` 目标通过 `moon check --deny-warn` 与真实 TCP 回环 HTTP + SSE + Lifecycle 单测；
- 同一份 `--target js` ESM 打包产物在 **Node.js `v26.4.0`** 与 **Bun `1.4.2`** 双运行时实机通过 Stdio（5 帧纯 JSON-RPC、`stdout` 零日志污染、`Logger::stderr()` 输出落 `stderr`）与 Streamable HTTP + SSE（`200` JSON、`202` Notification、`text/event-stream` `notifications/progress`）端到端验证。
