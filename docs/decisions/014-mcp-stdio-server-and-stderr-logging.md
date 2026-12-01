# ADR-014：生产级 MCP Stdio Server 子包分层、单管道多路复用取消传播与 `stdout` 零污染防线

- 状态：Accepted
- 日期：2026-12-01
- 关联：`REQ-MCP-01`、`REQ-MCP-02`、`REQ-MCP-03`、`REQ-KIT-02`、`REQ-LIFE-03`
- 关系：在严格守护 [ADR-002](002-core-async-and-multi-target-matrix.md)（零第三方运行时依赖与多目标纯核边界）、[ADR-008](008-compile-time-di-lifecycle-bundles-and-enterprise-kit.md)（按需微包与 `ciallo-mcp`）与 [ADR-012](012-int32-nullable-cancel-safety-and-v01-slimming.md)（`Int32` 规范名与非屏蔽子协程有界排空）的前提下，为 `unmbt/ciallo-mcp` 补齐生产级 MCP `stdio` 传输层，并同步加固 `unmbt/ciallo-mcp` 协议核与 `unmbt/ciallo-log` `stderr` 输出防线。

## 背景

`packages/mcp`（`unmbt/ciallo-mcp`）当前已完成 `McpServer::from_app`、`McpServer::handle_jsonrpc`、`McpServer::mount_http` 与 OpenAI / Anthropic Tool Schema 导出，能够通过虚拟请求 `http://mcp.local/...` 零成本复用 `unmbt/ciallo` 的 9 阶段管线、Schema 校验、RBAC 守卫与 RFC 9457 错误契约。

然而，当服务以 **MCP `stdio` 本地子进程** 形态被 Claude Code、Cursor、VS Code、Codex 等宿主通过 `stdin`/`stdout` 拉起时，现有实现存在 6 个架构级缺口与隐患：

1. **纯协议核与进程传输层边界冲突**：`unmbt/ciallo-mcp` 根包仅依赖 `unmbt/webstd` 与 `unmbt/ciallo`（`-all+native+js+wasm` 三目标，零进程标准流与 OS 信号依赖），可无包袱运行于 Cloudflare Workers / Edge / WASI 等无标准流宿主。若直接在根包引入 `core/async/stdio` 或 `core/async/signal`，将破坏无状态边缘环境的纯净性与 Tree-shake 能力。
   - 同时，经工具链实证（`lib/core/async/stdio/moon.pkg`）：标准库 `@stdio.stdin` / `@stdio.stdout` / `@stdio.stderr` 的真实实现仅覆盖 **`native` 与 `wasm`**（`js` / `wasm-gc` 为运行时抛错的 polyfill 桩），而 `@io.BinaryReader` / `@io.BinaryWriter` / `@io.memory_pipe` / `@aqueue.Queue` / `@async.Semaphore` 覆盖全部三异步目标（`native`、`js`、`wasm`），`@signal` 仅限 `native`。
2. **`ciallo-log` 默认向 `stdout` 打印日志导致 MCP 断连**：MCP 规范严禁 `stdout` 输出任何非 JSON-RPC 字节。当前 `packages/kit-log/logger.mbt` 的默认 `ConsoleSink` 调用 `println(line)` 直接写入 `fd 1`（`stdout`）；一旦业务 `App` 挂载默认 `LogBundle`，首条请求日志即会破坏 `stdout` JSON-RPC 帧流导致客户端断连。
3. **`App` 拓扑 `Lifecycle` 与 `ExecutionContext::wait_until` 悬空**：
   - 独立 `stdio` 子进程模式下不存在 `ciallo-native` 接管 `app.freeze()`、`app.start_lifecycles()` 与停机时的逆序有界 `app.stop_lifecycles()`，导致 ORM 连接池、Redis、OTel 批量导出器无法正常启停并在退出时丢数；
   - 现有 `McpServer::handle_jsonrpc` 默认构造了无调度器的 `ExecutionContext::ExecutionContext()`，但在 `tools/call` 返回前未调用 `exec_ctx.drain_background()`，导致非 HTTP 宿主下的 `AfterResponse` / `wait_until` 异步收尾任务丢失。
4. **队头阻塞 vs `@io.BinaryWriter` 单写契约冲突**：
   - 纯串行「读一行 → `await handle_jsonrpc` → 写一行」会导致并发 Tool Call 退化为串行，且慢查询期间无法读取后续 `ping` 与 `notifications/cancelled`；
   - 而 `@io.BinaryWriter` 契约禁止多协程并发写（即便是 `@stdio.Output`，大帧也会被拆分为多次底层写入而产生字节交错），多 Worker 直接写 `stdout` 会损坏 JSON-RPC 帧。
