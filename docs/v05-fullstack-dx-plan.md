# unmbt/ciallo v0.5 全栈研发体验收敛与下游样板上收计划（Fullstack DX Plan）

> **基线版本**：基于 `v0.4.0` 已发版基线（`unmbt/ciallo@0.4.0`、`unmbt/ciallo-ssr@0.4.0`、`unmbt/ciallo-ssr-qjs@0.4.0`、`unmbt/ciallo-orm@0.3.0`、`unmbt/ciallo-js@0.3.1`、`unmbt/ciallo-driver-sqlite@0.2.1`、`unmbt/ciallo-driver-d1@0.2.1`、`unmbt/ciallo-gen@0.4.0` 等，以 `.moonset/release-state.json` 为准）  
> **问题来源**：`unmbt/flow-board`（Native + SQLite / Bun + Node + SQLite / Cloudflare Workers + D1 + R2 / React 19 + Vinext SSR）与 `examples/fullstack-vinext` 双端同源全栈实践中暴露出的大量重复下游胶水代码  
> **当前状态**：`Completed`（Wave 1、Wave 2 与 Wave 3 已全部完成并补齐 `ADR-019`、`ADR-020` 与 `docs/spec/` 契约）

---

## 0. 背景与上下游职责边界

### 0.1 痛点综述

随着 `unmbt/ciallo` 在 `v0.4` 补齐双轨三端 SSR（`ciallo-ssr` / `ciallo-ssr-rabbita` / `ciallo-ssr-qjs`）并与 `v0.2` 数据套件（`driver-sqlite` / `driver-d1` / `orm` / `migrate`）组合落地真实全栈应用（`flow-board`），下游业务仓库出现了四类与业务完全无关、但每个全栈项目都会重复复制粘贴的“框架适配层”代码：

1. **轨道 B（React/Vinext WinterTC SSR）编译与运行时胶水**：
   - `flow-board/frontend/vite.config.ts` 中的 `cialloWintertcShims()` + `cialloBundleSsrReact()`（约 180 行）与 `examples/fullstack-vinext/vite.config.ts` 一字不差；
   - `flow-board/cmd/worker-cf/patch-fetch.mjs` + `ssrAdapter`、`cmd/server-js/server.mjs` 与 `examples/fullstack-vinext/scripts/serve-bun.mjs` 都在重复用 `AsyncLocalStorage` 劫持 `globalThis.fetch` 以支持 `http://ciallo.internal` / 相对路径内调。
2. **双数据库运行时（Native SQLite 单例 vs CF D1 请求级 Env）适配样板**：
   - 业务仓不得不在 `packages/app/app.mbt` 手写 `OrmBundle` 的替代分支（有单例 `db` 挂 `bundle`，无则仅挂 `data_error_mapper` 并在 `on_before_handle` 解析 `ctx.get(db_key)` / 注入 `traceparent` / `route` / `actor_id`）；
   - 业务仓不得不自建 `D1GuardDriver`（222 行）才能在 `moon test` 阶段拦截 D1 的 100 参数上限、禁止事务内 `RETURNING`、禁止写后读等问题。
3. **三端平台基础设施重复实现**：
   - 对象存储 `BlobStore`（Native `@fs` / JS `node:fs/promises` / CF R2 / Memory）在 `cmd/*` 和 `packages/ports` 写了 4 份；
   - Cloudflare `JsEnv` 读取环境变量/绑定、`ASSETS` 静态资产路由、SQLite 自动创建父目录、`QjsSsrEngine` 手动 `register_lifecycle`、`/openapi.json` + `/docs` 挂载、SQL 迁移文件手工内联拷贝（`migrations.mbt`）均由下游承担。
4. **本地测试与前端集成胶水**：
   - `scripts/cf-runtime-harness.mjs`（`createD1Shim`、`createMemoryR2Bucket`、`createStaticAssetsShim`、`applyMigrationsToD1Shim`）与 `scripts/run-e2e.mjs` 中的 `CookieClient`（CookieJar + CSRF + `Sec-Fetch-Site`）和子进程探活完全通用；
   - `frontend/lib/http.ts`（CSRF 自动注入 + RFC 9457 `ProblemDetails` 解析）与 `frontend/lib/ssr-fetch.ts`（RSC 调 `http://ciallo.internal` 透传 `cookie`）也是所有 Vinext 全栈项目的标准运行时。

### 0.2 明确留在下游的部分（边界守卫 / Non-Goals）

为防止框架过度膨胀或污染领域层，以下部分**严禁上收**，必须留在下游业务仓库（如 `flow-board`）：

- 业务领域模型（`domain`）、业务 DTO（`contract`）、业务服务（`service`）、仓储 SQL 实现（`repo/*_repo.mbt`）、业务路由（`app/routes_*.mbt`）以及业务级端口（如 `AuthActor`、`RealtimeHub`）；
- `cmd/*` 中的应用级薄装配（如 `--port`/`--db`/`--blobs` CLI 参数解析、业务环境变量名 `FLOWBOARD_ENV`、`build_app` 组装与定时维护任务）；
- 面向具体项目的编译生成产物（`qjs_bundle.gen.{mbt,c}`、`assets.gen.mbt`、`migrations.gen.mbt`、`api.client.ts`）；
- 下游业务级 E2E 流程断言与业务数据迁移 SQL 本身。

---

## 1. 总体分批路线与任务矩阵

按**“先纯 MoonBit 零新增发版生态 → 再补新微包与生成命令 → 最后补 JS/TS 伴生生态”**的顺序分 3 个 Wave 推进：

