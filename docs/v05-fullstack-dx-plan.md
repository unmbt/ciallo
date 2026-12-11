# unmbt/ciallo v0.5 全栈研发体验深化计划（Fullstack DX Plan — Round 2）

> **基线状态**：已承接此前三波全栈 DX 增强（`JsNativeModuleEngine` ALS Loopback、`D1GuardDriver`、双模 `OrmBundle`、`JsEnv` / `CfAssetsSource`、`QjsSsrEngine::ssr_bundle`、SQLite 自动建父目录、`unmbt/ciallo-blob`、`ciallo-gen migrate embed`、`OpenApiDocsBundle`、联合 `ciallo-qjs-pack`、`@unmbt/vite-plugin-ciallo`、`@unmbt/ciallo-testing` 与 `eden --with-runtime`），并在 `unmbt/flow-board` 四运行时（Native+SQLite / Bun / Node / Cloudflare Workers+D1+R2）全链路联调通过  
> **问题来源**：`unmbt/flow-board` 完成第一轮减负与真机浏览器实测后，进一步暴露出的**类型安全断层**（如手写 `apiFetch<TaskCardDto>` 与后端 `TaskDetailResp` 错配引发页面崩溃）以及剩余高频框架胶水代码  
> **当前状态**：`Completed (ciallo)`（Wave 1–3 在 `unmbt/ciallo` 全部落盘并通过全量门禁，下游 `unmbt/flow-board` 迁移按第 6 节独立推进）

---

## 0. 背景与上下游职责边界

### 0.1 痛点综述

完成第一轮基础设施上收后，`flow-board` 已清空 8 个纯胶水文件，但对照真实开发与浏览器联调体验，仍存在 6 类所有全栈项目都会反复遇到的体验断层与样板代码：

1. **前端强类型 Eden Client 落地断层（P0 — 直接导致线上/运行期崩溃）**：
   - `ciallo-gen eden --target ts --with-runtime` 已生成完整的强类型 `createCialloClient`，但业务组件仍被迫手写无类型校验的 `apiFetch<T>(...)`（导致 `PATCH /api/v1/tasks/:id` 实际返回 `TaskDetailResp` 却被误标成 `TaskCardDto`，运行期渲染直接白屏）；
   - 根因在于生成的 Client 缺少三块“最后一公里”能力：
     - 非 2xx 强制 `throw CialloHttpError`，缺少面向 UI 组件的判别联合 `safe` 调用形态（`{ ok: true, status, data } | { ok: false, status, problem }`）；
     - `ClientOptions` 仅从 `document.cookie` 读 CSRF，缺少 `csrfEndpoint` 自动兜底拉取与缓存；
     - `multipart/form-data` 上传与二进制下载接口被生成为 `Promise<unknown>` 且硬调 `resp.json()`，无法直接传入 `FormData` 或获取 `Response` / `Blob`。
2. **Session + CSRF 签发与轮换未闭环（P0）**：
   - `CsrfBundle` 目前仅负责“请求拦截校验”，但业务路由（如 `flow-board/packages/app/routes_auth.mbt`）仍不得不层层透传 `csrf_secret`、`csrf_cookie`、`secure_cookies`，手写 ~40 行 `issue_csrf_for_ctx`（查 `session_key.peek_id()`、验旧 token、造 nonce、签 cookie），且每次登录/注册 `sess.regenerate()` 后易漏掉旋转 CSRF；
   - `app.mbt` 仍需手写 `normalize_32_bytes`（把任意长度密钥 SHA-256 归一化为 32 字节供 `SessionOptions.keys`）以及 `__Host-` Cookie 前缀切换。
3. **Web 路由高频样板缺少一级辅助（P1）**：
   - `Context` 有 `param -> String?` 与 `param_as`，但缺 `require_param -> String raise HttpError`，业务仓需自建 `require_param`；
   - 单文件 multipart 上传（`routes_sync_search_blobs.mbt` L131-198）需手写 ~70 行分片循环、排空剩余分片、`sanitize_filename` 与 413 映射；
   - 安全附件下载需反复手拼 `X-Content-Type-Options: nosniff`、`Content-Disposition: attachment; filename="..."` 与文件名清洗；
   - `require_auth_guard` 本质是通用的“校验指定 `ContextKey[T]` 存在并附加 `Cache-Control`”守卫。