5. **请求取消传播断链（`notifications/cancelled` 被静默丢弃）**：现有 `server.mbt` 对 `id_opt is None` 一律直接 `return None`，未将 `notifications/cancelled` 桥接到请求级 `TaskGroup` 取消与 `ciallo-data` 连接池 `Lease::mark_tainted()` 脏连接驱逐闭环。
6. **本地鉴权、流式路由防挂死与协议演进缺口**：
   - Stdio 场景无外部 HTTP `Authorization` 头，需按 MCP 惯例支持从进程 `Env` 环境变量自动桥接 Bearer Token，并向路由上下文暴露传输类型标识；
   - `server.mbt` 中 `resp.body.read_all_text()` 未传入 `max_bytes` 上限，且 `export_mcp_tools` 未跳过无终止语义的 `GET` SSE/NDJSON 订阅路由，误触会永久挂死或混入 `: ping` 心跳帧；
   - `server.mbt` 写死 `protocol_version = "2025-03-26"` 却输出 `2025-06-18` 引入的 `structuredContent`，且尚未从 `OperationSpec.responses` 导出 `outputSchema` 或做 `initialize` 版本协商。

## 决策

### 1. 子包分层：守护 `unmbt/ciallo-mcp` 根包纯净，新增 `packages/mcp/stdio` 子包

对齐 `packages/orm`（纯核 + 子包分层）范式，不在根仓库碎片化新增顶层模块，而是在 `packages/mcp` 内拆分子包：

| 包路径 | 目录 | 支持 Targets | 依赖边界 | 核心职责 |
| :--- | :--- | :--- | :--- | :--- |
| **`unmbt/ciallo-mcp`**（根包） | `packages/mcp/` | `-all+native+js+wasm` | 仅 `webstd` + `ciallo`（零 `stdio`/`signal` 依赖） | `McpTool` 导出、`McpFilter`、`McpTransport`、`McpServer` 协议核、`handle_jsonrpc`、`mount_http`（Cloudflare Workers / Edge / WASI 零包袱可用） |
| **`unmbt/ciallo-mcp/stdio`**（新增子包） | `packages/mcp/stdio/` | `-all+native+js+wasm`（`serve_io` 三目标全通；`serve_stdio` 真实标准流覆盖 `native` + `wasm`；`#cfg(target = "native")` 条件挂接 `@signal`） | `ciallo-mcp` + `core/async`（`io`/`stdio`/`aqueue`/`semaphore`，`native` 条件编译 `signal`） | 流抽象入口 **`serve_io(&@io.BinaryReader, &@io.BinaryWriter)`**（支持 `@io.memory_pipe()` 三目标确定性单测及 JS Node/Bun/Deno 自定义流适配）、进程入口 **`serve_stdio()`** 与可选 MCP 日志接收器 `McpLogSink` |

> **关键设计拍板（抽出 `serve_io` 的双赢收益）**：
> 1. 所有并发多路复用、粘包分片、OOM 防护、取消传播与停机排空测试均直接基于标准库 `@io.memory_pipe()` 在内存中完成，无需拉起子进程，且在 `native`/`js`/`wasm` 三目标全绿；
> 2. 鉴于标准库 `@stdio.stdin`/`@stdio.stdout` 在 `js` 目标为 polyfill 桩，Node.js / Bun / Deno 宿主只需为进程标准流实现 `@io.BinaryReader`/`@io.BinaryWriter` 即可直接接入 `serve_io`，而 `native` 与 `wasm`（WASI/`moonrun`）开箱即用 `serve_stdio()`。

### 2. Stdio 运行时三段式并发拓扑与有界帧编解码