| Wave | Task | 优先级 | 归属 `ciallo` 模块/目录 | 消除的下游样板 |
| :--- | :--- | :--- | :--- | :--- |
| **Wave 1** | `TASK-01` | **P0** | `packages/ssr`（`js_engine.mbt`） | `patch-fetch.mjs`、`ssrAdapter`、`serve-bun.mjs` 全局 `fetch` 补丁 |
| **Wave 1** | `TASK-02` | **P0** | `packages/orm/testing` | `packages/repo/d1_guard.mbt`（222 行） |
| **Wave 1** | `TASK-03` | **P1** | `packages/orm/plugin` | `app.mbt` 中 `db?` 双模判断与 `QueryContext` 重复注入逻辑 |
| **Wave 1** | `TASK-04` | **P1** | `packages/adapter-js`、`packages/driver-d1` | `cmd/worker-cf/d1_env.mbt` 手写 FFI、`worker.mjs` 手写 `env.ASSETS` 路由 |
| **Wave 1** | `TASK-05` | **P1** | `packages/ssr`、`packages/ssr-qjs` | `cmd/server-native/main.mbt` 手动 `built.register_lifecycle(engine)` |
| **Wave 1** | `TASK-06` | **P2** | `packages/driver-sqlite`、`packages/orm/query` | Native/JS 手动建父目录、`packages/repo/batch.mbt` 分片工具 |
| **Wave 2** | `TASK-07` | **P1** | 新增 `packages/kit-blob`（`unmbt/ciallo-blob`） | `fs_blob_store.mbt`、`js_fs_blob_store.mbt`、`r2_blob_store.mbt`、`MemoryBlobStore` |
| **Wave 2** | `TASK-08` | **P1** | `packages/gen`（`ciallo-gen`） | `packages/repo/migrations.mbt` 手抄 SQL 与漂移风险 |
| **Wave 2** | `TASK-09` | **P2** | `packages/ciallo` | `app.mbt` 手写 `/openapi.json` + `/docs` 路由样板 |
| **Wave 2** | `TASK-10` | **P2** | `packages/ssr-qjs/cmd/ciallo-qjs-pack` | `scripts/build-native.mjs` 中拆成两次调用打包与平台判断 |
| **Wave 3** | `TASK-11` | **P0** | 新增 `js/vite-plugin-ciallo`（`@unmbt/vite-plugin-ciallo`） | `vite.config.ts` 中约 180 行 WinterTC shim 与 SSR bundle 插件 |
| **Wave 3** | `TASK-12` | **P0/P2** | 新增 `js/ciallo-testing`（`@unmbt/ciallo-testing`）+ `packages/gen/eden_ts.mbt` | `cf-runtime-harness.mjs`、`CookieClient`、`frontend/lib/{http,ssr-fetch}.ts` |

### 全局执行与验收红线（每个 Task 必须满足）

1. 严格遵守 [AGENTS.md](../AGENTS.md) 中的 MoonBit v1.0.0-rc1+ 语法红线（`Int32`/`UInt32`/`T?` 规范拼写、`Type::Type(...)` 构造器、`pub(open) trait` 带 `fn`、`extern "js"` 边界仅用 `FixedArray[T]` / `Bytes`、禁止 Tier 2 反向污染 Tier 0/1）。
2. 每个 Task 的公共 API 变更须先同步到 `docs/spec/`，重大分层新增（如 `kit-blob`、`js/` 伴生包）须补对应 ADR。
3. 变更完成后在受影响模块全量通过：
   - `moon fmt --check`
   - `moon info`
   - `moon check --deny-warn`
   - `moon test`（覆盖模块声明的全部目标，JS 目标同时跑 Node.js 与 Bun）
4. 面向公开 MoonBit 模块的改动通过 `.changeset/*.md` 记录，**严禁手改版本号或 `.moonset/release-state.json`**。

---

## 2. Wave 1：纯 MoonBit 底座增强与双端无缝收敛

### - [x] `TASK-01` [P0] `JsNativeModuleEngine` 内置 `AsyncLocalStorage` 请求级 `globalThis.fetch` Loopback 自动代理

- **定位**：`packages/ssr/js_engine.mbt`
- **现状痛点**：
  - Native 侧 `packages/ssr-qjs/bootstrap.mbt` 已内置了全局 `fetch` 对 `http://ciallo.internal` 与相对路径 `/` 的拦截；
  - 但 JS 侧 `JsNativeModuleEngine::render` 仅将 `loopbackFetch` 传入 `env.fetch` / `env.CIALLO_LOOPBACK.fetch`，未通过 `AsyncLocalStorage` 代理 `globalThis.fetch`；
  - 导致 `examples/fullstack-vinext/scripts/serve-bun.mjs`、`flow-board/cmd/worker-cf/patch-fetch.mjs`、`flow-board/cmd/server-js/server.mjs` 全部不得不重复手写 `AsyncLocalStorage` 与全局 `fetch` monkey-patch 包装 `ssrAdapter`。
- **接口设计与改造步骤**：
  1. 在 `JsNativeModuleEngine` 增加开关配置（保持默认向后兼容）：
     ```moonbit
     pub fn JsNativeModuleEngine::from_esm_handler(
       handler : JsFetchHandler,
       patch_global_fetch~ : Bool = true,
     ) -> JsNativeModuleEngine
     ```
  2. 在 `packages/ssr/js_engine.mbt` 的 JS 胶水中增加幂等的运行时初始化（通过 `globalThis.__cialloLoopbackAls` 与 `globalThis.__cialloFetchPatched` 保护，避免多次热加载重复包裹）：
     - 若宿主支持 `node:async_hooks`（Node.js / Bun / 启用 `nodejs_compat` 的 Cloudflare Workers），懒加载 `AsyncLocalStorage` 并挂载 `globalThis.AsyncLocalStorage ??= AsyncLocalStorage`；
     - 包裹 `globalThis.fetch`：当且仅当当前异步上下文存在 `loopbackAls.getStore()`，且请求 URL 为 `http://ciallo.internal*`、`https://ciallo.internal*` 或相对路径（以 `/` 开头且非 `//`）时，路由至当前请求的 `loopbackFetch`；其他外网请求原样透传原始 `fetch`。
     - 若某些精简 Edge 环境未启用 `node:async_hooks` 且 `globalThis.AsyncLocalStorage` 不存在，静默退化为仅注入 `env.fetch` / `env.CIALLO_LOOPBACK.fetch`，不抛异常。
  3. 每次调用 `fn.call(handler, req, env, ctx)` 时，若启用 `patch_global_fetch` 且 `loopbackAls` 可用，执行 `loopbackAls.run(loopbackFetch, () => fn.call(handler, req, env, ctx))`。
