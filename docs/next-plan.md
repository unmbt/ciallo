# unmbt/ciallo v0.5.0 架构加固、规范对齐与 DX 闭环计划（v0.5 Round 5 / Next Plan）

> **版本归属**：归入 **`v0.5.0` 统一发版轨道**（作为 `v0.5.0` Round 5 合入，随 `v0.5.0` 一并发布，不单开 `v0.6`）  
> **基线状态**：承接 `v0.5` Round 1–4（`4ec41aa` 已完成 Round 4 Wave 1–5；34 个公开 MoonBit 模块 + `js/` 伴生 pnpm 工作区，`ADR-001` ~ `ADR-027`）  
> **驱动场景**：基于 `ciallo` 框架源码深度审计与 `ciallo-admin`、`flow-board` 两个下游项目的实证核验，优先修复运行时并发/停机/路由边界缺陷，恢复版本治理与文档规范一致性，并补齐下游共性 DX 能力短板。  
> **当前状态**：`Completed`（Wave 1–3 共 14 项任务已全部落地、同步更新 `docs/spec/` / ADR / `SKILL.md` 并通过多轮对抗审查与全量验证）

---

## 0. 问题分级与下游反哺映射

| 来源 / 实证场景 | 经源码核验的根因 | 目标模块 | 对应任务 | 优先级 |
| :--- | :--- | :--- | :---: | :---: |
| 父应用同路径其他方法导致子应用 `mount` 返回 `405`；`freeze` 重建路由表吞错 | `pipeline.mbt` 先判 `allowed_methods` 再查 `compiled_mounts`；`app.mbt` `r.add(...) catch { _ => () }` | `packages/ciallo/core` | `TASK-01` | P1 |
| `adapter-native` 绑定端口失败泄露已启动资源；后台任务异常无声死亡 | `serve_with_ws` 先 `start_lifecycles()` 后 bind 且 `defer` 注册过晚；`spawn_lifecycle_tasks` `allow_failure=true` 无回调 | `packages/adapter-native`、`packages/ciallo/core` | `TASK-02` | P1 |
| 第三方 `KvStore` 接入 `KvDistributedLock` 静默退化为非原子 CAS | `KvStore` 默认 `put_if_absent`/`compare_and_swap` 等为非原子 `get`+`put`（仅官方 `MemoryKv`/`RedisKvStore` 覆写原子实现） | `packages/ciallo/runtime`、`packages/redis-plugin` | `TASK-03` | P1 |
| Bun/Node 存在活跃 WS 时优雅停机必卡满超时；Bun 缺 ping/pong；`JsHttpServer` 丢配置 | Bun(144) 与 Node(408) 均将 WS `onUpgrade` 纳入 `inFlight`；Bun 未接 `ws.ping/pong` 且写死 `idleTimeout: 255`；Node 写死 `MAX_WS_PAYLOAD` | `packages/adapter-js` | `TASK-04` | P1 |
| `AfterHandle` 改写 Body 后 `FieldMask` 触发二次 JSON 解析；`OpenApiDocsBundle` 强引用环与错误晚暴露 | `STAGE_RESP_SCHEMA` 仍比对旧 `ast_normalized_body`；`cached_specs : Array[(App, Bytes)]` 形成 `App` 引用环且首次请求才组装 OpenAPI | `packages/ciallo/core` | `TASK-05` | P1/P2 |
| 主仓包版本四散，下游依赖 `0.4.0`/`0.3.1`/`0.0.0` 混杂 | `.changeset/config.json` 在 `0ab19e4c` 被清空为 `"linked": []`，违背 `AGENTS.md` / `architecture-and-contracts.md`；`driver-mysql` 与 `kit-blob` 停在 `0.0.0` | `.changeset/`、工作区配置 | `TASK-06` | P1 |
| 文档宣称“拓扑 `Lifecycle`”而实现仅注册序；`NativeServerOptions` 与 `JsServeOptions` 漂移 | `Lifecycle` trait 无 `depends_on`；`JsServeOptions` 仅 5 项且 `install_signal_handlers` 默认值与 Native 相反 | `packages/ciallo/{runtime,core}`、`packages/adapter-{native,js}` | `TASK-07` | P1/P2 |
| `flow-board` 沿用弱 PBKDF2 默认迭代数且生产默认密钥未拦截；非法 Cookie 静默丢失 | `Pbkdf2Hasher` 默认 `iterations=10000`、`Argon2idHasher` 默认 `memory_kib=1024`、`CsrfOptions.secret` 无强度校验；`Cookie` 序列化非法返空串被静默丢弃 | `packages/kit-security`、`packages/webstd/http`、`packages/adapter-*` | `TASK-08` | P1/P2 |
| `README.mbt.md` 与 `architecture-and-contracts.md` 滞后于现状 | 仍标注 `25 Modules`、`ADR-001 ~ ADR-016`、MySQL 孵化、缺 `unmbt/ciallo-id` 依赖及 Node 运行时/CLI 版本区分 | `README.mbt.md`、`docs/spec/`、`AGENTS.md` | `TASK-09` | P2 |
| `ciallo-admin` `priv struct` 配置手写 `Schema`；`ciallo-gen` 大量 `abort()` 且未知方言静默回退 | `schema_gen` 忽略 `td.vis` 恒生成 `pub impl`；`main.mbt` 有 17 处 `abort()`、`parse_dialect_arg` `_ => Postgres`、读盘未预过滤测试/生成文件 | `packages/gen` | `TASK-10` | P1/P2 |
| `ciallo-admin` 关联表/登录态更新被迫写裸 SQL 绕过 `AuditHook` | `AuditHook` 缺少表排除名单与查询/操作级 opt-out | `packages/orm/query` | `TASK-11` | P2 |
| `flow-board` `DELETE` 可选 JSON Body 手写解析致 OpenAPI 割裂 | `delete_typed` 仅支持无 Body 签名的 handler；`Context` 缺 `json_opt` / `json_as_opt` | `packages/ciallo/core` | `TASK-12` | P2 |
| `ciallo-admin` 防 SSRF 代理无法安全开启重定向跟随 | `HttpSendOptions` 仅支持 `follow_redirects : Bool`，无逐跳 `on_redirect` 回调 | `packages/ciallo/runtime`、`packages/adapter-{native,js}` | `TASK-13` | P2 |
| `ciallo-admin` PC/H5 重复手写 401 防重弹窗逻辑 | `eden_ts.mbt` 仅有统一 `onError`，缺 `onUnauthorized` 与错误抑制协同机制 | `packages/gen` | `TASK-14` | P2 |

