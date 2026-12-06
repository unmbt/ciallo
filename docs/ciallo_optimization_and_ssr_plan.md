# unmbt/ciallo 底座收敛与双轨三端 SSR 工程实施计划（AI Agent Execution Plan）

> **文档类型**：SDD 实施计划与 AI 编码智能体执行规约（AI-Readable Specification & Task Checklist）  
> **目标里程碑**：`v0.4` 全栈同构闭环（Phase 11：前置底座收敛 + 双轨三端 SSR）  
> **状态**：`Accepted`（已落盘 [ADR-017](./decisions/017-dual-track-ssr-rabbita-and-quickjs.md)）  
> **基线规模**：27 个公开模块 + 3 个私有示例（新增后为 **30 个公开模块 + 5 个私有示例**）  
> **工具链红线**：`moonc v1.0.0-rc1+`、`moon 0.1.20261126+`、根 `moon.work` + `unmbt/moonset` 联动发版治理  
> **`unmbt/quickjs` 上游联调仓**：`E:\project\moonbit\justjavac\moonbit-quickjs`（分支 `unmbt/release`，基线 `v0.4.0`；遇绑定调整直接改此分支发测试包继续推进）  
> **前置必读**：[`AGENTS.md`](../AGENTS.md) → [`docs/README.md`](./README.md) → [`docs/sdd.md`](./sdd.md) → 本文档

---

## 0. AI 智能体执行协议（Agent Execution Protocol）

### 0.1 标准单步执行循环（Strict SDD Loop）

AI 智能体在推进本文档中的任一阶段（`PHASE-1` ~ `PHASE-7`）时，必须严格按以下 6 步闭环执行，**严禁跨阶段跳跃或带警告推进**：

1. **加载最小上下文（Read Context）**：仅按当前 Phase 标注的「必读上下文文件」精确读取源码，优先使用 `moon ide doc` / `moon ide outline` / `moon ide peek-def` 核实符号签名。
2. **契约先行（Phase 0 `declare` Stubs）**：对新增包先落盘 `moon.mod`、`moon.pkg`（仅导入公开签名实际引用的包，严守 `[0029] unused_package` 零容忍）与 `declare` 桩代码，通过多目标编译预检。
3. **测试先行（Write Black-Box Tests）**：在 `*_test.mbt` 中使用 `@pkg.fn_name` 显式前缀与 `debug_inspect` / `json_inspect` 编写阶段必测用例。
4. **最小实现（Implement Cohesive Files）**：按职责拆分高内聚 `.mbt` 文件（顶层以 `///|` 分隔），补齐实现并移除 `-declaration_unimplemented` 豁免。
5. **执行门禁（Run Gate Commands）**：运行当前 Phase 指定的 `moon fmt --check`、`moon info`、`moon check --deny-warn`（全支持目标）与 `moon test`，确保退出码为 `0` 且 `pkg.generated.mbti` 符合预期契约。
6. **状态勾选与证据回写（Mark Progress）**：在本文档中将已完成的 `- [ ] TASK-*` 更新为 `- [x] TASK-*`，并在 [`docs/spec/requirements.md`](./spec/requirements.md) 中回写对应 `REQ-SSR-*` 状态与测试证据。

### 0.2 本专项核心语法与架构红线速查（Anti-Hallucination Rules）

| 约束维度 | 强制正确做法（MUST DO） | 严禁行为（NEVER DO） |
| :--- | :--- | :--- |
| **词法钩子挂载顺序** | 先在根 `App` 注册全局横切 Bundle（`CompressBundle`、`OtelBundle`、`SessionBundle`、`CsrfBundle`），**最后**挂载 API 子插件与 `SsrBundle`（因 `ciallo` 按注册词法顺序快照钩子链） | 严禁在 `use_bundle(SsrBundle)` 或 `build_api_routes()` **之后**才调用 `.use_bundle(CompressBundle)`（会导致此前注册的路由无法命中压缩钩子） |
| **类型与构造语法** | 状态码/端口/毫秒级超时/池大小统一用 `Int32`，字节上限/时间戳用 `Int64`；可演进枚举/错误标 `#non_exhaustive`；构造器写 `pub fn Type::Type(...) -> Type` | 严禁写旧拼写 `Int`/`UInt`/`Option[T]`；严禁写 `options("is-main": true)`（CLI 必须用 `pkgtype(kind: "executable")`） |
| **各端入口函数规范** | Native 入口写 `async fn main { @ciallo_native.serve(app) }`；CF Worker 入口在模块顶层绑定 `let handler = @ciallo_js.to_fetch_handler(app)` 并导出 `#export_name("fetch") pub fn worker_fetch(...)` | 严禁在同步 `fn main` 内调异步 `serve`；严禁在每次 `worker_fetch` 请求内重复构建 `App` 或调用不存在的 `@ciallo_js.handle_fetch` |
| **流式租约异步归还** | `Body::stream_with_cleanup` 的 `on_cleanup : () -> Unit` 为同步闭包，而 `@pool.Pool::release` 为 `async fn`：`ssr-qjs` 在 `next_chunk` 正常 `EOF`/抛错时直接 `pool.release(lease)`；在同步 `cancel` 触发时标记 `lease.mark_tainted()` 并经 `@aqueue.Queue[Lease[QjsWorker]]`（`kind=Unbounded`）交由 `QjsSsrEngine` 的 `@runtime.Lifecycle::run_background` 协程异步回收（辅以 `exec_ctx.wait_until` 兜底单测场景） | 严禁把 `Lease[QjsWorker]` 挂在 `ctx.on_cleanup`（`App::fetch` 返回 `Body::Stream` 瞬间即触发 `defer ctx.run_cleanups()`，会导致流未读完 Worker 已被回收重入）；严禁在同一 `JSContext` 并发跑两个请求 |
| **目标后端纯净隔离** | `packages/ssr` 与 `packages/ssr-rabbita` 保持 `supported_targets = "-all+native+js+wasm"` 零 QuickJS 依赖；`packages/ssr-qjs` 限定 `"-all+native"` | 严禁向 `unmbt/ciallo` 核心包或 `--target js|wasm` 渗入任何 QuickJS C FFI；严禁在 `ssr-rabbita` 引入 `rabbita/server` 或外部 `moonbitlang/async` |
| **`unmbt/quickjs` 联调迭代** | 本地源码位于 `E:\project\moonbit\justjavac\moonbit-quickjs`（分支 `unmbt/release`）；遇 FFI 绑定缺失、C 桩调整或生命周期细节需增强时，直接在该仓库 `unmbt/release` 分支修改并发布测试版本包后在 `ciallo` 更新依赖继续开发 | 严禁在 `ciallo` 侧绕过类型安全硬写脆弱 hack 或复制粘贴 QuickJS C 源码进 `ciallo` 工作区 |

### 0.3 跨仓联调协议：`unmbt/quickjs` 本地源码与测试包发布流

`packages/ssr-qjs` 与 `cmd/ciallo-qjs-pack` 所依赖的 `unmbt/quickjs` 上游绑定仓库位于本地 **`E:\project\moonbit\justjavac\moonbit-quickjs`**，当前固定工作分支为 **`unmbt/release`**（当前基线 `version = "0.4.0"`，`src/core/pkg.generated.mbti` 已导出 `Runtime`、`Context`、`Value`、`InterruptFlag`、`Context::compile`、`Runtime::set_bytecode_module_loader(..., rom_data? : Bool)`、`Context::new_promise_capability`、`Context::define_function`、`Runtime::set_memory_limit`、`Runtime::set_max_stack_size`、`Runtime::update_stack_top`）。

开发推进过程中若发现 `unmbt/quickjs` 存在绑定签名不满足 SSR 需求（例如模块规范化回调、`JSValue` 零拷贝二进制传递、异常堆栈提取、`rom_data` 常量池指针生命周期或 Windows MSVC 编译兼容等），AI 智能体应**直接跨仓协同演进**，无需停滞等待：

1. **确认分支并直接修改上游绑定**：确认 `git -C "E:\project\moonbit\justjavac\moonbit-quickjs" branch --show-current` 为 `unmbt/release`，直接在 `src/` 下修改 C stub 与 `.mbt` 绑定代码。
2. **执行上游仓库门禁校验**：在 `E:\project\moonbit\justjavac\moonbit-quickjs` 运行 `moon fmt`、`moon info`、`moon check --target native --deny-warn` 与 `moon test --target native`，确保上游绑定与单测全绿。
3. **递增测试版本号并发布测试包**：在 `E:\project\moonbit\justjavac\moonbit-quickjs\moon.mod` 递增测试版本号（如 `0.4.1-alpha.1` 或补丁号 `0.4.1`），提交至 `unmbt/release` 分支并执行 `moon publish` 发布测试包。
4. **回 `ciallo` 升级依赖继续开发**：回到 `E:\project\moonbit\unmbt\ciallo` 执行 `moon update` 并在 `packages/ssr-qjs` 更新 `unmbt/quickjs` 至新发布的测试版本（确保运行时与 `cmd/ciallo-qjs-pack` 始终锁定同一版本），无缝继续当前 TASK。

---

## 1. 全局执行进度看板（Master Task Tracker）

> AI 智能体在完成对应阶段所有子任务并通过阶段门禁后，同步勾选此处里程碑选框：

- [x] **`PHASE-1`**：前置底座收敛与 `ADR-017` 落盘（修复 `GAP-01` ~ `GAP-05` 全部 5 处深水区隐患）
- [x] **`PHASE-2`**：跨三端 SSR 编排核 `packages/ssr`（`unmbt/ciallo-ssr`，Tier 1，`native+js+wasm`）
- [x] **`PHASE-3`**：纯 MoonBit 原生 SSR 引擎 `packages/ssr-rabbita`（`unmbt/ciallo-ssr-rabbita`，Tier 2，零 QuickJS 三端直出与水合）
- [x] **`PHASE-4`**：QuickJS 现代框架 SSR 引擎 `packages/ssr-qjs`（`unmbt/ciallo-ssr-qjs`，Tier 2，`native` 独占租约池与异步微任务泵）
- [x] **`PHASE-5`**：单二进制 `.rodata` 字节码与预压缩资产打包 CLI `packages/ssr-qjs/cmd/ciallo-qjs-pack`
- [x] **`PHASE-6`**：双轨全栈同源示例（`examples/fullstack-rabbita` + `examples/fullstack-ssr`）、三平台 CI 验收与 `moonset` 变更集登记（已通过 Linux / macOS / Windows 3 OS 矩阵 CI）
- [x] **`PHASE-7`**：真实框架生态实测 — **Nuxt 4（Vue 3.5 / Nitro）+ Vinext（React 19 Streaming Suspense）** SSR 演示、QuickJS / JS 同源实测与 `wintertc_bootstrap.js` 真实框架兼容加固