- **验收标准**：
  - 在 `packages/ssr/js_engine_test.mbt` 补充并发测试：两个并发渲染请求各自触发 `globalThis.fetch("/api/whoami")` 时携带不同请求头/Cookie，相互零串号，且外网 URL 走原 `fetch`；
  - 移除 `examples/fullstack-vinext/scripts/serve-bun.mjs` 中的手写 `loopbackAls` 与 `globalThis.fetch` 补丁，直接传入 `vinextEntry`，全套 E2E 通过。

---

### - [x] `TASK-02` [P0] `unmbt/ciallo-orm/testing` 新增 `D1GuardDriver`（本地测试拦截 D1 约束）

- **定位**：`packages/orm/testing/d1_guard.mbt`（新建）、`packages/orm/testing/moon.pkg`
- **现状痛点**：
  - `SqliteDriver::open_memory()` 允许单句超 100 个参数、事务内 `RETURNING`、事务内写后读，导致 SQL 在本地 `moon test` 全绿、部署到 Cloudflare D1 后运行时炸裂；
  - `flow-board/packages/repo/d1_guard.mbt` 自行实现了 222 行的 `D1GuardDriver`，该能力完全与业务无关且零平台依赖。
- **接口设计与改造步骤**：
  1. 在 `packages/orm/testing`（纯跨三目标 `-all+native+js+wasm`，仅依赖 `orm/{driver,dialect,schema}` 与 `data/codec`）新增 `D1GuardDriver`：
     ```moonbit
     pub struct D1GuardDriver { ... }
     pub fn D1GuardDriver::D1GuardDriver(inner : &@orm_driver.SqlDriver) -> D1GuardDriver
     pub impl @orm_driver.SqlDriver for D1GuardDriver
     ```
  2. 在内部 `D1GuardTx`（`impl @orm_driver.SqlTx`）严格复刻 Cloudflare `D1Tx` 行为契约：
     - `max_bind_params() -> Int32` 固定返回 `100`；在 `query_rows`、`execute`、`tx.query_rows`、`tx.execute` 均校验 `params.length() <= 100`，超限抛出 `@codec.DataError::BackendError(code="D1_MAX_BIND_PARAMS_EXCEEDED", ...)`；
     - `is_buffered_batch() -> Bool` 固定返回 `true`；
     - 事务内 `tx.query_rows` 拒绝含 `RETURNING` 或非 `SELECT`/`WITH`/`EXPLAIN` 语句（抛出 `D1_WRITE_QUERY_IN_TX_UNSUPPORTED`），并拒绝已暂存写操作后的交互式读（`!staged.is_empty()` 时抛出 `D1_INTERACTIVE_TX_UNSUPPORTED`）；
     - 事务内 `tx.execute` 仅入队暂存并返回占位 `ExecResult::ExecResult(rows_affected=0L)`；支持 `savepoint` / `release_savepoint` / `rollback_to_savepoint` 基于暂存水位的回滚；
     - `commit()` 时使用 `real_tx = inner.begin_tx()` + `defer @async.protect_from_cancel(...)` 原子重放全部暂存语句并提交。
  3. 同步将 `is_d1_guard_read_only_sql` 复用到 `@driver_sqlite.is_read_only_sql`（避免简单 `has_prefix` 在前导注释或 CTE `INSERT/RETURNING` 上的误判）。
- **验收标准**：
  - 在 `packages/orm/testing` 补齐单测覆盖 5 类场景：① 101 个绑定参数被拦截；② 事务内 `INSERT ... RETURNING` 被拦截；③ 事务内先写后读被拦截；④ Savepoint 水位回滚丢弃中间写操作；⑤ 纯写多表批提交正常落库；
  - 通过 `native`、`js`、`wasm` 三目标 `moon test` 与 `--deny-warn`。

---

### - [x] `TASK-03` [P1] `OrmBundle` 支持单例 DB 与请求级 Env DB（Cloudflare D1）双模注入

- **定位**：`packages/orm/plugin/plugin.mbt`、`packages/orm/plugin/plugin_test.mbt`
- **现状痛点**：
  - 当前 `@orm_plugin.bundle(db)` 强制传入单例 `@query.Db`；
  - 在 Cloudflare Workers 中，`D1Database` 来自每次请求的 `JsEnv`，应用启动期没有单例 `Db`，迫使下游在 `app.mbt` 手写 `match db { Some(d) => use_bundle(@orm_plugin.bundle(d)) None => on_error(data_error_mapper) }` 并重新手写一遍 `on_before_handle` 来拼接 `traceparent` / `route` / `actor_id`。
