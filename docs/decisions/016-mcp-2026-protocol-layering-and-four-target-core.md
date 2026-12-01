# ADR-016：MCP 2026-07-28 双纪元协议栈、四目标纯协议核分层与多端运行时加固

- **状态**：Accepted
- **日期**：2026-12-01
- **关联文档**：[ADR-002](002-core-async-and-multi-target-matrix.md)、[ADR-012](012-int32-nullable-cancel-safety-and-v01-slimming.md)、[ADR-014](014-mcp-stdio-server-and-stderr-logging.md)、[ADR-015](015-full-mcp-2025-protocol-primitives.md)

## 1. 背景与决策动机

在 [ADR-014](014-mcp-stdio-server-and-stderr-logging.md) 与 [ADR-015](015-full-mcp-2025-protocol-primitives.md) 落地后，为全面对齐官方 `@modelcontextprotocol/typescript-sdk` v2（`2026-07-28` 现代纪元 + `2025-11-25` 兼容纪元，覆盖 SEP-1865 `subscriptions/listen`、SEP-2106 非对象 `outputSchema`/`structuredContent`、SEP-2243 `Mcp-Method`/`Mcp-Name`/`Mcp-Param-*` 头体一致性校验、SEP-2322 `InputRequired` 多轮交互与 `RequestStateCodec` HMAC 完整性校验、SEP-2549 `CacheHint`、Origin/Host DNS Rebinding 防护）并解决审计检出的分层退化与多端暗坑，特立本 ADR 锁定四项正式架构决策：

1. **对齐全仓「4 目标纯核 + 3 目标引擎 + 对称传输子包」范式（ADR-002）**：`packages/mcp` 根包此前将纯协议 DTO、RFC 6570、Schema 导出、HMAC 校验、2026 协议校验与 1,300+ 行 Streamable HTTP 传输层混为一包，既导致根包被迫引入 `moonbitlang/core/async` / `aqueue`，也使 `wasm-gc` 后端完全无法复用近 5,000 行纯协议逻辑。
2. **契约演进红线（`#non_exhaustive`）**：按 `AGENTS.md` §2 与 ADR-014 §4.2，所有可演进公开 `enum` 与 `suberror`（含 `McpTransport`、`McpEra`、`McpProtocolError`、`InputRequest`、`HttpResponseMode`、`LegacyHttpMode`、`LegacyStdioMode`、`ServerEvent`、`RequestStateError` 等全部 17 项）必须显式标注 `#non_exhaustive`。
3. **跨运行时取消安全与有界队列背压**：
   - `ciallo-native` 的 `handle_connection` 必须将 `handle_single_request` 置于 `protect_from_cancel` 内的非屏蔽子协程运行并绑定 `shutdown_timeout_ms` 超时截断，彻底消除 `protect_from_cancel` 对 `request_timeout_ms` 与 SSE `: keepalive` 的屏蔽以及无限 SSE 流在 `SIGTERM` 下的死锁；
   - `ciallo-mcp/stdio` 必须通过 `io_group` 内 `defer @async.protect_from_cancel` + `writer_cond` 完成 `SIGINT`/`SIGTERM` 下的在途排空、关闭帧发射与 `outbox` 刷盘，且终态响应/关闭帧使用有界阻塞 `put` 绝不静默丢帧；
   - `ciallo-js` 通过 `js_wrap_cancellable_stream`（全运行时：Node.js / Bun / Cloudflare Workers）+ Node.js `close` 事件取消 + Bun `idleTimeout: 255` 彻底消除 SSE 断连泄漏与 10s 断流。
4. **多目标矩阵收口**：`unmbt/ciallo-mcp` 模块升级为 `supported_targets = "+native+js+wasm+wasm-gc"`；`unmbt/ciallo-mcp/stdio` 为 `wasm` 目标接入标准库原生 `core/async/signal`（移除 `signals_stub.mbt`）。

## 2. 四包分层架构

