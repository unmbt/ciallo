# unmbt/ciallo Workspace 文档与规范

> 状态：**`v0.1`（Web 立威）+ `v0.2`（全栈数据闭环，含 PG/MySQL/SQLite/D1 驱动）+ `v0.3`（企业级微包、静态资产与流式压缩、MCP `2026-07-28`/`2025-11-25` 双纪元四包分层、WASI Preview 2 与 `App::ws`）+ `v0.4`（底座收敛与双轨三端 SSR：`ciallo-ssr`、`ciallo-ssr-rabbita`、`ciallo-ssr-qjs` + `ciallo-qjs-pack`）+ `v0.5`（Round 1–6 全栈体验与企业级能力闭环：官方 MySQL 驱动、有状态 Token 会话与 `AeadKeyRing`、`RedisLock` 与常驻 `CronRunner`、S3/Range 流式存储与双端流式代理、`js/` 伴生 pnpm 工作区与契约收口）+ `v0.6`（三轨 SSR V8 引擎 `ssr-v8` + 引擎无关 `ssr-wintertc`、`ciallo-static-cf` 拆分、`require_key_guard(local_only~)`、`CfKvStore`、MySQL `ciallo-migrate` CLI 与装饰器全选项转发）已全面落盘验收**（ADR-001 ~ ADR-029 全部锁定，35 个根工作区公开模块 + 1 个独立工作区公开模块 `packages/ssr-v8` = **36 个公开模块** + 8 个私有示例（6 个根工作区同源验证示例 + 2 个独立框架 SSR 示例 `fullstack-nuxt`/`fullstack-vinext`）+ `js/` 独立 pnpm 伴生包通过四目标 `--deny-warn`、`moon fmt --check`、全套 `ciallo-gen --check` / `ciallo-qjs-pack --check`、Node.js/Bun 双 JS 运行时、Wasmtime 冒烟、`moon bench` 基准与 `unmbt/moonset` 发版门禁）。
>
> 本目录是 **`ciallo` Workspace** 的规格、设计决策与交付契约，按清晰的三代里程碑 + 独立孵化轨道演进：
> - **`v0.1`（Web 立威闭环）**：`unmbt/webstd`（独立四目标纯核：`url` 含 IPv6/端口拆分、`http` 含结构化 `Cookie`/CRLF 防护/`FormData`/有界 `SseDecoder`/`NdjsonDecoder`、`crypto` 零分配 SHA-256/PBKDF2 Midstate/BLAKE2b/ChaCha20）、`unmbt/ciallo`（规范名 `Int32`/`UInt32`、预编译 `CompiledRoutePlan`、零拷贝 Radix 路由、`CompiledSchema`、`Nullable[T]`/`Base64Bytes`/`SchemaRef`/`Int64String`/`Page[T]`/`CursorPage[T]`/`FieldMask` 分页透传、Track 2 AST 直通脱敏、手写 RFC 9457 `ProblemDetails`、`*_typed`/`*_sse_typed`/`*_ndjson_typed`、`App::ws` 一等公民 WebSocket、三目标 `SystemClock` 与取消安全 SSE 心跳）、`unmbt/ciallo-native`（纯 `native` 单协程请求模型 + `idle_conns` 秒醒 + 非屏蔽子协程排空 + `trust_proxy` + `native_http_client` + WebSocket）、`unmbt/ciallo-js`（`FixedArray` FFI + CF Workers `fetch`/Queue/Cron + Node.js/Bun `serve()` 优雅排空 + `fetch_http_client` + 全端 WebSocket）、`unmbt/ciallo-gen`（基于 `moonbitlang/parser` AST 的 `schema`/`orm`/`wire` + `ciallo-eden` TS/MoonBit 强类型 SDK + `migrate` 六大子命令）与 `unmbt/ciallo-testing`（流式 `TestClient` + `sync_openapi` + ORM `with_rollback_tx`）；
> - **`v0.2`（全栈数据闭环）**：`unmbt/ciallo-data`（统一超时预算 `Pool` + `Lease::mark_tainted` + `min_idle` 保活 + `SingleFlight` + SQLCommenter）、`unmbt/ciallo-orm`（纯核 + $O(1)$ 列索引共享 `SqlRow` + 统一 AST `QueryHook` + 完整 `DbTx` + `UserQueries[E]`）、三大独立驱动包 **`unmbt/ciallo-driver-pg`**（纯 MoonBit PG Wire v3 + SCRAM-SHA-256 + 预编译缓存 + 取消传播 + JS 桥接） / **`unmbt/ciallo-driver-sqlite`**（Native `sqlite3.c` WAL C FFI + `node:sqlite`/`bun:sqlite`） / **`unmbt/ciallo-driver-d1`**（64 位安全绑定 + Buffered Batch 事务）、`unmbt/ciallo-migrate`（Schema Diff + 索引/外键 + SQLite 12 步重建表 + `rollback_migrations` + 防漂移）、纯独立 `unmbt/ciallo-redis`（RESP2/3 全帧 + 游标 `RespDecoder` + 独占连接 `RedisPubSub` + Native/Node/Bun TCP + Edge `UpstashHttpTransport`）+ `unmbt/ciallo-redis-plugin`；
> - **`v0.3`（企业级与 AI 生态）**：按需 Tree-shake 微包集群 `ciallo-kit`（`config`/`Secret[T]`、`problem`、`log` 含同步 `StderrSink`、`id` 含 CSPRNG 与全栈 Trait、`security` 含 CORS 门禁/默认真实时钟 JWT/零分配 Argon2id、`resilience` 含 `RedisRateLimiter` Lua/租户隔离幂等/半开熔断、`actuator` 含 `/metrics` 基数保护、`otel`、`queue` 含 `RedisJobQueue` 与 `OutboxQueue`、`static` 含 VFS/强 `ETag`/`.br` & `.gz` 预压缩、`compress` 含流式 `Gzip`/`Deflate` 与抗 BREACH 防护）、**`unmbt/ciallo-mcp`**（[ADR-014](decisions/014-mcp-stdio-server-and-stderr-logging.md) / [ADR-015](decisions/015-full-mcp-2025-protocol-primitives.md) / [ADR-016](decisions/016-mcp-2026-protocol-layering-and-four-target-core.md)：全 4 目标含 `wasm-gc` 纯核 `unmbt/ciallo-mcp/protocol` + 零异步根包分发引擎 + 对称传输子包 `http` & `stdio`，完整支持 MCP `2026-07-28` & `2025-11-25` 双纪元协议栈、连接级 `McpSessionState` 隔离与并发 Batch）与 **`unmbt/ciallo-wasi`**（`wasi:http@0.2.0` / `wasi:io/streams@0.2.0` 流式组件桥接）；
> - **`v0.5`（Round 1–3 企业级全栈与 MySQL 生态闭环，ADR-018 ~ ADR-025）**：管线组合演进与模块解耦（`AroundHook`/`App::mount`/流式 `MultipartReader`）、可写流式 `unmbt/ciallo-blob`（Local/R2/纯 MoonBit AWS SigV4 `S3BlobStore`/`BlobRegistry`/RFC 9110 `Range` 206/416）、`js/` 独立 pnpm 伴生包（`@unmbt/vite-plugin-ciallo`/`@unmbt/ciallo-testing`/`@unmbt/ciallo-cli` 多应用编排）、`ciallo-gen` Struct `rename_all` & Eden TS Tag 分组/`onError`/`shouldRetry`、官方 **`unmbt/ciallo-driver-mysql`** 与 MySQL 迁移/Outbox/企业 ORM Hooks、有状态 `TokenSessionBundle`/`SafeAuth`/`AeadKeyRing`/脱敏/过载与防重提交守卫/dotenv、`RedisLock` & `RedisKvStore`（兼容 Redis 3.0+）、6 段 `CronExpr` 与常驻 `CronRunner`、双端全链路流式 `HttpClient`（`HttpSendOptions`/`filter_hop_by_hop_headers`）、有界权重 LRU `WeightedCache` 与流式 `InflateStreamDecoder`；
> - **独立孵化轨道**：`unmbt/ciallo-mongo`（完整契约保留于 [data-suite-contracts.md](spec/data-suite-contracts.md)，不阻塞主线节奏）。

