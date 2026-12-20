# ciallo v0.5.0 Round 6 改进计划

> 依据：2026-12-20 对 `ciallo`、`ciallo-admin`、`flow-board` 三仓源码/接口契约/配置的静态核验。
> 验证边界：当前环境未安装 `moon` 与 `pnpm`，本计划中的编译、测试与发版演练结论均为静态核验；执行 round 6 时须补齐真机构建与全目标 CI。
> 定位：Round 6 是 **v0.5.0 发版前的最后一次收口**。原则是只做「发版阻塞项 + 对外稳定后改造成本极高的 Breaking 债务」，其余 DX 能力全部留给 `v0.5.x` 的 Additive 迭代。

---

## 0. 结论

核心运行时设计成立，不需要推倒重做；但不建议按当前状态直接发版。建议按本计划完成一次外科手术式收口后发布 `v0.5.0`。

核验结果：原审计中 `ciallo` 部分绝大多数结论属实（版本分裂、changeset 格式混用、状态查找双轨、`AppBuildError` 语义失真、双端工厂不对称、`delete_*_with_opt_body` 绕过 Stage 3 校验、适配器包边界倒挂、多处 `abort()` 等），有两处口径需修正：

1. 原文称「4 个发版工程阻塞项」，但正文只列了 3 项；本计划将文档/死链/版本示例清理明确为第 4 项。
2. 原文称「8 个核心文件超过 1,300 行」；实际非测试 `.mbt` 超过 1,300 行的文件有 12 个（含 `mcp/protocol/types.mbt` 1856 行、`ssr/swr.mbt` 1717 行、`ssr-qjs/ssr_qjs.mbt` 1680 行、`mcp/http/http_mount.mbt` 1630 行、`ciallo/schema/compiled_schema.mbt` 1577 行等）。属于可维护性债，不阻塞发版。

---

## 1. 发版阻塞项（Release Blockers，必须全部完成）

### B1. 统一 34 个公开包版本并修复内部依赖锁定

核验事实（`packages/*/moon.mod`）：

- 34 个包当前分裂为 5 档版本：`0.4.0` / `0.3.1` / `0.3.0` / `0.2.1` / `0.0.0`。
- `packages/driver-mysql/moon.mod`、`packages/kit-blob/moon.mod` 仍为 `0.0.0`。
- `js/ciallo-cli`、`js/ciallo-testing`、`js/vite-plugin-ciallo` 已标为 `0.5.0`，与 MoonBit 包不一致。
- `packages/kit-log/moon.mod`、`packages/kit-problem/moon.mod` 锁定 `unmbt/webstd@0.2.0` / `unmbt/ciallo@0.3.0` 等旧版本。
- 8 个 `examples/*/moon.mod` 全部停在 `0.1.0`。

动作：

- 用 `moonset version`（修复 changeset 后）统一计算所有受影响包到 `0.5.0`；检查每个 `moon.mod` 的 `deps` 版本区间均指向本轮实际版本或兼容区间。
- 将 `driver-mysql`、`kit-blob` 从 `0.0.0` 纳入正式发版序列。
- 对齐 `js/*` 版本为 `0.5.0`；examples 可保留示例版本，但依赖须指向 `0.5.0` 或改为本地 workspace 依赖。
- 复核 `kit-log` / `kit-problem` 升级后与 `webstd 0.3.0` / `ciallo 0.4.0` 的编译兼容性（注意这两个包本身版本也会升到 0.5.0）。

验收：`grep` 全仓 `moon.mod` 不再出现旧版锁死依赖；`moon check --deny-warn` 全通。

### B2. 统一 `.changeset/` 包 ID 格式并实测 moonset 流程

核验事实（`.changeset/` 共 11 个未消费 changeset）：

- 早期 4 个（`v05-wave1~3-*`、`v05-round2-*`）使用 `"moonbit:unmbt/..."`。
- 后期 7 个（`v05-round3-*`、`v05-round4-wave1~5`）使用 `"unmbt/..."`。
- 两种前缀混用会导致 `moonset version` / `pub` 匹配不到包或漏改版本。

动作：

- 统一为仓库当前约定的包 ID 前缀（结合 `moonset` 实际识别格式，先在一份 changeset 上验证），批量改写 4 个旧文件。
- 新增 Round 6 的 changeset（包含本计划所有 Breaking API 变更，标 `minor`；v0.5.0 阶段按 `minor` 走）。
- 实测：`moonset status --verbose`、`moonset publish-plan --pretty`、`moonset version`（可用临时分支验证后回滚）、`moonset publish --dry-run`。

### B3. 全目标 CI 实测

必须在具备 `moon` + Node `>=22.5` + `pnpm` 的环境跑通：