- **接口设计与改造步骤**：
  1. 将 `bundle` 的 `db` 参数放宽为可选（并保持现有 `bundle(db, ...)` 调用点兼容，或显式区分 `db? : @query.Db`）：
     ```moonbit
     pub fn bundle(
       db? : @query.Db,
       name~ : String = "ciallo-orm",
       seed? : String,
       on_close? : async () -> Unit,
       actor_id_extractor? : (@core.Context) -> String?,
     ) -> &@core.CapabilityBundle
     ```
     > 注意：调整 `db` 为可选标签参数 `db?` 属于破坏性签名微调；若需 100% 保留原有位置参数 `bundle(db, ...)` 兼容，可保留 `bundle(db, ...)` 并在同包新增 `bundle_per_request(name?, seed?, actor_id_extractor?)`（或统一到 `OrmBundleOptions`），在实现阶段由 `docs/spec/` 最终定稿。
  2. `OrmBundle::install` 行为统一：
     - 始终全局注册 `data_error_mapper`；
     - 仅当存在单例 `db` 时调用 `app.provide(db_key, d)`、注册 `OrmHealthCheck` 与 `OrmLifecycle`；
     - `on_before_handle` 优先取 `ctx.get(db_key)`（请求级 Env 绑定，如 CF D1），其次回退 `ctx.get_state(db_key)` / 单例 `db`；统一注入 `traceparent`、`route` 与可选 `actor_id`（通过 `actor_id_extractor` 解析）到 `db.with_context(...)` 并写回 `ctx.set(db_key, req_db)`。
- **验收标准**：
  - 单测分别验证：① 传入单例 `db` 时注入 `db_key` + `/readyz` 探针 + `Lifecycle` + `actor_id` 透传；② 不传单例 `db`、仅通过请求 `EnvBuilder::bind(@orm_plugin.db_key, req_db)` 注入时，`ctx.require(@orm_plugin.db_key)` 能拿到带 `traceparent`/`route`/`actor_id` 的 `Db`，且未配置 `Env` 绑定时触发 `500` + `data_error_mapper` RFC 9457 映射。

---

### - [x] `TASK-04` [P1] `adapter-js` 补齐 `JsEnv` 绑定/变量读取与 `CfAssetsSource`，`driver-d1` 补齐 Env 构造辅助

- **定位**：`packages/adapter-js/`、`packages/driver-d1/`
- **现状痛点**：
  - `adapter-js` 的 `JsEnv` 为纯不透明 `#external pub type JsEnv`，未提供任何读字符串变量或取对象绑定的公开方法，下游 `cmd/worker-cf/d1_env.mbt` 必须手写一堆 `extern "js"`；
  - Cloudflare `[assets]` 的静态资源兜底需要在 `worker.mjs` 手写 `url.pathname.startsWith("/_next/") || ...` + `env.ASSETS.fetch(request)`，无法直接接入 `SsrBundle` 的 `assets : &@static.AssetSource`。
- **架构约束核查（模块 DAG）**：
  - `packages/driver-d1`（数据驱动）仅依赖 `ciallo-data` 与 `ciallo-orm`，**不应反向依赖 `packages/adapter-js`（Web 适配器）**，避免跨层循环依赖或将 `webstd`/`ciallo` 拉入数据驱动包；
  - `packages/adapter-js` 本身亦不应强制依赖 `driver-d1`（保持按需使用）。
  - **推荐解法**：
    - `adapter-js` 提供通用的 `JsEnv` 方法与 `JsBinding`（或 `JsFetcher`）：
      - `pub fn JsEnv::has(self : JsEnv, key : String) -> Bool`
      - `pub fn JsEnv::get_var(self : JsEnv, key : String) -> String?`（仅读取 `typeof env[key] === "string"`）
      - `pub fn JsEnv::copy_vars(self : JsEnv, builder : @runtime.EnvBuilder, keys : Array[String]) -> @runtime.EnvBuilder`
      - `#external pub type JsFetcher`（对应 CF Service Binding / `env.ASSETS`）+ `pub fn JsEnv::get_fetcher(self : JsEnv, key : String) -> JsFetcher?`
      - `pub struct CfAssetsSource { fetcher : JsFetcher }` 实现 `@static.AssetSource`（通过 `serve_asset` 代理调用 `fetcher.fetch(req)`；若返回 `404` 返回 `None` 交由 `SsrBundle` 继续走 SSR Fallback）。
    - `driver-d1` 侧提供独立于 `ciallo-js` 的原生绑定辅助：在 `driver-d1` 定义或接收任意外部 JS 对象提取，例如 `pub fn D1Driver::from_raw_env_binding(...)` 或通过 `adapter-js` 提供 `JsEnv::get_binding_raw[T](...)` 交由下游一行提取，彻底消灭手写 `extern "js"`。
- **验收标准**：
  - `packages/adapter-js`、`packages/driver-d1` 新增方法与 `CfAssetsSource` 均补齐单元测试（含 `404 -> None` 穿透到 SSR 的测试）；
  - `worker.mjs` 不再需要手写 `/_next/` / `/assets/` 分支拦截（或仅保留静态前缀加速注释说明）。

---

### - [x] `TASK-05` [P1] `SsrBundle` / `QjsSsrEngine` 支持引擎 `Lifecycle` 与 `HealthCheck` 自动注册

- **定位**：`packages/ssr/ssr.mbt`、`packages/ssr-qjs/ssr_qjs.mbt`
- **现状痛点**：
  - `QjsSsrEngine` 已实现 `Lifecycle`（预热池 `on_start` / 优雅排空 `on_stop`）与 `HealthCheck`，但 `SsrBundle::install` 只接管 `&SsrEngine`，导致每个 Native 入口（`flow-board/cmd/server-native/main.mbt:167`）都必须牢记手动调用 `built.register_lifecycle(engine)`，否则启动时 Worker 池未预热、退出时未释放。