---

## Wave 1：运行时正确性与并发安全加固（P1 优先）

### - [x] `TASK-01` [P1] 修复 `App::mount` 被父级 `405` 拦截与 `freeze` 路由重建吞错
- **定位**：`packages/ciallo/core/pipeline.mbt`（`414-472`）、`packages/ciallo/core/app.mbt`（`136-138`、`234-236`）
- **改造内容**：
  1. 在 `App::fetch_internal` 中，当父路由 `router.match_route` 未命中时，先尝试匹配 `compiled_mounts`（保留子应用自身路由匹配结果）；仅当子应用也未命中（或返回未匹配信号）时，再回退返回父级的 `OPTIONS 204` 或 `405 Method Not Allowed`（若父子同路径各自注册了不同方法，合并 `Allow` 头）。
  2. 保持 `compiled_fallback` 仍严格位于 `405` 判定之后（延续 `app_routes.mbt:174-176` 契约）。
  3. 移除 `App::freeze` 与 `App::rebuild_validate_router` 中 `r.add(...) catch { _ => () }` 的静默吞错，改为显式返回 `AppBuildError`（确保内部不变量异常时 fail-fast 而非静默丢路由）。
- **验收标准**：
  - 单测覆盖：父应用注册 `GET /sub/users`、子应用挂载于 `/sub` 注册 `POST /users` 时，`POST /sub/users` 正常命中子应用，`DELETE /sub/users` 返回 `405` 且 `Allow` 包含正确方法；`compiled_fallback` 不抢占 `405`。