- 全目标 `moon check --deny-warn`
- 全目标 `moon test`
- `js/` 工作区 lint / build / test 门禁
- `moonset publish --dry-run` 确认包拓扑发布顺序正确（`webstd` → `data-core` → `kit-*` → `ciallo` → 适配器 → 上层 kit/ssr 等）

### B4. 文档与示例清理

- 删除/修复 `AGENTS.md:14` 指向的不存在文件 `./docs/ciallo_optimization_and_ssr_plan.md`（改为实际 ADR/规划文档，或移除死链）。
- `README.mbt.md:145,333` 将硬编码 `unmbt/ciallo-gen/cmd/ciallo-gen@0.1.0` 更新为 `@0.5.0` 或改为变量说明。
- 核对 README / examples 中 `0.1.0`、`0.3.0`、`0.4.0` 等旧版本示例与当前发版一致。

---

## 2. Round 6 必须收口的 Breaking API 债务

以下均为「一旦对外稳定后改造成本极高」的变更，建议在 v0.5.0 一次做完；每项都须同步更新 `.mbti`、README、examples、下游迁移说明。

### 2.1 统一 Context 状态查找语义（最高优先级）

核验事实：

- `packages/ciallo/core/context.mbt:289-363`：`get` / `require` 只查 `locals -> env`，不查 `providers`；`get_state` / `state` 才查 `locals -> providers -> env`。
- 下游在路由中写 `ctx.require(db_key)`（db 由 `app.provide()` 注入）会莫名失败，是最高频 DX 坑。
- `ContextKey::new` 与 `ContextKey` 构造器重复暴露（`packages/ciallo/runtime/pkg.generated.mbti:34,38`）。

动作：

- `Context::get` / `require` 的查找链与 `get_state` / `state` 合并为同一实现（`locals -> providers -> env`），保留两者的错误文案/状态码差异（`require` 保持 HttpError 契约，`state` 保持 provider 语义或统一后给出迁移说明）。
- 移除重复的 `ContextKey::new`，仅保留 `ContextKey::ContextKey`；更新全部调用点。
- 补测试：通过 `app.provide()` 注入的 key 用 `require` 可取到；`ContextKey` 缺失时分别命中 missing_status / missing_detail。

### 2.2 修复 `AppBuildError` 语义失真与 Extractor 错误契约

核验事实：

- `packages/ciallo/core/app_typed.mbt:601-606`：除 `DuplicateOperationId` 外，所有 `@openapi.OpenApiError` 被覆写为 `InvalidPattern(pattern="", reason="OpenAPI generation error")`。
- `packages/ciallo/core/app.mbt:170-175`：缺失前置 Lifecycle 依赖被报成 `InvalidGuardConfig`。
- Extractor 错误类型分裂：`param_as` 抛 `@schema.ValidationError`；`require_param` / `query` / `require` / `state` 抛 `HttpError`；`query_as` 为无类型 `raise`；`json_as` 等隐式可能抛 `StreamError::StreamAlreadyConsumed`。

动作：

- `AppBuildError` 增加专用变体，例如 `OpenApi(@openapi.OpenApiError)`（或按错误细分）与 `MissingLifecycleDependency(lifecycle, dependency)`，不再复用 `InvalidPattern` / `InvalidGuardConfig`。
- 统一 Extractor 错误契约：明确所有 extractor 对外抛 `HttpError`（`param_as` / `query_as` 将 `ValidationError` 转换为 422 ProblemDetails；`json_as` 明确文档化并捕获 `StreamError` 映射为 400/415 等），并在 `.mbti` 中显式标注 `raise HttpError`。
- 补测试断言具体错误变体。

### 2.3 修复 `delete_*_with_opt_body` 绕过 Stage 3 校验

核验事实：

- `packages/ciallo/core/app_typed.mbt:179-186`（`delete_typed_with_opt_body`）与 `311-334`（`delete_no_content_with_opt_body`）将 `body_schema` 置为 `None`，仅填 OpenAPI `request_body`。
- 结果请求体解析与 Schema 校验退化到 Stage 5 (`Handle`) 的 `ctx.json_as_opt()`，无法在 `before_handle` 之前拦截非法载荷，偏离 9 阶段管线承诺。

动作：

- 两者保持 `request_body` 的 `required=false` 描述，同时设置 `body_schema = Some(@schema.Schema::schema_ref((None : Req?)))`，让 Stage 3 对可选 body 做校验。
- 核对 `post/put/patch_typed` 的 NoContent 分支（`app_typed.mbt:99-105,217-223`）中 `@json.from_json(Json::null()) catch { _ => ctx.json_as() }` 的冗余回退，移除非必要 catch 或明确其只用于 NoContent 哨兵。
- 补管线测试：非法 body 必须在 `before_handle` 之前返回 422。