---

## 2. 现有架构体检与 5 处前置隐患精确修复规格（`GAP-01` ~ `GAP-05`）

### 2.1 现有底座可复用优势（无需重复造轮子）

1. **严格单向四层 DAG 与目标后端隔离**：Tier 0（`unmbt/webstd`，4 目标含 `wasm-gc` 零异步纯核）→ Tier 1（`unmbt/ciallo` 9 阶段管线、`adapter-native`、`adapter-js`、`adapter-wasi`、`ciallo-testing`）→ 数据与企业微包套件（`ciallo-data` 连接池与 `SingleFlight`、`ciallo-orm`、`ciallo-redis`、`kit-static`、`kit-compress`、`kit-security` Session/CSRF、`kit-otel`、`ciallo-mcp`）边界正交，可直接作为全栈 SSR 的共享基础设施。
2. **编译期冻结热路径**：`packages/ciallo/core/app.mbt` 在 `App::freeze()` 阶段将路由预编译为 `CompiledRoutePlan`（`stage_mask : UInt32` 位掩码跳过空阶段 + `CompiledSchema` Thompson NFA），配合 `Router` 首字节有序二分与游标切片匹配，为 SSR 进程内零网络内调（Loopback Fetch）提供极低开销底座。
3. **防腐化工程治理**：`moon.work` + `unmbt/moonset` 三组 `linked` 联动发版、`ciallo-gen --check` 防契约漂移，以及覆盖 Linux / macOS / Windows + Node.js + Bun + Wasmtime 的 `--deny-warn` 门禁。

### 2.2 接入 SSR 前必须先行收敛的 5 处源码隐患清单

