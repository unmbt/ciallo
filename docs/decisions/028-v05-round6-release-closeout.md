# ADR-028: `v0.5.0` Round 6 发版收口（状态查找统一、错误契约修正、适配器选项对齐与包边界解耦）

- **状态**：Accepted
- **日期**：2026-12-20
- **关联规划**：[`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)（`v0.5.0` Round 6：发版阻塞项 `B1`–`B4` 与 Breaking API 债务 `2.1`–`2.7`）
- **关联决策**：[ADR-011](011-v1-rc1-alignment-and-contract-hardening.md)、[ADR-018](018-pipeline-composition-lockfree-context-and-module-decoupling.md)、[ADR-026](026-adapter-serve-options-and-trust-proxy.md)

## 1. 背景

`v0.5.0` 发版前静态核验暴露出一组一旦对外稳定后改造成本极高的契约债务：`Context::get/require` 与 `get_state/state` 两条查找链不一致、`AppBuildError` 复用无关变体掩盖 OpenAPI/Lifecycle 错误、Extractor 错误类型分裂、可选 body DELETE 路由绕过 Stage 3 校验、Native/JS 适配器客户端与 Server 选项不对称、`RouteOptions.bearer_auth` 与 `security` 重叠、`adapter-js` 反向依赖 `ciallo-static`，以及 CLI/测试辅助中的 `abort()` 与 `eden_ts.mbt` 内联 TS 运行时。Round 6 作为 `v0.5.0` 发布前的最后一次收口，在本 ADR 中一次性记录并落地这些 Breaking 变更与迁移路径。

## 2. 决策

### 2.1 统一 `Context` 状态查找链并移除 `ContextKey::new`

- `Context::get` / `Context::require` / `Context::get_state` / `Context::state` 全部委托给同一内部查找实现 `lookup_context_value`，查找顺序统一为 **请求局部 `locals` → `app.provide()` 注册的 `providers` → 只读 `Env` 绑定**；
- 错误契约保持两者分工：`require` 继续按 `ContextKey` 声明的 `missing_status` / `missing_detail` 抛 `HttpError`；`state` 缺失固定抛 `HttpError::InternalError`（500）且返回 `T`（不再走 `T?`）；`get` / `get_state` 返回 `T?`；
- 移除重复暴露的 `ContextKey::new`，仅保留 `ContextKey::ContextKey` 构造器；全仓调用点已迁移；
- `require_key_guard` 的 `include_providers~` 参数保留为兼容占位（恒忽略），providers 始终参与查找；
- 新增 `Context::get_local`（只读请求局部 `locals`，不回退 providers/Env）：`BlobBundle` / `OrmBundle` 在 Stage 2 `on_parse(scope=Global)` 将每请求 `Env` 绑定（如 R2 / D1）提升进 `locals` 前先用 `get_local` 检查，既保证路由级 `before_handle` 与 handler 看到一致的 Env 覆盖优先级，又保留更早 hook 显式设置的请求局部覆盖；选择 `on_parse` 而非 Stage 1 `on_request` 是为了让播种可经含无 prefix 的 `guard_group` 干净传播（无前缀 `guard_group` 注册 `on_request` 会抛 `InvalidGuardConfig`）。`OrmBundle` 在 around 阶段（全部 `before_handle` 之后）对生效 `Db` 注入 `traceparent` / `route` / `actor_id`，因此路由级显式 `ctx.set(db_key, ...)` 局部覆盖同样获得注入；`LogBundle` 的 `after_response` 也改用 `get_local` 优先采用请求局部自定义 logger（含 Stage 1 早退路径）。

### 2.2 修正 `AppBuildError` 语义与 Extractor `HttpError` 契约

- `AppBuildError` 新增两个专用变体：
  - `OpenApi(error~ : @openapi.OpenApiError)`：`App::openapi_document` 将非 `DuplicateOperationId` 的 OpenAPI 生成错误原样上抛，不再伪造 `InvalidPattern`；
  - `MissingLifecycleDependency(lifecycle~ : String, dependency~ : String, loc~ : SourceLoc?)`：`App::start_lifecycles` 拓扑排序发现缺失前置依赖时抛出，不再误报 `InvalidGuardConfig`；
- 所有对外 Extractor 统一显式抛出 `HttpError`：
  - `Context::param_as`：路径参数缺失或类型/约束违例统一转换为 `HttpError::UnprocessableEntity`（422 ProblemDetails，`path` 指向 `/{key}`）；
  - `Context::query_as`：`ValidationError` 统一转换为 422 ProblemDetails，不再抛出 `@schema.ValidationError`；
  - `Context::json_as` / `json_as_opt`：捕获流错误并将已消费流映射为 400，畸形 JSON 为 400、缺失/不支持 Content-Type 为 415；`json_as_opt` 仅在 body 为空时返回 `None`，显式 JSON `null` 仍按目标 `T` Schema 校验为 422（与导出的 OpenAPI/MCP 请求体 Schema 一致）；
  - `Context::bytes` / `text` / `json` / `json_opt` 的 `.mbti` 均显式标注 `raise HttpError`。

### 2.3 可选 body 路由纳入 Stage 3 校验

- `CompiledRoutePlan` 新增阶段位 `STAGE_BODY_OPTIONAL`（`0x2000U`，包含于 `STAGE_TRANSFORM_ANY`）：当路由声明 `body_schema = Some(...)` 且 `request_body` 为可选（`required=false`）时设置；
- Stage 3 对带该阶段位的路由调用 `ctx.json_opt()`：有 body 时执行 Schema 校验并缓存 `coerced_body`，无 body 时跳过；非法载荷在 `BeforeHandle` 之前返回 422；
- `delete_typed_opt_body` / `delete_no_content_opt_body` 在保留 OpenAPI `RequestBodySpec::Json(required=false)` 描述的同时设置 `body_schema = Some(@schema.Schema::schema_ref((None : Req?)))`，消除 Stage 5 逃逸；
- `post/put/patch_typed` 及对应 NoContent 路由的 `NoContent` 哨兵分支移除冗余 `catch { _ => ctx.json_as() }` 回退，仅从 `Json::null()` 解码哨兵值；
- `unmbt/ciallo-mcp/protocol` 的 `export_mcp_tools` 读取 `requestBody.required=false`：可选 body 统一包装为可选顶层 `body` 参数且不进入 `required`；若路径/查询参数已占用 `body` 名，则按 `request_body` / `__body_N` 依次避让并通过 `McpTool.body_wrapper_key` 告知服务端输入映射，避免覆盖同名参数或产生重复 `required`。

### 2.4 对齐 Native/JS HTTP Client 工厂与 Server Options 命名

- `native_http_client` 新增 `follow_redirects~ : Bool = true`；与 `fetch_http_client` 的 `follow_redirects` / `max_redirects` / `max_response_bytes` 语义保持一致（工厂级开关与单次请求 `HttpSendOptions` 取逻辑与：任一为 `false` 即不跟随重定向）；
- `native_http_client` 与 `fetch_http_client` 的 `max_redirects~` 默认值统一为 `5`，且 `fetch_http_client` 在未提供 `on_redirect` 钩子时也按 `max_redirects` 执行手动重定向上限；
- `fetch_http_client` 新增 `max_response_bytes~ : Int64 = 16_777_216L`（16 MiB），与 Native 对齐；流式与缓冲路径均按 `effective_max_bytes` 增量限额（`<= 0` 表示不限），缓冲路径默认经由 reader 增量读取；
- `JsServeOptions` 字段 `idle_timeout_seconds : Int32` 更名为 `keep_alive_timeout_ms : Int32`（默认 `65_000`，与 `NativeServerOptions.keep_alive_timeout_ms` 一致）；Bun 端由毫秒转换为秒（向上取整并钳制到 `0..255`）传入 `idleTimeout`，Node 端直接赋值 `server.keepAliveTimeout`；
- 本次仅完成两端 Client 工厂与 `keep_alive_timeout_ms` 的命名/语义对齐；`JsServeOptions` 仍不包含 Native 专属的 `max_connections`、`reuse_addr`、`request_timeout_ms`、`header_timeout_ms`、`body_read_timeout_ms`、`max_url_bytes`、`max_header_bytes` 等字段，`install_signal_handlers` 默认值按运行时差异保留（JS `false` / Native `true`）；完整 Server Options 字段对齐留待 `v0.6`。

### 2.5 路由 API 命名收敛与 `RouteOptions` 收口

- 删除 `RouteOptions.bearer_auth` 与 `OperationSpec.bearer_auth`，`security : Array[@openapi.SecurityRequirement]` 成为唯一认证声明来源；新增辅助函数 `@openapi.bearer_security(scheme_name~="bearerAuth", bearer_format?)` 并在 `unmbt/ciallo` 根门面重导出；
- `App::guard_group` 的 `bearer_auth~ : Bool` 替换为 `security~ : Array[@openapi.SecurityRequirement] = []`，合并子路由时按顺序去重并集；
- `@mcp.protocol` 的 `McpTool.bearer_auth` 字段保留，由 `OperationSpec.security` 中是否存在 `SecurityScheme::Bearer` 派生；
- 路由构造器命名统一如下（见 §4 迁移表）：
  - 无 body 路由：`post_no_content` / `put_no_content` / `patch_no_content` / `delete_no_content`（handler 为 `async (Context) -> Unit`）；
  - 强类型 body 的 NoContent 路由：`post_no_content_typed` / `put_no_content_typed` / `patch_no_content_typed`（handler 为 `async (Context, Req) -> Unit`）；
  - 可选 body DELETE 路由：`delete_typed_opt_body`（返回 `Resp`）与 `delete_no_content_opt_body`（返回 `Unit`）。
- `SchemaNode::any_of` 补充文档注释，明确其为 `Union(variants, discriminator=None)` 的别名并导出为 `anyOf`（`Union` 带 `discriminator` 与 `OneOf` 均导出为 `oneOf`）；
- `RouteOptions` 字段按职责分组与 `HttpError` 变体风格统一（位置参数 vs 标签参数）明确延后至 `v0.6`，不在 `v0.5.0` 内继续扩大破坏面。

### 2.6 解耦 `adapter-js` 对 `ciallo-static` 的反向依赖

- 将 `CfAssetsSource` 及其 Cloudflare `[assets]` Fetcher 桥接 extern 从 `unmbt/ciallo-js`（`packages/adapter-js`）迁移至新子包 **`unmbt/ciallo-static/cf`**（`packages/kit-static/cf`，`supported_targets = "-all+js"`）；
- `unmbt/ciallo-js` 移除 `unmbt/ciallo-static` 依赖与 `@static` import，恢复纯适配层边界；`unmbt/ciallo-static` 新增 `unmbt/ciallo-js@0.5.0` 依赖并仅在 `cf` 子包内引用；
- `examples/cf-worker` 不涉及 `CfAssetsSource`（无需改动）；`packages/adapter-js` 测试拆分为 `js_env_test.mbt`（仅 `JsEnv` 契约）与 `packages/kit-static/cf/cf_test.mbt`（`CfAssetsSource` 200/304/404、URL 转义与 Cookie 行为）。

### 2.7 移除 `abort()` 与拆出 Eden TS 运行时资源

- CLI 入口 `ciallo-migrate`、`ciallo-qjs-pack` 新增 `cli_fail`（写 `stderr` 后 `@env.exit(1)`），错误路径不再 `abort()`；
- `unmbt/ciallo-testing` 的 `TestClient::{get, delete, post_json, put_json, patch_json, ws}` 移除 `abort()`，改为以 `raise Error` 传播受控错误（非法 URL 时为 `@url.UrlError`），非法路径不再进程级中止；
- `packages/gen/eden_ts.mbt` 内联 TS 运行时常量抽离为独立可读资源文件 `packages/gen/eden_ts_runtime.mbt`（`eden_ts_stream_helpers` + `eden_ts_runtime_prologue`），使用 `#|` 原始多行字符串保持输出字节级一致。

### 2.8 发版治理收口

- `.changeset/` 中 4 个早期 `"moonbit:unmbt/..."` 前缀统一为 `"unmbt/..."`，并新增 Round 6 changeset（覆盖全部 Breaking 变更）；
- `.changeset/config.json` 的 `linked` 分组收敛为包含全部 34 个公开包的统一版本组，使 `moonset version` 将 34 个包与内部依赖锁定一并规划到 `0.5.0`（`driver-mysql`、`kit-blob` 脱离 `0.0.0`，`kit-log`/`kit-problem` 过期依赖同步刷新）；
- 私有示例 `examples/*/moon.mod` 的内部依赖统一更新为 `@0.5.0`。

## 3. 后果与约束

- 所有改动均为 `v0.5.0` 一次性 Breaking 收口；下游（`ciallo-admin`、`flow-board` 等）须按第 4 节迁移后升级到 `@0.5.0`；
- `unmbt/ciallo-static` 变为依赖 `unmbt/ciallo-js`，发布拓扑顺序调整为 `webstd` → `ciallo-id` → `ciallo` → `ciallo-js` → `ciallo-static` → 上层 kit/ssr；无循环依赖；
- `Context::require` 现在可读取 `app.provide()` 注入的 provider，既有误用 `get_state` 的代码可直接改用 `require` 并保持 `HttpError` 契约；
- `TestClient` 非法路径由进程中止改为受控 `Error` 传播，测试框架可捕获并报告具体错误（非法 URL 为 `@url.UrlError`）；
- `McpTool` 为 `pub(all) struct`，新增必填字段 `body_wrapper_key` 对手写字面量构造属源码破坏；通过 `export_mcp_tools` / `McpServer::from_app` 生成的工具表无需改动。

## 4. 下游迁移清单

| 旧写法 | 新写法 |
| :--- | :--- |
| `delete_typed_with_opt_body(...)` | `delete_typed_opt_body(...)` |
| `delete_no_content_with_opt_body(...)` | `delete_no_content_opt_body(...)` |
| `post_no_content(...)`（带 `Req` body 的强类型重载） | `post_no_content_typed(...)` |
| `put_no_content(...)`（带 `Req` body） | `put_no_content_typed(...)` |
| `patch_no_content(...)`（带 `Req` body） | `patch_no_content_typed(...)` |
| `post_no_content_unit(...)` | `post_no_content(...)`（无 body） |
| `RouteOptions::RouteOptions(bearer_auth=true, ..)` | `RouteOptions::RouteOptions(security=[@ciallo.bearer_security()], ..)` |
| `OperationSpec::OperationSpec(bearer_auth=true, ..)` | `OperationSpec::OperationSpec(security=[@openapi.bearer_security()], ..)` |
| `App::guard_group(bearer_auth=true, ..)` | `App::guard_group(security=[@ciallo.bearer_security()], ..)` |
| `JsServeOptions::JsServeOptions(idle_timeout_seconds=255, ..)` | `JsServeOptions::JsServeOptions(keep_alive_timeout_ms=65_000, ..)` |
| `@ciallo_js.CfAssetsSource::from_js_env(env)` | 在应用 `moon.mod` 增加 `"unmbt/ciallo-static@0.5.0"`，`moon.pkg` 引入 `"unmbt/ciallo-static/cf" @cf` 后调用 `@cf.CfAssetsSource::from_js_env(env)` |
| `ContextKey::new("user", missing_status=401)` | `ContextKey::ContextKey("user", missing_status=401)` |
| `ctx.param_as("id")` 捕获 `@schema.ValidationError` | 统一捕获 `@core.HttpError`（422 ProblemDetails） |
| `AppBuildError::InvalidPattern(pattern="", reason="OpenAPI generation error")` 匹配 | `AppBuildError::OpenApi(error~)` |
| `AppBuildError::InvalidGuardConfig(...)` 匹配缺失 Lifecycle 依赖 | `AppBuildError::MissingLifecycleDependency(lifecycle~, dependency~, ..)` |
| `@ciallo_js.fetch_http_client(..)` 无响应上限 | 默认 16 MiB 上限；如需关闭传 `max_response_bytes=0L` |
| `@ciallo_native.native_http_client(..)` 无重定向开关 | 支持 `follow_redirects=false` 全局关闭重定向 |
| 捕获 `TestClient::get` 进程 abort | 捕获受控 `Error`（非法 URL 时为 `@url.UrlError`，或让测试直接失败） |
| 手写 `McpTool { name, description, input_schema, output_schema, meth, path, param_names, query_names, body_is_wrapped, body_fields, bearer_auth, is_streaming }` 字面量构造 | 优先使用 `export_mcp_tools` / `McpServer::from_app` 生成；如必须手写，补全 `title` / `annotations` / `icons` / `meta` 与必填字段 `body_wrapper_key`（默认 `"body"`，须与 `input_schema` 中包装属性名一致），服务端 `tools/call` 依据 `tool.body_wrapper_key` 取参 |
