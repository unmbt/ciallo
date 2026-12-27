# ADR-029: V8 Native SSR 引擎（`unmbt/ciallo-ssr-v8`）与引擎无关 WinterTC 公共层（`unmbt/ciallo-ssr-wintertc`）

- **状态**：Accepted
- **日期**：2026-12-27
- **关联议题 / 文档**：[ADR-017](./017-dual-track-ssr-rabbita-and-quickjs.md)、`unmbt/v8@0.1.0`

---

## 1. 背景与动因

ADR-017 落地了双轨三端 SSR 架构（纯 MoonBit `ciallo-ssr-rabbita` + Native QuickJS-NG `ciallo-ssr-qjs`）。QuickJS-NG 具备极致的单二进制轻量体积（<1 MB）和确定性冷启动（~1.17 ms），但在以下生产场景存在物理瓶颈：

1. **大组件树渲染吞吐**：QuickJS-NG 为纯解释器，无 JIT 加速，大页面（500+ 节点 React 19 / Vue / Nuxt 4 / SvelteKit SSR）单请求耗时进入毫秒级；
2. **现代 Web/ECMA 标准完备性**：复杂国际化应用依赖完整 ICU `Intl`（`Intl.DateTimeFormat` / `Intl.NumberFormat`），部分前端库依赖 `WebAssembly` 或原生 `.ts` 服务端入口（要求精确堆栈行号）；
3. **代码重复治理**：若直接新增 V8 SSR 引擎而不抽象公共层，将与 `packages/ssr-qjs` 重复约 2,000 行 WinterTC JS Bootstrap、OS CSPRNG 熵源、WHATWG URL 解析与并发 `fetch()` HTTP 桥接代码。

同时，`unmbt/v8@0.1.0` 已发布预编译 `libv8_monolith`（V8 15.9.128.73，含 TurboFan JIT、内嵌 ICU `Intl`、`WebAssembly`、纯 MoonBit `ts-strip`、Heap Snapshot、ESM Module Code Cache、高层 `V8Value` 操作与三平台 `--consumer` 配置）。

---

## 2. 核心架构决策

### 2.1 多态边界保持在 `@ssr.SsrEngine`，不下沉通用 `JsEngine` Trait

- `QjsSsrEngine`（解释器、`InterruptFlag`、严格 `Value -> Context -> Runtime` 销毁、`rom_data` 跨平台字节码）与 `V8SsrEngine`（JIT、原子引用计数、不可捕获 `TerminateExecution`、进程内 Heap Snapshot、ESM Module Code Cache、原生 `.ts` 擦除）底层模型差异显著。
- 维持顶层引擎并列（`QjsSsrEngine` / `V8SsrEngine` 均实现 `@ssr.SsrEngine`、`@runtime.Lifecycle`、`@runtime.HealthCheck`）+ 底层共享纯逻辑与 WinterTC 公共层，避免强行最小公约数抽象带来的间接开销和特性折损。

### 2.2 抽离引擎无关公共层 `packages/ssr-wintertc`（`unmbt/ciallo-ssr-wintertc`）

- 零 QuickJS、零 V8 依赖（`supported_targets = "-all+native"`），加入根 `moon.work` 与常规 CI。
- 统一迁移并共享：
  1. **两阶段 WinterTC JS Bootstrap**：
     - `wintertc_snapshot_js`（Phase 1，纯 JS，完全兼容 V8 `create_snapshot()`）：不在顶层读取 `globalThis.__ciallo_host`，暴露一次性自毁入口 `globalThis.__ciallo_init_host(rawHost)`，调用后冻结宿主绑定、删除 `__ciallo_init_host` 与 `__ciallo_host` 并直接返回私有内部桥接对象（`__ciallo_runtime` 从不挂上 `globalThis`）；
     - `wintertc_bootstrap_js`（单次求值版，兼容 QuickJS 预编译字节码）；
     - `node_async_hooks_esm_source`（虚拟 `"node:async_hooks"` `AsyncLocalStorage` 模块）。
  2. **统一 OS CSPRNG 熵源与 WHATWG URL 工具**：C 符号统一命名为 `ciallo_wintertc_random_fill`，避免 `ssr-qjs` 与 `ssr-v8` 同进程链接时符号冲突；
  3. **HTTP / SubFetch 并发编排工具**：`headers_to_json`、`parse_js_response_headers`、`build_js_request_url`、`is_loopback_target`、`compute_slice_budget`、`execute_single_subfetch`、`execute_fetches_concurrently` 与全部安全上限常量。
- `packages/ssr-qjs` 改为依赖 `unmbt/ciallo-ssr-wintertc`，公开 `.mbti` 保持 100% 零破坏兼容。

### 2.3 严格依赖隔离与独立工作区治理（`packages/ssr-v8`）