| 隐患 ID | 精确源码位置（已核实） | 根因与故障表现剖析 | 确定性修复规格 |
| :--- | :--- | :--- | :--- |
| **`GAP-01`** | [`packages/ciallo/core/pipeline.mbt:288-359`](../packages/ciallo/core/pipeline.mbt#L288-L359)<br>[`packages/ciallo/router/router.mbt:462-518`](../packages/ciallo/router/router.mbt#L462-L518) | **缺少一等公民 `App::fallback`，导致 Stage 1 早退与 `/*` 通配路由两难**：<br>① 若效仿 `StaticBundle` 挂在 Stage 1 `on_request`，会早于路由匹配及 Stage 3/4 的 `SessionBundle`/`CsrfBundle` 运行；<br>② 若注册 `GET /*` 通配路由，客户端对 `POST /api/users` 误发 `GET` 时，`router.mbt:463-481` 会回溯命中根部 `wildcard_child` 吞掉 `405 Method Not Allowed`，且 `router.mbt:495` 对根路径 `/` 计算 `start_pos = 2 > end = 1` 不进入 `wildcard_child`。 | 1. 在 `AppBuildError`（`#non_exhaustive`）新增 `DuplicateFallback(loc~ : SourceLoc?)`；<br>2. 在 `App` 新增 `#callsite(autofill(loc)) pub fn App::fallback(Self, allow_override? : Bool, Handler, loc~ : SourceLoc) -> Self raise AppBuildError`（根包 `unmbt/ciallo` 同步重导出）；<br>3. `fallback` 复用 `RouteEntry` -> `CompiledRoutePlan` 编译逻辑（继承当前 `App` 词法钩子并在 `use_plugin` 中合并父级钩子，但**不写入 `self.routes` 与 OpenAPI 文档**）；<br>4. 在 `pipeline.mbt:338` 当 `match_res is None && allowed.is_empty()` 时，若存在 `compiled_fallback` 则绑定 `matched_plan = Some(fb_plan)`、`matched_pattern = Some("<fallback>")` 并正常进入 Stage 2..8；若 `allowed` 非空仍严格走 `204 OPTIONS` 或 `405 MethodNotAllowed`！ |
| **`GAP-02`** | [`packages/ciallo/core/pipeline.mbt:235`](../packages/ciallo/core/pipeline.mbt#L235)<br>[`packages/webstd/http/body.mbt:15-52`](../packages/webstd/http/body.mbt#L15-L52) | **流式响应生命周期提前释放（Streaming SSR 致命悬垂风险）**：<br>`pipeline.mbt:235` 在 `App::fetch` 顶部声明 `defer ctx.run_cleanups()`。当 Streaming SSR（如 React `<Suspense>`）返回 `Body::Stream(ByteStream)` 时，`App::fetch` 返回 `Response` 瞬间即执行 `run_cleanups()`，此时适配器尚未拉取任何流分块；若在此归还 `QjsWorker` 租约，会导致流渲染中途 Worker 被并发重入或销毁。 | 在 `unmbt/webstd/http`（保持零 `core/async` 依赖、全 4 目标兼容）新增：<br>• `pub fn ByteStream::with_cleanup(Self, () -> Unit) -> Self`<br>• `pub fn Body::stream_with_cleanup(ByteStream, () -> Unit) -> Body`<br>内部以 `cleaned : Ref[Bool]` 保证幂等单次触发：无论 `next_chunk()` 返回 `None`（正常 `EOF`）、`next_chunk()` 抛出异常（先调 `cleanup` 再原样重抛），还是 `cancel(reason)` 被适配器/管线调用（含 `HEAD`/`204`/`304` 剥离流、客户端断连），均精确执行一次清理回调。 |
| **`GAP-03`** | [`packages/ciallo/core/pipeline.mbt:75-93`](../packages/ciallo/core/pipeline.mbt#L75-L93)<br>[`packages/ciallo/core/pipeline.mbt:535-571`](../packages/ciallo/core/pipeline.mbt#L535-L571) | **自定义 SSR 错误页丢失前置响应头与 Cookie**：<br>`pipeline.mbt:536` 仅在 `if failed_err is None` 时调用 `ctx.apply_response_metadata(response)`。当全栈应用通过 `app.on_error` 渲染自定义 404/500 HTML 错误页时，前置阶段写入 `ctx` 的 `X-Request-Id`、CSRF Cookie 或 Session 续期 Cookie 全部被丢弃。 | 将 `run_on_error` 返回值改为 `(@http.Response, Bool)`（第二个布尔值 `recovered_by_mapper` 表示是否由用户 `ErrorMapper` 返回 `Some(resp)` 恢复）。在 Stage 7（`pipeline.mbt:536`）：当 `failed_err is None \|\| recovered_by_mapper` 时均执行 `response = ctx.apply_response_metadata(response)`，但 `FieldMask` 稀疏裁剪与 `STAGE_RESP_SCHEMA` 双轨 JSON 脱敏仍仅在 `failed_err is None` 时运行。 |
| **`GAP-04`** | [`packages/kit-static/fs_wasm.mbt:1-7`](../packages/kit-static/fs_wasm.mbt#L1-L7)<br>[`packages/kit-compress/compress.mbt:368-378`](../packages/kit-compress/compress.mbt#L368-L378)<br>[`packages/adapter-wasi/component_bridge.mbt:224-226`](../packages/adapter-wasi/component_bridge.mbt#L224-L226) | **三端静默行为差异与 WASI 后台排空阻塞隐患**：<br>① `FsAssetSource` 在 `--target wasm` 下静默返回 `None`；<br>② `ContentEncoding::Br` 在 `CompressOptions` 中存在，但动态 `compress_response` 仅运行 `Gzip`/`Deflate` 编码器；<br>③ `component_bridge.mbt:224` 在请求末尾同步 `exec_ctx.drain_background()`，慢速 SWR 刷新会阻塞 WASI 实例释放。 | ① 在 `FsAssetSource` 文档注释明确声明仅用于 Native/Node/Bun 开发或宿主机目录，Wasm/Edge 生产环境统一用 `MemoryAssetSource`；<br>② 在 `CompressOptions` 文档明确动态压缩支持 `Gzip`/`Deflate`，Brotli（`.br`）统一由 `ciallo-static` 构建期预压缩零 CPU 直出；<br>③ `SsrBundle` 投递到 `exec_ctx.wait_until` 的 SWR 后台重验证任务强制包裹 `@async.with_timeout_opt(swr_revalidate_timeout_ms, ...)` 有界超时预算。 |
| **`GAP-05`** | [`AGENTS.md:4`](../AGENTS.md#L4)、[`docs/README.md:3`](./README.md#L3)<br>`packages/*/moon.mod`、`packages/*/*/moon.pkg` | **工作区模块计数与目标集表达式微漂移**：<br>① `AGENTS.md` 与 `docs/README.md` 仍写“25 个公开模块”（`moon.work` 现为 27 个，合入 SSR 后为 30 个）；<br>② 11 处清单仍使用旧式隐式叠加 `"+native+js+wasm+wasm-gc"`，其余均已使用显式白名单 `"-all+..."`。 | ① 同步校准 `AGENTS.md` 与 `docs/README.md` 模块台账；<br>② 将 `webstd`、`ciallo`、`kit-compress`、`kit-config`、`kit-id`、`kit-static`、`mcp` 的 `moon.mod` 以及 `driver-pg/proto`、`kit-compress/codec`、`kit-static/vfs`、`kit-id` 的 `moon.pkg` 统一规范化为 `supported_targets = "-all+native+js+wasm+wasm-gc"`。 |

---

## 3. 三端兼容、双轨互补的现代 SSR 总体架构设计

### 3.1 模块拓扑与单向依赖图（1 个三端编排核 + 2 个按需引擎包）

为同时支持 **轨道 A（[`moonbit-community/rabbita`](https://github.com/moonbit-community/rabbita) 纯 MoonBit 全栈同构 SSR）** 与 **轨道 B（React/Next-Vinext、Vue/Nuxt 4、SvelteKit、SolidStart 经 QuickJS 或 Edge V8 渲染）**，严禁向 `unmbt/ciallo` 核心层引入任何 UI 框架或 JS 引擎依赖，采用以下三模块正交分层拓扑：

```mermaid
flowchart TD
  subgraph Tier0["Tier 0 · 四目标纯核 (-all+native+js+wasm+wasm-gc)"]
    WEBSTD["unmbt/webstd (url + http + Body::stream_with_cleanup)"]
  end

  subgraph Tier1["Tier 1 · 三端 Web 与 SSR 编排核 (-all+native+js+wasm)"]
    CORE["unmbt/ciallo (9-Stage Pipeline + App::fallback)"]
    STATIC["unmbt/ciallo-static (VFS + Strong ETag + .br/.gz)"]
    COMPRESS["unmbt/ciallo-compress (Streaming Gzip/Deflate)"]
    DATA["unmbt/ciallo-data (Pool + Lease + SingleFlight)"]
    SSR["unmbt/ciallo-ssr (SsrBundle + SWR + Loopback + JsNativeModuleEngine)"]
  end

  subgraph Tier2["Tier 2 · 按需具象 SSR 引擎与构建工具"]
    RABBITA["unmbt/ciallo-ssr-rabbita (-all+native+js+wasm · 纯原生零 QuickJS)"]
    QJS["unmbt/ciallo-ssr-qjs (-all+native · unmbt/quickjs 租约池 + 微任务泵)"]
    PACK["cmd/ciallo-qjs-pack (-all+native · .rodata 字节码与预压缩资产生成)"]
  end

  CORE --> WEBSTD
  STATIC --> CORE
  COMPRESS --> CORE
  SSR --> CORE
  SSR --> STATIC
  SSR --> DATA
  RABBITA --> SSR
  QJS --> SSR
  QJS --> DATA
  PACK --> QJS
```

### 3.2 9 阶段生命周期与三段式精确分流管线

结合 `GAP-01`（`App::fallback`）与 `GAP-03`（`ErrorMapper` 元数据保留），`SsrBundle` 在 `App::fetch` 中的精确控制流如下：

```mermaid
flowchart LR
  REQ["HTTP Request"] --> S1["Stage 1: on_request (StaticBundle VFS)"]
  S1 -->|"命中静态资产 (/_nuxt/*, /_rabbita/*, /assets/*)"| FAST["200/304 + ETag/.br 零鉴权直出"]
  S1 -->|"未命中静态资产"| ROUTER["Router::match_route"]
  ROUTER -->|"命中已注册契约路由 (/api/*, /_mcp, /ws)"| API["CompiledRoutePlan (Stage 2..8)"]
  ROUTER -->|"未命中且 allowed_methods 非空"| M405["204 OPTIONS / 405 MethodNotAllowed"]
  ROUTER -->|"未命中且 allowed_methods 为空"| FB["App::fallback (Stage 2..4: Session/CSRF/Auth)"]
  FB --> GUARD{"路径命中 api_prefixes?"}
  GUARD -->|"是 (如 GET /api/unknown)"| P404["raise HttpError::not_found -> RFC 9457 JSON"]
  GUARD -->|"否 (页面 GET / Form POST)"| ENGINE["SsrBundle (Prerender / SWR / Dynamic / Spa)"]
  ENGINE --> S7["Stage 7: MapResponse (Cookie/Header 合并 + CompressBundle)"]
  S7 --> S8["Stage 8: wait_until (有界超时 SWR 刷新 + OTel Span)"]
```

### 3.3 三端 × 双前端技术栈兼容矩阵

仅在最薄的宿主入口包（`cmd/server-native`、`cmd/worker-js`、`cmd/component-wasi`）注入具象 `&@ssr.SsrEngine`，业务路由、鉴权、ORM、SWR 与 Loopback 逻辑 **100% 跨三端同源共享（业务包零 `#cfg`）**：

| 目标后端 (`--target`) | 轨道 A：Rabbita 纯 MoonBit SSR (`ciallo-ssr-rabbita`) | 轨道 B：现代 TS/JS 框架 SSR (Nuxt / Vinext / SvelteKit / Vite) | 静态资产与压缩承载 |
| :--- | :--- | :--- | :--- |
| **`native`**（单文件可执行程序） | 直接编译为原生机器码同步直出 HTML（零 QuickJS 依赖，单次渲染 `< 50µs`）或 Transcript 水合 | `ciallo-ssr-qjs` 内嵌 `unmbt/quickjs` 独占租约池 + `.rodata` 只读预编译字节码（Worker 冷启动 `< 2ms`） | `MemoryAssetSource` 内嵌 `.br`/`.gz` 或 `FsAssetSource` + `CompressBundle` |
| **`js`**（CF Workers / Bun / Node） | `RabbitaPageEngine` 直接编译为 ESM 在 V8 / JSC 中同构运行 | `ciallo-ssr` 内置 `JsNativeModuleEngine` 零序列化开销直调宿主原生 ESM `entry.fetch(req, env, ctx)` | Workers Static Assets 或 `MemoryAssetSource` + `CompressBundle` |
| **`wasm`**（Wasmtime / Spin WASI P2） | `RabbitaPageEngine` 同步直出 + `RabbitaAppEngine` Transcript 水合 | 支持 `Prerender` / `Spa` 静态壳直出，或在 WASI P2 组件编排层经 `HttpClient` 对接独立前端子组件 | `MemoryAssetSource` 编译进 `.wasm` 线性内存只读段 |

### 3.4 SDD 需求追踪矩阵（待增补至 `docs/spec/requirements.md`）

| 需求 ID | 所属模块 | 核心验收契约摘要 | 目标状态 |
| :--- | :--- | :--- | :--- |
| `REQ-LIFE-06` | `unmbt/ciallo`、`unmbt/webstd` | `App::fallback`（保卫 `405`/`OPTIONS` 且继承词法钩子）、`ErrorMapper` 恢复态保留 `ctx` 头与 `Cookie`、`Body::stream_with_cleanup` 三出口幂等回收 | `Proposed` |
| `REQ-SSR-01` | `unmbt/ciallo-ssr` | 三段式请求分流（Stage 1 静态短路 + `api_prefixes` RFC 9457 保护 + `App::fallback` SSR 调度）与 `Prerender`/`Swr`/`Dynamic`/`Spa` 四模式路由匹配 | `Proposed` |
| `REQ-SSR-02` | `unmbt/ciallo-ssr` | SWR 隐私防串号守卫（含私密请求/响应头或非 `200` 强制绕过 `KvStore`）+ `SingleFlight` 防缓存击穿 + `wait_until` 有界超时后台刷新 | `Proposed` |
| `REQ-SSR-03` | `unmbt/ciallo-ssr` | 进程内零网络 `http://ciallo.internal` `loopback_fetch`（透传 `Cookie`/`Authorization`/W3C 子 Span，超 `max_loopback_depth` 触发递归熔断） | `Proposed` |
| `REQ-SSR-04` | `unmbt/ciallo-ssr` | `--target js` 原生 `JsNativeModuleEngine`（ESM WinterTC `fetch` 零拷贝桥接）与跨三端开发态 `DevProxyEngine`（转发 Vite/Nuxt/Warren Dev Server） | `Proposed` |
| `REQ-SSR-05` | `unmbt/ciallo-ssr-rabbita` | 三端通用 `RabbitaPageEngine`（强类型 Props + 防 `</script>` 逃逸 JSON 注水 + `WARREN_*` 热重载注入）与 `native`/`wasm` `RabbitaAppEngine` Transcript 水合 | `Proposed` |
| `REQ-SSR-06` | `unmbt/ciallo-ssr-qjs` | 单请求独占 `Lease[QjsWorker]` 池、宿主加速 WinterTC Bootstrap（含单租约 `AsyncLocalStorage`）、`TaskGroup` 并发 `fetch` 微任务泵、双层超时与脏实例重建 | `Proposed` |
| `REQ-SSR-07` | `unmbt/ciallo-ssr-qjs` | `cmd/ciallo-qjs-pack` 单二进制打包器（锁定同版本 `unmbt/quickjs` 产出 `rom_data=true` C 字节码常量数组，支持 `--assets-only` 生成 `.br`/`.gz` `MemoryAssetSource`） | `Proposed` |

---

## 4. 核心模块契约规范与底层工程机制

### 4.1 前置底座增量契约（`unmbt/webstd/http` & `unmbt/ciallo/core`）

```moonbit
// --- packages/webstd/http/body.mbt ---
/// 包装底层 ByteStream，确保在以下任一终止路径上精确幂等执行一次 `on_cleanup`：
/// 1. `next_chunk()` 返回 `None`（正常流结束 EOF）；
/// 2. `next_chunk()` 抛出异常（先执行 `on_cleanup()` 再原样重抛异常）；
/// 3. `cancel(reason)` 被适配器或管线调用（含客户端断连、204/304/HEAD 剥离响应体）。
pub fn ByteStream::with_cleanup(
  self : ByteStream,
  on_cleanup : () -> Unit,
) -> ByteStream

pub fn Body::stream_with_cleanup(
  stream : ByteStream,
  on_cleanup : () -> Unit,
) -> Body

// --- packages/ciallo/core/core.mbt & app.mbt ---
// 在 #non_exhaustive pub(all) suberror AppBuildError 中新增变体：
//   DuplicateFallback(loc~ : SourceLoc?)

/// 注册未匹配路由兜底处理器：
/// - 严格在 `Router::match_route` 返回 `None` **且** `Router::allowed_methods` 为空时执行；
/// - 完整继承当前 `App` 词法作用域上的 Stage 2..8 钩子与 `ErrorMapper`，不污染 OpenAPI 文档；
/// - 同一 `App`（含 `use_plugin` 合并）重复注册且 `allow_override=false` 时抛 `AppBuildError::DuplicateFallback`。
#callsite(autofill(loc))
pub fn App::fallback(
  self : App,
  allow_override~ : Bool = false,
  handler : Handler,
  loc~ : SourceLoc,
) -> App raise AppBuildError
```

### 4.2 `packages/ssr`（`unmbt/ciallo-ssr`，Tier 1，`supported_targets = "-all+native+js+wasm"`）

#### （1）模块配置基线

* `moon.mod`：`name = "unmbt/ciallo-ssr"`，`supported_targets = "-all+native+js+wasm"`，仅依赖工作区内 `unmbt/webstd`、`unmbt/ciallo`、`unmbt/ciallo-static`、`unmbt/ciallo-data`（**零第三方依赖**）。
* `.changeset/config.json`：加入第 3 个企业微包联动组（与 `unmbt/ciallo-static`、`unmbt/ciallo-compress`、`unmbt/ciallo-mcp`、`unmbt/ciallo-wasi` 同组）。

#### （2）公开 `declare` 接口契约（`packages/ssr/ssr.mbt`）

```moonbit
///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror SsrError {
  EngineUnavailable(String)
  RenderTimeout(timeout_ms~ : Int32)
  MemoryLimitExceeded(limit_bytes~ : Int64)
  ScriptException(message~ : String, stack~ : String?)
  LoopbackDepthExceeded(max_depth~ : Int32)
  UpstreamFailure(String)
}

///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum SsrRenderMode {
  /// 构建期或启动期静态预渲染缓存
  Prerender
  /// Stale-While-Revalidate：KvStore 缓存 + SingleFlight 防击穿 + wait_until 有界超时后台刷新
  Swr(ttl_secs~ : Int32, stale_while_revalidate_secs~ : Int32)
  /// 实时动态 SSR（支持流式 Body::Stream 与个性化 Cookie）
  Dynamic
  /// 纯客户端渲染壳直出（从 AssetSource 读取指定 HTML 资产如 "/index.html"）
  Spa(shell_asset~ : String)
}

///|
#derive(Debug, Eq)
pub(all) struct SsrRouteRule {
  pattern : @url.UrlPattern
  mode : SsrRenderMode
  cache_vary_headers : Array[String]
}

///|
pub fn SsrRouteRule::SsrRouteRule(
  pathname~ : String,
  mode~ : SsrRenderMode,
  cache_vary_headers~ : Array[String] = [],
) -> SsrRouteRule

///|
pub fn SsrRouteRule::prerender(pathname : String) -> SsrRouteRule

///|
pub fn SsrRouteRule::swr(
  pathname : String,
  ttl_secs~ : Int32,
  stale_while_revalidate_secs~ : Int32 = 300,
  cache_vary_headers~ : Array[String] = [],
) -> SsrRouteRule

///|
pub fn SsrRouteRule::dynamic(pathname : String) -> SsrRouteRule

///|
pub fn SsrRouteRule::spa(
  pathname : String,
  shell_asset~ : String = "/index.html",
) -> SsrRouteRule

///|
/// 传递给具象 SSR 引擎的进程内渲染上下文
pub struct SsrRenderContext {
  app_ctx : @core.Context
  /// 进程内零网络开销 API 内调入口（自动透传 Cookie / Authorization / W3C 子 Span 并校验递归深度）
  loopback_fetch : async (@http.Request) -> @http.Response raise SsrError
}

///|
/// 跨三端统一的 SSR 渲染引擎抽象（rabbita / quickjs / js-native / dev-proxy 均实现此 Trait）
pub(open) trait SsrEngine {
  fn engine_name(Self) -> String
  async fn render(
    Self,
    req : @http.Request,
    ctx : SsrRenderContext,
  ) -> @http.Response raise SsrError
}

///|
pub(all) struct SsrOptions {
  api_prefixes : Array[String]
  static_options : @static.StaticOptions
  route_rules : Array[SsrRouteRule]
  default_mode : SsrRenderMode
  max_loopback_depth : Int32
  render_timeout_ms : Int32
  swr_revalidate_timeout_ms : Int32
  cache_key_prefix : String
}

///|
pub fn SsrOptions::SsrOptions(
  api_prefixes~ : Array[String] = ["/api", "/_mcp", "/openapi.json", "/docs", "/healthz", "/metrics"],
  static_options~ : @static.StaticOptions = @static.StaticOptions::StaticOptions(
    immutable_prefixes=["/_rabbita/", "/_nuxt/", "/_next/static/", "/assets/"],
  ),
  route_rules~ : Array[SsrRouteRule] = [],
  default_mode~ : SsrRenderMode = SsrRenderMode::Dynamic,
  max_loopback_depth~ : Int32 = 4,
  render_timeout_ms~ : Int32 = 5000,
  swr_revalidate_timeout_ms~ : Int32 = 3000,
  cache_key_prefix~ : String = "ciallo:ssr:v1:",
) -> SsrOptions

///|
pub struct SsrBundle {
  engine : &SsrEngine
  assets : &@static.AssetSource?
  kv : &@runtime.KvStore?
  options : SsrOptions
}

///|
pub fn SsrBundle::SsrBundle(
  engine~ : &SsrEngine,
  assets? : &@static.AssetSource,
  kv? : &@runtime.KvStore,
  options~ : SsrOptions = SsrOptions::SsrOptions(),
) -> SsrBundle

///|
pub impl @core.CapabilityBundle for SsrBundle

///|
/// 开发态热重载代理引擎（三端通用，基于 @runtime.HttpClient 转发至 Vite / Nuxt / Warren 开发服）
pub struct DevProxyEngine {
  upstream_origin : String
  client : &@runtime.HttpClient
}

///|
pub fn DevProxyEngine::DevProxyEngine(
  upstream_origin~ : String,
  client~ : &@runtime.HttpClient,
) -> DevProxyEngine

///|
pub impl SsrEngine for DevProxyEngine
```

*(注：`--target js` 专属 `JsNativeModuleEngine` 通过 `#cfg(target="js")` 在 `packages/ssr/js_engine.mbt` 中暴露，直接桥接宿主 V8/Bun 原生 ESM WinterTC `fetch` 处理器。)*

#### （3）两道核心安全不变量（Security Invariants）

1. **SWR 隐私防串号守卫（Anti-Cache-Poisoning）**：
   * **请求侧旁路条件**：仅对 `GET` / `HEAD` 生效；若请求携带 `Cookie` 或 `Authorization` 头，且当前命中的 `SsrRouteRule.cache_vary_headers` 未显式声明对应头名，**禁止读取或写入共享 `KvStore`**，直接降级为 `Dynamic` 单次渲染。
   * **响应侧旁路条件**：若引擎返回的 `Response` 状态码 `!= 200`、为 `Body::Stream`（除非缓冲快照完成且体积 `<= 512 KiB`）、`!resp.cookies.is_empty()`、包含 `Set-Cookie` 头、或 `Cache-Control` 含 `private` / `no-store` / `no-cache`，**严禁写入 `KvStore`**。
   * **防击穿与有界后台刷新**：同一缓存键并发回源经 `@ciallo_data.SingleFlight` 合并为单次渲染；过期处于 `stale_while_revalidate_secs` 窗口内时立即返回旧快照，并通过 `ctx.exec_ctx().wait_until` 启动包裹 `@async.with_timeout_opt(options.swr_revalidate_timeout_ms, ...)` 的非阻塞后台重验证。
2. **进程内 Loopback 零网络内调与递归熔断**：
   * `SsrBundle` 通过内部 `Ref[@core.App?]` 在 `install(sub)` 或首次请求时绑定宿主根 `App` 引用；当 `loopback_fetch` 收到 `http://ciallo.internal/*`（或相对路径）请求时，读取请求头 `x-ciallo-ssr-depth`（缺省 `0`）：
     * 若 `depth >= options.max_loopback_depth`（默认 `4`），立即抛出 `SsrError::LoopbackDepthExceeded(max_depth=options.max_loopback_depth)`（由 `SsrBundle` 映射为 `508 Loop Detected` `ProblemDetails`）；
     * 否则克隆请求头，注入 `x-ciallo-ssr-depth: \{depth + 1}`、透传原请求 `Cookie` / `Authorization`、并由 `ctx.trace_ctx().child_span(clock)` 生成子 `traceparent`，直接在当前协程内存调用 `root_app.fetch(internal_req, env=ctx.env(), exec_ctx=ctx.exec_ctx())`。

---

### 4.3 `packages/ssr-rabbita`（`unmbt/ciallo-ssr-rabbita`，Tier 2，零 QuickJS 三端原生引擎）

[`moonbit-community/rabbita`](https://github.com/moonbit-community/rabbita) 本身是支持 `native`、`js`、`wasm` 的纯 MoonBit 声明式 UI 框架，**严禁绕道 QuickJS**，也**严禁引入强绑定 `moonback` 与旧事件循环的 `rabbita/server`**。本包仅依赖 `moonbit-community/rabbita` 与 `moonbit-community/rabbita/html`，提供双模式：

1. **主力模式 `RabbitaPageEngine`（`native` + `js` + `wasm` 三端 100% 通用）**：
   * 路由规则通过异步 Loader（在 `core/async` 中直调 `ciallo-orm` / `ciallo-redis` 或 `loopback_fetch`）获取强类型 `Props : ToJson`，交由前后端共享纯函数 `(Props) -> @html.Html` 编译为原生机器码执行同步 HTML 序列化（`< 50µs`）。
   * **HTML-Safe JSON 状态注水（防 XSS 脚本逃逸）**：序列化到 `<script id="__ciallo_rabbita_state__" type="application/json">` 前，执行单遍字符扫描转义：
     * `<` → `\u003c`、`>` → `\u003e`、`&` → `\u0026`、`U+2028` → `\u2028`、`U+2029` → `\u2029`（彻底免疫 `</script>` 或 `<!--` 闭合逃逸）。
   * **`warren dev` 热重载无缝衔接**：读取 `ctx.env()` 中的 `WARREN_MODE`、`WARREN_DIST`、`WARREN_CLIENT`；当 `WARREN_MODE == Some("development")` 时自动在 `<head>` 末尾注入热更新客户端脚本标签。
2. **增强模式 `RabbitaAppEngine`（`#cfg(not(target="js"))`，覆盖 `native` + `wasm`）**：
   * 面向使用 Rabbita `create_resource` 组件内异步取数的现有 TEA 应用，在包内局部消化 `-alert_experimental` 封装 `@rabbita.App::render(url~, head~, timeout~)`，输出 `<script id="__rabbita_transcript">` 供浏览器 `@rabbita.new(app).hydrate()` 原生水合，确保下游业务仓库 `moon check --deny-warn` 零警告。

---

### 4.4 `packages/ssr-qjs`（`unmbt/ciallo-ssr-qjs`，Tier 2，`--target native` 现代前端框架引擎）

针对 React 19 / Next.js（Vinext）、Vue 3.5 / Nuxt 4（Nitro `cloudflare-module` / `base-worker`）、SvelteKit、SolidStart，**绝不在 C/MoonBit 层模拟易碎的 Node.js 私有模块（`node:http`/`node:fs`/`node:vm`），统一锁定 WinterTC 标准 Fetch Handler（`export default { async fetch(req, env, ctx) }`）**。

#### （1）单线程 `core/async` 与 QuickJS 微任务泵 + 流式租约生命周期图

QuickJS-NG 无 C 栈协程，但 JS `async fetch(req)` 在遇到 `await` 时会将协程帧保存在 JS 堆 Promise 状态机中并立即清空 C 调用栈返回待决 `Promise`。`ssr-qjs` 据此构建零锁竞争事件泵与双路径租约回收机制：

```mermaid
flowchart LR
  REQ["HTTP 页面请求 (GET /posts)"] --> POOL["Pool::acquire -> 独占 Lease[QjsWorker]"]
  POOL --> ENTRY["同步片 (CPU <= 500ms): entry.fetch(req)"]
  ENTRY -->|"返回缓冲 Response"| BUF["拷贝状态码/头/Bytes -> 立即 pool.release(lease)"]
  ENTRY -->|"挂起待决 Promise"| PUMP["微任务事件泵 (drain pending_fetches)"]
  PUMP -->|"with_task_group 并发扇出"| LOOP["loopback_fetch (http://ciallo.internal)"]
  LOOP -->|"回填 Promise"| PUMP
  PUMP -->|"Promise Fulfilled (ReadableStream)"| STREAM["Body::stream_with_cleanup"]
  STREAM -->|"next_chunk EOF / Error (async)"| REL_ASYNC["直接调用 pool.release(lease)"]
  STREAM -->|"cancel 断连/剥离 (sync)"| REL_SYNC["AbortController.abort + mark_tainted -> @aqueue.Queue 异步回收协程"]
```

#### （2）双层超时与并发 `Promise.all` 扇出时序图

```mermaid
sequenceDiagram
  participant C as "App::fetch (core/async)"
  participant E as "QjsSsrEngine (Wall Timeout 5000ms)"
  participant W as "QjsWorker (QuickJS-NG)"
  participant L as "loopback_fetch (In-Process API)"

  C->>E: render(req, ssr_ctx)
  E->>W: set_timeout_ms(500) + call entry.fetch(js_req)
  Note over W: 组件触发 Promise.all([fetch('/api/a'), fetch('/api/b')])
  W-->>E: 返回 Pending Promise + clear_timeout()
  E->>W: 读取 pending_fetches 队列 (2 条请求)
  par "@async.with_task_group 并发内调"
    E->>L: root_app.fetch('/api/a', depth=1)
    E->>L: root_app.fetch('/api/b', depth=1)
  end
  L-->>E: 返回 2 个 @http.Response
  E->>W: set_timeout_ms(500) + resolve PromiseCapabilities + execute_pending_job()
  W-->>E: Promise Fulfilled (HTML / ReadableStream) + clear_timeout()
  E-->>C: @http.Response (缓冲直返或 Body::stream_with_cleanup)
```

#### （3）五大生产级硬化机制

1. **单请求独占 `Lease[QjsWorker]` + `AsyncLocalStorage` 零串台**：
   * 复用 `@pool.Pool[QjsWorker]`（默认 `pool_size = 4`）。同一时刻每个 `QjsWorker` 严格服务单个请求，使 `wintertc_bootstrap.js` 仅需约 30 行栈式 `AsyncLocalStorage` 即可作为 `node:async_hooks` 虚拟模块导出，100% 兼容 Nuxt `unctx` 与 Next/Vinext `headers()` / `cookies()`。
   * **同步 `cancel` 与异步 `Pool::release` 桥接**：`QjsSsrEngine` 实现 `@runtime.Lifecycle`（持有 `@aqueue.Queue[Lease[QjsWorker]]`，`kind=Unbounded`）。流式 `next_chunk` 读至 `EOF` 或异常时在异步闭包内直接 `pool.release(lease)`；若适配器触发同步 `cancel(reason)`，清理闭包同步调用 JS `AbortController.abort(reason)`、`lease.mark_tainted()`，并通过 `release_queue.try_put(lease)` 交由 `run_background` 回收协程（若 `Lifecycle` 未启动则回退 `ctx.exec_ctx().wait_until(() => pool.release(lease))`），保证 `PoolStats.in_use` 100% 归零无泄漏。
2. **双层超时拆分与脏实例有序销毁**：
   * **内层同步 CPU 中断**：仅在每次进入 C 栈执行 JS（`entry.fetch` 首调、每轮 `execute_pending_job`、`reader.read()`）前调用 `Runtime::update_stack_top()` 与 `InterruptFlag::set_timeout_ms(max_cpu_slice_ms.to_uint64())`（默认 `500ms`），返回 MoonBit 挂起等待 I/O 前立即 `clear_timeout()`。
   * **外层全链路墙钟限时**：整次 `render` 包裹 `@async.with_timeout_opt(max_render_wall_ms, ...)`（默认 `5000ms`）。
   * **脏实例回收顺序铁律**：一旦触发 CPU 中断、超过 `Runtime::set_memory_limit(max_memory_bytes.to_uint64())`（默认 `64 MiB`）或流中途 `cancel`，立即调用 `lease.mark_tainted()`；连接池 `close` 回调严格按 **`Value::destroy() -> Context::destroy() -> Runtime::destroy()`** 顺序销毁，绝不触发 QuickJS GC 引用计数断言崩溃。
3. **宿主加速版 WinterTC Bootstrap（Host-Accelerated Runtime）**：
   * JS 层仅提供薄类外壳（`Headers`、`Request`、`Response`、`URL`、`URLSearchParams`、`TextEncoder`/`TextDecoder`、`ReadableStream`/`TransformStream`、`AbortController`、`crypto.subtle` 子集），底层重计算经 `Context::define_function` 直接回调 `unmbt/webstd` 原生 UTF-8、`@url.Url::parse`、CSPRNG 与 SHA-256/HMAC。
4. **单二进制 `.rodata` 零拷贝字节码打包器 `cmd/ciallo-qjs-pack`**：
   * 置于 `packages/ssr-qjs/cmd/ciallo-qjs-pack`（`pkgtype(kind: "executable")`），与运行时严格锁定同一版本 `unmbt/quickjs`。
   * 扫描前端 ESM 构建目录（如 `.output/server/**/*.mjs`），将模块编译为 C `const uint8_t[]` 只读字节码数组，运行时以 `rom_data=true` 零拷贝挂载，多 Worker 共享进程 `.rodata` 常量池。
   * 支持 `--assets-only` 子模式：扫描静态目录（含 Rabbita `client.js` 或 Vite `dist/client`），自动计算强 `ETag` 与 `.gz` 预压缩字节并生成 `MemoryAssetSource` `.mbt` 源码。
5. **端到端 `ciallo-gen eden` 契约闭环**：
   * Rabbita 轨直接共享 `#ciallo.schema` MoonBit DTO 包与 `ciallo-gen eden --target mbt`；
   * QuickJS / Edge 轨直接导入 `ciallo-gen eden --target ts` 产出的 `api.client.ts`，配置 `baseUrl: import.meta.env.SSR ? "http://ciallo.internal" : window.location.origin`，SSR 走内存零序列化内调，浏览器水合后无缝走标准 HTTP。

#### （4）`packages/ssr-qjs` 核心公开 `declare` 契约

```moonbit
///|
#derive(Debug, Eq)
pub(all) struct QjsPoolOptions {
  pool_size : Int32
  min_idle : Int32
  acquire_timeout_ms : Int32
  max_cpu_slice_ms : Int32
  max_render_wall_ms : Int32
  max_memory_bytes : Int64
  max_stack_bytes : Int64
  allow_external_fetch : Bool
}

///|
pub fn QjsPoolOptions::QjsPoolOptions(
  pool_size~ : Int32 = 4,
  min_idle~ : Int32 = 1,
  acquire_timeout_ms~ : Int32 = 2000,
  max_cpu_slice_ms~ : Int32 = 500,
  max_render_wall_ms~ : Int32 = 5000,
  max_memory_bytes~ : Int64 = 67_108_864L,
  max_stack_bytes~ : Int64 = 1_048_576L,
  allow_external_fetch~ : Bool = false,
) -> QjsPoolOptions

///|
pub(all) struct EmbeddedModuleEntry {
  specifier : String
  bytecode : Bytes
}

///|
pub(all) struct EmbeddedQjsBundle {
  entry_specifier : String
  modules : Array[EmbeddedModuleEntry]
}

///|
pub struct QjsSsrEngine {
  // private fields: Pool[QjsWorker], @aqueue.Queue[Lease[QjsWorker]], options, external_http_client
}

///|
pub fn QjsSsrEngine::from_embedded(
  bundle~ : EmbeddedQjsBundle,
  options~ : QjsPoolOptions = QjsPoolOptions::QjsPoolOptions(),
  external_http_client? : &@runtime.HttpClient,
) -> QjsSsrEngine

///|
pub fn QjsSsrEngine::from_esm_sources(
  entry_specifier~ : String,
  modules~ : Map[String, String],
  options~ : QjsPoolOptions = QjsPoolOptions::QjsPoolOptions(),
  external_http_client? : &@runtime.HttpClient,
) -> QjsSsrEngine

///|
pub fn QjsSsrEngine::pool_stats(Self) -> @pool.PoolStats

///|
pub impl @ssr.SsrEngine for QjsSsrEngine

///|
pub impl @runtime.Lifecycle for QjsSsrEngine

///|
pub impl @runtime.HealthCheck for QjsSsrEngine
```

---

### 4.5 三端同源标准装配范式（已核实词法顺序与适配器真实签名）

```moonbit
// 1. 共享全栈核心组装包（shared_fullstack/app.mbt —— 同时兼容 native + js + wasm，零 #cfg）
pub fn build_fullstack_app(
  ssr_engine : &@ssr.SsrEngine,
  static_assets : &@static.AssetSource,
  kv~ : &@ciallo.KvStore = @ciallo.MemoryKv::MemoryKv(),
) -> @ciallo.App raise @ciallo.AppBuildError {
  // 铁律：先挂载全局横切 Bundle（Compress / OTel / Session / CSRF），再挂载 API 子应用与 SsrBundle！
  @ciallo.App::App()
  .use_bundle(@compress.CompressBundle::CompressBundle())
  .use_plugin(build_api_plugin(kv~))
  .use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=ssr_engine,
      assets=static_assets,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(
        route_rules=[
          @ssr.SsrRouteRule::prerender("/about"),
          @ssr.SsrRouteRule::swr("/posts/*", ttl_secs=60, stale_while_revalidate_secs=300),
        ],
      ),
    ),
  )
}

// 2A. Native 单二进制生产入口（cmd/server-native/main.mbt，supported_targets = "-all+native"）
async fn main {
  let engine = @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle=embedded_qjs_bundle(),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=4, max_cpu_slice_ms=500),
  )
  let app = (try! build_fullstack_app(engine, embedded_public_assets()))
    |> app => try! app.register_lifecycle(engine)
  @ciallo_native.serve(
    app,
    options=@ciallo_native.NativeServerOptions::NativeServerOptions(port=8080),
  )
}

// 2B. Cloudflare Workers 入口（cmd/worker-js/worker.mbt，pkgtype(kind: "foreign_library")）
let worker_handler : (
  @ciallo_js.JsRequest,
  @ciallo_js.JsEnv,
  @ciallo_js.JsExecutionContext,
) -> @js_async.Promise[@ciallo_js.JsResponse] = {
  let engine = @ssr.JsNativeModuleEngine::from_esm_handler(js_imported_ssr_entry)
  let app = try! build_fullstack_app(engine, embedded_public_assets())
  @ciallo_js.to_fetch_handler(app)
}

#export_name("fetch")
pub fn worker_fetch(
  req : @ciallo_js.JsRequest,
  env : @ciallo_js.JsEnv,
  ctx : @ciallo_js.JsExecutionContext,
) -> @js_async.Promise[@ciallo_js.JsResponse] {
  worker_handler(req, env, ctx)
}
```

---

## 5. 分阶段实施路线与可勾选原子任务清单（`PHASE-1` ~ `PHASE-7`）

### `PHASE-1`：前置底座收敛与 `ADR-017` 落盘（修复 `GAP-01` ~ `GAP-05`）

* **前置依赖**：无（基于现有 27 模块全绿基线启动）
* **必读上下文**：
  * [`docs/decisions/README.md`](./decisions/README.md)、[`docs/spec/requirements.md`](./spec/requirements.md)
  * [`packages/webstd/http/body.mbt`](../packages/webstd/http/body.mbt)
  * [`packages/ciallo/core/app.mbt`](../packages/ciallo/core/app.mbt)、[`packages/ciallo/core/pipeline.mbt`](../packages/ciallo/core/pipeline.mbt)、[`packages/ciallo/exports.mbt`](../packages/ciallo/exports.mbt)
  * [`packages/kit-static/fs_wasm.mbt`](../packages/kit-static/fs_wasm.mbt)、[`packages/kit-compress/compress.mbt`](../packages/kit-compress/compress.mbt)
* **原子任务清单**：
  - [x] `TASK-1.1`：**落盘 `ADR-017` 与 `REQ-*` 契约** — 新建 `docs/decisions/017-dual-track-ssr-rabbita-and-quickjs.md` 并在 `docs/decisions/README.md` 登记索引；在 `docs/spec/requirements.md` 新增 `REQ-LIFE-06` 与 `REQ-SSR-01` ~ `REQ-SSR-07`（初始状态 `Accepted`）。
  - [x] `TASK-1.2`：**实现 `GAP-02` 流式幂等清理原语** — 在 `packages/webstd/http/body.mbt` 实现 `ByteStream::with_cleanup` 与 `Body::stream_with_cleanup`（零 `core/async` 依赖），在 `packages/webstd/http/http_test.mbt` 与 `stream_async_test.mbt` 增加正常 `EOF`、`next_chunk` 抛错、`cancel` 主动中断及重复调用幂等性单测。
  - [x] `TASK-1.3`：**实现 `GAP-01` `App::fallback` 一等公民兜底路由** — 在 `packages/ciallo/core` 新增 `AppBuildError::DuplicateFallback` 与 `App::fallback`（支持词法钩子快照、`use_plugin` 父级钩子合并、`App::freeze` 预编译为 `compiled_fallback`、不进入 `openapi_document`），在 `pipeline.mbt:338` 仅当 `match_res is None && allowed.is_empty()` 时调度 `compiled_fallback`；在 `core_test.mbt` 验证：根路径 `/` 命中 fallback、`POST /api/users` 误发 `GET` 仍返回 `405`（不误入 fallback）、`OPTIONS` 仍返回 `204`、重复注册抛 `DuplicateFallback`。
  - [x] `TASK-1.4`：**实现 `GAP-03` 自定义 `ErrorMapper` 元数据保留** — 修改 `packages/ciallo/core/pipeline.mbt` 中 `run_on_error` 返回 `(@http.Response, Bool)`，当用户 `on_error` 返回 `Some(resp)` 恢复响应时仍执行 `ctx.apply_response_metadata(response)`（保留前置写入的 `Header` 与 `Cookie`，跳过正常态 `FieldMask` 与 `response_schema` 脱敏），在 `core_test.mbt` 补充 HTML 404/500 错误页携带 Session Cookie 与 `X-Request-Id` 回归测试。
  - [x] `TASK-1.5`：**收敛 `GAP-04` & `GAP-05` 元数据与跨端文档** — 完善 `FsAssetSource` 与 `CompressOptions` 跨目标文档说明；将工作区内剩余 11 处 `supported_targets = "+native+js+wasm+wasm-gc"` 统一改为 `"-all+native+js+wasm+wasm-gc"`；校准 `AGENTS.md` 与 `docs/README.md` 模块计数说明。
* **阶段验收门禁（Gate 1）**：
  * `moon -C packages/webstd test --target native`、`--target js`、`--target wasm`、`--target wasm-gc` 全绿且 `moon -C packages/webstd check --deny-warn` 零警告；
  * `moon -C packages/ciallo test --target native`、`--target js`、`--target wasm` 全绿且 `moon -C packages/ciallo check --deny-warn` 零警告；
  * 全仓 `moon fmt --check`、`moon info`（核对 `.mbti` 增量）与 `moon check --deny-warn` 通过。

---

### `PHASE-2`：跨三端 SSR 编排核 `packages/ssr`（`unmbt/ciallo-ssr`）

* **前置依赖**：`PHASE-1` 全部勾选完成
* **必读上下文**：
  * [`moon.work`](../moon.work)、[`.changeset/config.json`](../.changeset/config.json)
  * [`packages/kit-static/pkg.generated.mbti`](../packages/kit-static/pkg.generated.mbti)、[`packages/data-core/pkg.generated.mbti`](../packages/data-core/pkg.generated.mbti)、[`packages/ciallo/runtime/pkg.generated.mbti`](../packages/ciallo/runtime/pkg.generated.mbti)
  * [`packages/adapter-wasi/component_bridge.mbt`](../packages/adapter-wasi/component_bridge.mbt)
* **原子任务清单**：
  - [x] `TASK-2.1`：**注册模块与落盘 Phase 0 `declare` 契约桩** — 在 `moon.work` 与 `.changeset/config.json` 注册 `packages/ssr`（`unmbt/ciallo-ssr`），创建 `moon.mod`、`moon.pkg` 与 `ssr.mbt` 全部 `declare` 签名，通过 `native`/`js`/`wasm` 三目标桩检查。
  - [x] `TASK-2.2`：**实现三段式请求分流与 `SsrRouteRule` 匹配器** — 实现 Stage 1 静态资产短路（委托 `ciallo-static`）、`App::fallback` 挂载、`api_prefixes` 边界守卫（未匹配 API 路径抛 `HttpError::not_found` 产出 RFC 9457 JSON）以及 `Prerender` / `Swr` / `Dynamic` / `Spa` 规则匹配。
  - [x] `TASK-2.3`：**实现 `http://ciallo.internal` 零网络内调与递归熔断** — 实现 `loopback_fetch`：自动透传原请求 `Cookie`/`Authorization`、派生子 `traceparent`、递增 `x-ciallo-ssr-depth`，超 `max_loopback_depth` 立即抛 `SsrError::LoopbackDepthExceeded`。
  - [x] `TASK-2.4`：**实现带隐私防串号守卫的 SWR 缓存引擎** — 基于 `@runtime.KvStore` + `@ciallo_data.SingleFlight` 实现 SWR：严格执行请求侧（`Cookie`/`Authorization` 未列入 `cache_vary_headers` 旁路）与响应侧（`Set-Cookie`/`private`/`no-store`/非 `200` 旁路）防串号检查；`wait_until` 后台刷新强制包裹 `@async.with_timeout_opt(swr_revalidate_timeout_ms, ...)`。
  - [x] `TASK-2.5`：**实现 `DevProxyEngine`、`JsNativeModuleEngine`（`#cfg(target="js")`）与包级 `SKILL.md`** — 完成开发服代理转发、JS 宿主原生 ESM `fetch` 零拷贝桥接（FFI 严守 `FixedArray`/`Bytes` 边界）、黑盒单测 `ssr_test.mbt` 及 `packages/ssr/SKILL.md`。
* **阶段验收门禁（Gate 2）**：
  * `moon -C packages/ssr check --target native --deny-warn`、`--target js --deny-warn`、`--target wasm --deny-warn` 全绿；
  * `moon -C packages/ssr test --target native`、`--target js`、`--target wasm` 全部通过（覆盖防串号旁路、`SingleFlight` 并发合并、4 层递归熔断、API 前缀 404 JSON 保护）；
  * 回写 `REQ-SSR-01` ~ `REQ-SSR-04` 状态。

---

### `PHASE-3`：纯原生 SSR 引擎 `packages/ssr-rabbita`（`unmbt/ciallo-ssr-rabbita`）

* **前置依赖**：`PHASE-2` 全部勾选完成
* **必读上下文**：
  * `packages/ssr/pkg.generated.mbti`
  * 通过 `moon fetch` / `moon ide doc` 核查 `moonbit-community/rabbita` 与 `moonbit-community/rabbita/html` 最新签名（严禁引入 `rabbita/server`）
* **原子任务清单**：
  - [x] `TASK-3.1`：**脚手架与依赖边界锁定** — 创建 `packages/ssr-rabbita`（`unmbt/ciallo-ssr-rabbita`，`supported_targets = "-all+native+js+wasm"`），登记 `moon.work` 与 `.changeset/config.json`，先落盘 `RabbitaPageEngine` 与 `#cfg(not(target="js"))` `RabbitaAppEngine` 的 `declare` 契约并通过三目标检查。
  - [x] `TASK-3.2`：**实现 HTML-Safe JSON 状态转义器与 `RabbitaPageEngine`** — 实现 `<`/`>`/`&`/`U+2028`/`U+2029` 单遍转义器（附 `"</script><script>alert(1)</script>"` 注入防御单测）、强类型异步 Loader + `@html.Html` 同步直出管线，以及 `WARREN_MODE`/`WARREN_CLIENT` 开发态脚本自动注入。
  - [x] `TASK-3.3`：**实现 `RabbitaAppEngine`（`native` + `wasm`）与 `SKILL.md`** — 在包内局部消化 `-alert_experimental` 封装 `@rabbita.App::render` Transcript 水合输出，确保外部调用方零编译警告；补齐三目标黑盒测试与 `packages/ssr-rabbita/SKILL.md`。
* **阶段验收门禁（Gate 3）**：
  * `moon -C packages/ssr-rabbita check --target native --deny-warn`、`--target js --deny-warn`、`--target wasm --deny-warn` 全绿；
  * `moon -C packages/ssr-rabbita test --target native`、`--target js`、`--target wasm` 全绿；`moon -C packages/ssr-rabbita bench --target native --build-only` 通过；
  * 回写 `REQ-SSR-05` 状态。

---

### `PHASE-4`：QuickJS 现代框架引擎 `packages/ssr-qjs`（`unmbt/ciallo-ssr-qjs`）

* **前置依赖**：`PHASE-2` 全部勾选完成
* **必读上下文**：
  * [`packages/data-core/pool/pool.mbt`](../packages/data-core/pool/pool.mbt)
  * [`packages/adapter-native/server.mbt`](../packages/adapter-native/server.mbt)
  * 本地 `unmbt/quickjs` 仓库（`E:\project\moonbit\justjavac\moonbit-quickjs`，`unmbt/release` 分支）下的 `moon.mod` 与 `src/core/pkg.generated.mbti`（若开发途中需扩展或调整 QuickJS C FFI 绑定，直接按 `0.3` 节流程修改 `unmbt/release` 分支并发测试包后更新依赖继续推进）
* **原子任务清单**：
  - [x] `TASK-4.1`：**脚手架与 `declare` 契约落盘** — 创建 `packages/ssr-qjs`（`unmbt/ciallo-ssr-qjs`，`supported_targets = "-all+native"`），登记 `moon.work` 与 `.changeset/config.json`，落盘 `QjsPoolOptions`、`EmbeddedQjsBundle`、`QjsSsrEngine` 契约并通过 `--target native` 桩检查。
  - [x] `TASK-4.2`：**编写宿主加速版 `wintertc_bootstrap.js`** — 实现轻量标准类外壳（`Headers`、`Request`、`Response`、`URL`、`URLSearchParams`、`TextEncoder`/`TextDecoder`、`ReadableStream`/`TransformStream`、`AbortController`、`crypto`）回调 `webstd` 原生函数，并内置单租约独占版 `node:async_hooks`（`AsyncLocalStorage`）虚拟模块。
  - [x] `TASK-4.3`：**实现 `QjsWorker` 租约池、微任务事件泵与并发 `fetch` 扇出** — 基于 `@pool.Pool[QjsWorker]` 封装独占租约；实现 `pending_fetches` 批量提取 + `@async.with_task_group` 并发 `loopback_fetch` 泵送；严格按 `Value -> Context -> Runtime` 顺序编写脏实例销毁钩子。
  - [x] `TASK-4.4`：**实现流式 `ReadableStream` 桥接与 `@aqueue.Queue` 异步回收闭环** — 对接 `Body::stream_with_cleanup`：正常 `EOF`/异常在异步 `next_chunk` 内直调 `pool.release(lease)`；同步 `cancel` 触发 `AbortController.abort` + `lease.mark_tainted()` 并经 `@aqueue.Queue` 投递至 `QjsSsrEngine` 的 `Lifecycle::run_background` 协程回收（无调度器时回退 `exec_ctx.wait_until`）。
  - [x] `TASK-4.5`：**双层超时、故障注入单测与 `SKILL.md`** — 落地单步同步 CPU `InterruptFlag`（`500ms`）+ 全链路异步 `@async.with_timeout_opt`（`5000ms`）；在 `ssr_qjs_test.mbt` 完成 `while(true){}` 死循环中断、`new Array(1e8)` OOM 隔离、`Promise.all` 并发内调、`AsyncLocalStorage` 20 并发零串台、以及流式断连 `PoolStats.in_use == 0` 必测用例；编写 `packages/ssr-qjs/SKILL.md`。
* **阶段验收门禁（Gate 4）**：
  * `moon -C packages/ssr-qjs check --target native --deny-warn` 与 `moon -C packages/ssr-qjs test --target native` 全绿；
  * 回写 `REQ-SSR-06` 状态。

---

### `PHASE-5`：单二进制打包器 `packages/ssr-qjs/cmd/ciallo-qjs-pack`

* **前置依赖**：`PHASE-4` 全部勾选完成
* **必读上下文**：
  * [`packages/gen/moon.mod`](../packages/gen/moon.mod)（参考 CLI `pkgtype(kind: "executable")` 与 `--check` 防漂移设计）
  * [`packages/kit-static/pkg.generated.mbti`](../packages/kit-static/pkg.generated.mbti)、[`packages/kit-compress/pkg.generated.mbti`](../packages/kit-compress/pkg.generated.mbti)
  * `E:\project\moonbit\justjavac\moonbit-quickjs`（`unmbt/release` 分支）：核对 `Context::compile`、`Context::write_object_bytecode` 与 `Runtime::set_bytecode_module_loader(..., rom_data=true)` 行为，如需定制 C 数组/ROM 常量池加载接口直接在该分支演进并发测试包
* **原子任务清单**：
  - [x] `TASK-5.1`：**实现 ESM 模块树预编译与 `rom_data=true` 字节码生成** — 在 `packages/ssr-qjs/cmd/ciallo-qjs-pack`（`pkgtype(kind: "executable")`，锁定同包 `unmbt/quickjs` 版本）实现扫描 `.mjs`/`.js` 目录，编译输出只读字节码与 `EmbeddedQjsBundle` 绑定代码，并在 `QjsSsrEngine::from_embedded` 验证多 Worker 共享零拷贝加载。
  - [x] `TASK-5.2`：**实现 `--assets-only` 预压缩静态资产代码生成与 `--check` 模式** — 支持扫描前端静态产物目录（含 Rabbita `client.js` 或 Vite/Nuxt `public`），计算强 `ETag` 与 `.gz` 预压缩载荷（及识别已有 `.br` 伴生文件），输出确定性排序的 `MemoryAssetSource` `.mbt` 文件，并支持 `--check` CI 防漂移校验。
* **阶段验收门禁（Gate 5）**：
  * `moon -C packages/ssr-qjs build --target native` 与打包往返集成测试（打包 -> `from_embedded` 渲染 -> `--check` 幂等比对）全部通过；
  * 回写 `REQ-SSR-07` 状态。

---

### `PHASE-6`：双轨全栈示例、全矩阵 CI 门禁与 `moonset` 发版就绪

* **前置依赖**：`PHASE-3` 与 `PHASE-5` 全部勾选完成
* **必读上下文**：
  * [`examples/shared-api/moon.mod`](../examples/shared-api/moon.mod)、[`examples/native-server/main.mbt`](../examples/native-server/main.mbt)、[`examples/cf-worker/worker.mbt`](../examples/cf-worker/worker.mbt)
  * [`.github/workflows/`](../.github/workflows/)
* **原子任务清单**：
  - [x] `TASK-6.1`：**构建 `examples/fullstack-rabbita`（`private = true`）** — 验证 Rabbita 纯 MoonBit 全栈应用在 `native` 单二进制、`js`（CF Workers / Bun）与 `wasm`（WASI P2）三端共享 `#ciallo.schema` API、SWR 缓存与客户端水合。
  - [x] `TASK-6.2`：**构建 `examples/fullstack-ssr`（`private = true`）** — 验证零 npm 依赖的现代前端 WinterTC 产物（含 Streaming Suspense `<template id="B:0">`、`AsyncLocalStorage` 与 `eden --target ts` `http://ciallo.internal` 内调）在 Native QuickJS 字节码池与 JS 原生 `JsNativeModuleEngine` 同源运行（真实 Nuxt 4 / Vinext 框架构建演示与兼容实测安排在 `PHASE-7`）。
  - [x] `TASK-6.3`：**基准测试与全仓门禁闭环** — 新增 `moon bench` 基准用例验证冷启动与直出延迟；运行全仓四目标 `moon check --deny-warn`、`moon fmt --check`、`moon info`、全量 `moon test`（Native + Node + Bun + Wasm）。
  - [x] `TASK-6.4`：**`moonset` 变更集与发布拓扑预演** — 生成 `.changeset/*.md` 记录 `webstd`、`ciallo` 及 3 个新增 SSR 公开模块变更，执行 `moonset doctor`、`moonset status --verbose` 与 `moonset publish --dry-run` 确保 30 个公开模块 DAG 拓扑顺序无误。
* **阶段验收门禁（Gate 6）**：
  * 全仓 30 个公开模块 + 5 个私有示例在各自目标后端零警告、零测试失败通过，`moonset doctor` 全绿，且 GitHub Actions 3 OS（Ubuntu / macOS / Windows）矩阵 CI 全绿。

---

### `PHASE-7`：真实 Nuxt 4 + Vinext（React 19）SSR 演示、QuickJS / JS 同源实测与兼容加固

* **前置依赖**：`PHASE-6` 全部勾选且 3 OS 矩阵 CI 全绿
* **目标定位**：用**真实生产框架构建产物**（而非零依赖手写 ESM 桩）端到端压测 `unmbt/ciallo-ssr-qjs`（QuickJS-NG `wintertc_bootstrap.js` + `ciallo-qjs-pack`）与 `unmbt/ciallo-ssr`（`JsNativeModuleEngine`），补齐真实框架依赖的 WinterTC 边角语义并固化双端同源演示。
* **必读上下文**：
  * [`packages/ssr-qjs/bootstrap.mbt`](../packages/ssr-qjs/bootstrap.mbt)、[`packages/ssr-qjs/host_bindings.mbt`](../packages/ssr-qjs/host_bindings.mbt)、[`packages/ssr-qjs/worker.mbt`](../packages/ssr-qjs/worker.mbt)
  * [`packages/ssr-qjs/pack/`](../packages/ssr-qjs/pack/)、[`packages/ssr/js_engine.mbt`](../packages/ssr/js_engine.mbt)
  * [`examples/fullstack-ssr/`](../examples/fullstack-ssr/)、[`.github/workflows/ci.yml`](../.github/workflows/ci.yml)
* **原子任务清单**：
  - [x] `TASK-7.1`：**Nuxt 4（Vue 3.5 + Nitro `cloudflare-module` / `base-worker`）真实 SSR 演示与同源实测** — 搭建可浏览器交互与双端一键启动的 Nuxt 4 全栈示例（[`examples/fullstack-nuxt/`](../examples/fullstack-nuxt/)，使用 `ciallo-gen eden --target ts` 经 `http://ciallo.internal` 调用 Ciallo API，覆盖 `useAsyncData` / Nitro `experimental.asyncContext` `unctx` `AsyncLocalStorage`、实时新增笔记、Cookie 旁路 SWR、Scalar `/docs` 与 `/_nuxt/*` 预压缩静态资产），使用 `bun` 构建 WinterTC Server Bundle（15 模块、`1.75 MB` 字节码）→ `ciallo-qjs-pack --c-out` 编译为 `rom_data=true` `.rodata` → 在 Native `QjsSsrEngine::from_embedded`（`bun run serve:native`）与 JS/Bun `JsNativeModuleEngine`（`bun run serve:bun`）上双端同源跑通首屏 SSR、`__NUXT_DATA__` 水合、SWR/Cookie 防串号与 `/_nuxt/*` 预压缩直出。
  - [x] `TASK-7.2`：**Vinext（React 19 `renderToReadableStream` + `<Suspense>`）真实 SSR 演示与流式同源实测** — 搭建可浏览器交互与双端一键启动的 Vinext / React 19 全栈示例（[`examples/fullstack-vinext/`](../examples/fullstack-vinext/)，包含真实 `<Suspense>` `<template id="B:0">` 异步数据边界、`"use client"` `PostComposer` 交互水合、`next/headers` `headers()`/`cookies()` `AsyncLocalStorage` 与 `Promise.all` 内调 Ciallo API），构建 WinterTC Server Bundle（57 模块、`2.72 MB` 字节码）→ `ciallo-qjs-pack --c-out` 打包 → 在 Native `QjsSsrEngine::from_embedded`（`bun run serve:native`）与 JS/Bun `JsNativeModuleEngine`（`bun run serve:bun`）上双端同源验证流式分块输出、客户端中途断连 `cancel` 后 `PoolStats.in_use == 0` 以及 SWR/Cookie 防串号。
  - [x] `TASK-7.3`：**`wintertc_bootstrap.js` 真实框架兼容补齐与回归单测** — 针对 Nuxt 4（Nitro）与 Vinext（React 19）在 QuickJS-NG 中实测暴露出的 Web API 缺口，补齐 `globalThis.AsyncLocalStorage` + `AsyncLocalStorage.snapshot()`/`bind()` + 原生 `async`/`await` 武装传播、WHATWG `ReadableStream` `pullAgain` / `type: "bytes"` BYOB / `tee()` / `pipeTo` 选项 / `Response.prototype.clone()`、`MessageChannel`/`MessagePort`、精确 UTF-8 边界 `TextEncoder.prototype.encodeInto` 与流式 `TextDecoder(..., { stream: true })`、`AbortSignal.any`/`timeout`、`DOMException`/`Event`/`EventTarget`/`Blob`、只读 `process.env`/`process.nextTick`、`Headers` 可迭代构造、`URL.canParse`，以及 `pump_promise_until_settled` 有界 `0ms` 宏任务优先调度（流式 `<Suspense>` 首包不阻塞于慢速 `fetch` 且防饥饿）与 `adapter-js` 流式 `cancel` `WriterError` 收敛；全部沉淀为 `packages/ssr-qjs/ssr_qjs_test.mbt` 确定性回归用例（10/10 全绿）。
  - [x] `TASK-7.4`：**独立框架 E2E CI Job、性能基线实测与变更集记录** — 新增独立 CI 工作流 [`.github/workflows/ssr-frameworks-e2e.yml`](../.github/workflows/ssr-frameworks-e2e.yml) 直接驱动 [`examples/fullstack-nuxt/`](../examples/fullstack-nuxt/) 与 [`examples/fullstack-vinext/`](../examples/fullstack-vinext/) 的 `bun run e2e`（单源驱动浏览器交互 Demo 与 E2E 门禁，独立本地 `moon.work` 与主仓 3-OS 纯 MoonBit `verify` 完全解耦）；实测 Native QuickJS（`--release`，`rom_data=true` C `.rodata`）vs Bun `JsNativeModuleEngine` 基线：**Nuxt 4.7.1** Native Worker 冷启动 `10ms`、冷 TTFB `5ms`、热 TTFB `4ms`（Bun 冷 `66.53ms` / 热 `14.82ms`）；**Vinext 1.4.7 / React 19.3.1 Streaming `<Suspense>`** Native Worker 冷启动 `7ms`、冷 TTFB `6ms`、热 TTFB `9ms`（6 流式分块，Bun 冷 `68.30ms` / 热 `8.01ms`，24 分块）；已补充 `.changeset/v04-phase7-real-framework-ssr.md` 与文档回写。
* **阶段验收门禁（Gate 7）**：
  * 真实 Nuxt 4 产物与真实 Vinext（React 19 `<Suspense>`）产物均在 Native `QjsSsrEngine::from_embedded`（`rom_data=true`）与 JS/Bun `JsNativeModuleEngine` 双端同源通过端到端渲染、内调 API 与流式取消测试；
  * `packages/ssr-qjs` 全量单测与 `--deny-warn` 全绿，主仓 3 OS 矩阵 CI 零回归。

---

## 6. 最终交付验收清单（Definition of Done Checklist）

> 所有阶段完成后，AI 智能体必须逐项核验并勾选以下量化 DoD 指标，全部为 `[x]` 方可视为本计划闭环交付：

- [x] **`DOD-1` 三端编译纯净度**：全仓 `moon check --target native|js|wasm|wasm-gc --deny-warn` 与 `moon fmt --check` 零警告通过；检查 `packages/ssr` 与 `packages/ssr-rabbita` 的 `--target js|wasm` 编译产物确保 **零 QuickJS C FFI 符号渗入**。
- [x] **`DOD-2` 流式取消与租约零泄漏**：模拟流式 SSR 分 5 块慢速输出期间并发打入 20 个请求，且半数客户端中途主动断连触发 `cancel`：断言 `AsyncLocalStorage` 零跨请求串台，且全部结束后 `QjsSsrEngine::pool_stats().in_use == 0`。
- [x] **`DOD-3` 恶意/故障脚本沙箱自愈**：在 `ssr-qjs` 中依次注入 `while(true){}` 死循环、`new Uint8Array(128 * 1024 * 1024)` 内存超限、以及自我 `fetch("http://ciallo.internal/self")` 死递归：断言死循环在 `500ms` CPU 时间片内被强制中断并自动销毁重建干净 Worker，递归超 `4` 层立即熔断返回结构化 `ProblemDetails`，后续正常请求 100% 恢复成功。
- [x] **`DOD-4` 防串号与防 XSS 安全铁律**：页面 Props 含 `"</script><script>alert(1)</script>"` 时输出 JSON 100% 转义为 `\u003c/script\u003e`；携带 `Cookie`/`Authorization` 或响应含 `Set-Cookie`/`Cache-Control: private` 的请求命中 `Swr` 规则时，共享 `KvStore` 写入次数严格为 `0`。
- [x] **`DOD-5` 性能基线达标**：`moon bench --target native --release` 实测 `RabbitaPageEngine` 同步直出 `25.51µs < 50µs`、`SsrBundle` SWR 内存 `KvStore` 命中（含路径归一化/`is_api_path`/`match_route_rule`/TTL 新鲜度校验）`16.75µs < 50µs`、`QjsSsrEngine::from_embedded`（`rom_data=true`）单 Worker 冷启动初始化 `926.33µs < 2ms`。
- [x] **`DOD-6` SDD 与发版治理闭环**：`ADR-017`、`docs/spec/requirements.md`（`REQ-LIFE-06` + `REQ-SSR-01..07`）、各新增公开包 `SKILL.md` 及 `.changeset/*.md` 全部就位，`moonset doctor` 与 `moonset status --verbose` 零异常。
- [x] **`DOD-7` 真实框架双端实测闭环（`PHASE-7`）**：真实 **Nuxt 4.7.1（Vue 3.5 / Nitro `cloudflare_module` + `unctx` ALS）** 与 **Vinext 1.4.7（React 19.3.1 Streaming `<Suspense>` + `next/headers` ALS）** 构建产物经 `ciallo-qjs-pack --c-out` 打包后，在 Native QuickJS 字节码池（Nuxt 冷启 `8ms` / 热 TTFB `< 3ms`，Vinext 冷启 `8ms` / 热 TTFB `5-8ms`）与 JS/Bun `JsNativeModuleEngine` 双端同源通过渲染、内调 `http://ciallo.internal` API、流式断连租约归零（`in_use == 0`）及独立 E2E CI（`.github/workflows/ssr-frameworks-e2e.yml`）验证。