### - [x] `TASK-02` [P1] 修复 `adapter-native` `Lifecycle` 泄露与 `spawn_lifecycle_tasks` 静默吞错
- **定位**：`packages/adapter-native/server.mbt`（`1190-1241`）、`packages/ciallo/core/app.mbt`（`774-778`、`AppOptions`）
- **改造内容**：
  1. 在 `adapter-native` `serve_with_ws` 中，先解析并绑定监听地址（或紧接在 `app.start_lifecycles()` 后立即注册符合 ADR-012 非屏蔽子任务超时的 `errdefer` 回收已启动的 `Lifecycle`），确保 `Addr::parse` 失败或 `EADDRINUSE` 端口冲突时不会泄露连接池/Redis/Cron 资源。
  2. 在 `AppOptions`（或 `spawn_lifecycle_tasks`）新增 `on_background_error : ((String, Error) -> Unit)?` 回调（默认输出结构化错误到 `stderr`）；`App::spawn_lifecycle_tasks` 包裹 `lc.run_background()` 捕获异常并调用该回调，同时保留 `allow_failure=true` 语义避免单个后台协程拖垮主服务。
- **验收标准**：
  - 单测验证：`serve_with_ws` 端口占用失败时已启动 `Lifecycle::on_stop` 被逆序调用；`run_background()` 抛错时 `on_background_error` 收到正确的 `lifecycle_name` 与错误对象且主服务继续运行。

### - [x] `TASK-03` [P1] 收紧 `KvStore` 原子 CAS 契约，防止 `KvDistributedLock` 静默降级
- **定位**：`packages/ciallo/runtime/runtime.mbt`（`344-379`、`829-950`）、`packages/ciallo/runtime/lock.mbt`（`124,132,149`）、`packages/redis-plugin/plugin.mbt`（`90-270`）、`docs/decisions/027-distributed-lock-contract-and-kv-cas.md`
- **现状核验**：官方 `MemoryKv` 与 `RedisKvStore` 已提供原子覆写，但 `KvStore` 默认 `= _` 实现仍为非原子 `get`→`put/delete`（ADR-027 当初为兼容测试替身保留），导致外部/自定义 `KvStore`（如 Cloudflare Workers KV）接入 `KvDistributedLock` 时静默存在 TOCTOU 竞态。
- **改造内容**：
  1. 为 `KvStore` 新增默认方法 `supports_atomic_cas(Self) -> Bool = _`（默认返回 `false`），在 `MemoryKv` 与 `RedisKvStore` 覆写返回 `true`（或结合 ADR-027 评估拆出 `AtomicKvStore` 并在 `KvStore` 默认 CAS 返回 `RuntimeError::Unavailable`）。
  2. `KvDistributedLock` 在构造或 `acquire`/`renew`/`release` 时强制校验 `store.supports_atomic_cas()`，不支持时立即 fail-closed 返回 `RuntimeError::Unavailable`，禁止在非原子 KV 上运行分布式锁。
  3. 同步更新 ADR-027 与 `SKILL.md` 说明。
- **验收标准**：使用仅实现基础 `get`/`put`/`delete` 的自定义 `KvStore` 构造或调用 `KvDistributedLock` 时明确返回 `RuntimeError::Unavailable`；现有 `MemoryKv`/`RedisKvStore` 与测试替身回归全绿。

### - [x] `TASK-04` [P1] 修复 `adapter-js` Bun/Node WebSocket 停机阻塞、Ping/Pong 与配置硬编码
- **定位**：`packages/adapter-js/server.mbt`（`81-168,205,243-252,408,644-715,768-774`）、`packages/adapter-js/websocket.mbt`（`38-43`）
- **现状核验**：不仅 Bun（144 行），Node 路径（408 行）也将 WS `onUpgrade` 放入 `inFlight`，两者在存在空闲长连接时优雅停机都会卡满整个 `shutdown_timeout_ms`。
- **改造内容**：
  1. **Bun & Node 优雅停机分离 WS 追踪**：将活跃 WebSocket 连接从 HTTP `inFlight` 集合中独立出来（改为 `activeWebSockets` 集合）；`close()` 阶段先向活跃 WS 发送 `1001 Going Away` close 帧并等待短暂宽限，再排空普通 HTTP `inFlight`，避免空闲长连接阻塞停机超时。
  2. **Bun Ping/Pong 补齐**：在 Bun WS adapter 实现 `__cialloPing` / `__cialloPong`（转发至 `ws.ping(data)` / `ws.pong(data)`）；对 Cloudflare Workers 平台限制（标准 WebSocket API 无底层 ping/pong 控制帧）在文档中明确标注。
  3. **消除硬编码配置**：在 `JsServeOptions` 增加 `idle_timeout_seconds`（Bun `idleTimeout`）与 `max_ws_message_bytes`（替换 Node 硬编码 `16 MiB`）；在 `JsHttpServer` 结构体持久化 `shutdown_timeout_ms`，使手动 `srv.close()` 默认沿用启动时的超时配置而非回退 `5000ms`。