4. **ORM `IN (...)` 命名参数批量拼接繁琐（P1）**：
   - `chunk_by_bind_limit` 与 `sql_placeholders` 已合入，但 `raw_exec` 仅支持命名参数（`:p1`），导致 `collab_repo.mbt`、`task_repo.mbt` 中仍有 10+ 处手写 `named_placeholders(chunk.length(), start=3)` + 循环 `params.push(...)`，以及 `db_helpers.mbt` 里的 `text_params` / `exec_query` 包装。
5. **全栈单测起手式重复（P1）**：
   - 每个全栈项目都要在 `app_test.mbt` 重写 ~30 行 `MockSsrEngine`；
   - 8 个测试文件重复写同一段 12 行“开内存 SQLite → 套 `D1GuardDriver` → 执行 `apply_migrations` → `defer sqlite.close()`”。
6. **跨平台构建/生成脚本与工具分发耦合（P2）**：
   - `scripts/{gen-contracts,build-native,build-js,build-cf}.mjs` 4 个脚本重复封装 Windows `spawnSync` 与查找 `../ciallo/_build/...` 产物的路径，[flow-board/moon.mod](../../flow-board/moon.mod) 亦硬编码了 `../ciallo/_build/wasm/.../ciallo-gen.wasm`；
   - `js/` 伴生 npm 包目前尚无自动化发版工作流，阻碍下游彻底脱离同级 `../ciallo` 目录独立运行。

### 0.2 明确留在下游的部分（边界守卫 / Non-Goals）

以下业务域内容**严禁上收**，必须留在下游业务仓库（如 `flow-board`）：

- 业务领域模型与规则（`packages/domain/`：RBAC 矩阵、LexoRank 排序）；
- 业务表 SQL、业务仓储与业务 FTS5 投影（`packages/repo/{*_repo,fts}.mbt`）；
- 业务级端口与实现（`packages/ports/{AuthActor,RealtimeHub}`、`SqlLeaseRealtimeHub`）；
- 前端业务组件与业务输入解析器（`frontend/components/*`、`frontend/lib/quick-parse.ts`）。

---

## 1. 总体分批路线与任务矩阵

按 **“先消除运行期类型/安全隐患 → 再收敛路由/ORM/测试高频样板 → 最后补齐统一 CLI 与 npm 发版闭环”** 分 3 个 Wave 推进：

| Wave | Task | 优先级 | 归属 `ciallo` 模块/目录 | 消除的下游痛点与样板 |
| :--- | :--- | :--- | :--- | :--- |
| **Wave 1** | `TASK-01` | **P0** | `packages/gen/eden_ts.mbt` | 前端手写 `apiFetch<T>` 导致契约错配白屏；补 `safe` Client、`csrfEndpoint`、multipart/binary 支持 |
| **Wave 1** | `TASK-02` | **P0** | `packages/kit-security/{http_guards.mbt,session.mbt}` | `routes_auth.mbt` 40 行手写 CSRF 签发/轮换、`app.mbt` `normalize_32_bytes` 与 `__Host-` 前缀样板 |
| **Wave 2** | `TASK-03` | **P1** | `packages/ciallo/core/`、`packages/ciallo/exports.mbt` | 手写 `require_param`、70 行 multipart 上传循环、附件下载安全头样板、`require_auth_guard` |
| **Wave 2** | `TASK-04` | **P1** | `packages/orm/query/{batch_and_cursor.mbt,query.mbt}` | `collab_repo.mbt` / `task_repo.mbt` 10+ 处 `named_placeholders` + `p1..pN` 循环与 `text_params` |
| **Wave 2** | `TASK-05` | **P1** | `packages/ssr/`、`packages/migrate/` | `app_test.mbt` 手写 `MockSsrEngine`；8 个测试文件重复写内存 SQLite + `D1GuardDriver` + 迁移初始化 |
| **Wave 3** | `TASK-06` | **P2** | `js/ciallo-cli/`（或扩展 `packages/gen`）+ `.github/workflows/` | 4 个重复 `.mjs` 构建脚本、硬编码 `../ciallo/_build/...` 路径，以及 `js/` npm 伴生包自动化发版缺失 |