## 阅读顺序

1. [SDD 规约](sdd.md)：目标、追踪链路、需求 ID 规则、五步交付节奏与不可变原则。
2. [项目定位、生态辨析与需求规格矩阵](spec/requirements.md)：生态边界、Non-Goals、`REQ-*` 验收矩阵与状态追踪表。
3. [Workspace 拓扑与 AI-Native `declare` 接口契约](spec/architecture-and-contracts.md)：`moon.work` 多模块 DAG 分层、`.changeset/config.json`、`moon.mod` / `moon.pkg` 基线与 Web 核心 / `ciallo-gen` / `ciallo-testing` 全量强类型 `declare` 签名。
4. [官方数据套件契约与核心机制（ORM + Migrate + Redis + 孵化 MongoDB）](spec/data-suite-contracts.md)：零反射三轨 ORM（PG + SQLite/D1 优先）、`ciallo-migrate` Schema Diff 与防漂移、Virtual Package 驱动、协作式多路复用 Redis（含 Schema-Safe `RedisKey` + SingleFlight + `CapabilityBundle`）与独立孵化 MongoDB 契约。
5. [核心算法、生命周期管线与跨平台适配器机制](spec/algorithms-and-mechanisms.md)：Radix 路由算法、9 阶段生命周期、作用域隔离与去重、原生 `raise` Extractor、双轨零开销脱敏、RFC 9457、W3C `traceparent` + SQLCommenter、拓扑 `Lifecycle` 与请求级取消传播机制。
6. [分阶段 SDD 执行路线与验收门禁](spec/roadmap-and-acceptance.md)：`v0.1`（Phase 0～6）、`v0.2`（Phase 7～9）、`v0.3`（Phase 10）与孵化轨道串行推进计划、TDD 必测用例、`--deny-warn` + `moonset` 发布门禁与包级 `SKILL.md` 规范。
7. [Web 标准调研剖析与 MoonBit 版架构设计](references.md)：WinterTC（ECMA-429）演进、Hono / h3 / ElysiaJS + Spring Boot / GoFrame / Rust Tower / MCP 架构剖析以及 `ciallo` Workspace 全景总结。
8. [决策记录（ADR）](decisions/README.md)：关键架构选型（ADR-001 ~ ADR-029）。