- **验收标准**：
  - Node 与 Bun 集成测试验证：存在空闲 WS 连接时 `srv.close()` 在百毫秒级完成而非卡满 `shutdown_timeout_ms`；Bun ping/pong 生效；`srv.close()` 遵守启动传入的 `shutdown_timeout_ms`。

### - [x] `TASK-05` [P1/P2] 修复 `Stage 7` `FieldMask` 二次解析与 `OpenApiDocsBundle` 引用环/延迟报错
- **定位**：`packages/ciallo/core/pipeline.mbt`（`728-765`）、`packages/ciallo/core/openapi_docs.mbt`（`29-32,120-161`）、`packages/ciallo/core/app.mbt`
- **现状核验**：当 handler 在 Stage 5 走快速路径设置了 `ast_normalized_body`，而 `AfterHandle`/`AroundHook` 改写了 `response.body` 时，Stage 7 `STAGE_SPARSE_FIELDS` 投影完成后，`STAGE_RESP_SCHEMA` 仍拿旧引用做 `physical_equal` 导致重复 `parse + normalize + stringify`。
- **改造内容**：
  1. 在 Stage 7 记录 `projected_in_stage7 : Bool`（或在投影成功后更新/跳过 `STAGE_RESP_SCHEMA`），确保已通过 `apply_sparse_field_mask_parsed` 结合 `route_resp_schema` 投影的响应不再触发 Track 2 二次遍历。
  2. 移除 `OpenApiDocsBundle` 闭包中捕获 `cached_specs : Array[(App, Bytes)]` 形成的 `App` 强引用环：改为在 `App` 上挂载按需/freeze 缓存槽或注册 freeze 校验钩子，在保持“允许先装 `OpenApiDocsBundle` 后注册业务路由”的前提下，使 `DuplicateOperationId` / `InvalidPattern` 在 `App::freeze()` 阶段即 fail-fast 暴露，并消除测试/热重建时的 `App` 内存驻留。
- **验收标准**：
  - 单测验证：`AfterHandle` 改写 JSON Body + `?fields=...` 时不再触发 Track 2 重复解析；含重复 `operation_id` 且启用 `OpenApiDocsBundle` 的 `App` 在 `freeze()` 阶段即报错。

---

## Wave 2：版本治理、规范一致性与安全默认加固

### - [x] `TASK-06` [P1] 恢复 `.changeset/config.json` 联动组并统一 `v0.5.0` 发版基线
- **定位**：`.changeset/config.json`、`docs/spec/architecture-and-contracts.md`（`127-135`）、`AGENTS.md`（`59`）
- **现状核验**：`0ab19e4c` 意外将 `.changeset/config.json:7` 清空为 `"linked": []`，导致 34 个模块分裂在 `0.4.0` / `0.3.1` / `0.3.0` / `0.2.1` / `0.0.0` 五档，其中 `driver-mysql` 与 `kit-blob` 仍为 `0.0.0`。
- **改造内容**：
  1. 恢复 `.changeset/config.json` 的无环 `linked` 联动分组（基于 `76c24d02` 方案并补入 `unmbt/ciallo-driver-mysql` 与 `unmbt/ciallo-blob`），或在文档中同步明确分层联动策略。
  2. 在 `v0.5.0` 发版前将 `driver-mysql`、`kit-blob` 与全仓联动包收口至统一兼容版本基线，彻底消除下游依赖 `@0.0.0` 的现象。
  3. 同步增强 `@unmbt/ciallo-cli` 脚手架/诊断（可选提供兼容版本检查或本地工作区对齐辅助）。
- **验收标准**：`.changeset/config.json` 与 `AGENTS.md`/`architecture-and-contracts.md` 完全一致；全仓无未纳入治理的公开包；`v0.5.0` changeset 演练无环且版本对齐。