### 全局执行与验收红线（每个 Task 必须满足）

1. 严格遵守 [AGENTS.md](../AGENTS.md) 中的 MoonBit v1.0.0-rc1+ 语法红线（`Int32`/`UInt32`/`T?`、`Type::Type(...)`、`pub(open) trait` 带 `fn`、`extern "js"` 边界仅用 `FixedArray[T]` / `Bytes`、严禁 Tier 2 反向依赖 Tier 0/1，严禁破坏模块 DAG）。
2. 公共 API 变更须先同步到 `docs/spec/`；新增独立包或工具链工作流须补齐对应 ADR（从 `ADR-021` 起递增编号）。
3. 每个受影响模块全量通过：
   - `moon fmt --check`
   - `moon info`
   - `moon check --deny-warn`
   - `moon test`（覆盖模块声明的全部目标，JS 目标同时跑 Node.js 与 Bun）
4. 面向公开 MoonBit 模块的改动通过 `.changeset/*.md` 记录，**严禁手改版本号或 `.moonset/release-state.json`**；`js/` 下 npm 包仍维持 **pnpm workspace** 独立治理。

---

## 2. Wave 1：端到端类型安全与认证/CSRF 闭环（P0）

### - [x] `TASK-01` [P0] `ciallo-gen eden --target ts` 增强：`safe` Result Client、`csrfEndpoint` 自动兜底与 Multipart/Binary 支持

- **定位**：`packages/gen/eden_ts.mbt`、`packages/gen/eden_ts_test.mbt`、`packages/ciallo/openapi/`（如需补齐 multipart/binary OpenAPI 响应标注辅助）
- **现状痛点**：
  - `createCialloClient` 默认在非 2xx 时抛出 `CialloHttpError`，导致 React/UI 组件仍倾向手写无类型校验的 `apiFetch<T>`，进而产生 `PATCH /api/v1/tasks/:id` 把 `TaskDetailResp` 误当 `TaskCardDto` 的静默类型错误；
  - `ClientOptions` 仅读取浏览器已有的 CSRF Cookie，首次未建 Cookie 时无法像 `http.ts` 一样自动请求 `csrfEndpoint` 获取并缓存；
  - `uploadAttachment`（`multipart/form-data`）与 `downloadAttachment`（二进制字节流）均生成为 `Promise<unknown>` 并调用 `resp.json()`，无法直接通过生成客户端调用。
- **接口设计与改造步骤**：
  1. **Result 风格安全调用形态（`--with-runtime` 模式）**：
     - 导出通用判别联合类型与包装函数：
       ```ts
       export type ApiResult<T> =
         | { ok: true; status: number; data: T }
         | { ok: false; status: number; problem: ProblemDetails };
       ```
     - 在 `createClient` 返回对象上提供 `safe` 命名空间（或在 `ClientOptions` 支持 `safe` 包装器 `createSafeClient` / `client.safe.<op>(...)`），底层统一捕获 `CialloHttpError` 及网络错误并兜底为标准 `ProblemDetails`，**100% 复用生成的入参与返回值类型**，使组件调用 `client.safe.updateTask({ params: { taskId }, body })` 在编译期即锁定 `res.data` 为 `TaskDetailResp`。
  2. **`csrfEndpoint` 自动拉取与缓存**：
     - `ClientOptions` 新增可选配置：
       ```ts
       csrfEndpoint?: string;
       csrfTokenField?: string; // 默认 "csrf_token"
       ```
     - 发送不安全方法（`POST`/`PUT`/`PATCH`/`DELETE`）且未显式传 `csrfHeaderName` 时：先查 `getCsrfToken` → 再查 `readBrowserCookie(csrfCookieNames)` → 再查内存缓存 → 若配置了 `csrfEndpoint` 则自动 `GET` 一次并缓存 token（带并发去重 Promise，避免并发请求重复拉取）。
     - 同步提供 `setCachedCsrfToken(token: string)` 供 `/bootstrap` 等场景直接预热。
  3. **Multipart 上传与二进制/非 JSON 响应处理**：
     - `requestRaw` 支持 `body instanceof FormData`（不强设 `content-type: application/json`，交由浏览器/Fetch 自动附加 boundary）；
     - 解析 OpenAPI `requestBody.content`：若为 `multipart/form-data` 生成 `body: FormData`；若 `responses` 的 `2xx` 内容类型为非 JSON（如 `application/octet-stream`、无 `application/json` 或声明 `format: binary`），生成返回 `Promise<Response>`（或 `Promise<Blob>`）而非强调 `resp.json()`。
     - 保持 `with_runtime=false` 默认输出向后兼容（字节级不变）。
