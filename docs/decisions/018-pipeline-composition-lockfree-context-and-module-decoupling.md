# ADR-018: 管线组合演进、无锁上下文键、模块解耦与生态完备化

- **状态**：Accepted
- **日期**：2026-12-06
- **关联决策**：补充并演进 [ADR-003](003-staged-lifecycle-and-scoped-encapsulation.md)、[ADR-005](005-workspace-multi-module-and-moonset-release.md)、[ADR-007](007-unified-codegen-dual-track-normalization-and-extractors.md)、[ADR-008](008-compile-time-di-lifecycle-bundles-and-enterprise-kit.md)、[ADR-010](010-phase0-precheck-resolutions.md) 与 [ADR-017](017-dual-track-ssr-rabbita-and-quickjs.md)

## 1. 背景与动因

经过全仓源码审计与前序安全/性能加固，框架仍存在若干结构性演进瓶颈与跨层耦合：

1. **9 阶段管线组合与注册顺序割裂**：`App::route` 在注册瞬间浅拷贝所有钩子，导致在路由之后挂载的 `Scope::Global` 钩子仅作用于 `404`/`405` 而不作用于已注册路由；缺少洋葱式 `AroundHook`（难以表达请求级事务/信号量/计时包裹）；`guard_group` 内注册 `on_request` 会击穿前缀影响兄弟路由；缺少前缀剥离的 `App::mount`。
2. **上下文键与环境派生开销**：`ContextKey[T]` 内置全局可变 `slot : Ref[T?]`，不仅每次写入需堆分配投影闭包，也在多线程调度下存在竞争隐患；`Env::with_binding` 按连接全量克隆 `Map`；`Context::get_state` 未打通 `env.bindings` 回退链。
3. **跨层依赖耦合与联动组爆炸半径**：`unmbt/ciallo-id` 因内联 `Schema`/`SqlValue` 实现反向拉取 Web + ORM；`unmbt/ciallo-testing` 仅因 11 行 `with_rollback_tx` 强绑 ORM 造成 Group 1 ↔ Group 2 双向夹心；`unmbt/ciallo-queue` 强绑 Redis + ORM；16 个正交包绑在单一 Group 3 联动组。
4. **核心功能与真实基础设施门禁缺口**：缺少零全量缓冲流式 `MultipartReader`、ORM `*_returning` 解码与 CTE/子查询/窗口函数/行锁/部分唯一索引 AST、内存双工 `TestClient::ws` 与单连接 `SAVEPOINT` 代理 `with_rollback_db`、OpenAPI 3.1 多认证/多媒体/`AllOf`/`OneOf`、强类型参数 `eden_mbt`，以及真实 PostgreSQL 17 / Redis 7 / Cloudflare `workerd` / `moon bench` 回归门禁；此外历史 ADR-010 曾预想 PG 驱动依赖外部 C 驱动，现已演进为纯 MoonBit PG Wire v3 实现，需正式更新记录。

## 2. 架构决策

### 2.1 延迟合并根级 `Global` 钩子、`AroundHook` 与 `App::mount`
- 为每个 `ScopedHook[H]` 分配单调递增 `Int64` 标识；路由与 `fallback` 仍保留词法注册位置快照，但在 `App::freeze()` 编译 `CompiledRoutePlan` 时，统一将根 `App` 上尚未附加的 `Scope::Global` 钩子按注册序补齐（不重复、不回溯 `Local`/`Scoped`）。
- 引入 `Next` 与 `AroundHook = async (Context, Next) -> @http.Response` 及 `App::on_around` / `RouteOptions.around`，仅在路由含 `around` 钩子时置位 `STAGE_AROUND`，无 `around` 路由零闭包开销。
- `App::guard_group` 若携带非根 `prefix`，自动将其内注册的 Stage 1 `on_request` 包装为段边界前缀守卫；无前缀 `guard_group` 注册 `on_request` 直接抛 `AppBuildError::InvalidGuardConfig`。
- 新增 `App::mount(prefix, child_app)`：按最长前缀优先匹配段边界 `/prefix` 与 `/prefix/*`，剥离前缀后委托 `child_app.fetch`，自动继承父级全局钩子、生命周期、健康检查与 OpenAPI 路径聚合。
- `App::ws` 默认标记 `hide_from_openapi=true`，校验多值 `Upgrade` token、拒绝 `HEAD`（`405`）、缺失宿主 `ws_upgrade_slot_key` 时返回 `501`，并将 `ctx.on_cleanup` 延迟至 `WsHandler` 退出后执行。

### 2.2 无锁 `ContextKey[T]`、O(1) `Env` 叠加层与三级 `get_state`
- 移除 `ContextKey[T]` 的全局可变 `slot : Ref[T?]`，改用单调 `Int64` 键身份 + 内部装箱 `ValueBox[T]`（经 `%identity` 擦除，零闭包分配、100% 不可变且跨多端无锁并发安全）。
- `Env::with_binding` 改为不可变链表叠加层（`BindingOverlay::Layer`），按连接派生耗时与内存均为 $O(1)$，不再全量克隆基础 `Map`。
- 统一 `Context::get`（`locals -> env.bindings`）与 `Context::get_state`（`locals -> app_providers -> env.bindings`），消除 `remote_addr_key` 硬编码特判。