### - [x] `TASK-07` [P1/P2] 补齐真正的拓扑 `Lifecycle` 与跨平台 `ServerOptions` 对齐
- **定位**：`packages/ciallo/runtime/runtime.mbt`（`456-462`）、`packages/ciallo/core/app.mbt`（`688-695,741-801`）、`packages/adapter-native/server.mbt`（`3-47`）、`packages/adapter-js/server.mbt`（`698-715`）、`docs/decisions/008-compile-time-di-lifecycle-bundles-and-enterprise-kit.md`、`docs/decisions/026-adapter-serve-options-and-trust-proxy.md`
- **改造内容**：
  1. 为 `Lifecycle` trait 新增默认方法 `depends_on(Self) -> Array[String] = _`（默认返回 `[]`，保持零破坏兼容）。
  2. 在 `App::freeze()` 对去重后的 `lifecycles` 执行稳定的 Kahn 拓扑排序：无依赖边时保持注册顺序，存在环依赖或缺失前置依赖（可选严格校验）时返回 `AppBuildError`，启动按拓扑序、停机按拓扑逆序。
  3. 对齐 `NativeServerOptions` 与 `JsServeOptions` 公共配置项：统一 `install_signal_handlers` 默认值语义（或在 ADR-026 明确并记录合理差异），为 `JsServeOptions` 补齐 `public_origin`、`max_ws_message_bytes`、`idle_timeout_seconds` 等运行时可支持选项。
- **验收标准**：
  - 单测覆盖：乱序注册 `A(depends_on=["B"])`、`B` 时按 `B -> A` 启动、`A -> B` 停止；环依赖 `A <-> B` 在 `freeze()` 报错；无依赖时严格保持注册序。

### - [x] `TASK-08` [P1/P2] `kit-security` 默认强度、密钥防呆与 `Cookie` 非法配置校验
- **定位**：`packages/kit-security/password.mbt`（`278-335,581-584`）、`packages/kit-security/session.mbt`（`5-14,383-409`）、`packages/kit-security/http_guards.mbt`（`756-774`）、`packages/webstd/http/cookie.mbt`（`132-135`）、`packages/adapter-{js,native}/`
- **现状核验**：`Pbkdf2Hasher` 默认 `iterations = 10000`、`Argon2idHasher` 默认 `memory_kib = 1024, iterations = 2` 均偏低；`CsrfBundle::install` 未校验 `opts.secret` 长度；`Cookie::to_set_cookie_header()` 对非法配置（如本地 HTTP 下误用 `__Host-`）静默返 `""` 并被适配器静默丢弃。
- **改造内容**：
  1. 提高 `Pbkdf2Hasher` 默认迭代数（如 `100_000`–`600_000`，同时提供 `Pbkdf2Hasher::edge_worker()` 适配 CF Workers CPU 预算与 `testing()` 预设）；评估并提高 `Argon2idHasher` 生产默认参数并补充 OWASP 选型文档与 `SKILL.md` 指引。
  2. 在 `CsrfBundle::install` 中校验 `Some(secret)` 非空且长度满足最小安全阈值（如 `>= 32` 字节）；提供统一的生产密钥强度校验 helper（校验最小长度、非全零/低熵及禁止 `derive_session_key(b"")`）。
  3. 在 `webstd/http/cookie.mbt` 提供显式 `Cookie::validate(self) -> Result[Unit, CookieError]`（或说明违反 `__Host-`/`__Secure-`/非法字符原因）；适配器层在丢弃无效 Cookie 时保留防注入兜底并支持诊断告警钩子/日志。
- **验收标准**：单测覆盖弱/空 CSRF 密钥拒绝、密钥防呆 helper、`Cookie::validate` 错误分类，以及新默认密码哈希的向后验证兼容性（旧哈希仍可 `verify`）。