- **验收标准**：
  - `packages/gen` 补充快照与边界单测，覆盖 `client.safe.*` 类型签名、`csrfEndpoint` 自动拉取与并发去重、`FormData` 请求体与二进制响应；
  - `flow-board/frontend` 将 `TaskDetailDrawer.tsx`、`BoardWorkspace.tsx` 等核心调用切换至生成的 `client.safe.*`，消除手写 `apiFetch<T>` 强转，并通过 `tsc --noEmit` 与全套 E2E。

---

### - [x] `TASK-02` [P0] `unmbt/ciallo-security` 补齐 `CsrfBundle` 上下文签发/轮换与 Session 密钥/Cookie 辅助

- **定位**：`packages/kit-security/{http_guards.mbt,session.mbt}`、`packages/kit-security/session_sid_csrf_proxy_test.mbt`
- **现状痛点**：
  - `CsrfBundle` 只拦截不签发，下游 auth 路由（`flow-board/packages/app/routes_auth.mbt`）必须到处透传 `csrf_secret`、`csrf_cookie`、`secure_cookies` 并手写 40 行 `issue_csrf_for_ctx`；
  - `SessionOptions` 严格要求 32 字节密钥，每个应用都得手写 `normalize_32_bytes` 和 `if secure_cookies { "__Host-..." } else { "..." }`。
- **接口设计与改造步骤**：
  1. **`CsrfBundle` 注入请求级 `CsrfIssuer`（或直接提供上下文函数）**：
     - 在 `packages/kit-security` 新增 `pub struct CsrfIssuer` 与 `pub let csrf_issuer_key : @runtime.ContextKey[CsrfIssuer]`（由 `CsrfBundle::install` 通过 `app.provide` 自动注册，读取 `CsrfOptions` 中的 `secret`、`cookie_name`、`bind_session`、`cookie_secure` / `same_site`）；
     - 提供两个开箱便捷函数：
       ```moonbit
       pub fn ensure_csrf(
         ctx : @core.Context,
         force_rotate~ : Bool = false,
       ) -> String raise @core.HttpError

       pub fn rotate_csrf(ctx : @core.Context) -> String raise @core.HttpError
       ```
     - 行为契约：
       - 若 `CsrfOptions.bind_session == true`，自动从 `ctx.get(session_key)` 读取 `sess.peek_id().unwrap_or("")`；
       - `!force_rotate` 时先校验 `ctx.cookie(cookie_name)` 是否合法且匹配当前 `session_id`，合法则直接复用返回，避免重复写 `Set-Cookie`；
       - 否则用 `kit-security` 内置的跨目标 CSPRNG（`entropy_*.mbt`）生成高熵随机 nonce，签发 token 并写入 `ctx.set_cookie(...)` 返回（不再需要下游手动传 `clock` 或 `ULID` 生成器）；
       - 为 `CsrfOptions` 补齐可选字段 `cookie_secure~ : Bool = false`、`cookie_same_site~ : @http.SameSite = @http.SameSite::Lax`（保持现有调用点 100% 兼容）。
  2. **Session 密钥归一化与 `__Host-` Cookie 命名辅助**：
     - `pub fn derive_session_key(raw : BytesView) -> @config.Secret[Bytes]`：长度恰好 32 字节直接封装，否则通过 SHA-256 派生 32 字节密钥；
     - `pub fn host_cookie_name(base : String, secure~ : Bool) -> String`：`secure=true` 返回 `"__Host-\{base}"`（若已含前缀不重复拼接），`secure=false` 返回 `base`。
