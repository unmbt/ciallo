# ADR-020: `v0.5` Wave 3 — `js/` 独立 pnpm Workspace 伴生生态包与 `ciallo-gen eden` TypeScript 运行时增强

- **状态**：Accepted
- **日期**：2026-12-11
- **关联规划**：原 `docs/v05-fullstack-dx-plan.md`（`TASK-11`..`TASK-12`，已完成并归档至 [`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)）

## 1. 背景

在 Wave 1 与 Wave 2 收敛完纯 MoonBit 侧的 SSR Loopback、D1Guard、OrmBundle、CfAssetsSource、BlobStore、`migrate embed`、`OpenApiDocsBundle` 与 `ciallo-qjs-pack` 联合打包后，全栈应用（`flow-board`、`examples/fullstack-vinext`）在 JavaScript / TypeScript 侧仍存在三类高频重复胶水：

1. **Vite + Vinext WinterTC SSR 构建插件样板（~180 行）**：每个 Vinext 全栈项目都在 `vite.config.ts` 中复制 `cialloWintertcShims()`（`node:fs`/`node:path`/`node:buffer`/`node:crypto` 虚拟模块）与 `cialloBundleSsrReact()`（`ssr`/`rsc` 环境 `noExternal: true`、`rolldownOptions.platform = "neutral"`、`external: ["node:async_hooks"]` 与 `workerd`/`worker`/`edge-light` resolve conditions）；
2. **Cloudflare Workers 本地测试 Harness 与 HTTP/进程测试胶水**：下游反复手写 `createD1Shim`（含 D1 100 绑定参数上限与 `batch` 原子事务）、`createMemoryR2Bucket`、`createStaticAssetsShim`、`applyMigrationsToD1Shim`、`CookieClient`（CookieJar + 自动 CSRF / `Sec-Fetch-Site` 同源头）与 `pickFreePort` / `withSpawnedServer`（含 Windows 文件句柄延迟清理容错）；
3. **前端 HTTP / RSC Loopback 通信层样板**：下游在 `ciallo-gen eden --target ts` 产出之上，仍需手写 RFC 9457 `ProblemDetails` 类型守卫、浏览器 CSRF Cookie 注入中间件钩子与 RSC `http://ciallo.internal` Cookie 透传 `fetch` 包装。

## 2. 决策

### 2.1 `js/` 独立 pnpm Workspace 物理隔离治理

- 在仓库 `js/` 目录下建立独立的 **pnpm workspace**（`js/pnpm-workspace.yaml`、`js/package.json`、`js/pnpm-lock.yaml`、`js/tsconfig.base.json`、`js/.gitignore`），统一使用 `pnpm` 执行依赖安装、构建、类型检查与测试（`pnpm --dir js install --frozen-lockfile`、`pnpm --dir js -r build`、`pnpm --dir js -r typecheck`、`pnpm --dir js -r test`）。
- **严格物理隔离**：不在仓库根目录放置 `package.json` 或 `pnpm-workspace.yaml`，也不将 `js/` 纳入根 `moon.work` 或 `.moonset/release-state.json`，确保 `moonset doctor`、`moonset status`、`moonset version` 与 `moonset publish` 零干扰、零 unmanaged manifest 警告。
- `js/` 下各包采用纯 TypeScript ESM 构建（`tsc` 输出 `dist/*.js` + `dist/*.d.ts`），零重度运行时依赖，测试基于 Node.js 22+ 内置 `node:test` 与 `node:sqlite` 直接驱动。

### 2.2 新增 `@unmbt/vite-plugin-ciallo`（`js/vite-plugin-ciallo`）

- 声明 `peerDependencies: { "vite": ">=6.0.0" }`，零运行时依赖。
- 导出：
  - `cialloWintertcShims(options?)`：提供 `node:fs`/`node:path`/`node:buffer`/`node:crypto` 虚拟模块（支持 `extraShims`、`exclude`、`ignoreEnvironments`），默认跳过 `client` 环境且始终保留 `node:async_hooks` 与 `node:module` 外部解析；
  - `cialloBundleSsrReact(options?)`：为 `ssr`/`rsc` 环境统一配置 WinterTC resolve conditions、`noExternal: true`、`rolldownOptions.platform = "neutral"` 与 `external: ["node:async_hooks", ...]`（支持扩展 `external`/`conditions`/`environments`）；
  - `cialloVinext(options?)`：一键组合 `cialloWintertcShims`、可选用户传入的 `vinext` 插件实例、`cialloBundleSsrReact` 及可选开发期 `apiProxyTarget` 代理配置。
- `examples/fullstack-vinext/vite.config.ts` 迁移至 `@unmbt/vite-plugin-ciallo`（10 行以内），通过本地 `file:../../js/vite-plugin-ciallo` 依赖联调并在 `ssr-frameworks-e2e` 中验证 Native QuickJS-NG + Bun 双端渲染。

### 2.3 新增 `@unmbt/ciallo-testing`（`js/ciallo-testing`）

- 零外部二进制与运行时依赖，兼容 Node.js 22.5+ 内置 `node:sqlite`（同时兼容 Bun）：
  - **Cloudflare Workers 本地 Harness**：
    - `createD1Shim(options?)`：严格对齐 `unmbt/ciallo-driver-d1` 协议（`prepare`/`bind`/`raw({ columnNames })`/`all`/`first`/`run`/`batch`/`exec`/`close`），默认强制 100 绑定参数上限（抛出含 `D1_MAX_BIND_PARAMS_EXCEEDED` 错误）并在 `batch` 中使用 `BEGIN IMMEDIATE ... COMMIT` / `ROLLBACK` 保证原子性；
    - `applyMigrationsToD1Shim(d1, source)`：支持迁移目录路径（兼容 Wrangler `<ver>_<name>.sql` 与 `.up.sql` 排序、忽略 `.down.sql`）或内存 SQL 列表；
    - `createMemoryR2Bucket()`：严格对齐 `unmbt/ciallo-blob` `R2BlobStore`（`put`/`get`/`head`/`delete`/`list`，防御性字节拷贝，`httpMetadata.contentType` 保真）；
    - `createStaticAssetsShim(rootDir, options?)`：基于 `node:fs` + Web 标准 `Response`，严格对齐 `unmbt/ciallo-js` `CfAssetsSource`（`realpath` 路径穿越防护、`404` 穿透 SSR、MIME/ETag/304/Immutable Cache-Control）。
  - **HTTP Cookie / CSRF 测试客户端**：
    - `CookieClient`：内置 RFC 6265 CookieJar（支持 `getSetCookie()`、Path/Expires/Max-Age 删除），支持可配置 `csrfCookieNames`（默认 `["__Host-csrf", "csrf_token"]`）、`csrfHeaderName`（默认 `"x-csrf-token"`）、`csrfEndpoint` 自动预取与 `sec-fetch-site: same-origin` / `origin` 同源防伪头注入。
  - **子进程编排与清理**：
    - `pickFreePort(host?)`、`withSpawnedServer(options, fn)`（提前退出快速失败、捕获日志尾部、SIGTERM→SIGKILL 优雅/强杀、Windows `EBUSY`/`EPERM` 退避重试文件清理）及 `removeWithRetry(path, options?)`。

### 2.4 `unmbt/ciallo-gen` `eden --target ts` 可选运行时增强（`--with-runtime`）

- 为保持既有纯生成契约与全部 `--check` 快照 100% 向后兼容，`generate_eden_ts` 新增默认关闭的可选标签参数：
  - `pub fn generate_eden_ts(openapi_json : Json, with_runtime~ : Bool = false) -> String raise GenError`
- CLI `ciallo-gen eden` 新增 `--with-runtime` 开关（仅允许配合 `--target ts`，配合 `--target mbt` 时显式报错）。
- 当 `with_runtime=true` 时，生成的 TypeScript SDK 额外包含并通过 `tsc --strict` 校验：
  - `isProblemDetails` / `parseProblemDetails` / `readProblemDetails` / `isCialloHttpError`；
  - SSR 安全的 `readBrowserCookie`；
  - `ClientOptions` 扩展 `credentials`、`csrfCookieNames`、`csrfHeaderName`、`getCsrfToken`、`onRequest`、`onResponse` 钩子，并导出 `createCialloClient` 别名；
  - `createSsrFetch({ baseUrl, getCookie, defaultHeaders, fetch })` RSC Loopback `fetch` 辅助。

## 3. 后果与约束

- `ci.yml` 新增独立 `js-workspace` 任务运行 `pnpm --dir js install --frozen-lockfile && pnpm --dir js -r build && pnpm --dir js -r typecheck && pnpm --dir js -r test`，并扩展 `typecheck-eden-ts` 覆盖 `--with-runtime` 生成产物；
- `ssr-frameworks-e2e.yml` 监听 `js/vite-plugin-ciallo/**` 并在 Vinext E2E 前通过 `pnpm` 构建 `js/` workspace；
- 面向 MoonBit 模块 `unmbt/ciallo-gen` 的改动继续通过 `.changeset/v05-wave3-fullstack-dx.md` 记录，JS 伴生包独立演进发版。