### 2.4 对齐双端工厂与 Server Options

核验事实：

- `packages/adapter-native/pkg.generated.mbti:13`：`native_http_client` 有 `max_response_bytes`、`max_redirects`，缺 `follow_redirects`。
- `packages/adapter-js/pkg.generated.mbti:16`：`fetch_http_client` 有 `follow_redirects`、`max_redirects`，缺 `max_response_bytes`。
- `NativeServerOptions` 与 `JsServeOptions` 字段集合与命名不一致（如 `keep_alive_timeout_ms` / `idle_timeout_seconds`）。

动作：

- 补齐两端 HTTP client 选项并保持语义一致；另一端不支持的选项需在文档中明确或统一忽略/报错策略。
- 统一 Server Options 命名（建议以 `NativeServerOptions` 为基线补全 JS 端字段，或抽出公共字段约定）；这是 Breaking，需同步下游。

### 2.5 路由 API 命名与 `RouteOptions` 收口

核验事实：

- `post_no_content_unit`（无 body）与 `delete_no_content`（无 body，但命名未区分 typed 版本）不对称；`delete_typed_with_opt_body` / `delete_no_content_with_opt_body` 命名风格不统一。
- `RouteOptions` 平铺 22 个字段（`packages/ciallo/core/core.mbt:610-634`），其中 `bearer_auth : Bool` 与 `security : Array[SecurityRequirement]` 语义重叠。

动作：

- 定一套一致命名并在 0.5.0 落地，例如：无 body 用 `*_no_content`（确保 `delete_no_content` 语义一致）、必填 typed body 用 `*_no_content_typed`、可选 body 用 `*_no_content_opt_body` / `*_typed_with_opt_body`；给出迁移表。
- 评估将 `RouteOptions` 按职责分组（如 `OpenApiOptions`、`ExecutionOptions`）或至少移除与 `security` 重叠的 `bearer_auth`（保留兼容辅助函数至下个版本或直接 Breaking）。Round 6 内若时间不足，至少移除 `bearer_auth` 并明确 `security` 为唯一来源。
- `SchemaNode` 的 `Union` / `OneOf` 与 `any_of` 别名关系需在文档与类型层面澄清；`HttpError` 变体风格统一（位置参数 vs 标签参数）列入同一 Breaking 批次或明确记为 v0.6。

### 2.6 解耦 `adapter-js` 对 `ciallo-static` 的反向依赖

核验事实：

- `packages/adapter-js/pkg.generated.mbti` 直接依赖 `unmbt/ciallo-static` 与 `unmbt/ciallo-static/vfs`；`adapter-native` 无此耦合。
- 纯 API 的 JS 服务会被迫引入静态资源包。

动作：

- 将 `CfAssetsSource` 相关能力拆到 `ciallo-static` 的 JS/CF 适配模块（或独立包），`adapter-js` 恢复纯适配层边界。
- 迁移 `examples/cf-worker` 与 `packages/adapter-js` 测试引用。

### 2.7 建议同批完成的低成本清理

- 清理 `packages/migrate/cmd/ciallo-migrate/main.mbt:207,711,714`、`packages/ssr-qjs/cmd/ciallo-qjs-pack/main.mbt:524,531`、`packages/testing/test_client.mbt`、`packages/testing/ws_client.mbt` 中的 `abort(...)`：CLI 入口改为打印错误并返回非零退出码；测试辅助抛受控错误/断言。
- 拆分超长文件与内联 TS 字符串（可放 v0.5.x，但建议顺手处理 `packages/gen/eden_ts.mbt:740` 附近的 200+ 行内联 TS 运行时，至少抽成独立资源构建，便于维护）。

---

## 3. 明确不纳入 Round 6（留给 v0.5.x，Additive）

以下均为向后兼容增强，不得挤占发版窗口：

1. `ciallo-config`：内置默认值、trim、字段别名。
2. 路由 query 类型单点声明（handler 与 OpenAPI 自动共享 `Query` 类型，消除 `ctx.query_as()` + `with_query((None: Foo?))` 双写）。
3. 跨平台 CSPRNG 随机令牌 API；`kit-id/ulid.mbt` 文档增加醒目警告「单调 ULID 仅用于排序 ID，禁止用作安全令牌」。
4. Cloudflare 分布式 `KvStore` 适配器（KV / Durable Objects / Rate Limiting binding）与声明式 `Env` binding 映射。
5. `HttpClient` pre-connect resolved-IP hook（支撑 SSRF 防护抗 DNS rebinding）。
6. `@security.require_safe_once` 两阶段机制（`peek` + `commit`），避免业务校验失败或事务回滚误烧令牌。
7. `@orm_ast.SelectAst` 便捷 JOIN 分页构建器。
8. JS Dev Host 热重载。
9. Eden TS 客户端 401 hook 执行顺序默认值优化（文档写明 `suppressOnErrorWhenUnauthorized: false` + `ctx.handled = true`，或提供更安全默认）。
10. `ciallo-cli` 降低 Node 版本门槛（运行时支持 Node 18+，CLI 目前 `engines.node >=22.5.0`）与跨目录路径归一化内置。

