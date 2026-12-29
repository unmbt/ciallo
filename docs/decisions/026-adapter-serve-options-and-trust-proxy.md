# ADR-026: 跨适配器 `TrustProxyOptions`、`serve` 签名收口与 `App` 注册约定

- **状态**：Accepted
- **日期**：2026-12-18
- **关联规划**：[`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)（`v0.5` Round 4 Wave 2：`TASK-05`、`TASK-06`、`TASK-07`、`TASK-08`）

## 1. 背景

在下游 `ciallo-admin` 与多端示例（Native / Node.js / Bun / Cloudflare Workers）的实证落地中，适配器与核心路由契约暴露出以下重复与不一致：

1. **代理信任配置五元组多处重复**：`trust_proxy`、`proxy_header_strategy`、`trusted_proxy_cidrs`、`trusted_proxy_hops`、`real_ip_header` 在 `NativeServerOptions`、`JsServeOptions`、`@ciallo_js.serve`、`to_fetch_handler`、`to_fetch_handler_with_ws` 五处平铺声明，且 `ProxyHeaderStrategy` 在 `adapter-native` 与 `adapter-js` 各自复制了一份定义；
2. **`serve` 入口风格分裂**：`@ciallo_native.serve(app, options~, env~, on_listen?)` 已收敛为 `options~` 结构化入口，而 `@ciallo_js.serve` 同时平铺了 `host~`、`port~`、`trust_proxy~` 等 9 个字段与 `options?`，增加了调用歧义与维护成本；
3. **`App` 链式与命令式混用产生 `ignore(...)` 噪音**：`App` 路由/钩子注册方法原地修改并返回 `Self` 以便链式书写，但调用方在嵌入 `mount_*_routes(app)` 切片函数或条件分支时不得不打断链式调用或包裹大量 `ignore(...)`；
4. **跨目标进程环境与 `.env` 读取缺少对称辅助**：每个 Node.js/Bun 入口需手写 30+ 行 `extern "js"` 读取 `process.env` 与 `.env`，而 `kit-config` 纯核必须保持四目标零 I/O。

## 2. 决策

### 2.1 在 `ciallo/core` 共享 `ProxyHeaderStrategy` 与 `TrustProxyOptions`

- 在 `packages/ciallo/core/proxy.mbt` 定义唯一的 `ProxyHeaderStrategy`（`#non_exhaustive`，含 `XForwardedOnly` / `ForwardedOnly` / `ForwardedThenXForwarded`）与 `TrustProxyOptions`：
  - `enabled : Bool`（默认 `false`）
  - `strategy : ProxyHeaderStrategy`（默认 `XForwardedOnly`）
  - `trusted_cidrs : Array[String]`（默认 `[]`）
  - `trusted_hops : Int32`（默认 `1`）
  - `real_ip_header : String?`（默认 `None`）
- 由 `unmbt/ciallo` 根包门面、`unmbt/ciallo-native` 与 `unmbt/ciallo-js` 通过 `pub using` 统一重导出，删除 `adapter-native/proxy_ip.mbt` 与 `adapter-js/proxy_ip.mbt` 中的重复枚举定义。

### 2.2 收口 `NativeServerOptions`、`JsServeOptions`、`serve` 与 `to_fetch_handler*`

鉴于 `v0.5.0` 尚未发布，直接移除冗余平铺参数，不保留废弃双轨（对齐 ADR-013）：

- `NativeServerOptions` 与 `JsServeOptions` 将 5 个 `trust_proxy*` 字段收敛为 `proxy : TrustProxyOptions`（构造器默认 `TrustProxyOptions::TrustProxyOptions()`）；
- `v0.5` Round 5 进一步补齐 `JsServeOptions` 跨端对齐字段：`public_origin : String?`、`idle_timeout_seconds : Int32`（默认 `255`，映射 Bun `idleTimeout`）与 `max_ws_message_bytes : Int64`（默认 `16 MiB`，对齐 Native），并由 `JsHttpServer` 持久化启动时的 `shutdown_timeout_ms` 供 `srv.close()` 默认沿用；
- `install_signal_handlers` 默认值保留有意平台差异：`NativeServerOptions` 默认 `true`（阻塞式主进程 `serve()` 依赖信号取消退出），`JsServeOptions` 默认 `false`（非阻塞式 `serve()` 返回 `JsHttpServer` 句柄，由宿主控制 `.close()` 或按需传 `install_signal_handlers=true`，避免在单测/嵌入式宿主中污染全局 `process` 信号监听）；
- `@ciallo_js.serve` 收口为：
  ```moonbit
  pub async fn serve(
    app : @core.App,
    options~ : JsServeOptions = JsServeOptions::JsServeOptions(),
    env_mapper? : (JsEnv) -> @runtime.Env,
    on_listen? : (Int32) -> Unit,
  ) -> JsHttpServer
  ```
  与 `@ciallo_native.serve(app, options~, env~, on_listen?) -> Unit` 保持一致的参数组织。两者返回值有意保留平台差异：Native 适配器阻塞至取消/信号排空返回 `Unit`；JS 适配器返回 `JsHttpServer` 句柄以支持宿主主动 `.port()` 查询与 `.close()` 停机（配合 `install_signal_handlers=true` 自动接管 `SIGINT`/`SIGTERM`）。
- `@ciallo_js.to_fetch_handler` 与 `to_fetch_handler_with_ws` 将 5 个代理平铺参数收敛为 `proxy~ : TrustProxyOptions = TrustProxyOptions::TrustProxyOptions()`，并支持可选 `public_origin? : String`。

### 2.3 `App` 注册约定与 `App::configure`

- 保留 `App` 原地修改并返回 `Self` 的既有契约（不破坏全库与下游链式写法）；
- 新增 `App::configure(self : App, f : (App) -> Unit raise AppBuildError) -> App raise AppBuildError`，在链式构造中安全嵌入命令式切片注册（如 `app.configure(a => mount_rbac(a))`）或条件分支；
- **推荐风格**：
  - 小型聚合或单个切片内优先使用连续链式 `app.get(...).post_typed(...)`（结尾仅在返回 `Unit` 的函数体中无需再逐行 `ignore`）；
  - 跨切片装配或含 `if`/循环的注册使用 `app.configure(...)` 或 `app.guard_group(...)`。

### 2.4 跨目标环境与可选文本文件读取归属双端适配器

- 保持 `unmbt/ciallo-config` 纯核四目标零 I/O，不在 `kit-config` 引入文件系统或 `process.env` 依赖；
- 在 `unmbt/ciallo-native`（`env_io.mbt`）与 `unmbt/ciallo-js`（`env_io.mbt`）提供完全对称的公开函数：
  - `read_process_env() -> Map[String, String]`（Native 走 `moonbitlang/core/env`；JS 兼容 Node.js / Bun `process.env` 与 Deno `Deno.env.toObject()`，Edge/Workers 安全返回空 `Map`）；
  - `async read_optional_text_file(path : StringView) -> String? raise @runtime.RuntimeError`（文件不存在返回 `None`；JS 侧通过动态 `import("node:fs/promises")` 读取，避免污染 Cloudflare Workers 静态打包，无 FS 运行时抛 `RuntimeError::Unavailable`，其他 I/O 错误抛 `RuntimeError::IoFailure`）。

## 3. 影响与迁移

- `v0.5.0` 发布前破坏性收口：
  - `NativeServerOptions(trust_proxy=..., ...)` → `NativeServerOptions(proxy=TrustProxyOptions(enabled=..., ...))`；
  - `@ciallo_js.serve(app, host=..., port=..., ...)` → `@ciallo_js.serve(app, options=JsServeOptions(host=..., port=..., proxy=...))`；
  - `to_fetch_handler(app, trust_proxy=...)` → `to_fetch_handler(app, proxy=TrustProxyOptions(enabled=...))`。
- 下游 `ciallo-admin` 仅需同步更新 `apps/admin-server/cmd/{native,node}/main.mbt` 与 `apps/job-server/cmd/node/main.mbt` 共 3 处调用点。
