# 决策记录（ADR）

ADR 文件记录影响多个模块或开发阶段的关键架构决策。修改已接受（`Accepted`）决策时必须新建编号递增的 ADR 替代或补充，严禁直接覆写历史 ADR 的既有决策结论。

| 编号 | 决策主题 | 状态 |
| :--- | :--- | :--- |
| [ADR-001](001-neutral-http-core-and-runtime-adapters.md) | 中立 Web 标准 HTTP 核心与多运行时适配器策略（含 CF Workers 选型 `--target js`） | Accepted |
| [ADR-002](002-core-async-and-multi-target-matrix.md) | 对齐 `moonset` 采用标准库 `moonbitlang/core/async*` 与子包四/三目标矩阵 | Accepted |
| [ADR-003](003-staged-lifecycle-and-scoped-encapsulation.md) | 显式 9 阶段生命周期管线、默认局部作用域隔离与无关联类型抽象策略 | Accepted |
| [ADR-004](004-type-sound-errors-schema-ssot-and-serverless-context.md) | 全分支类型化错误契约、Schema 单一数据源脱敏与 Serverless 上下文一等公民 | Accepted |
| [ADR-005](005-workspace-multi-module-and-moonset-release.md) | 采用 `moon.work` 多模块 Workspace、独立 Web 标准包 `unmbt/webstd` 与 `moonset` 发版治理 | Accepted |
| [ADR-006](006-data-suite-orm-redis-mongodb.md) | 官方数据全家桶架构（零反射 ORM + Redis + MongoDB）——底座共享，范式原生 | Accepted |
| [ADR-007](007-unified-codegen-dual-track-normalization-and-extractors.md) | 统一 `pre-build` 代码生成（`ciallo-gen`：Schema-Struct SSOT + `ciallo-eden` RPC）、双轨零开销脱敏、原生 Extractor 与 SSE/Scalar | Accepted |
| [ADR-008](008-compile-time-di-lifecycle-bundles-and-enterprise-kit.md) | 编译期 DI、拓扑启停 `Lifecycle`、`CapabilityBundle`、取消传播、W3C OTel 与 `ciallo-kit` / `ciallo-mcp` 微包集群 | Accepted |
| [ADR-009](009-phased-release-cadence-v01-v03-and-incubation.md) | 发布节奏收敛：`v0.1` Web 立威、`v0.2` 全栈数据闭环、`v0.3` 企业级与 AI 生态，以及 MongoDB / MySQL 独立孵化轨道 | Accepted |
| [ADR-010](010-phase0-precheck-resolutions.md) | Phase 0 预检拍板：`ContextKey[T]`、`webstd` 异步测试分层、强类型路由契约、`moonx`/`dev_build`、优雅排空与 `Scope` 快照语义 | Accepted |
| [ADR-011](011-v1-rc1-alignment-and-contract-hardening.md) | MoonBit `v1.0.0-rc1` 深度对齐：一等公民 `Cookie`、Keep-Alive 空闲断连排空、`NoContent`/`ResponseKind`/`SchemaRef` 契约完备化与 `Int64`/`@async.Cond` 四大防线 | Accepted |
| [ADR-012](012-int32-nullable-cancel-safety-and-v01-slimming.md) | `Int32`/`UInt32` 规范名对齐、`Nullable[T]`/`Base64Bytes` 线格式收口、子协程取消安全防线、`AppBuildError`/只读 `Env` 与 `v0.1` 聚焦瘦身 | Accepted |
| [ADR-013](013-canonical-spelling-only-and-http-error-helpers.md) | 严格统一规范类型拼写（废除 `Int`/`UInt`/`Option[T]` 旧拼写双拼写兼容）与补齐 `HttpError` 11 个 `#callsite` 构造辅助函数 | Accepted |
| [ADR-014](014-mcp-stdio-server-and-stderr-logging.md) | 生产级 MCP Stdio Server 子包分层（`unmbt/ciallo-mcp/stdio`）、三段式并发取消传播与 `ciallo-log` `StderrSink` `stdout` 零污染防线 | Accepted |
| [ADR-015](015-full-mcp-2025-protocol-primitives.md) | 完整 MCP `2025-11-25` + `server/discover` 协议原语、纯独立 `McpServer` 与 Node.js / Bun `--target js` 全端 Stdio & HTTP 交付 | Accepted |
| [ADR-016](016-mcp-2026-protocol-layering-and-four-target-core.md) | MCP `2026-07-28` 双纪元协议栈、四目标纯协议核分层（`protocol` 含 `wasm-gc` + 根包引擎 + `http`/`stdio` 对称子包）与多端运行时加固 | Accepted |
| [ADR-017](017-dual-track-ssr-rabbita-and-quickjs.md) | 底座收敛（`App::fallback` / `Body::stream_with_cleanup` / `ErrorMapper` 元数据保留）与双轨三端 SSR 架构（`ciallo-ssr` + `ciallo-ssr-rabbita` + `ciallo-ssr-qjs`） | Accepted |
| [ADR-018](018-pipeline-composition-lockfree-context-and-module-decoupling.md) | 管线组合演进（延迟 `Global` 合并 / `AroundHook` / `App::mount`）、无锁 `ContextKey`、模块单向解耦、流式 Multipart、高阶 ORM/OpenAPI/Eden 与真实基础设施 CI 门禁 | Accepted |
| [ADR-019](019-kit-blob-and-v05-fullstack-dx-wave2.md) | `v0.5` Wave 2：Tier 2 可写对象存储微包 `unmbt/ciallo-blob`、`ciallo-gen migrate embed`、`OpenApiDocsBundle` 与 `ciallo-qjs-pack` 联合打包 | Accepted |
| [ADR-020](020-js-companion-workspace-and-v05-wave3.md) | `v0.5` Wave 3：`js/` 独立 pnpm Workspace 伴生生态包（`@unmbt/vite-plugin-ciallo`、`@unmbt/ciallo-testing`）与 `ciallo-gen eden --target ts --with-runtime` 增强 | Accepted |
| [ADR-021](021-cli-orchestration-and-npm-release.md) | `v0.5` Round 2：统一全栈任务编排 CLI（`@unmbt/ciallo-cli`）与 `js/` 伴生 npm 包自动化发版治理 | Accepted |
| [ADR-022](022-mysql-driver-and-dialect-completeness.md) | `v0.5` Round 3 Wave 2：官方 MySQL 驱动（`unmbt/ciallo-driver-mysql`）与方言/迁移/Outbox 生产闭环 | Accepted |
| [ADR-023](023-stateful-token-session-and-enterprise-guards.md) | `v0.5` Round 3 Wave 3：有状态 Token 会话、细粒度权限/二级安全守卫与企业安全原语（`AeadKeyRing` / 脱敏 / CORS 增强） | Accepted |
| [ADR-024](024-cron-runner-and-distributed-lock.md) | `v0.5` Round 3 Wave 4：分布式锁原语（`RedisLock` / `RedisKvStore`）与常驻 Cron 调度运行时（`CronRunner`） | Accepted |
| [ADR-025](025-streaming-blob-and-http-proxy-runtime.md) | `v0.5` Round 3 Wave 5：流式对象存储（S3 / Range / `BlobRegistry`）与双端流式 HTTP 代理运行时（`HttpClient` / `WeightedCache` / `InflateStreamDecoder`） | Accepted |
| [ADR-026](026-adapter-serve-options-and-trust-proxy.md) | `v0.5` Round 4 Wave 2：跨适配器 `TrustProxyOptions`、`serve` 签名收口、`App` 注册约定与跨端环境/文件读取 | Accepted |
| [ADR-027](027-distributed-lock-contract-and-kv-cas.md) | `v0.5` Round 4 Wave 4：统一 `DistributedLock` 契约、`KvStore` 原子 CAS/续期与 `CronRunner` 租约续期 | Accepted |
| [ADR-028](028-v05-round6-release-closeout.md) | `v0.5.0` Round 6 发版收口：状态查找统一、`AppBuildError`/Extractor 错误契约、可选 body Stage 3 校验、双端适配器选项对齐、路由命名与 `bearer_auth` 收口、`CfAssetsSource` 迁移至 `ciallo-static/cf` 与 `abort()` 清理 | Accepted |
| [ADR-029](029-v8-ssr-engine-and-wintertc-shared-layer.md) | Tier 2 Native V8 WinterTC SSR 引擎（`unmbt/ciallo-ssr-v8`）与引擎无关 WinterTC 公共层（`unmbt/ciallo-ssr-wintertc`） | Accepted |