- **接口设计与改造步骤**：
  1. 在 `packages/ssr/ssr.mbt` 扩展 `SsrBundle::SsrBundle` 可选参数：
     ```moonbit
     pub fn SsrBundle::SsrBundle(
       engine~ : &SsrEngine,
       assets? : &@static.AssetSource,
       kv? : &@runtime.KvStore,
       lifecycle? : &@runtime.Lifecycle,
       health_check? : &@runtime.HealthCheck,
       options~ : SsrOptions = SsrOptions::SsrOptions(),
     ) -> SsrBundle
     ```
     并在 `SsrBundle::install` 中自动注册传入的 `lifecycle` 与 `health_check`。
  2. 在 `packages/ssr-qjs` 提供便捷组装方法：
     ```moonbit
     pub fn QjsSsrEngine::ssr_bundle(
       self : QjsSsrEngine,
       assets? : &@static.AssetSource,
       kv? : &@runtime.KvStore,
       options~ : @ssr.SsrOptions = @ssr.SsrOptions::SsrOptions(),
     ) -> @ssr.SsrBundle
     ```
     内部同时将 `self as &@ssr.SsrEngine`、`self as &@runtime.Lifecycle`、`self as &@runtime.HealthCheck` 一次挂全。
- **验收标准**：
  - 验证通过 `app.use_bundle(engine.ssr_bundle(...))` 启动 `App` 时，`engine.on_start()`、`engine.on_stop()` 与 `/readyz` 健康探针均自动生效；
  - `examples/fullstack-ssr` 与 `examples/fullstack-vinext` 同步切用后无需再手动调用 `register_lifecycle`。

---

### - [x] `TASK-06` [P2] `driver-sqlite` 自动建父目录 + `orm/query` 通用参数分片辅助

- **定位**：`packages/driver-sqlite/{config.mbt,native_conn.mbt,js_conn.mbt}`、`packages/orm/query/batch_and_cursor.mbt`
- **现状痛点**：
  - Native 入口（`main.mbt`）与 JS 入口（`server.mbt`）每次打开文件型 SQLite（如 `./data/flowboard.db`）前，都要各自手写 `parent_dir` + `@fs.mkdir` 或 `node:fs/promises` `mkdir`；
  - `orm/query` 已内置 `insert_many` 的按 `max_bind_params()` 分片逻辑，但业务在写 `WHERE id IN (?, ?, ...)` 批量查询/更新时仍需在下游重复造 `chunk_ids` / `sql_placeholders`（如 `flow-board/packages/repo/batch.mbt`）。
- **接口设计与改造步骤**：
  1. `SqliteConfig` 新增 `create_parent_dirs~ : Bool = true` 字段：
     - 当 `!config.is_memory() && config.create_parent_dirs` 且非只读打开时，Native `native_conn.mbt` 自动调用 `@fs.mkdir(parent, permission=0o755, recursive=true, allow_existing=true)`，JS `js_conn.mbt` 自动调用 `fsp.mkdir(path.dirname(filePath), { recursive: true })`。
  2. `packages/orm/query/batch_and_cursor.mbt` 补充通用分片工具函数：
     - `pub fn[T] chunk_by_bind_limit(items : Array[T], max_bind_params~ : Int32, reserve~ : Int32 = 0) -> Array[Array[T]]`（自动扣除同语句其他绑定参数占用的 `reserve` 配额，下限兜底 `1`）；
     - `pub fn sql_placeholders(count : Int32, dialect~ : @dialect.DialectKind = @dialect.DialectKind::Sqlite, start_index~ : Int32 = 1) -> String`（同时兼容 SQLite/MySQL `?` 与 PostgreSQL `$1, $2, ...`）。
- **验收标准**：
  - `SqliteDriver::open` 传入深层不存在的子目录路径（如 `<tmp>/a/b/c/test.db`）时无需外部预先建目录即可成功建库（Native + Bun + Node 三环境通过）；
  - `chunk_by_bind_limit` 与 `sql_placeholders` 补齐边界单测（空数组、`reserve >= max_bind_params`、PG 起始偏移等）。

---

## 3. Wave 2：新微包与代码生成 / OpenAPI 体验补齐

### - [x] `TASK-07` [P1] 新增 Tier 2 微包 `packages/kit-blob`（`unmbt/ciallo-blob`）

- **定位**：新建 `packages/kit-blob/`（`moon.mod` 包名 `unmbt/ciallo-blob`，纳入 `moon.work` 与 `.changeset`，配齐 `README.mbt.md` 与 `SKILL.md`）
- **现状痛点**：
  - `ciallo` 已有 `KvStore` 与只读 `AssetSource`（`kit-static`），但缺乏可写对象/附件存储抽象；
  - `flow-board` 为支持附件上传下载，不得不自己写 4 份代码：`ports.mbt`（`BlobStore` Trait + `MemoryBlobStore`）、`cmd/server-native/fs_blob_store.mbt`（Native `@fs`）、`cmd/server-js/js_fs_blob_store.mbt`（JS `node:fs/promises`）、`cmd/worker-cf/r2_blob_store.mbt`（CF R2）。
- **接口设计与改造步骤**：
  1. **分层与目标**：作为 `ciallo-kit` 成员（Tier 2，独立按需引入，不进入 Tier 0/1 `ciallo` 根核）；支持 `-all+native+js+wasm`（其中 `R2BlobStore` 通过 `#cfg(target="js")` 或独立 `r2_js.mbt` 仅在 JS 目标编译，Native/JS `FsBlobStore` 通过条件文件/同名公共类型统一对外接口）。
  2. **核心契约**：
     - `#non_exhaustive #derive(Eq, @debug.Debug) pub(all) suberror BlobError { InvalidKey(String); TooLarge(Int64); UnsupportedMime(String); StorageFailure(String) }`
     - `pub(all) struct BlobObject { content_type : String; data : Bytes }`
     - `pub(open) trait BlobStore`（方法 `async fn put(Self, key~ : String, content_type~ : String, data~ : Bytes) -> Unit raise BlobError`、`async fn get(Self, key~ : String) -> BlobObject? raise BlobError`、`async fn delete(Self, key~ : String) -> Unit raise BlobError`）
     - `pub let blob_store_key : @runtime.ContextKey[&BlobStore]`
     - `pub fn validate_blob_key(key : String) -> Unit raise BlobError`（拒绝空键、`..`、`\`、`:`、前导 `/`、NUL 字节，并在文件系统实现上二次校验 `realpath`/前缀边界防止路径穿越）
     - 4 个开箱实现：
       - `MemoryBlobStore`（全目标，供单测/E2E）；
       - `FsBlobStore`（Native `@fs` + JS `node:fs/promises`，落盘文件 + `.ct` 元数据或 sidecar）；
       - `R2BlobStore`（JS 目标，`#external pub type JsR2Bucket` + `R2BlobStore::from_js_env`）；
       - `BlobBundle`（支持单例 `&BlobStore` 注入，同时与 `OrmBundle` 一样支持从请求级 `Env` 读取 `blob_store_key`）。