### 2.3 Workspace 单向依赖解耦与联动组精细化
- **`unmbt/ciallo-id` 归位 Tier 0 零依赖纯核**：仅保留 stdlib JSON 实现；`Schema`/`FromParam` 移入 `unmbt/ciallo/schema/id_impl.mbt`，`ToSqlValue`/`FromSqlValue` 移入 `unmbt/ciallo-orm/schema/id_impl.mbt`（完全符合 MoonBit 孤儿规则，零破坏性变更）。
- **`unmbt/ciallo-testing` 纯化为 Tier 1**：移除 `ciallo-data`/`ciallo-orm` 依赖；将 `with_rollback_tx` 与新增的单连接 `SAVEPOINT` 代理 `with_rollback_db` 迁入 `unmbt/ciallo-orm/testing`。
- **`unmbt/ciallo-queue` 拆分为三模块**：`unmbt/ciallo-queue`（纯核心抽象 + 内存队列 + Cron + CF 桥接，仅依赖 `unmbt/ciallo`）、`unmbt/ciallo-queue-redis`（`RedisJobQueue`）与 `unmbt/ciallo-queue-outbox`（`OutboxQueue`）。
- **`.changeset/config.json` 联动组重构**：消除 Group 1 ↔ Group 2 环（`ciallo-gen` 独立发版，`ciallo-testing` 留在 Tier 1 Web 组），将原 Group 3 拆分为 `kit` 微包组与 `ssr` 套件组，`webstd`/`ciallo-id`/`ciallo-gen`/`ciallo-mcp`/`ciallo-wasi` 保持独立发版，形成严格单向 DAG。

### 2.4 流式 Multipart、ORM 高阶能力、OpenAPI 3.1/Eden、纯血 PG 驱动与真实 CI 矩阵
- `unmbt/webstd/http` 新增零全量缓冲流式 `MultipartReader` / `MultipartPart` / `MultipartLimits` 与 `sanitize_filename`，配套 `Context::multipart_reader` 与引号感知 boundary 解析。
- `unmbt/ciallo-orm` 新增 `Db`/`DbTx` 的 `insert_returning`/`update_returning`/`delete_returning` 解码 API，AST 与方言补齐 `CteClause`（`WITH`/`WITH RECURSIVE`）、`Exists`/`InSubquery`/`ScalarSubquery`、`Window` 窗口函数、`LockMode`（`FOR UPDATE SKIP LOCKED` 等）、`OnConflict.target_where` 部分唯一索引及引号感知 `Expr::Raw`（`??` 转义）。
- `unmbt/ciallo-testing` 新增内存双工 `TestClient::ws`、RFC 6265 Cookie Jar（`Path`/`Domain`/`Secure`/空值合规）与 ESM 异步 `node:fs/promises`。
- `unmbt/ciallo/schema` 与 `openapi` 补齐 `AllOf`/`OneOf`/`AnyOf`、`SecurityScheme`（Bearer/ApiKey/Cookie/OAuth2/OIDC）、`RequestBodySpec`（JSON/Multipart/FormUrlEncoded/Raw/Multi）与 `hide_from_openapi`；`eden_mbt` 保留路径/查询参数强类型（`Int32`/`Double`/`Bool`/`Array[T]`），`eden_ts` 支持 `allOf` 交叉类型与 `FormData`/`URLSearchParams`。
- **更新 ADR-010 驱动记录**：`unmbt/ciallo-driver-pg` 已在 Native/Wasm 端实现零外部 C 依赖的纯 MoonBit PostgreSQL Wire Protocol v3（含 SCRAM-SHA-256、TLS 与 PgBouncer 兼容模式）并在 JS 端桥接 `pg`。
- **真实基础设施 CI 与参考示范**：`.github/workflows/ci.yml` 接入 `postgres:17`、`redis:7`、Cloudflare `workerd`（Miniflare）、Wasmtime 与 `scripts/bench-gate.mbtx` 性能回归门禁（覆盖 `driver-sqlite`）；重构 `examples/fullstack-nuxt` 与 `examples/fullstack-vinext` 为 `#ciallo.schema` + `*_typed` 强契约，并新增旗舰参考示例 `examples/enterprise-fullstack`。

## 3. 后果与验证
- 所有 32 个公开模块与 6 个私有工作区示例遵循严格单向依赖 DAG，无任何跨组环。
- 经全仓四目标 `moon check --deny-warn`、`moon test`、`moon fmt --check`、`moon info`、`ciallo-gen --check`、`scripts/lint-workflows.mbtx`、`scripts/bench-gate.mbtx` 与多路子智能体独立审查验证。