## SDD 工作规则

- **先有契约，后有代码**：所有公共 API 变更与新增能力必须先进入 `docs/spec/` 的 `declare` 契约和需求矩阵，再进入实现。
- **Web 标准纯核独立跨四目标**：`unmbt/webstd` 以及 `unmbt/ciallo` 内的 `router`、`schema`、`openapi`、`unmbt/ciallo-mcp/protocol`（以及数据套件的纯协议/AST 包：`orm/{ast,dialect,schema}`、`driver-pg/proto`、`redis/resp`、`mongo/{bson,query}`）保持零 I/O、零异步纯函数，必须同时通过 `native`、`js`、`wasm`、`wasm-gc` 四目标编译与测试。
- **零第三方运行时依赖**：异步、HTTP 底层服务、TCP Socket 与 JS Promise 桥接统一采用标准库 `moonbitlang/core/async` 及其子包（对齐 `unmbt/moonset` [ADR-003](../../moonset/docs/decisions/003-core-async.md) 与 `unmbt/clack` [ADR-002](../../clack/docs/decisions/002-core-async-and-multi-target-web-demo.md)），不引入外部 `moonbitlang/async`。
- **数据套件解耦、底座共享、范式原生**：`unmbt/webstd` 与 `unmbt/ciallo` 永不反向依赖数据库驱动；ORM、Redis 与 MongoDB 共享 `unmbt/ciallo-data` 底座但各自保留 100% 原生数据模型 API（详见 [ADR-006](decisions/006-data-suite-orm-redis-mongodb.md)）。
- **Workspace 统一由 `moonset` 治理发版与 `.moonset/release-state.json` 生命周期约定**：所有根工作区版本升级、跨模块 `moon.mod` 依赖同步、Changelog 生成与拓扑发布统一通过 `unmbt/moonset` 执行（详见 [ADR-005](decisions/005-workspace-multi-module-and-moonset-release.md)），严禁手改版本号或绕过 `publish --dry-run`。`.moonset/release-state.json` 是由 `moonset version`（Release PR）自动生成并持久化的发布意图快照，合并到 `master` 后由 `.github/workflows/moonset-release.yml` 消费以执行幂等发布、Git Tag 与 GitHub Release（已打标版本会自动跳过，直到下一次 `moonset version` 覆写），开发者不得手工编辑或误删该文件。`.changeset/config.json` 采用 `"linked": []` 按包独立演进 semver；独立工作区公开包（如 `packages/ssr-v8` / `unmbt/ciallo-ssr-v8`）严禁写入根 `.changeset/*.md`，由 `scripts/sync-standalone-versions.mbtx` 同步依赖后独立发版。
- **严格门禁与回写证据**：提交或进入下一阶段前，必须通过 `moon fmt --check`、`moon info`、`moon check --deny-warn`（覆盖对应目标）与 `moon test`，并在 [需求矩阵](spec/requirements.md#2-功能与非功能需求规格矩阵) 回写状态与验证证据。

## 状态标记

| 标记 | 含义 |
| :--- | :--- |
| `Proposed` | 已提出，边界或签名尚待探针验证 |
| `Accepted` | 契约已冻结，可进入实现 |
| `Implemented` | 已实现并具备可复现的测试/命令验证证据 |
| `Deferred` | 明确延后至后续迭代（如 `v0.2`） |
| `Rejected` | 不纳入产品范围（Non-Goal） |

## 当前已实证基线

- **工具链**：`moon 0.1.20261126`、`moonc v1.0.0-rc1`（`moon fmt` 与 `.mbti` 规范名为 **`Int32` / `UInt32`**，状态码/端口/毫秒级超时统一写 `Int32`，字节大小/`Cookie.max_age`/真实时间戳写 `Int64`；注意 `Int64::to_json` 输出字符串映射 `Int64String`，可空值统一用 `Nullable[T]` 替代标准库 `[v]` 编码的 `T?`）；Workspace 根清单采用 `moon.work`（`members = [...]`，默认分支确认为 `master`）；`js/` 伴生工作区要求 Node `>=22.5.0`、pnpm `>=10.0.0`（兼容 `pnpm 10` / `^12`，lockfile `9.0`），内置根级 ESLint + Prettier（`pnpm --dir js lint` / `format:check`）。
- **发版治理**：采用 `unmbt/moonset`（`.changeset/config.json`，`schemaVersion: 1`，`baseBranch: "master"`，原生支持 `moon.work` + `moon.mod` DSL、拓扑排序发布与 `private = true` 模块隔离）。
- **标准库异步与网络能力（已核查 `lib/core/async` 与 `wasm` `moonrun` 探针）**：
  - `moonbitlang/core/async`（支持 `native`、`js`、`wasm`，不支持 `wasm-gc`）：协程调度、`sleep(Int)`、`Timer`、`with_timeout(_opt)(Int, ...)`、`with_task_group`、`Queue`、`Mutex`、`Semaphore`、无锁边缘触发 `@async.Cond`（须配同步 `while` 谓词循环）、`protect_from_cancel`。
  - `moonbitlang/core/async/http`：HTTP 类型与客户端覆盖 `native`、`js`、`wasm`；内置服务端 `Server`（`Server::Server`、`Server::accept(Self) -> ServerConnection`、`Server::run_forever`）支持 `native` 与 `wasm`；`send_response` 采用单值 `extra_headers` + 结构化 `cookies : Array[Cookie]`。
  - `moonbitlang/core/async/fs` + `core/env`（`native`、`wasm`）：已实机验证在 `--target wasm`（`moonrun`）下 `@fs.read_text`、`@fs.write_text`、`@fs.readdir(..., sort=true)` 与 `@env.args()` 原生可用，直接支撑 `ciallo-gen` 免安装运行。
  - `moonbitlang/core/async/socket`（`native`、`wasm`）：异步 TCP 客户端/服务端连接，支撑原生 HTTP 服务及数据套件直连协议（Redis RESP / MongoDB `OP_MSG` / SQL TCP）。
  - `moonbitlang/core/async/js_async`（仅 `js`）：`Promise::from_async`、`Promise::wait`、`run_promise`、`AbortController`、`AbortSignal`、`JsReadableStream`、`ReadableStream::from_js`。
  - `moonbitlang/core/async/io`（`native`、`js`、`wasm`）：`BinaryReader`、`BinaryWriter`、`memory_pipe`（支撑 `unmbt/ciallo-mcp/stdio` `serve_io` 三目标抽象流与内存确定性单测）。
  - `moonbitlang/core/async/stdio`（真实实现为 `native`、`wasm`；`js` / `wasm-gc` 为抛错 polyfill 桩）：`stdin`、`stdout`、`stderr`（支撑 `unmbt/ciallo-mcp/stdio` `serve_stdio`；JS Node/Bun/Deno 宿主通过自定义流适配接入 `serve_io`）。
  - `moonbitlang/core/async/signal`（仅 `native`）：`set_global_cancellation_signals`（`SIGINT` / `SIGTERM` / `SIGHUP` / `SIGBREAK`），配合手动 `Server::accept` + `protect_from_cancel` 实现优雅排空。
  - `moonbitlang/core/async/websocket`（`native`、`wasm`）：列为 `v0.3` 跨端 WebSocket 候选底座。
- **`ciallo` Workspace 多模块目标后端矩阵**：
  - `packages/webstd`（`unmbt/webstd`：`http`、`url`、`crypto`、同步 `SseDecoder`/`NdjsonDecoder`、根门面）：生产代码全四目标（`native`、`js`、`wasm`、`wasm-gc`）零 `core/async` 依赖；异步流测试通过 `moon.pkg` `#cfg(not(target="wasm-gc"))` 仅在三目标运行，独立版本线。
  - `packages/ciallo`（`unmbt/ciallo`）：纯核子包 `router`、`schema`（含 `CompiledSchema`/`Page`/`CursorPage`/`FieldMask`）、`openapi` 为全四目标；`runtime`（含 `SystemClock`/`WsPeer`）、`core`（含 `CompiledRoutePlan`/`App::ws`）与根门面为三目标（`-all+native+js+wasm`）。
  - `packages/adapter-native`（`unmbt/ciallo-native`）：`-all+native`（纯 `native` 高并发单协程服务器、`native_http_client`、`App::ws` 与 `SIGTERM` 优雅排空）。
  - `packages/adapter-js`（`unmbt/ciallo-js`）：`-all+js`（Cloudflare Workers `fetch`/Queue/Cron、Node.js/Bun `serve()`、`fetch_http_client` 与全端 `App::ws`）。
  - `packages/gen`（`unmbt/ciallo-gen`）：`-all+wasm+native`（Tier 2 CLI，基于 `moonbitlang/parser` AST，提供 `schema`、`eden --target ts|mbt`、`orm`、`wire`、`migrate diff|status|apply|down|verify|seed` 全子命令）。
  - `packages/testing`（`unmbt/ciallo-testing`）：`-all+native+js+wasm`（流式 `TestClient`、`sync_openapi`、Mock 套件与 ORM 用例级自动事务回滚 `with_rollback_tx`）。
  - `packages/{data-core,orm,migrate,driver-d1,driver-pg,driver-mysql,driver-sqlite,redis,redis-plugin}`（全栈数据闭环，共 9 个公开模块）：纯协议/AST 子包（含 `driver-pg/proto`、`driver-mysql/proto`、`orm/{ast,dialect,schema}`、`redis/resp`）四目标，协程客户端/连接池/分布式锁三目标；`driver-pg`、`driver-mysql`、`driver-sqlite`、`driver-d1` 覆盖原生 TCP/C FFI 与 Node/Bun/Cloudflare Edge 运行时；`packages/mongo`（`unmbt/ciallo-mongo`）归入独立孵化轨道。
  - `packages/{kit-*,mcp,adapter-wasi}`（`v0.3` 企业级微包集群、ADR-016 四包分层 MCP 与 `wasi:http@0.2.0`，共 13 个联动公开模块）：按需 Tree-shake 独立模块；其中 `kit-config`、`kit-id`、`kit-static/vfs`、`kit-compress/codec`、`mcp/protocol` 支持全四目标（含 `wasm-gc`）。
  - `examples/{shared-api,native-server,cf-worker}`：`private = true`（含 `shared-api/eden_client` 与 `shared-api/persistence` 端到端代码生成校验子包），按各自目标参与工作区测试与 CI 门禁。