### - [x] `TASK-09` [P2] 文档、规范与版本边界全量同步
- **定位**：`README.mbt.md`、`docs/spec/architecture-and-contracts.md`（`190-192`）、`AGENTS.md`（`28`）、`packages/adapter-js/SKILL.md`、`js/ciallo-cli/README.md`
- **改造内容**：
  1. 更新 `README.mbt.md`：同步为 **34 个公开模块**、`ADR-001 ~ ADR-027`，将 `driver-mysql` 从“独立孵化”改为已落地模块，补齐 `v0.4`/`v0.5` 新增模块（`ssr`/`ssr-rabbita`/`ssr-qjs`、`kit-blob`、`kit-compress`、`kit-static`、`kit-queue-{redis,outbox}`、`js/` 伴生工作区）。
  2. 更新 `docs/spec/architecture-and-contracts.md`：`packages/ciallo` 依赖图补入 `unmbt/ciallo-id`（Tier 0）；更新 `AGENTS.md:28` 为 `ADR-001 ~ ADR-027`。
  3. 明确区分 **运行时 Node.js 18+**（`adapter-js`）与 **开发期 CLI / `node:sqlite` 工具链 Node.js >= 22.5.0**（`js/ciallo-cli`）的版本要求。
- **验收标准**：文档中的模块数、ADR 编号、依赖矩阵与仓库实况 100% 一致。

---

## Wave 3：下游反哺核心 DX 能力升级

### - [x] `TASK-10` [P1/P2] `ciallo-gen` 支持 `priv struct` Schema、严格方言校验与友好 CLI 诊断
- **定位**：`packages/gen/schema_gen_parse.mbt`（`574-703`）、`packages/gen/schema_gen.mbt`（`211-225,550-610`）、`packages/gen/cmd/ciallo-gen/main.mbt`（`101-107,214-228` 及 17 处 `abort()`）
- **改造内容**：
  1. **`priv struct` Schema 派生**：在 `schema_gen_parse.mbt` 解析 `td.vis`；对非 `pub` 结构体在 `schema_gen.mbt` 生成包内可见的 `impl @schema.Schema for <Type>`（及对应 `ToJson`/`FromJson`，不输出 `pub impl` / `pub extend`），消除 `ciallo-admin` 等下游为内部配置结构体手写 `Schema` 的样板。
  2. **严格方言解析**：`parse_dialect_arg` 显式匹配 `"pg" | "postgres" | "postgresql" | "sqlite" | "d1" | "mysql"`，遇到未知/拼写错误方言（如 `msyql`）返回 `Err(...)` 并以非零退出码终止。
  3. **消除 `abort()`**：将 `cmd/ciallo-gen/main.mbt` 的 17 处 `abort(...)` 替换为清晰的 `stderr` 诊断输出 + 非零退出码（不再像运行时 panic）。
  4. **输入文件预过滤**：在 `read_mbt_input_files` 与 `Wire` 扫描阶段即跳过 `*_test.mbt`、`*_wbtest.mbt`、`*.gen.mbt`，减少无效磁盘读取 I/O。
- **验收标准**：新增 `priv struct` + `#ciallo.schema` 单测与端到端生成验证；未知 `--dialect` 稳定返回非零退出码与可读错误消息；全文件无 `abort()`。

### - [x] `TASK-11` [P2] `ciallo-orm` `AuditHook` 支持表级排除与操作级 opt-out
- **定位**：`packages/orm/query/hooks_tenant_audit.mbt`（`301-447`）、`packages/orm/query/db.mbt`（`QueryContext` / `Db`）
- **改造内容**：
  1. 为 `AuditHook` 新增可选配置 `exclude_tables : Array[String]`（或检查表元信息是否存在审计列），使关联表/控制表/日志表无需再绕过 `Db` 写裸 SQL。
  2. 提供操作级 opt-out 能力（如 `QueryContext` 增加 `skip_audit : Bool` 或 `Db::without_audit()` / `Db::without_hooks()` 轻量派生），支持“登录更新 `last_login_at` 不覆写 `updated_at`/`updated_by`”等细粒度业务场景。
- **验收标准**：单测覆盖表级排除、`skip_audit` 跳过审计列注入、默认行为保持不变。