- **验收标准**：
  - 覆盖路径穿越拒绝（`../x`、`/abs`、`a\b`、`a:b`）、`put -> get -> delete` 往返一致、`Content-Type` 保留、`MemoryBlobStore` / `FsBlobStore`（Native + Bun + Node）全通过；
  - 通过 `moon fmt --check`、`moon check --deny-warn` 与 `moon test`。

---

### - [x] `TASK-08` [P1] `ciallo-gen` 新增 `migrate embed` 子命令（SQL 单一事实源生成）

- **定位**：`packages/gen/cmd/ciallo-gen/main.mbt`、`packages/gen/`
- **现状痛点**：
  - Cloudflare `wrangler d1 migrations apply` 要求目录下有实体 `.sql` 文件（`migrations/0001_init.sql` 等）；
  - Native 侧 `@migrate.apply_migrations(driver, migrations)` 希望将迁移 SQL 编进单二进制；
  - `flow-board` 目前靠人工把 `migrations/*.sql` 的内容手工复制到 `packages/repo/migrations.mbt`，极易出现两边 SQL 不一致的隐蔽漂移。
- **接口设计与改造步骤**：
  1. 在 `ciallo-gen migrate` 子命令下新增 `embed`：
     ```bash
     ciallo-gen migrate embed --dir migrations -o packages/repo/migrations.gen.mbt [--fn-name app_migrations] [--migrate-alias migrate] [--check]
     ```
  2. 解析策略同时兼容两种命名规范（按版本号排序）：
     - Wrangler 风格：`<version>_<name>.sql`（`up_sql` 取整文件内容，`down_sql = None`）；
     - 双文件风格：`<version>_<name>.up.sql` + 可选 `<version>_<name>.down.sql`（复用 `load_migrations_from_dir` 逻辑）。
  3. 生成确定的 MoonBit 源码（使用 `#|` 多行原始字符串字面量转义，保证 `moon fmt --check` 零差异），输出 `pub fn <fn_name>() -> Array[@<alias>.MigrationFile]`。
  4. 支持 `--check` 参数，接入 CI 门禁防漂移（SQL 文件改动而未重新生成时直接失败退出）。
- **验收标准**：
  - 在 `packages/gen` 新增单测与 CLI wbtest：覆盖 Wrangler 单 `.sql` 与 `.up.sql`/`.down.sql` 双格式、多行内容/引号转义、确定性排序与 `--check` 漂移报错；
  - 生成文件不经手改即可通过 `moon fmt --check` 与 `moon check --deny-warn`。

---

### - [x] `TASK-09` [P2] `packages/ciallo` 提供 `OpenApiDocsBundle`（一键挂载 `/openapi.json` 与 `/docs`）

- **定位**：`packages/ciallo/openapi/`、`packages/ciallo/exports.mbt`
- **现状痛点**：
  - 每个使用 OpenAPI + Scalar 的应用（包括 `flow-board/packages/app/app.mbt:256-293`、`examples/fullstack-vinext/app.mbt`）都要重复写 `app.openapi_document(info).to_json().stringify()`、构造 `scalar_html(...)`、注册两段 `hide_from_openapi=true` 的 GET 路由以及 `if expose_docs` 开关。
- **接口设计与改造步骤**：
  1. 新增 `OpenApiDocsOptions` 与 `OpenApiDocsBundle`（实现 `@core.CapabilityBundle`）：
     ```moonbit
     pub(all) struct OpenApiDocsOptions {
       info : @openapi.OpenApiInfo
       spec_path : String
       docs_path : String
       title : String?
       script_url : String?
       enabled : Bool
     }
     ```
  2. 在 `install(self, app)` 中：若 `!self.options.enabled` 直接返回；否则先记录配置，在请求期或构建期生成 OpenAPI JSON 与 Scalar HTML（注意处理挂载顺序：因 `app.openapi_document` 需汇总已注册路由，需明确文档约束 **`OpenApiDocsBundle` 须在所有 API 路由挂载之后、且在 `SsrBundle` fallback 之前调用 `use_bundle`**，或通过 `on_start` / 延迟首次请求缓存 `Once` 生成，彻底消除顺序陷阱！推荐采用**首次请求懒生成并缓存**，彻底无视挂在路由前还是路由后）。
- **验收标准**：
  - 单测验证：`enabled=true` 时 `GET /openapi.json` 与 `GET /docs` 返回 200 及正确 `Content-Type`，且两者自身不会出现在 `/openapi.json` 的 `paths` 中；`enabled=false` 时均不可访问。

---

### - [x] `TASK-10` [P2] `ciallo-qjs-pack` 支持单命令联合打包 `server + client` 资产

- **定位**：`packages/ssr-qjs/cmd/ciallo-qjs-pack/main.mbt`
- **现状痛点**：
  - 下游 `build-native.mjs` 与 `examples/fullstack-vinext/scripts/build-and-pack.mjs` 都必须连续调用两次 `ciallo-qjs-pack`（一次打 `dist/server`，一次 `--assets-only` 打 `dist/client`），还要自己写跨平台找 `.exe`/无后缀二进制的逻辑。