- **验收标准**：
  - `packages/kit-security` 单测覆盖：① 匿名请求 `ensure_csrf` 首次签发 + 二次幂等复用；② `sess.regenerate()` 后 `rotate_csrf` 强制旋转且旧 token 失效；③ 未配置 `CsrfBundle` 时调用 `ensure_csrf` 返回明确 `500`；④ `derive_session_key` 32B 直通与非 32B SHA-256 派生；⑤ `host_cookie_name` 幂等性；
  - 通过 `native`、`js`、`wasm` 三目标 `moon test --deny-warn`。

---

## 3. Wave 2：核心路由、ORM 批量 SQL 与全栈测试体验收敛（P1）

### - [x] `TASK-03` [P1] `packages/ciallo/core` 补齐 `require_param`、`read_uploaded_file`、`attachment_response` 与 `require_key_guard`

- **定位**：`packages/ciallo/core/{context.mbt,guards.mbt}`、`packages/ciallo/exports.mbt`
- **现状痛点**：
  - 业务路由中高频出现 4 类样板：`require_param(ctx, "id")`、70 行单文件 multipart 上传解析循环、带 `nosniff` + `Content-Disposition` 的附件下载响应、以及按 `ContextKey` 鉴权的 `require_auth_guard`。
- **接口设计与改造步骤**：
  1. **路径参数必填辅助**：
     ```moonbit
     #callsite(autofill(loc))
     pub fn Context::require_param(
       self : Context,
       name : StringView,
       loc~ : SourceLoc,
     ) -> String raise HttpError
     ```
     缺失或为空字符串时抛出 `HttpError::bad_request("missing path param '\{name}'", loc~)`。
  2. **单文件 Multipart 上传辅助**：
     ```moonbit
     #derive(Eq, @debug.Debug)
     pub(all) struct UploadedFile {
       field_name : String
       file_name : String
       content_type : String
       data : Bytes
     }

     #callsite(autofill(loc))
     pub async fn Context::read_uploaded_file(
       self : Context,
       field~ : String = "file",
       fallback_any_file~ : Bool = true,
       default_file_name~ : String = "upload.bin",
       max_bytes~ : Int64 = 10_485_760L,
       max_parts~ : Int32 = 8,
       loc~ : SourceLoc,
     ) -> UploadedFile raise HttpError
     ```
     - 内部复用 `self.multipart_reader(limits=...)`：匹配首个 `part.name == field`（或 `fallback_any_file && part.filename is Some(_)`）的分片，使用 `safe_filename` / `@http.sanitize_filename` 清洗文件名，读满后**自动 drain 其余分片**防止连接泄漏；
     - 缺少 `multipart/form-data` 或无匹配分片抛出 `HttpError::bad_request`，超限抛出 `HttpError::payload_too_large(max_bytes)`。
  3. **安全附件下载响应辅助**：
     ```moonbit
     pub fn Context::attachment_response(
       self : Context,
       filename~ : String,
       content_type~ : String = "application/octet-stream",
       data~ : Bytes,
       inline_disposition~ : Bool = false,
     ) -> @http.Response
     ```
     自动执行 `@http.sanitize_filename`、拒绝含 CR/LF 的 `content_type`、强制附加 `X-Content-Type-Options: nosniff` 与 `Content-Disposition: attachment|inline; filename="..."`。
  4. **通用上下文键守卫**：
     ```moonbit
     pub fn[T] require_key_guard(
       key : @runtime.ContextKey[T],
       cache_control? : String,
     ) -> EarlyHook
     ```
     先应用可选 `cache-control` 响应头，再检查 `ctx.get(key)`；缺失时沿用 `ContextKey` 自身声明的 `missing_status` 与 `missing_detail` 直接返回标准 RFC 9457 `ProblemDetails` 响应。
- **验收标准**：
  - 在 `packages/ciallo/core` 补齐单测：覆盖 `require_param` 缺失/空串 400、`read_uploaded_file` 正常上传 + 多分片 drain + 路径穿越文件名清洗 + 超 `max_bytes` 413 + 缺失文件 400、`attachment_response` `nosniff` 与文件名转义、`require_key_guard` 放行与 401/503 拦截；
  - 同步在 `packages/ciallo/exports.mbt` 导出 `type UploadedFile` 与 `require_key_guard`，通过四目标检查。