---

## 4. 核验证据速查

| 结论 | 证据位置 | 核验结果 |
| :--- | :--- | :--- |
| 包版本 5 档分裂 | `packages/*/moon.mod` | 属实（34 包） |
| `driver-mysql` / `kit-blob` 为 `0.0.0` | 同上 | 属实 |
| `kit-log` / `kit-problem` 锁旧版 | `packages/kit-log/moon.mod:20-21`、`kit-problem/moon.mod:20-21` | 属实（`webstd@0.2.0`、`ciallo@0.3.0`） |
| changeset 前缀混用 | `.changeset/v05-*.md` | 属实（4 个 `moonbit:unmbt/...`，7 个 `unmbt/...`） |
| Context 双轨查找 | `packages/ciallo/core/context.mbt:289-363` | 属实 |
| `ContextKey::new` 重复 | `packages/ciallo/runtime/pkg.generated.mbti:34,38` | 属实 |
| `AppBuildError` 错误归类失真 | `app_typed.mbt:601-606`、`app.mbt:170-175` | 属实 |
| Extractor 错误分裂 | `packages/ciallo/core/pkg.generated.mbti:166-195` | 属实 |
| `delete_*_with_opt_body` 绕过 Stage 3 | `app_typed.mbt:179-186,311-334` | 属实（`body_schema: None`） |
| 双端 client 选项不对称 | `adapter-native/pkg.generated.mbti:13`、`adapter-js/pkg.generated.mbti:16` | 属实 |
| `RouteOptions` 22 字段 | `core.mbt:610-634` | 属实（`bearer_auth` 与 `security` 重叠） |
| `adapter-js` 反向依赖 `ciallo-static` | `packages/adapter-js/pkg.generated.mbti:8-9,40` | 属实 |
| CLI 仍用 `abort()` | migrate/qjs-pack/testing | 属实 |
| 死链与旧版本示例 | `AGENTS.md:14`、`README.mbt.md:145,333` | 属实 |
| `Require_safe_once` 提前消费 | `packages/kit-security/token_session.mbt:722+` | 属实（`require_safe_once` 返回 `EarlyHook`，在 `before_handle` 即 `consume_safe_token`） |
| ULID 单调自增 | `packages/kit-id/ulid.mbt:167-177` | 属实（同时间戳仅对 80-bit 随机数 `+1`） |

---

## 5. Round 6 验收清单

- [x] 34 个包版本与内部依赖一致，`driver-mysql` / `kit-blob` 不再是 `0.0.0`。
- [x] 11+1 个 changeset 包 ID 前缀统一，`moonset status/publish-plan/version` 正常。
- [x] `moon check --deny-warn`、`moon test` 全目标通过（native + js + wasm/wasm-gc 适用目标）。
- [x] `js/` 工作区 lint / build / test 通过（因本地 pnpm 9 与 `engines.pnpm>=10` 不匹配，已用 `js/node_modules/.bin/{prettier,eslint,tsc}` 与 `node --test` 等价门禁验证）。
- [x] `moonset publish --dry-run` 按拓扑顺序通过（已在版本消费前对 pending 发布计划完成拓扑预检；`moonset version` 消费 changeset 后 `moonset status` 显示 0 changesets、`release-state.json` 记录 34 个 `@0.5.0` tag 属预期状态）。
- [x] Breaking 变更全部有迁移说明，README/examples 同步。
- [ ] 下游 `ciallo-admin`、`flow-board` 按第 6 节方式适配后编译通过（外部仓库，需在各自仓库升级到 `@0.5.0` 后验证）。

## 6. 下游联动

Round 6 合入后，`ciallo-admin` 与 `flow-board` 需同步把 `moon.mod` 依赖从 `@0.4.0` / `@0.3.1` 等升级到 `@0.5.0`（本地 workspace 使用 `moon.work` 路径依赖），并处理：

- `ctx.require(provider_key)` 语义统一后的调用点复查（之前误用 `require` 查 provider 的地方现在会成功，但应统一改为 `ctx.state` / `ctx.require` 中约定的一种写法，避免风格漂移）。
- Server/Client options 命名变化。
- 路由 API 命名迁移。
- `adapter-js` 拆包后 CF worker 的静态资源挂载方式。