| 包名 | 路径 | 目标后端 | 核心职责与依赖边界 |
| :--- | :--- | :--- | :--- |
| **`unmbt/ciallo-mcp/protocol`** | `packages/mcp/protocol` | **`native` / `js` / `wasm` / `wasm-gc`（全 4 目标）** | 纯同步协议核：全部协议 DTO、`#non_exhaustive` 枚举/错误、`UriTemplate`（RFC 6570）、LLM Schema 导出（OpenAI/Anthropic/MCP + SEP-986）、HMAC-SHA256 `RequestStateCodec`（必填 `now_seconds~`）、SEP-1865 `SubscriptionFilter`、`validation_2026`（严格 `YYYY-MM-DD` 纪元判定、SEP-2243、SEP-2106、RFC 6454 `validate_origin_header`）。**零 `core/async`、零 `ciallo/core`、零 `ciallo/runtime`** |
| **`unmbt/ciallo-mcp`** | `packages/mcp` | `native` / `js` / `wasm` | 协议分发引擎：`McpServer`、`McpRequestContext`、`mcp_transport_key`、`McpDispatchResult`，并通过 `pub using @mcp_protocol { ... }` 零破坏重导出协议纯核。**生产代码零 `core/async` / `aqueue` / `stdio` / `signal` / `ciallo-log` 依赖** |
| **`unmbt/ciallo-mcp/http`** | `packages/mcp/http` | `native` / `js` / `wasm` | Streamable HTTP + SSE 传输子包（与 `stdio` 对称）：`mount_http(server, target_app, path~, options~)`、延迟提交响应头的并发实时 SSE 升级、SEP-1865 HTTP `subscriptions/listen`、有界队列终态帧必达、客户端断连取消、405 `Allow: POST` 与 `MAX_BATCH_SIZE=100` |
| **`unmbt/ciallo-mcp/stdio`** | `packages/mcp/stdio` | `native` / `js` / `wasm` | 进程/流式 Stdio 传输子包：`serve_io` / `serve_stdio` / `McpLogSink` / `StdioServerOptions`；`native` 与 `wasm` 共用 `core/async/stdio` + `core/async/signal`，`js` 桥接 `process.stdin`/`stdout`（支持 `AbortSignal` 与 `close`） |

## 3. 安全与协议红线加固要点

- **防 DoS 溢出**：`parse_cursor` 严格检测 `Int32` 溢出边界并在 `paginate_json_array` 防护负下标与求和溢出。
- **严格 Origin 与日期校验**：`validate_origin_header` 禁止非 HTTP(S) 协议落入 hostname 匹配、拒绝含路径/查询/锚点及纯空白 Origin；`is_modern_protocol_version` 先验证严格 `YYYY-MM-DD` 合法日期再比较版本。
- **双纪元硬隔离**：Legacy 纪元拒绝 `server/discover` / `subscriptions/listen`（`-32601`）并忽略伪造的 `inputResponses`/`requestState`；Modern 纪元拒绝非对象 `inputResponses` / 非字符串 `requestState` / 非对象 `params`（`-32602`），拦截 `-32042 UrlElicitationRequired` 转为 `-32603`（HTTP 500）。
- **SEP-2106 投影一致**：`CallToolResult::to_json_for_era(..., output_schema?)` 与 `wrap_output_schema_for_legacy` 共享 `is_non_object_json_schema_root` 判定（含 union/无 `type` Schema 与 Draft 2019-09 `$recursiveRef`）。
- **`from_app` 路由安全**：剥离外层 `/mcp` POST 传输头（`content-length`/`content-type`/`host`/`mcp-*`），并对通配符 `*param` 逐段百分号编码防止 `?`/`#` 注入。

## 4. 验证证据

- `unmbt/ciallo-mcp/protocol` 在 **`wasm-gc`**、`wasm`、`js`、`native` **全部 4 个目标**通过 `moon check --deny-warn` 与 `moon test`；
- `unmbt/ciallo-mcp`、`unmbt/ciallo-mcp/http`、`unmbt/ciallo-mcp/stdio`、`unmbt/ciallo-log` 在 `native` / `js` / `wasm` 三目标通过 `moon check --deny-warn` 与全量 `moon test`；
- `unmbt/ciallo-native`（`native`）通过真实 TCP 回环 SSE `: ping` 心跳与 `SIGTERM` 无限流停机不死锁测试；`unmbt/ciallo-js`（`js`）通过 `--deny-warn` 与全量测试。