### - [x] `TASK-12` [P2] `ciallo/core` 支持 `delete_typed` 可选 JSON Body 与 `Context::json_opt`
- **定位**：`packages/ciallo/core/app_typed.mbt`（`145-161,267`）、`packages/ciallo/core/context_request.mbt`（`219-254,495-514`）
- **改造内容**：
  1. 在 `Context` 新增 `json_opt(self) -> Json?` 与 `json_as_opt[T : @json.FromJson + @schema.Schema](self) -> T?`：当请求体为空（且未强制要求 JSON Content-Type）时返回 `None`，非空时按既有 Schema 校验与反序列化规则解析。
  2. 新增支持可选 JSON Body 的 `DELETE` 类型化注册接口（如 `delete_typed_with_opt_body` / `delete_no_content_with_opt_body` 或扩展 `delete_typed`），同步将可选 `requestBody`（`required: false`）写入 OpenAPI 元数据，消除代码与 OpenAPI 文档割裂。
- **验收标准**：单测覆盖 `DELETE` 空体、合法 JSON 体、非法 JSON 体（400/422）及生成的 OpenAPI `requestBody.required == false`。

### - [x] `TASK-13` [P2] `HttpClient` 支持重定向逐跳拦截钩子 `on_redirect`
- **定位**：`packages/ciallo/runtime/runtime.mbt`（`385-423`）、`packages/adapter-native/http_client.mbt`、`packages/adapter-js/http_client.mbt`
- **改造内容**：
  1. 在 `HttpSendOptions` 增加 `on_redirect : ((Int, String, String) -> Result[Unit, String])?`（或结构化 `RedirectDecision`：允许/中止/拒绝，入参含跳数、当前 URL、目标 `Location` URL）。
  2. 在 `adapter-native` 与 `adapter-js` 实现：当 `follow_redirects == true` 且配置了 `on_redirect` 时，底层使用手动重定向模式逐跳回调校验，一旦回调拒绝立即中止请求并向上返回明确错误，支撑下游反向代理安全防 SSRF 跳转。
- **验收标准**：Native 与 JS 双端单测覆盖合法重定向放行、回调拦截内网跳转、超过 `max_redirects` 终止。

### - [x] `TASK-14` [P2] `ciallo-gen eden` TS 客户端增强 `onUnauthorized` 与错误抑制协同
- **定位**：`packages/gen/eden_ts.mbt`（`700-729`）、`js/` 运行时辅助包（如适用）
- **改造内容**：
  1. 在 Eden TS `ClientOptions` 新增可选 `onUnauthorized?: (ctx: ErrorContext) => void | Promise<void>`（或为 `ErrorContext` 增加 `handled` / `suppressError` 标记，以及 `suppressOnErrorWhenUnauthorized?: boolean` 默认 `true`）。
  2. 约定当收到 `401` 且用户配置了 `onUnauthorized` 时，优先执行 `onUnauthorized` 并默认抑制通用 `onError` 的 UI 提示，避免下游多端应用各自编写 `status === 401` 防重逻辑。
- **验收标准**：生成的 TS 客户端通过 `tsc` 与 Vitest 测试，覆盖 `401` 仅触发 `onUnauthorized` 不重复触发错误提示、显式关闭抑制时两者均触发。

---

## 推进顺序与验证清单

1. **Wave 1 → Wave 2 → Wave 3** 按序推进，每完成一个 Wave 更新对应单测、`docs/spec/` 与受影响的 `SKILL.md`。
2. 全量验证基线（需具备 `moon`、Node >= 22.5、`pnpm`）：
   - `moon check --all` / `moon test --all`（覆盖 `native`、`js`、`wasm` 目标）
   - `pnpm -C js test` / `pnpm -C js build`
   - 若涉及 `ciallo-gen` 与 `eden_ts` 变更，在下游 `ciallo-admin` 与 `flow-board` 回归 `ciallo-gen --check` 与类型检查。
3. **审计核验备注**（已核实无需误改的细微差异）：
   - `KvStore` 官方实现 `MemoryKv` 与 `RedisKvStore` 已具备原子 CAS，本轮 `TASK-03` 重点是防止第三方/自定义 `KvStore` 静默降级，而非重写已有官方实现。
   - `Stage 7` `FieldMask` 二次解析仅在 `AfterHandle`/`AroundHook` 改写过 Stage 5 响应体时触发，正常直出路径已走快速通路。
   - `ciallo-gen` 三个下游生成器已内部跳过 `*_test.mbt`/`*_wbtest.mbt`/`*.gen.mbt`，`TASK-10` 预过滤旨在消除多余磁盘读取而非修复错误生成。