---

### - [x] `TASK-04` [P1] `unmbt/ciallo-orm/query` 补齐 `IN (...)` 命名参数与值集合辅助

- **定位**：`packages/orm/query/batch_and_cursor.mbt`、`packages/orm/query/query.mbt`、`packages/orm/exports.mbt`
- **现状痛点**：
  - `raw_exec` / `raw_query` 仅接受命名参数 `Array[(String, SqlValue)]`，导致分片 `WHERE id IN (...)` 场景中下游反复手写 `named_placeholders(chunk.length(), start=3)` + `for tid in chunk { params.push(("p\{...}", SqlValue::Text(tid))) }`；
  - 同时位置参数场景重复手写 `values.map(v => SqlValue::Text(v))`。
- **接口设计与改造步骤**：
  1. 新增命名 `IN` 列表展开辅助：
     ```moonbit
     pub fn[T : @orm_schema.ToSqlValue] named_in_params(
       prefix~ : String = "in_",
       values : Array[T],
       start_index~ : Int32 = 1,
     ) -> (String, Array[(String, @orm_schema.SqlValue)])
     ```
     返回 `(":in_1, :in_2, ...", [("in_1", ...), ("in_2", ...)])`，可直接拼接进 `raw_query` / `raw_exec` 的 `WHERE id IN (\{ph})`，同时天然兼容 SQLite/D1 `?` 与 PostgreSQL `$N` 方言编译。
  2. 新增类型安全值数组转换辅助：
     ```moonbit
     pub fn[T : @orm_schema.ToSqlValue] to_sql_values(
       values : Array[T],
     ) -> Array[@orm_schema.SqlValue]
     ```
  3. 新增一步到位的高阶分片执行辅助（可选，零分配浪费）：
     - `named_in_chunks[T : ToSqlValue](items : Array[T], max_bind_params~ : Int32, reserve~ : Int32 = 0, prefix~ : String = "in_") -> Array[(String, Array[(String, SqlValue)])]`，把“按限额分片 + 生成命名占位符 + 组装参数数组”合为单次遍历。
- **验收标准**：
  - 补齐单测覆盖空数组、自定义 `prefix`/`start_index`、`reserve` 扣减、`Int32`/`Int64`/`String` 多类型与 `expand_named_sql`（SQLite `?` 和 Postgres `$N`）联调；
  - 通过全目标 `moon test --deny-warn`。

---

### - [x] `TASK-05` [P1] 全栈测试基础设施：`MockSsrEngine` 与 `with_memory_migrated_db`

- **定位**：
  - `packages/ssr/mock_engine.mbt`（新建，归属 `unmbt/ciallo-ssr`）
  - `packages/migrate/test_db.mbt`（新建，归属 `unmbt/ciallo-migrate`，严格遵循模块 DAG）
- **模块 DAG 核查（关键约束）**：
  - `unmbt/ciallo-testing` 仅依赖 `webstd` + `ciallo`，**不应反向依赖 `ciallo-ssr`**；因此 `MockSsrEngine` 放在 `unmbt/ciallo-ssr`（零新增模块依赖，纯跨 `-all+native+js+wasm`）；
  - `unmbt/ciallo-driver-sqlite` 仅依赖 `ciallo-data` + `ciallo-orm`，**不依赖 `ciallo-migrate`**；而 `unmbt/ciallo-migrate` **已依赖** `ciallo-orm`（含 `D1GuardDriver`）与 `ciallo-driver-sqlite`，因此一键内存迁移测试库辅助放在 `unmbt/ciallo-migrate`（零新增模块依赖，仅 `#cfg(any(target="native", target="js"))` 或条件文件支持 Native/JS）。