- **接口设计与改造步骤**：
  1. 在保留现有 `--dir` / `--assets-only` 向后兼容的前提下，新增联合模式参数：
     - `--server-dir <dir>`、`--client-dir <dir>`、`--out-dir <dir>`（默认产出 `<out-dir>/qjs_bundle.gen.mbt`、`<out-dir>/qjs_bundle.gen.c`、`<out-dir>/assets.gen.mbt`）、`--c-prefix <prefix>`、`--check`。
  2. `--check` 在联合模式下同步校验三份输出产物的幂等性（零漂移）。
- **验收标准**：
  - `main_wbtest.mbt` 验证联合模式一次生成 3 个文件且 `--check` 通过；旧模式参数保持 100% 兼容。

---

## 4. Wave 3：JS/TS 伴生生态包

> **架构治理提示**：`js/` 下的 npm 伴生包采用 **pnpm workspace**（`pnpm-workspace.yaml` + `pnpm-lock.yaml`），与 MoonBit 核心库严格物理隔离，不纳入 `moon.work` 与 `.moonset/release-state.json`，拥有独立的 `package.json`、版本线与基于 `pnpm` 的 CI 构建/测试/类型检查流水线（所有 workspace 安装、构建、类型检查与测试命令统一通过 `pnpm` 执行）。

### - [x] `TASK-11` [P0] 新增 `@unmbt/vite-plugin-ciallo`（收编 `vite.config.ts` 的 WinterTC 与 SSR Bundling 插件）

- **定位**：新建 `js/vite-plugin-ciallo/`（npm 包名 `@unmbt/vite-plugin-ciallo`）
- **现状痛点**：
  - `flow-board/frontend/vite.config.ts`（L8-188）与 `examples/fullstack-vinext/vite.config.ts`（L8-194）存在近 180 行完全复制的 `cialloWintertcShims()`（`node:fs` / `node:path` / `node:buffer` / `node:crypto` 虚拟模块）和 `cialloBundleSsrReact()`（强制 `ssr`/`rsc` 环境 `noExternal: true`、`rolldownOptions.platform = "neutral"`、`external: ["node:async_hooks"]`、`workerd`/`worker`/`edge-light` resolve conditions）。
  - 一旦后续 Vite 8 / Vinext / QuickJS-NG 升级需要调整 shim（例如补充 `node:stream` 或 `node:url` 边界），所有下游项目都得逐个手动同步改 `vite.config.ts`。
- **接口设计与改造步骤**：
  1. 创建独立 TypeScript/ESM npm 包 `js/vite-plugin-ciallo`，零重度运行时依赖，声明 peerDependency `vite >= 6`。
  2. 导出：
     - `cialloWintertcShims(options?)`
     - `cialloBundleSsrReact(options?)`（允许扩展额外 `external` 或 `conditions`）
     - `cialloVinext(options?)`：一键组合插件数组（包含以上两个插件，并可选整合 `vinext` 或提供 `apiProxyTarget` 开发期代理配置）。
  3. 优先迁移 `examples/fullstack-vinext/vite.config.ts` 验证可用性（通过 pnpm workspace 协议 `workspace:*` 本地联调，所有构建与校验命令统一通过 `pnpm` 执行，发布到 npm 后切正式版本号）。
- **验收标准**：
  - `examples/fullstack-vinext/vite.config.ts` 与 `flow-board/frontend/vite.config.ts` 均可精简至 15 行以内；
  - 构建出的 `dist/server/index.js` 在 QuickJS-NG（Native 单二进制）与 Bun / Cloudflare Workers 三端均通过 SSR 渲染验证。

---

### - [x] `TASK-12` [P0/P2] 新增 `@unmbt/ciallo-testing` JS 测试工具包 & 增强 `eden --target ts` 客户端运行时

- **定位**：新建 `js/ciallo-testing/`（npm 包名 `@unmbt/ciallo-testing`）；增强 `packages/gen/eden_ts.mbt`
- **现状痛点**：
  - `flow-board/scripts/cf-runtime-harness.mjs` 写了 130 行通用的 Cloudflare Workers 本地模拟器（`createD1Shim` 含 100 参数上限校验、`createMemoryR2Bucket`、`createStaticAssetsShim`、`applyMigrationsToD1Shim`）；`run-e2e.mjs` 写了 100 行通用的 `CookieClient`（CookieJar + 自动带 `x-csrf-token` 与 `sec-fetch-site: same-origin`）与子进程端口探活器；
  - `flow-board/frontend/lib/http.ts` 与 `ssr-fetch.ts` 手写了 CSRF Cookie 读取、RFC 9457 `ProblemDetails` 解析和 RSC `http://ciallo.internal` Cookie 透传。
- **接口设计与改造步骤**：
  1. **`@unmbt/ciallo-testing`（JS/TS npm 包）**：
     - 导出 CF 本地测试 Harness：`createD1Shim`（基于 Node.js 22.5+ 内置 `node:sqlite` `DatabaseSync`，可选兼容 `bun:sqlite`）、`createMemoryR2Bucket`、`createStaticAssetsShim`（基于 `node:fs` + 标准 Web `Response`，不依赖 `Bun.file`）、`applyMigrationsToD1Shim`，确保在 Node.js + `pnpm` 环境下零外部二进制依赖直接运行；
     - 导出 HTTP 测试客户端：`CookieClient`（支持可配置的 `csrfCookieNames`、`csrfEndpoint`、`csrfHeaderName`，内置 CookieJar 与同源防伪头注入）；
     - 导出进程编排器：`pickFreePort()`、`withSpawnedServer({ cmd, args, healthPath, timeoutMs }, fn)`（含 Windows 文件句柄延迟清理容错）。
  2. **`packages/gen/eden_ts.mbt` 增强**：
     - 保持纯生成契约无副作用的默认行为；新增可选运行时辅助（或命令行开关 `--with-runtime` / 生成 `ProblemDetails` 类型守卫、`createCialloClient` 中间件钩子，支持注入 `csrfCookieNames` 自动附带 `x-csrf-token`、统一解包 `ProblemDetails`、以及 `createSsrFetch({ baseUrl: "http://ciallo.internal/api/v1", getCookie })` 辅助）。