- `unmbt/ciallo`、`unmbt/ciallo-ssr`、`unmbt/ciallo-ssr-wintertc`、`unmbt/ciallo-ssr-qjs` **绝不**依赖 `unmbt/v8`，确保不需要 V8 的用户与常规 PR CI 零下载/零 C++20 链接成本。
- `packages/ssr-v8`（`unmbt/ciallo-ssr-v8`，`supported_targets = "-all+native"`）采用独立 `packages/ssr-v8/moon.work` + 独立三平台 CI 工作流（`.github/workflows/ssr-v8.yml`，含 `actions/cache@v4` 缓存预编译 `v8-15.9.128.73`）。
- 仓库内 `packages/ssr-v8/moon.pkg`（以及 V8 示例消费者 `moon.pkg`）强制保持平台无关，严禁提交 `fetch_v8.mbtx --consumer` 写入的本机绝对路径（由 `scripts/lint-workflows.mbtx` 自动拦截）。
- **发版版本同步门禁**：由于 `packages/ssr-v8` 位于独立 `moon.work`、`moonset version` 不会自动改写其 `moon.mod`，`scripts/lint-workflows.mbtx` 强制校验所有独立公开包的内部 `unmbt/ciallo-*` 依赖版本必须与根工作区当前版本严格一致（且同步校验 `.github/workflows/ssr-v8.yml` 路径触发器与 `CHANGELOG.md`）；Release PR 合并前须同步更新 `packages/ssr-v8/moon.mod`、`version` 与 `CHANGELOG.md`，并在 `unmbt/ciallo-ssr-wintertc` 发布至 mooncakes.io 后随发 `unmbt/ciallo-ssr-v8`。

### 2.4 冷启动与安全策略

- **进程内预热（不生成跨平台 `.rodata`）**：V8 Heap Snapshot 与 Code Cache 绑定 V8 版本、CPU 架构与编译宏；`V8SsrEngine::on_start()` 在进程内生成一份 WinterTC Heap Snapshot（`enable_snapshot=true`）及同快照上下文编译的 ESM Module Code Cache（`enable_code_cache=true`），供 `Pool[V8Worker]` 全生命周期与 Worker 轮换共享复用。
- **双层超时 + OOM 自愈 + 流式零泄漏**：单 CPU 片 `timeout_ms` 看门狗终止（`ExecutionTerminated` -> `504 RenderTimeout`）、堆/ArrayBuffer 超限（`OutOfMemory` / 超大 TypedArray 分配 -> `503 MemoryLimitExceeded`）均强制 `lease.mark_tainted()` 销毁 Isolate；流式响应复用 `Body::stream_with_cleanup` + `@aqueue.Queue` 异步回收闭环。
- **`load_esm` 顶层 `await` 缓存边界**：沿用 `unmbt/v8@0.1.0` 安全不变量，仅同步 settled 且无报错的模块图自动提交至 Context 统一静/动态模块缓存（标准同步导出 `default.fetch` 的 SSR bundle 自动共享静态与动态 `import()` 单例）。

---

## 3. 实测对比基线（Windows x64 MSVC `--release`）

| 指标 | `QjsSsrEngine` (QuickJS-NG) | `V8SsrEngine` (V8 15.9 JIT) | 选型指引 |
| :--- | :---: | :---: | :--- |
| Worker 冷启动 | **1.17 ms** (`rom_data` 字节码) | **1.90 ms** (Snapshot + Code Cache；裸启动 2.48 ms) | 极速冷启动/极小二进制选 QuickJS |
| 轻量页面 SSR (`light_html`) | 108.00 µs | **61.66 µs** (**1.75x**) | 高频 API/SSR 网关优先 V8 |
| 500 节点 HTML 树 SSR (`tree_500_nodes`) | 6.78 ms | **600.89 µs** (**11.28x**) | 重型 React/Vue/Nuxt SSR 强烈推荐 V8 |
| 内嵌 ICU `Intl` / `WebAssembly` / 原生 `.ts` | 需外部 polyfill / 预编译 | **原生开箱即用（1:1 `.ts` 行号）** | 国际化/TS 直出/Wasm 优先 V8 |
| 二进制与接入成本 | <1 MB，零外部库 | ~29–62 MB 预编译 `libv8_monolith` + 一步 `--consumer` | 嵌入式/轻量 CLI 选 QuickJS |

### 3.1 真实全栈框架 E2E 实测（`examples/fullstack-nuxt` vs `examples/fullstack-vinext`）

- **`examples/fullstack-nuxt`（Nuxt 4 + Vue 3.5 + Nitro，`QjsSsrEngine` `.rodata` 单二进制）**：`cold_start_ms=8`，`ttfb_cold_ms=7`，`ttfb_warm_ms=4`（对比 Bun `64.39 ms` / `12.29 ms`）；
- **`examples/fullstack-vinext`（Vinext + React 19.3.1 RSC + `<Suspense>` 流式，59 个 Vite ESM 模块，`V8SsrEngine` Snapshot + Code Cache）**：`cold_start_ms=114`，`ttfb_cold_ms=44`，`ttfb_warm_ms=6`，`stream_chunks=6`（对比 Bun `78.60 ms` / `9.86 ms`），完整验证 `<template id="B:0">` 流式注水、`cookies()`/`headers()` `AsyncLocalStorage` 隔离、并发 `http://ciallo.internal` loopback `fetch` 与流中取消零租约泄漏（`pool_stats().in_use == 0`）。