- **接口设计与改造步骤**：
  1. **`packages/ssr/mock_engine.mbt`**：
     ```moonbit
     pub struct MockSsrEngine { ... }
     pub fn MockSsrEngine::from_fn(
       name~ : String = "mock-ssr",
       handler : async (@http.Request, SsrRenderContext) -> @http.Response raise SsrError,
     ) -> MockSsrEngine
     pub fn MockSsrEngine::static_html(
       html : String,
       status~ : Int32 = 200,
     ) -> MockSsrEngine
     pub impl SsrEngine for MockSsrEngine
     ```
     支持传入闭包测试 `ctx.loopback_fetch`，也支持 `static_html` 一行构造占位引擎。
  2. **`packages/migrate/test_db.mbt`（Native + JS 目标）**：
     ```moonbit
     pub async fn[R] with_memory_migrated_db(
       migrations : Array[MigrationFile],
       d1_guard~ : Bool = true,
       f : async (@orm_query.Db) -> R,
     ) -> R
     ```
     内部统一封装：`SqliteDriver::open_memory()` → `defer @async.protect_from_cancel(() => sqlite.close())` → 按 `d1_guard` 决定是否套 `@orm_testing.D1GuardDriver` → `apply_migrations`（将 `ApplyFailed` 格式化为清晰错误信息）→ `Db::Db(...)` → 调用 `f(db)`。
- **验收标准**：
  - `packages/ssr` 单测验证 `MockSsrEngine::from_fn` 触发 `loopback_fetch` 与 `static_html` 渲染；
  - `packages/migrate` 单测验证 `with_memory_migrated_db` 在 `d1_guard=true` 下自动拦截 >100 绑定参数与事务内写后读，并在闭包正常返回或抛错时均正确释放 SQLite 连接（Native + Node + Bun 三环境通过）。

---

## 4. Wave 3：工具链统一编排与 JS 伴生包发版闭环（P2）

### - [x] `TASK-06` [P2] 补齐 `js/` 伴生 npm 包自动化发版工作流 & 轻量全栈任务编排 CLI（`@unmbt/ciallo-cli`）

- **定位**：
  - `.github/workflows/npm-release.yml`（新建，独立于 `moonset-release.yml`，遵守 `ADR-020` 物理隔离原则）
  - `js/ciallo-cli/`（新建，npm 包名 `@unmbt/ciallo-cli`，纳入 `js/pnpm-workspace.yaml`）
  - `docs/decisions/021-*.md`（记录统一 CLI 与 npm 发版治理决策）
- **现状痛点**：
  - 当前 `ciallo` 仅有 `moonset-release.yml` 负责 MoonBit 模块发版到 mooncakes.io，`js/` 下的 `@unmbt/vite-plugin-ciallo` 和 `@unmbt/ciallo-testing` 缺少自动化发布流程；
  - 下游项目需复制 4 份 `.mjs` 构建脚本（`gen-contracts.mjs`、`build-native.mjs`、`build-js.mjs`、`build-cf.mjs`），且硬编码了 `../ciallo/_build/...` 下的 `ciallo-gen.wasm` 与 `ciallo-qjs-pack` 二进制路径。
- **接口设计与改造步骤**：
  1. **npm 伴生包发版流水线（`.github/workflows/npm-release.yml`）**：
     - 监听 `js-v*` tag（或 `workflow_dispatch`），在 `js/` 执行 `pnpm install --frozen-lockfile` → `pnpm -r typecheck` → `pnpm -r build` → `pnpm -r test` → `pnpm -r publish --access public --no-git-checks`（支持 provenance）；
     - 严格不触碰 `moon.work` 与 `.moonset/release-state.json`。
  2. **`@unmbt/ciallo-cli` 轻量编排器**：
     - 统一封装跨平台（Windows/macOS/Linux）命令执行、`ciallo-gen`（支持从本地 workspace 或 `.mooncakes/unmbt/ciallo-gen` / 环境变量 `CIALLO_ROOT` 自动解析）与 `ciallo-qjs-pack` 定位；
     - 提供声明式配置（如 `ciallo.config.json` / CLI 参数）驱动两条核心子命令：
       - `ciallo gen [--check]`：串联 `migrate embed` → `schema` → OpenAPI 导出测试 → `eden --target ts --with-runtime`；
       - `ciallo build <native|js|cf> [--check]`：串联前端构建 →（Native 触发联合 `ciallo-qjs-pack`）→ `moon build --release --deny-warn`。