`unmbt/ciallo-mcp/stdio` 采用 **「单读协程 + 有界 Worker 协程池 + 单写协程队列」** 拓扑（详见 [algorithms-and-mechanisms.md](../spec/algorithms-and-mechanisms.md#6-mcp-stdio-并发多路复用取消传播与-stdout-零污染机制)）：

1. **单读协程（Reader）与有界按行切帧**：
   - 不直接裸用 `@http.NdjsonDecoder`（单行非法 JSON 会 `raise StreamError` 中断整条流），也不裸调无长度上限的 `reader.read_until(b"\n")`（恶意超长无换行输入可致 OOM）；
   - 实现 `read_bounded_line(reader, max_message_bytes)`（利用 `reader.peek()` 扫描 `\n`，累计超 `max_message_bytes` 默认 `4 MiB` 时丢弃排空直至下一个 `\n` 并回发 `-32600 Invalid Request`），剥离末尾可选 `\r`（兼容 Windows CRLF），忽略空行；
   - 单行 `@json.parse` 失败仅回发 `-32700 Parse error`，绝不断连或丢弃同一 chunk 后续合法帧。
2. **有界 Worker 协程池与 `notifications/cancelled` 取消传播（防满并发堵死 Reader）**：
   - 使用 `@async.Semaphore(options.max_concurrency)`（默认 `16`）限制同时执行的业务请求数，避免突发批量 Tool Call 打满本地数据库连接池；
   - **关键不变量：`sem.acquire()` 必须下沉到 Worker 协程内部，严禁在 Reader 循环内阻塞等待信号量**。若在 Reader 内 `acquire()`，当 `max_concurrency` 个慢查询全部占满且新请求到达时，Reader 会挂起导致后续 `notifications/cancelled` 无法被读出而形成取消死锁。因此 Reader 仅对总排队数做快速失败准入检查（`in_flight.length() >= options.max_pending` 时立即向 `outbox` 回发 `-32000 Server overloaded` 而不阻塞读取），且 `ping` 等轻量控制请求不占用业务信号量；
   - 规范化请求键 `request_id_key(id : Json) -> String?`（区分 `String` 与 `Number`，拒绝 `Null`/`Object`/`Array`），Reader `spawn` Worker 后立即将 `@async.Task[Unit]` 登记于 `in_flight : Map[String, @async.Task[Unit]]`（`defer in_flight.remove(key)`），Worker 内部先 `sem.acquire()`（并在成功获取后 `defer sem.release()`），确保排队等待信号量的任务同样可被随时取消；
   - Reader 收到 `method == "notifications/cancelled"` 时提取 `params.requestId` 并立即调用 `task.cancel()`：利用 MoonBit `v1.0.0-rc1` 粘性取消语义直接穿透请求级 `TaskGroup`，触发 `ciallo-orm` / `ciallo-data` `Pool` 的 `Lease::mark_tainted()` 销毁脏连接，Worker 退出前执行 `defer` 释放资源且**绝不向 `outbox` 写入已取消请求的响应**。
3. **单写协程（Writer）与出站单行编码铁律**：
   - 所有出站帧（响应、错误帧、流式进度通知、MCP 日志通知）统一经 `@aqueue.Queue[Bytes]` 投递至独占 Writer 协程串行 `writer.write(frame)`，严格遵守 `@io.BinaryWriter` 单并发契约并杜绝大帧交错；
   - 使用 `Json::stringify()`（无 `indent` 紧凑单行，内嵌换行转义为 `\n`）+ `"\n"` 经 `@utf8.encode` 编码。
4. **双触发非屏蔽子协程优雅停机（对齐 `ciallo-native` 与 ADR-012）**：
   - 启动时执行 `ignore(server.app().freeze())` 与 `server.app().start_lifecycles()`；`native` 下且 `install_signal_handlers == true` 时注册 `@signal.set_global_cancellation_signals([SIGINT, SIGTERM])`（并行单测传 `false`）；
   - 收到 `stdin` EOF 或终止信号后跳出读循环，在 `defer @async.protect_from_cancel(...)` 中严格遵循 **ADR-012 非屏蔽子协程铁律**：先在独立非屏蔽子协程内按 `shutdown_timeout_ms` 排空在途请求与 `wait_until`，随后 `outbox.close()` 等待 Writer 刷完最后一帧，再在独立非屏蔽子协程内按 `shutdown_timeout_ms` 逆序执行 `server.app().stop_lifecycles()`。

### 3. `packages/kit-log`（`unmbt/ciallo-log`）：同步 `StderrSink` 与 `stdout` 零污染防线

- `LogSink::write(Self, String) -> Unit` 为同步接口，不可直接调用异步的 `@stdio.stderr.write`。
- 在 `packages/kit-log` 新增 **`pub struct StderrSink {}`**（`impl LogSink for StderrSink`）与便捷构造器 **`Logger::stderr(...)`**：
  - `stderr_native.mbt`（`native`）：通过轻量 C FFI 封装 `fwrite` + `fflush(stderr)`（零事件循环依赖，崩溃前可立即刷盘）；
  - `stderr_js.mbt`（`js`）：JS FFI 绑定 `(line) => console.error(line)`；
  - `stderr_wasm.mbt`（`wasm`）：对接 WASI `fd_write(2, ...)`（不可用时静默安全回退，绝不回落至 `stdout`）。
- 进阶能力：在 `unmbt/ciallo-mcp/stdio` 提供同步非阻塞 `McpLogSink`（实现 `@ciallo_log.LogSink`，通过 `outbox.try_put(...)` 投递 MCP `notifications/message` 帧），让结构化且已脱敏的 `ciallo-log` 日志直接呈现在 Claude Code / MCP Inspector 的 Logs 面板中。
- 在 `packages/kit-log/SKILL.md` 与 `packages/mcp/SKILL.md` 醒目标注红线：**MCP Stdio 模式下严禁使用默认 `ConsoleSink`，必须使用 `StderrSink` 或 `McpLogSink`**。

### 4. `packages/mcp`（`unmbt/ciallo-mcp`）协议核 4 处联动增强

以下增强位于 `packages/mcp` 根包，同时惠及 Streamable HTTP 与 Stdio 两种传输层：

1. **暴露 `McpServer::app` 与独立调用 `ExecutionContext` 排空**：
   - 新增 `pub fn McpServer::app(self : McpServer) -> @core.App` 供子包接管 `freeze()` / `start_lifecycles()` / `stop_lifecycles()`；
   - 在 `McpServer::handle_jsonrpc` 中，当调用方未注入自定义后台调度器（`!exec_ctx.has_scheduler()`）时，在 `tools/call` 返回前显式执行 `exec_ctx.drain_background()`，防止无宿主或单测环境下丢失 `AfterResponse` / `wait_until` 任务。
2. **传输标识 `McpTransport` 与本地凭证桥接**：
   - 在 `unmbt/ciallo-mcp` 新增 `#non_exhaustive pub(all) enum McpTransport { Stdio; StreamableHttp }` 与顶层键 `pub let mcp_transport_key : @runtime.ContextKey[McpTransport]`；`mount_http` 注入 `StreamableHttp`，`serve_io` 注入 `Stdio`；
   - `StdioServerOptions` 提供 `bearer_token_env : String?` 与 `base_headers : @http.Headers`，启动时从 `env.get_var(key)` 自动装配 `Authorization: Bearer <token>`（不覆盖显式已设头），令开启 `bearer_auth` / `ciallo-security` 的业务路由零修改复用。
3. **流式路由防挂死与进度通知桥接**：
   - `McpServer::from_app` 新增 `max_response_bytes~ : Int64 = 4L * 1024L * 1024L`（对齐 `Body::read_all_text(max_bytes? : Int64)`）；
   - `McpFilter` 新增 `include_streaming~ : Bool = false`，`export_mcp_tools` 检查 `OperationSpec.responses` 中的 `ResponseKind::Sse` / `ResponseKind::Ndjson`，默认跳过无终止语义的 `GET` 流式订阅路由；
   - `McpServer::handle_jsonrpc` 新增可选回调 `on_notification? : (Json) -> Unit`：当 `tools/call` 携带 `params._meta.progressToken` 且命中 `@http.Body::Stream`（SSE/NDJSON）响应时，复用 `@http.SseDecoder` / `@http.NdjsonDecoder` 边消费 chunk 边剥离 `: ping` 心跳并实时发送 `notifications/progress` 帧，同时严守 `max_response_bytes` 上限。
4. **协议版本协商、`outputSchema` 导出与 2026 规范前瞻兼容**：
   - 维护支持版本表 `["2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"]`，`initialize` 按客户端 `params.protocolVersion` 协商回显；
   - `McpTool` 新增 `output_schema : Json?`，在 `schema_export.mbt` 中从 `OperationSpec.responses` 提取主 `2xx` `ResponseKind::Json(schema)` 导出为 MCP 标准 `outputSchema` 字段（在支持该字段的协议版本中与 `structuredContent` 保持契约一致）；
   - 在 `handle_jsonrpc` 预留 `"server/discover"` 无状态能力发现分支，并对无法解析请求 `id` 的错误帧支持按协议策略处理，平滑衔接后续 MCP 规范演进。

## 后果

- **零破坏、高内聚**：`unmbt/ciallo-mcp` 根包保持三目标无 `stdio`/`signal` 纯净边界，不新增碎片化顶层模块，业务应用可用同一份 `build_app()` 通过 CLI 参数（如搭配 `unmbt/cac` 的 `--mcp-stdio`）实现 HTTP Server + 本地 MCP Stdio Server 双模单二进制交付；
- **可测试性与生产确定性**：7 项基于 `@io.memory_pipe()` 与多目标编译的验收门禁全部纳入 [roadmap-and-acceptance.md](../spec/roadmap-and-acceptance.md)，确保半包粘包、防 OOM、并发乱序单写、全链路取消传播、生命周期排空与 `stdout` 零污染均可自动化验证。
