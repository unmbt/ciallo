# ADR-017：底座收敛与双轨三端 SSR 架构（Rabbita 纯原生轨 + QuickJS / Edge V8 现代前端轨）

- **状态**：Accepted
- **日期**：2026-12-05
- **关联文档**：[ADR-002](002-core-async-and-multi-target-matrix.md)、[ADR-003](003-staged-lifecycle-and-scoped-encapsulation.md)、[ADR-005](005-workspace-multi-module-and-moonset-release.md)、[ADR-008](008-compile-time-di-lifecycle-bundles-and-enterprise-kit.md)、[ADR-012](012-int32-nullable-cancel-safety-and-v01-slimming.md)、[ciallo_optimization_and_ssr_plan.md](../ciallo_optimization_and_ssr_plan.md)

## 1. 背景与决策动机

在 `v0.1` ~ `v0.3`（27 个公开模块 + 3 个私有示例）全面验收后，为使 `unmbt/ciallo` 具备全栈同构 SSR 交付能力——同时服务 **轨道 A（纯 MoonBit 声明式 UI 框架 [`moonbit-community/rabbita`](https://github.com/moonbit-community/rabbita)）** 与 **轨道 B（React/Next-Vinext、Vue/Nuxt 4、SvelteKit、SolidStart 等现代前端 WinterTC 产物）**——并覆盖 `native`、`js`、`wasm`（WASI P2）三端运行环境，架构审计暴露出 5 处必须先行收敛的底座隐患（`GAP-01` ~ `GAP-05`）：

1. **缺少一等公民 `App::fallback`（`GAP-01`）**：将页面渲染挂载在 Stage 1 `on_request` 会绕过路由匹配与 Stage 3/4 鉴权/Session/CSRF 钩子；而使用 `GET /*` 通配路由既会在对 `POST /api/users` 误发 `GET` 时吞掉 `405 Method Not Allowed`，又无法匹配根路径 `/`。
2. **流式响应生命周期提前释放（`GAP-02`）**：`App::fetch` 顶部的 `defer ctx.run_cleanups()` 在返回 `Body::Stream` 瞬间即触发，若 Streaming SSR（如 React `<Suspense>`）依赖 `ctx.on_cleanup` 归还独占 `QjsWorker` 租约，会导致流未读完即被回收重入。
3. **自定义错误页丢失前置响应元数据（`GAP-03`）**：Stage 7 此前仅在 `failed_err is None` 时调用 `ctx.apply_response_metadata(response)`，导致 `app.on_error` 渲染自定义 HTML 404/500 错误页时，前置阶段写入的 `X-Request-Id`、CSRF Cookie 与 Session 续期 Cookie 全部丢失。
4. **跨端静默行为差异与 WASI 排空风险（`GAP-04`）**：`FsAssetSource` 在 `--target wasm` 静默返回 `None`、`CompressOptions` 含 `ContentEncoding::Br` 但动态压缩仅执行 `Gzip`/`Deflate`，且 WASI 请求末尾同步排空 `wait_until` 时慢速 SWR 刷新会阻塞实例释放。
5. **工作区模块台账与 `supported_targets` 表达式漂移（`GAP-05`）**：文档仍写 25 个公开模块（实际已为 27 个，合入 SSR 后为 30 个），且 11 处清单仍沿用隐式叠加 `"+native+js+wasm+wasm-gc"`。

## 2. 核心架构决策

### 2.1 前置底座收敛（`PHASE-1`）

1. **一等公民 `App::fallback`**：
   - 在 `AppBuildError`（`#non_exhaustive`）新增 `DuplicateFallback(loc~ : SourceLoc?)`；
   - 在 `App` 新增 `#callsite(autofill(loc)) pub fn App::fallback(Self, allow_override~ : Bool = false, Handler, loc~ : SourceLoc) -> Self raise AppBuildError`；
   - `fallback` 复用 `RouteEntry` -> `CompiledRoutePlan` 预编译机制（快照当前词法钩子，并在 `use_plugin` 中按原顺序前置合并父级钩子、参与 `seen_plugins` 去重，但**绝不写入 `routes` 与 OpenAPI 文档**）；
   - 在 `App::fetch` 路由锚点中，**严格仅当 `router.match_route` 返回 `None` 且 `router.allowed_methods` 为空时**才调度 `compiled_fallback`（设置 `matched_pattern = Some("<fallback>")` 并完整执行 Stage 2..8）；若 `allowed_methods` 非空，仍严格返回 `204 OPTIONS` 或 `405 Method Not Allowed`。
2. **四目标零异步流式幂等清理原语**：
   - 在 `unmbt/webstd/http` 新增 `ByteStream::with_cleanup(Self, () -> Unit) -> Self` 与 `Body::stream_with_cleanup(ByteStream, () -> Unit) -> Body`（保持零 `core/async` 依赖、全 4 目标含 `wasm-gc` 编译）；
   - 内部以 `cleaned : Ref[Bool]` 保证单次幂等触发：无论 `next_chunk()` 返回 `None`（正常 `EOF`）、抛出异常或协程取消（经 `defer` 先执行清理再传播），还是适配器/管线调用 `cancel(reason)`（先调底层 `self.cancel(reason)` 再执行 `on_cleanup()`），均精确执行一次；触发后后续 `next_chunk()` 直接返回 `None` 且重复 `cancel()` 不再触碰底层流；管线在 `AfterHandle`/`MapResponse` 钩子抛错丢弃旧 `Body::Stream` 时亦同步调用 `cancel` 防止租约泄漏。
3. **自定义 `ErrorMapper` 恢复态元数据保留**：
   - `run_on_error` 返回 `(@http.Response, Bool)`（标记是否由用户 `ErrorMapper` 返回 `Some(resp)` 恢复）；进入 `run_on_error` 前清空错误前残留的 `ctx.status_override` 并快照前置 `header_ops`/`pending_cookies` 长度；
   - Stage 7 在 `recovered_by_mapper` 为 `true` 时按三层时间顺序优先级合并元数据（前置 `ctx` 默认头/Cookie ＜ `ErrorMapper` 显式返回的 `resp` 头/Cookie ＜ `ErrorMapper` 内部新写入的 `ctx` 状态/头/Cookie），既保留 `X-Request-Id` 与 Session `Cookie` 又绝不让陈旧的 `Cache-Control`/`Content-Type` 覆写错误页；`FieldMask` 稀疏裁剪与 `STAGE_RESP_SCHEMA` 脱敏仍严格仅在 `failed_err is None` 时执行。
4. **跨端契约显式化与清单规范化**：
   - 明确 `FsAssetSource`（Native/Node/Bun 宿主机目录；Wasm/Edge 生产用 `MemoryAssetSource`）与 `CompressOptions`（动态编码支持 `Gzip`/`Deflate`，`.br` 经 `ciallo-static` 构建期预压缩直出）文档契约；
   - 全仓所有 `supported_targets` 统一使用显式白名单 `"-all+..."`，同步校准模块台账。

### 2.2 三模块正交分层拓扑与目标后端隔离

绝不向 `unmbt/webstd` 或 `unmbt/ciallo` 核心渗入任何 UI 框架或 JS 引擎依赖，新增 3 个独立发布模块（全部加入 `.changeset/config.json` 企业微包联动组）：

| 模块 | 路径 | 分层与目标后端 | 核心职责与依赖边界 |
| :--- | :--- | :--- | :--- |
| **`unmbt/ciallo-ssr`** | `packages/ssr` | Tier 1（`-all+native+js+wasm`） | 跨三端 SSR 编排核：`SsrEngine` Trait、`SsrBundle`（Stage 1 静态短路 + `api_prefixes` RFC 9457 保护 + `App::fallback` 调度）、防串号 SWR（`KvStore` + `SingleFlight` + `wait_until` 有界超时刷新）、`http://ciallo.internal` 零网络内调与递归熔断、`DevProxyEngine` 及 `#cfg(target="js")` `JsNativeModuleEngine`。**零第三方依赖、零 QuickJS** |
| **`unmbt/ciallo-ssr-rabbita`** | `packages/ssr-rabbita` | Tier 2（`-all+native+js+wasm`） | 纯 MoonBit 原生 SSR 引擎：三端通用 `RabbitaPageEngine`（强类型异步 Loader + HTML-Safe `<`/`>`/`&`/`U+2028`/`U+2029` 转义 JSON 注水 + `WARREN_*` 热重载注入）与 `#cfg(not(target="js"))` `RabbitaAppEngine` Transcript 水合。**严禁引入 `rabbita/server` 或外部 `moonbitlang/async`** |
| **`unmbt/ciallo-ssr-qjs`** | `packages/ssr-qjs` | Tier 2（`-all+native`） | 基于 `unmbt/quickjs` 的现代前端 WinterTC 引擎：独占 `Pool[QjsWorker]` + 单租约 `AsyncLocalStorage`、`TaskGroup` 并发 `fetch` 微任务泵、`Body::stream_with_cleanup` + `@aqueue.Queue` 异步回收闭环、双层超时（500ms CPU `InterruptFlag` + 5000ms 墙钟）、`Value -> Context -> Runtime` 脏实例销毁顺序，以及同包锁定版本的 `cmd/ciallo-qjs-pack` 单二进制 `.rodata` 字节码与静态资产打包 CLI |

### 2.3 词法挂载顺序与安全红线

- **词法挂载铁律**：宿主 `App` 必须先注册全局横切 Bundle（`CompressBundle`、`OtelBundle`、`SessionBundle`、`CsrfBundle`），再挂载 API 子应用，**最后**挂载 `SsrBundle`（保证 `App::fallback` 快照完整前置钩子链）。
- **SWR 隐私防串号**：仅缓存 `GET`/`HEAD`；请求含 `Cookie`/`Authorization` 且未显式声明于 `cache_vary_headers`，或响应非 `200` / 含 `Set-Cookie` / `private` / `no-store` / `no-cache` 时，严禁读写共享 `KvStore`。
- **SWR 后台刷新有界超时**：投递至 `exec_ctx.wait_until` 的重验证任务强制包裹 `@async.with_timeout_opt(swr_revalidate_timeout_ms, ...)`，防止 WASI `drain_background()` 或 Serverless 结束阶段被慢速上游无限阻塞。

## 3. 验收与演进追踪

本 ADR 通过 [`docs/spec/requirements.md`](../spec/requirements.md) 中 `REQ-LIFE-06` 与 `REQ-SSR-01` ~ `REQ-SSR-07` 追踪落地，按 [`docs/ciallo_optimization_and_ssr_plan.md`](../ciallo_optimization_and_ssr_plan.md) `PHASE-1` ~ `PHASE-6` 串行验收交付。