- **验收标准**：
  - `js/ciallo-testing` 通过 `pnpm --filter @unmbt/ciallo-testing test`（底层采用 `node --test` 或 `vitest`，统一由 `pnpm` 驱动）执行单元测试，覆盖 D1 shim 100 参数报错、batch 事务原子性、Memory R2 读写删与 `CookieClient` Set-Cookie/CSRF 生命周期；
  - `packages/gen` 增加 `eden_ts` 增强输出的快照单测并通过 `moon test`。

---

## 5. 工程治理、发版与验证门禁

1. **SDD 契约与 ADR 同步**：
   - Wave 1 修改既有公开包签名前，先更新 [docs/spec/architecture-and-contracts.md](spec/architecture-and-contracts.md) 与 [docs/spec/data-suite-contracts.md](spec/data-suite-contracts.md)；
   - 启动 Wave 2（`packages/kit-blob`）与 Wave 3（`js/` 伴生 npm 包目录治理）前，在 [docs/decisions/](decisions/README.md) 新增递增编号的 ADR（如 `ADR-019`）。
2. **新模块接入清单（适用于 `packages/kit-blob`）**：
   - 在 `packages/kit-blob` 补齐 `moon.mod`、`README.mbt.md`、`SKILL.md`、`.gitattributes` 遵循 LF；
   - 加入根目录 [moon.work](../moon.work) 的 `members`；
   - 按 `moonset add` 规范生成 `.changeset/*.md`，严禁手工编辑各 `moon.mod` 版本号或 `.moonset/release-state.json`。
3. **JS/TS 伴生包独立治理（pnpm workspace）**：
   - `js/` 目录独立采用 **pnpm workspace**（配置 `pnpm-workspace.yaml` 与 `pnpm-lock.yaml`），所有 JS/TS workspace 命令统一使用 `pnpm` 实现（如 `pnpm install --frozen-lockfile`、`pnpm -r build`、`pnpm -r test`、`pnpm -r typecheck`），并与 `moonset` 发版流程物理隔离，防止影响 `moonset doctor` 与 `moonset publish`。
4. **全量验证门禁**：
   - 每次 Wave 收口前，必须在 `unmbt/ciallo` 执行 `moon fmt --check`、`moon check --deny-warn`、`moon test`（Native + Node + Bun + Wasm）、`ciallo-gen --check` 及 `examples/fullstack-vinext` E2E 验证；其中 JS/TS workspace 与示例前端的构建、类型检查、测试及 E2E 触发命令统一通过 `pnpm` 执行（MoonBit 侧 `moon test --target js` 仍可保持 Node.js / Bun 双 JS 引擎运行时验证矩阵）。

---

## 6. 下游 `unmbt/flow-board` 预期减负验收清单

各 Wave 在 `unmbt/ciallo` 落地后，下游 `flow-board` 可对应删除或精简以下文件（作为最终集成验收标准）：

| 对应 Wave | 下游 `flow-board` 目标文件 | 预期变化 |
| :--- | :--- | :--- |
| Wave 1 | `cmd/worker-cf/patch-fetch.mjs` | **整文件删除** |
| Wave 1 | `cmd/worker-cf/worker.mjs`、`cmd/server-js/server.mjs` | 删除 `ssrAdapter` 与 `loopbackAls` 包装；`worker.mjs` 移除手写静态前缀路由 |
| Wave 1 | `packages/repo/d1_guard.mbt`（222 行） | **整文件删除**，测试直接切用 `@orm_testing.D1GuardDriver` |
| Wave 1 | `packages/app/app.mbt` | DB 双模判断与 `on_before_handle` 上下文注入精简约 40 行 |
| Wave 1 | `cmd/worker-cf/d1_env.mbt`、`cmd/server-native/main.mbt`、`cmd/server-js/server.mbt` | 删除手写 `JsEnv` FFI、手动 `register_lifecycle` 与手写 SQLite `mkdir` |
| Wave 1 | `packages/repo/batch.mbt` | **整文件删除**，改用 `@orm_query.chunk_by_bind_limit` + `sql_placeholders` |
| Wave 2 | `cmd/server-native/fs_blob_store.mbt`、`cmd/server-js/js_fs_blob_store.mbt`、`cmd/worker-cf/r2_blob_store.mbt` | **3 个文件全部删除**，改用 `@blob.FsBlobStore` / `@blob.R2BlobStore` |
| Wave 2 | `packages/ports/ports.mbt` | 移除 `BlobError` / `BlobObject` / `BlobStore` / `MemoryBlobStore`，仅保留业务域 `AuthActor` 与 `RealtimeHub` |
| Wave 2 | `packages/repo/migrations.mbt` | 替换为 `ciallo-gen migrate embed` 自动生成的 `migrations.gen.mbt` 并接入 `--check` |
| Wave 2 | `packages/app/app.mbt`、 `scripts/build-native.mjs` | `/openapi.json` + `/docs` 改为 `OpenApiDocsBundle`；`build-native.mjs` 单命令联合打包 |
| Wave 3 | `frontend/vite.config.ts` | 从 197 行精简至 ~12 行（直接调用 `cialloVinext()`） |
| Wave 3 | `scripts/cf-runtime-harness.mjs`、`scripts/run-e2e.mjs`、`frontend/lib/{http,ssr-fetch}.ts` | `cf-runtime-harness.mjs` **整文件删除**；`run-e2e.mjs` 仅保留业务流断言；前端通信层复用生成的标准运行时 |