- **验收标准**：
  - `js/ciallo-cli` 通过 `pnpm --filter @unmbt/ciallo-cli typecheck`、`build`、`test`；
  - `npm-release.yml` 通过 YAML/Action 语法检查与 dry-run 验证；
  - `flow-board/scripts/` 4 个构建/契约脚本可精简为一行调用或直接交由 `ciallo gen` / `ciallo build` 执行。

---

## 5. 工程治理与验证门禁

1. **SDD 契约与 ADR 同步**：
   - Wave 1 修改 `packages/gen`、`packages/kit-security` 公共契约前，先同步 `docs/spec/architecture-and-contracts.md`；
   - Wave 2 扩展 `packages/ciallo/core`、`packages/orm/query`、`packages/ssr`、`packages/migrate` 同步更新 `docs/spec/architecture-and-contracts.md` 与 `docs/spec/data-suite-contracts.md`；
   - Wave 3 启动前新增 `docs/decisions/021-cli-orchestration-and-npm-release.md`。
2. **变更记录（Changesets）**：
   - 每个 Wave 完成后在 `.changeset/` 新增对应变更说明，严禁手改 `moon.mod` 版本号或 `.moonset/release-state.json`。
3. **全量验证门禁**：
   - MoonBit 侧：`moon fmt --check`、`moon info`、`moon check --deny-warn`、`moon test`（Native + Node + Bun + Wasm）；
   - JS/TS 侧：`pnpm --dir js -r typecheck`、`pnpm --dir js -r build`、`pnpm --dir js -r test`；
   - 下游回归：以 `unmbt/flow-board` 四运行时 E2E（Native+SQLite / Bun / Node / Cloudflare+D1+R2）作为最终集成验收门禁。

---

## 6. 下游 `unmbt/flow-board` 预期减负与防回归验收清单

各 Wave 在 `unmbt/ciallo` 落地后，`flow-board` 对应完成以下收口作为最终验收标准：

| 对应 Wave | 下游 `flow-board` 目标文件 | 预期变化 |
| :--- | :--- | :--- |
| Wave 1 (`TASK-01`) | `frontend/lib/http.ts`、`frontend/components/{TaskDetailDrawer,BoardWorkspace,FocusViewClient,WorkspaceShell,...}.tsx` | 业务组件迁移至生成的强类型 `client.safe.*`，彻底消除手写 `apiFetch<T>` 契约错配风险；上传/下载直接走生成客户端 |
| Wave 1 (`TASK-02`) | `packages/app/routes_auth.mbt`、`packages/app/app.mbt` | 删除 40 行 `issue_csrf_for_ctx`、`normalize_32_bytes` 与 `session_cookie_name`/`csrf_cookie_name`，改用 `@security.ensure_csrf` / `rotate_csrf` / `derive_session_key` / `host_cookie_name` |
| Wave 2 (`TASK-03`) | `packages/app/routes_focus.mbt`、`packages/app/routes_sync_search_blobs.mbt` | 删除 `require_param`、`require_auth_guard` 与 ~70 行 multipart 循环，改用 `ctx.require_param`、`ctx.read_uploaded_file`、`ctx.attachment_response`、`@ciallo.require_key_guard` |
| Wave 2 (`TASK-04`) | `packages/repo/{collab_repo,task_repo,focus_repo,db_helpers}.mbt` | 删除 `named_placeholders` 与 `text_params`，10+ 处分片批量 SQL 切用 `@orm_query.named_in_params` / `named_in_chunks` |
| Wave 2 (`TASK-05`) | `packages/app/{app,phase1..6}_test.mbt`、`packages/repo/d1_guard_test.mbt` | 删除手写 `MockSsrEngine` 与 8 份重复测试 DB 初始化代码，切用 `@ssr.MockSsrEngine` 与 `@migrate.with_memory_migrated_db` |
| Wave 3 (`TASK-06`) | `scripts/{gen-contracts,build-native,build-js,build-cf}.mjs`、`moon.mod` | 消除 4 份重复跨平台脚本与 `../ciallo/_build/...` 硬编码，支持通过发布的 mooncakes + npm 包独立拉起 |
