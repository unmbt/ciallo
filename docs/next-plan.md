# unmbt/ciallo v0.5 架构收敛与全栈 DX 打磨计划（v0.5 Round 4 / Next Plan）

> **版本归属**：归入 **`v0.5` 统一发版轨道**（`v0.5` 尚未发包，本计划作为 `v0.5` Round 4 合入，随 `v0.5.0` 一并发布，不单开 `v0.6`）  
> **基线状态**：承接 `v0.5` Round 1–3（`ADR-001` ~ `ADR-025`，34 个公开 MoonBit 模块 + `js/` 伴生 pnpm 工作区；Round 3 `TASK-01` ~ `TASK-12` 已于 `0a90590` 验收完成）  
> **驱动场景**：基于下游 `unmbt/ciallo-admin` 与企业级参照工程 `demo` 的架构、安全、规范与 DX 实证复盘，集中上收下游被迫手写的通用垫片，修复已暴露的封装/去重缺陷，并补齐 ORM、`ciallo-cli` 与 Eden TS 的体验短板。  
> **当前状态**：`In Progress`（Wave 1、Wave 2、Wave 3、Wave 4 已完成验收，Wave 5 待推进；涉及公共 API 或跨模块契约变更须先同步 `docs/spec/` 与对应 ADR）

---

## 0. 背景、痛点映射与边界守卫

### 0.1 下游实证痛点 → `ciallo` 归属与改造映射

| 下游实证痛点（`ciallo-admin`） | 根因分析 | Round 4 目标模块 | 对应任务 |
| :--- | :--- | :--- | :---: |
| `AdminServerConfig` 等配置放弃 `load_as`，各服务手抄 `cfg_*` 解析；密钥明文 `String` | `coerce_env_json` 缺空白 trim、空串处理与 CSV → `Array[String]`；`Secret[T].value` 为 `pub` 只读字段绕过 `expose()` | `packages/kit-config` | `TASK-01` |
| `/readyz` 对 DB/Redis 重复探活；`admin-server`/`job-server` 各手写一份探针 | `ActuatorBundle` 合并 `app.health_checks()` 与 `extra_checks` 未去重；框架未提供开箱即用的 `SqlHealthCheck` / `RedisHealthCheck` | `packages/kit-actuator`、`orm`、`redis` | `TASK-02` |
| 流式上传被迫手写 136 行 FIPS 180-4 SHA-256（`sha256_stream.mbt`） | `webstd/crypto` 仅有 `Poly1305State` 增量接口，SHA-256/512 仅为一次性 API | `packages/webstd/crypto` | `TASK-03` |
| 手写 `err_bad_request` / `err_not_found` 等包装与 90 行 `parse_redis_url`（不支持 IPv6 / URL 编码密码） | `kit-problem` 仅导出 `conflict`/`gateway_timeout`/`service_unavailable`；`redis` 缺 `RedisConfig::from_url` | `packages/kit-problem`、`packages/redis` | `TASK-04` |
| 14 条 `204 No Content` 路由被迫降级为非类型化接口 + 手写 `body_schema` / `ResponseKind::Empty`；重复手写 `extract_client_ip` 与每路由 `tags` | `ciallo/core` 缺无响应体强类型路由、`App::guard_group` 缺 `tags?`、`Context` 缺 `client_ip()` 便捷方法 | `packages/ciallo/core` | `TASK-05` |
| 用 `UuidV7` 当 Argon2id 盐；手写 171 行 `sanitize.mbt`（且 `truncate_utf16` 可能截断代理对） | `PasswordHasher::hash_password` 强制要求传入 `salt~`；缺统一 JSON/Query 脱敏器与 Unicode 安全截断 | `packages/kit-security` | `TASK-06` |
| 每个 `cmd/node/main.mbt` 手写 `extern "js"` 读 `process.env` 与 `.env` | 缺少跨目标 `load_process_env()` / `read_dotenv_file()` | `packages/kit-config`、`adapter-{native,js}` | `TASK-07` |
| `@ciallo_native.serve` 与 `@ciallo_js.serve` 签名/返回值不一致；`ignore(...)` 满屏 | 5 个 `trust_proxy*` 参数多处平铺重复；`serve` 参数风格分裂；`App` 原地修改与链式返回 `Self` 混用 | `packages/ciallo/core`、`adapter-{native,js}` | `TASK-08` |
| `ciallo.config.json` 被迫把 MySQL/SQLite 迁移拆在 root 与 `apps.admin-server`；手列 5 个 `dto_*.mbt` | `gen.migrations` 仅支持单对象（`eden` 已支持数组）；`gen.schemas` 不支持 glob/目录；未接 `gen.orm`/`gen.wire` | `js/ciallo-cli` | `TASK-09` |
| `api-client/src/index.ts` 重写 300+ 行 `createAdminRawClient` 与 `invokeProxyRaw`；单文件 `admin.client.ts` 达 4,579 行 | Eden TS 未暴露复用同一管线的 `client.raw(...)`；运行时全部内联进生成文件 | `packages/gen`、`js/` | `TASK-10` |
| 后端 `dev` 无自动重建重启与统一检查入口 | `ciallo-cli` 仅有 `gen` 和 `build` | `js/ciallo-cli` | `TASK-11` |
| 下游写 132 处 `raw_query`/`raw_exec` 绕过 ORM Hook；手写 `and_expr`、`escape_like_literal`、`ms * 1000L` | `orm/ast` `Expr` 仅有 `and_`/`or_`/`not_`，缺乏轻量查询 DSL；`QueryContext` 仅接受 `now_micros?` | `packages/orm/{ast,query}` | `TASK-12` |
| 手写 `DistributedLock` 包装（Redis/DB/MemoryKv），且 `MemoryKv` 续期为非原子 `get`+`put` | `ciallo/runtime` 无统一 `DistributedLock` 契约；`KvStore` 缺 `compare_and_swap` / `expire_if_equals` | `packages/ciallo/runtime`、`data-core`、`orm`、`redis` | `TASK-13` |
| 手写 `parse_cron_auto`；长任务锁无自动续期 | `CronExpr` 仅分离 `parse` / `parse_with_seconds`；`CronRunner` 仅在获取时一次性给 TTL | `packages/kit-queue` | `TASK-14` |
| 多个核心 `.mbt` 达 1,700–3,600+ 行；`schema_gen` 膨胀 ~6.25×；本地联调 `moon.work` 需手列 24 项 | 随 Round 1–3 快速迭代积累的大文件与仓库卫生债务 | 全 Workspace | `TASK-15` |

### 0.2 明确留在下游的 Non-Goals（边界守卫）

- **业务域垂直切片与策略**：RBAC 权限树、动态代理 SSRF 白名单/业务路由、字典/区划/操作日志表结构与接口；
- **前端框架封装与 UI**：Naive UI / Vant 组件、Pinia Store、页面级路由守卫；
- **重型 ORM 魔法或隐式全局状态**：`orm/ast` 仅提供显式、零反射的轻量构建器，不引入运行期反射或隐式线程局部事务。

---

## 1. 总体分批路线与任务矩阵

| Wave | Task | 优先级 | 归属模块 / 目录 | 关联文档 / ADR | 核心交付 |
| :--- | :--- | :---: | :--- | :--- | :--- |
| **Wave 1** | `TASK-01` | **P0** | `packages/kit-config` | 同步 Spec | `Secret[T].value` 私有化；`coerce_env_json` 支持 trim、空串处理、CSV → `Array[String]` |
| **Wave 1** | `TASK-02` | **P0** | `packages/kit-actuator`、`orm`、`redis` | 同步 Spec | `ActuatorBundle` 探针按名去重；内置 `SqlHealthCheck` / `RedisHealthCheck` |
| **Wave 1** | `TASK-03` | **P1** | `packages/webstd/crypto` | 同步 Spec | 增量流式 `Sha256State` / `Sha512State`（对齐 `Poly1305State`） |
| **Wave 1** | `TASK-04` | **P1** | `packages/kit-problem`、`packages/redis/client` | 同步 Spec | 补全常用 HTTP 状态码构造器；`RedisConfig::from_url`（复用 `webstd/url`） |
| **Wave 2** | `TASK-05` | **P1** | `packages/ciallo/core` | 同步 Spec | `204` 无响应体强类型路由；`App::guard_group` `tags?`；`Context::client_ip()` |
| **Wave 2** | `TASK-06` | **P1** | `packages/kit-security` | 同步 Spec | `hash_password_auto`（CSPRNG 盐）；通用 JSON/Query 脱敏器与 Unicode 安全截断 |
| **Wave 2** | `TASK-07` | **P1** | `packages/kit-config`、`adapter-{native,js}` | 同步 Spec | 跨目标 `load_process_env()` / `read_dotenv_file()` |
| **Wave 2** | `TASK-08` | **P1** | `packages/ciallo/core`、`adapter-{native,js}` | **ADR-026**（按需） | 统一 `serve` 签名、抽离 `TrustProxyOptions`、`App` 注册 `ignore(...)` 噪音收敛 |
| **Wave 3** | `TASK-09` | **P1** | `js/ciallo-cli` | 修订 ADR-021 | `gen.migrations` 支持数组、`gen.schemas` 支持 glob/目录、接入 `gen.orm`/`gen.wire` |
| **Wave 3** | `TASK-10` | **P1/P2** | `packages/gen/eden_ts.mbt`、`js/` | 同步 Spec | Eden TS 暴露 `client.raw(...)` + `extractProblemDetails` / `parseContentDispositionFilename`；P2 评估 `@unmbt/ciallo-client` 与按 Tag 分文件 |
| **Wave 3** | `TASK-11` | **P1/P2** | `js/ciallo-cli` | 修订 ADR-021 | **[P1]** `ciallo dev`（零依赖 watch + 变更分级 + 影子 `.exe` 防锁 + 进程树清理 + 增量 `gen`）；**[P2]** `check` / `doctor` / `init` |
| **Wave 4** | `TASK-12` | **P1** | `packages/orm/{ast,query}` | 同步 Data Spec | 轻量 `Expr` 构建 DSL、`escape_like_literal` / `like_contains`、`QueryContext.now_ms?` |
| **Wave 4** | `TASK-13` | **P2** | `packages/ciallo/runtime`、`orm/plugin`、`redis-plugin` | **ADR-027** | 统一 `DistributedLock` 契约与 Redis/SQL/KV 实现；`KvStore` `compare_and_swap` / `expire_if_equals` |
| **Wave 4** | `TASK-14` | **P2** | `packages/kit-queue` | 同步 Spec | `CronExpr::parse_auto`（5/6 段）；`CronRunner` 可选内置租约自动续期 |
| **Wave 5** | `TASK-15` | **P2** | 全 Workspace | 同步 `AGENTS.md`/`README.md` | 超大 `.mbt` 拆分、`schema_gen` 膨胀评估、仓库卫生与文档/示例计数对齐 |

### 全局执行与验收红线

1. 遵守 [AGENTS.md](../AGENTS.md) 中的 MoonBit v1.0.0-rc1+ 红线：`Int32`/`UInt32`/`T?` 规范名、`Type::Type(...)` 构造器、`trait`/`impl` 带 `fn`、`#non_exhaustive` 枚举、`extern "js"` 仅传 `FixedArray[T]`/`Bytes`、严禁引入外部 `moonbitlang/async`、不破坏 Tier 0/1/2 DAG。
2. **SDD 先行**：公共签名变更先更新 `docs/spec/` 与对应 ADR，再实现并执行 `moon info` 核对 `.mbti` diff。
3. **零警告全矩阵门禁**：
   - MoonBit：`moon fmt --check`、`moon info`、`moon check --deny-warn`、`moon test`（覆盖各模块声明目标，JS 目标含 Node.js + Bun）。
   - JS：`pnpm --dir js -r typecheck`、`pnpm --dir js -r build`、`pnpm --dir js -r test`（`TASK-15` 后补 `lint`）。
   - 发版治理：每个 Wave 完成后通过 `.changeset/*.md` 记录变更，严禁手改版本号或 `.moonset/release-state.json`。

---

## 2. 分项详细设计

### Wave 1：安全封装缺陷与高频基础补全

#### - [x] `TASK-01` [P0] `kit-config`：`Secret[T]` 封装收口与 `coerce_env_json` 增强
- **定位**：`packages/kit-config/secret.mbt`、`packages/kit-config/config.mbt`、`packages/kit-config/pkg.generated.mbti`
- **现状痛点**：
  - `Secret[T]` 声明 `pub struct Secret[T] { value : T }`，调用方可直接读 `.value` 绕过 `expose()` 审计入口。
  - `coerce_env_json` 不做空白 trim、不处理空串 `""`（可选整型/布尔/字符串字段校验失败）、不支持 CSV 字符串 → `Array[String]`（如 `CORS_ALLOWED_ORIGINS=http://a,http://b`），导致下游放弃 `load_as`。
- **接口与设计**：
  1. 将 `Secret[T]` 内部字段改为 `priv value : T`，仅通过 `Secret::expose` 访问（`v0.5.0` 未发版前直接收口）。
  2. `coerce_env_json`：对 `Boolean`/`Integer`/`Number` 先 `trim()`；对 `Array(String)` 在源值为 `String` 且来自 env/dotenv 层时按逗号拆分为非空去空白数组；明确空串对可选/可空字段的处理规则（`""` 视为缺失/`None`，保留 `String` 非空字段校验）。
  3. 同步核查 `examples/*` 与单测，确保 `load_as` 与 `#ciallo.schema` 配置结构体端到端可用。
- **验收标准**：四目标单测覆盖 `Secret` 不可直接读 `.value`、` " 8080 " ` / ` " TRUE " ` / ` "" ` / CSV 数组转换与 `.env` 解析失败显式报错。

#### - [x] `TASK-02` [P0] `kit-actuator`：探针去重与内置 `SqlHealthCheck` / `RedisHealthCheck`
- **定位**：`packages/kit-actuator/actuator.mbt`、`packages/orm/plugin/`、`packages/redis-plugin/`
- **现状痛点**：
  - `actuator.mbt` 将 `app.health_checks()` 与 `options.extra_checks` 直接拼接，未按 `check_name()` 去重，下游同时传两者时每次 `/readyz` 会执行两遍探活并覆盖 `components[name]`。
  - 下游 `admin-server` 和 `job-server` 各自手写 `DbHealthCheck` / `RedisHealthCheck` / `JobDbHealthCheck`。
- **接口与设计**：
  1. `run_readiness_probes` / `/readyz` 路由按 `check_name()` 去重（保留后注册或先注册并在文档中写明，同时在 `debug` 模式下可提示重复名）。
  2. 在 `unmbt/ciallo-orm/plugin` 提供 `SqlHealthCheck`（执行 `SELECT 1`，记录 `dialect` 与 `elapsed_micros`）；在 `unmbt/ciallo-redis-plugin` 提供 `RedisHealthCheck`（执行 `PING`）。不破坏 `kit-actuator` 零数据层依赖边界。
- **验收标准**：同名探针仅执行一次的回归单测；`SqlHealthCheck` / `RedisHealthCheck` 成功与失败路径单测。

#### - [x] `TASK-03` [P1] `webstd/crypto`：增量流式 `Sha256State` / `Sha512State`
- **定位**：`packages/webstd/crypto/`
- **现状痛点**：`webstd/crypto` 已有 `Poly1305State::{Poly1305State, update, finalize}`，但 SHA-256/512 仅暴露一次性 `sha256(BytesView)` / `sha256_hex(BytesView)`，迫使下游流式上传手写 136 行 SHA-256。
- **接口与设计**：
  - 复用内部压缩状态暴露 `Sha256State` 与 `Sha512State`：`::new()`/`::Sha256State()`、`update(Self, BytesView) -> Unit`、`finalize(Self) -> Bytes`、`finalize_hex(Self) -> String`（以及 `clone` / `reset` 按需），保持零 `core/async` 与全四目标支持。
- **验收标准**：全四目标 FIPS 180-4 向量测试（含空输入、64/128 字节块边界、单字节分片与大块一致）。

#### - [x] `TASK-04` [P1] `kit-problem` 状态码构造器与 `redis` `RedisConfig::from_url`
- **定位**：`packages/kit-problem/`、`packages/redis/client/`
- **现状痛点**：
  - `kit-problem` 仅导出 `conflict`、`gateway_timeout`、`service_unavailable`。
  - `redis/client` 缺 `RedisConfig::from_url`，与 `driver-mysql` / `driver-pg` 不一致。
- **接口与设计**：
  1. `kit-problem` 补全带 `#callsite(autofill(loc))` 的 `bad_request` (400)、`unauthorized` (401)、`forbidden` (403)、`not_found` (404)、`unprocessable_entity` (422)、`too_many_requests` (429)、`internal` (500)，签名与 `conflict` 保持一致。
  2. `RedisConfig::from_url(StringView) -> RedisConfig raise @codec.DataError`，复用 `unmbt/webstd/url` 解析 `redis://` / `rediss://`、`[user:pass@]`（URL 解码）、IPv6 字面量 `[::1]:6379`、`/db` 与默认 RESP2 (`protocol_version=2`)。
- **验收标准**：`kit-problem` 各构造器状态码/默认 `code`/`loc` 单测；`RedisConfig::from_url` 覆盖 IPv4/IPv6、特殊字符密码、TLS、非法 scheme/port/db。

---

### Wave 2：Web 核心路由 DX、安全原语与跨端配置

#### - [x] `TASK-05` [P1] `ciallo/core`：204 无响应体强类型路由、`guard_group` `tags?` 与 `Context::client_ip()`
- **定位**：`packages/ciallo/core/`
- **现状痛点**：14 条 204 路由被迫写非类型化 `api.post/put/delete` + `ctx.json_as()` + 手动 `body_schema` + `response_kind=Empty`，极易与 OpenAPI 漂移；`guard_group` 缺 `tags?`；`remote_addr_key` 缺便捷方法。
- **接口与设计**：
  1. 提供 `post_no_content`、`put_no_content`、`patch_no_content`、`delete_no_content`（或 `*_typed_empty`，自动设置 `status=204`、`response_kind=Empty`、绑定 `Req : FromJson + Schema` 的 `body_schema`，handler 返回 `Unit`），并确认无 Body 的 `post_no_content_unit` / `delete_no_content` 用法简洁。
  2. `App::guard_group` 增加 `tags? : Array[String]`，自动合并到子路由 OpenAPI `tags`（不重复）。
  3. `Context::client_ip(self : Context) -> String?` 读取 `remote_addr_key`。
- **验收标准**：OpenAPI 生成快照验证 `204` 无响应体、`body_schema` 自动导出、`guard_group` `tags` 继承；`client_ip()` 在有无 `remote_addr_key` 时行为正确。

#### - [x] `TASK-06` [P1] `kit-security`：`hash_password_auto` 与通用 JSON/Query 脱敏器
- **定位**：`packages/kit-security/`
- **现状痛点**：`Argon2idHasher::hash_password` 强制调用方传 `salt~`；下游 `sanitize.mbt` 重复实现 JSON/Query 脱敏且按 UTF-16 切片截断可能劈开代理对。
- **接口与设计**：
  1. 为 `Argon2idHasher` / `Pbkdf2Hasher`（或 `PasswordHasher`）增加 `hash_password_auto(Self, StringView) -> String raise SecurityError`（内部使用 CSPRNG 生成 16 字节随机盐）。
  2. 提供可配置 `JsonSanitizer` / `sanitize_json_value` / `sanitize_json_text` / `sanitize_query_string`：默认复用 `mask_phone`/`mask_email`/`mask_id_card`/`mask_bank_card`/`mask_name` 与全量遮蔽键白名单（`password`/`secret`/`token`/`authorization`/`cookie`/`apikey`/`credential` 等），并按 Unicode 标量值（码点）安全截断，统一替代各处自研脱敏。
- **验收标准**：`hash_password_auto` 两次哈希结果不同且均可 `verify_password`；脱敏器覆盖嵌套对象、深度上限、emoji/生僻字截断边界与非 JSON 文本兜底。

#### - [x] `TASK-07` [P1] 跨目标环境与 `.env` 文件读取辅助
- **定位**：`packages/adapter-native/`、`packages/adapter-js/`（或 `packages/kit-config` 平台子包）
- **现状痛点**：每个 Node.js/Bun 后端入口都手写 35 行 `extern "js"` `js_read_env_pairs` / `js_read_dotenv_file`。
- **接口与设计**：
  - 保持 `kit-config` 纯核四目标零 I/O，在 `adapter-native` 与 `adapter-js`（或 `kit-config/io` `-all+native+js`）提供对称 API：`read_process_env() -> Map[String, String]` 与 `read_optional_text_file(path : StringView) -> String?`（JS 侧使用动态 `import("node:fs/promises")`，不污染 CF Workers 静态打包，且在文件不存在时返回 `None`，其它 I/O 错误可显式区分）。
- **验收标准**：Native、Node.js、Bun 单测通过；CF Workers `wrangler`/ESM 构建不被 `node:fs` 阻断。

#### - [x] `TASK-08` [P1] 跨适配器 `serve` 签名统一、`TrustProxyOptions` 与 `App` 注册 ergonomics
- **定位**：`packages/ciallo/core/`、`packages/adapter-native/`、`packages/adapter-js/`（按需新增 `docs/decisions/026-adapter-serve-options-and-trust-proxy.md`）
- **现状痛点**：
  - `@ciallo_native.serve(app, options=...) -> Unit` 与 `@ciallo_js.serve(app, host?, port?, ..., options?) -> JsHttpServer` 风格分裂。
  - `trust_proxy`、`proxy_header_strategy`、`trusted_proxy_cidrs`、`trusted_proxy_hops`、`real_ip_header` 5 个字段在多个结构体和函数中重复声明。
  - `App` 方法在原地修改并返回 `Self` 的设计下，配合 `mount_*_routes` 与 `guard_group` 导致调用方满屏 `ignore(...)`。
- **接口与设计**：
  1. 在 `packages/ciallo/core`（或 `runtime`）定义共享 `TrustProxyOptions`（含 `ProxyHeaderStrategy`），在 `NativeServerOptions`、`JsServeOptions` 与 `to_fetch_handler*` 中统一复用。
  2. 统一 `@ciallo_native.serve` 与 `@ciallo_js.serve` 以 `options?` 为主入口（收口冗余平铺参数或标注弃用）。
  3. 明确 `App` 路由注册风格规范（评估提供 `App::configure((App) -> Unit)` / 文档统一链式 vs 命令式用法，减少无意义 `ignore(...)`）。
- **验收标准**：Native/JS 适配器及全部 `examples/*` 迁移通过四目标 `--deny-warn`。

---

### Wave 3：CLI 多应用编排与 Eden TS 逃生舱

#### - [x] `TASK-09` [P1] `@unmbt/ciallo-cli`：`migrations` 数组化、`schemas` 自动发现与 `orm`/`wire` 接入
- **定位**：`js/ciallo-cli/src/{config.ts,commands.ts}`、`js/ciallo-cli/test/`
- **现状痛点**：`gen.migrations` 仅支持单对象；`gen.schemas` 需逐文件登记；`ciallo-gen` 已支持 `orm` 与 `wire`，但 `ciallo-cli` 未开放配置。
- **接口与设计**：
  1. `GenConfig.migrations` 扩展为 `MigrationsGenConfig | MigrationsGenConfig[]`（向后兼容单对象）。
  2. `GenConfig.schemas` 支持 `dir`/`glob` 模式（按 `*.mbt` 扫描含 `#ciallo.schema` 的文件，排除 `*.gen.mbt` 与 `*_test.mbt`）并与既有 `{ input, output }` 显式项兼容。
  3. 补接 `gen.orm` 与 `gen.wire`（含 `--check` 漂移校验）。
- **验收标准**：`js/ciallo-cli` 单测覆盖单/多迁移、glob 扫描与 `--check` 失败诊断。

#### - [x] `TASK-10` [P1/P2] `ciallo-gen eden --target ts`：`client.raw` 与运行时拆分
- **定位**：`packages/gen/eden_ts.mbt`、`packages/gen/eden_ts_runtime_test.mbt`、`js/`
- **现状痛点**：生成的 `createClient` 未暴露底层原始请求方法，下游被迫重写 300+ 行 `createAdminRawClient`；单个 `admin.client.ts` 已达 4,579 行（内联全部运行时）。
- **接口与设计**：
  1. **[P1]** 在 `--with-runtime` 产物上暴露 `client.raw(method, path, init?) -> Promise<Response>`，100% 复用 `getAuthToken`、`filterQueryValue`、`timeoutMs`、`maxRetries`、`shouldRetry`（含 403 重放）、`onRequest`/`onResponse`/`onError` 与 `ReadableStream` 非重放保护。
  2. **[P1]** 内置导出 `extractProblemDetails(input)`、`extractProblemMessage(input, fallback?)`、`parseContentDispositionFilename(header)`（RFC 5987）。
  3. **[P2]** 评估抽出零依赖 `@unmbt/ciallo-client` 伴生运行时包，并支持 `--split-by-tag` 按 Tag 分文件输出以降低 PR diff 噪音。
- **验收标准**：`eden_ts_runtime_test.mbt` 覆盖 `client.raw` 的认证、超时、403 重放与错误钩子；生成 TS 通过 `tsc --strict --noEmit`。

#### - [x] `TASK-11` [P1/P2] `@unmbt/ciallo-cli`：补齐 `ciallo dev`（热重启）与 `check` / `doctor` / `init`
- **定位**：`js/ciallo-cli/src/{cli.ts,config.ts,runner.ts,dev.ts,commands.ts}`、`js/ciallo-cli/test/`
- **现状痛点**：`ciallo-cli` 仅有 `gen` 与 `build`，后端开发只能一次性 `moon run`，改代码需手动重启；`runner.ts` 当前仅有同步 `spawnSync`，缺少异步受控子进程管理；对照 `demo` 的 `mvn-dev-watch.js`，须规避其仅限单应用、依赖原生 `@parcel/watcher`、`cmd.exe` 包装导致 Windows 残留子进程占端口、Windows 运行中产物被锁无法覆盖，以及不中断过时编译与不联动 `codegen` 等问题。
- **架构决策**：**不直接套壳 `moon build --watch`**（无法在构建前按变更类型插队跑 `ciallo-gen schema` / `migrate embed` 或处理 `.env` 重启）。由 `ciallo dev` 统一调度单次 `moon build --output-json --target-dir _build-dev`，既保留 `moon` 自身增量缓存，又通过 `artifact` JSON 精确获取可执行文件绝对路径，并保持 `@unmbt/ciallo-cli` **零运行时依赖**（Node `>=22.5.0`）。
- **接口与设计**：
  1. **[P1] `ciallo dev` 命令与配置**：
     - CLI：`ciallo dev [--app <name>] [--target native|js] [--no-gen] [--openapi] [--debounce <ms>] [--clear] [--config <path>]`。
     - `ciallo.config.json`（顶层及 `apps.<name>`）新增可选 `dev` 字段：`target`（默认 `native`）、`watch`（额外监听目录）、`ignore`、`debounceMs`（默认 `150`）、`drainTimeoutMs`（默认 `3000`）、`env`、`args`、`targetDir`（默认 `_build-dev`）；直接复用 `build.{native,js}.pkg`，零重复配置。
     - 多应用支持通过 `--app <name>` 指定单个应用；不传时按配置并行拉起并带 `[app]` 日志前缀（或仅配置单应用时省略前缀）。
  2. **[P1] 零依赖监听与防死循环忽略规则**：
     - 使用 Node 22 原生 `node:fs` `watch(dir, { recursive: true })`（Win/macOS/Linux 原生支持），不引入 `@parcel/watcher`。
     - 监听目录自动从 `ciallo.config.json` + `moon.work` `members`（含本地联调的 `../ciallo/packages/*`）+ `.env*` 推导。
     - 自动忽略 `_build*`、`.mooncakes`、`node_modules`、`target*`、`.git`、`dist`、`*_test.mbt`、`*.mbti`，以及**生成器自身产出**（`*.gen.mbt`、`openapi.json`、`eden.out`），杜绝 `gen` 写回触发无限重启。
  3. **[P1] 变更分级（避免每次保存都跑全套 `openapiTestPkg` `moon test`）**：
     | 变更类型 | 触发动作 |
     | :--- | :--- |
     | 测试 / 构建产物 / `*.gen.mbt` / `openapi.json` / `eden.out` | 忽略 |
     | `.env*` | 不编译，直接重启进程 |
     | 普通 `.mbt` / `moon.pkg` / `moon.mod` | `moon build --output-json` → 重启 |
     | 命中 `gen.schemas` 的 DTO | 单文件 `ciallo-gen schema` → `moon build` → 重启 |
     | 命中 `gen.migrations` 的 `.sql` | `ciallo-gen migrate embed` → `moon build` → 重启 |
     | 开启 `--openapi` 或终端按 `g` | 追加跑 `openapiTestPkg` + `eden` 刷新前端 TS 客户端 |
  4. **[P1] 产物隔离与 Windows 影子可执行文件（防文件锁）**：
     - 构建默认传 `--target-dir _build-dev`（与正式 `_build` 隔离，开发期间跑 `moon test` / `moon build` 互不踩踏）。
     - **Native 目标**：`moon build` 编译期间旧进程**继续运行**（编译失败旧服务不中断）；旧进程实际运行的是副本 `_build-dev/.run/<app>-<seq>.exe`，原 `native.exe` 不会被 Windows 锁死；编译成功后：优雅停旧并**等待 `close`** → 复制新产物为 `_build-dev/.run/<app>-<seq+1>.exe` → 清理旧副本 → 直接 `spawn` 新 `.exe`（**不包 `cmd.exe`**）。
     - **JS 目标**：解析 `moon build --target js --output-json` 输出的 `.js` 路径，停旧后直接 `spawn(process.execPath, [artifact])`（无文件锁问题）。
  5. **[P1] 异步 `runner`、可中断单飞队列与跨平台进程树清理**：
     - 在 `runner.ts` 新增异步 `spawnManaged`（复用 `resolvePlatformCommand`）。
     - 单飞 + 防抖队列（默认 150ms）合并变更并升级到最高动作级别；若 `moon build` 进行中又有新改动，立即中止过时构建进程并重跑新一轮（`ciallo-gen` 写文件阶段等待完成以防半截文件）。首次构建失败**不退出 CLI**，保持监听等待修复后自动拉起。
     - 跨平台停机：POSIX 使用 `detached: true`，先 `process.kill(-pid, "SIGTERM")`，超时后 `SIGKILL`；Windows 直接启动 `.exe` / `node.exe`，超时后用 `taskkill /PID <pid> /T /F` 兜底；**必须等待旧进程 `close` 后再启动新进程**以防 `EADDRINUSE`。
     - 启动子进程时自动注入 `CIALLO_DEV=1`，供业务应用在开发态缩短 graceful shutdown drain 超时。
     - TTY 交互快捷键（对齐 Vite）：`r` 立即重启、`g` 手动触发全量 `ciallo gen`（含 OpenAPI/Eden）、`c` 清屏、`q` 退出。
  6. **[P2] 配套诊断与脚手架子命令**：
     - `ciallo check`：串联 `gen --check` + `moon fmt --check` + `moon check --deny-warn`。
     - `ciallo doctor`：检查 `moon` / `node` / `pnpm` / `ciallo-gen` 版本与 `ciallo.config.json` 合法性。
     - `ciallo init`：脚手架生成最小 `ciallo.config.json` 与入口模板。
- **验收标准**：
  - `js/ciallo-cli` 单测覆盖参数解析、`dev` 配置校验、变更分级与防死循环忽略规则、队列合并与过时构建中断、`--output-json` `artifact` 解析、以及影子 `.exe` 切换逻辑；
  - Windows 与 POSIX 下冒烟验证：编译失败不杀旧进程、`.env` 变更免编译重启、改 DTO 仅跑单文件 `schema` gen、重启与 `SIGINT` 后无残留子进程占端口。

---

### Wave 4：ORM 易用性、分布式锁抽象与调度增强

#### - [x] `TASK-12` [P1] `orm/ast` & `orm/query`：轻量查询 DSL、`LIKE` 转义与 `QueryContext.now_ms?`
- **定位**：`packages/orm/ast/`、`packages/orm/query/`、`packages/orm/exports.mbt`
- **现状痛点**：`Expr` 仅有 `and_`/`or_`/`not_`，构造条件极其冗长，导致下游出现 132 处裸 SQL；`QueryContext` 仅接受 `now_micros?`，下游每处乘 `1000L`。
- **接口与设计**：
  1. 新增零反射轻量构造器：`col(name, table?)` 与链式/辅助函数 `eq`/`ne`/`gt`/`ge`/`lt`/`le`/`like`/`ilike`/`in_`/`is_null`/`is_not_null`、`val(...)`、`and_all(Array[Expr?])`、`and_opt(Expr?, Expr?)`。
  2. 提供 `escape_like_literal(StringView) -> String` 与 `like_contains(String?) -> String?`（与 `dialect` 已实现的 `ESCAPE` 子句对齐）。
  3. `QueryContext` 支持可选 `now_ms? : Int64`（若与 `now_micros?` 同时传入明确优先级），并同步补 `Db` 快捷方法或文档，明确提示 `raw_query`/`raw_exec` **不经过** `QueryHook`（软删/审计/防全表写）。
- **验收标准**：四目标 AST/方言单测覆盖全部构建器与 MySQL/PG/SQLite 渲染；`examples/` 或单测演示用 DSL 重写动态分页查询。

#### - [x] `TASK-13` [P2] 统一 `DistributedLock` 契约与 `KvStore` 原子续期
- **定位**：`packages/ciallo/runtime/`、`packages/data-core/`、`packages/orm/plugin/`、`packages/redis/client/`、`packages/redis-plugin/`（按需 `ADR-027`）
- **现状痛点**：下游手写 `DistributedLock` 统一包装，且 `MemoryKv` 续期为非原子 `get` + `put` 存在竞态。
- **接口与设计**：
  1. 在 `runtime`（或 `data-core`）定义 `pub(open) trait DistributedLock` 与 `DistributedLockLease`（`try_acquire`、`extend_ttl`、`release`）。
  2. `RedisLock` 直接实现该契约；补充 `SqlLeaseLock`（支持 PG/MySQL/SQLite 租约表）与 `KvDistributedLock`。
  3. `KvStore` 补充 `compare_and_swap`（或 `put_if_equals` / `expire_if_equals`），消除 `KvDistributedLock` 续期竞态（`RedisKvStore` 走 Lua，`MemoryKv` 同步原子更新）。
- **验收标准**：三套实现共用同一套契约测试（互斥、非持有者释放失败、续期成功/过期失败、取消安全释放）。

#### - [x] `TASK-14` [P2] `kit-queue`：`CronExpr::parse_auto` 与 `CronRunner` 租约续期
- **定位**：`packages/kit-queue/`
- **接口与设计**：
  1. 新增 `CronExpr::parse_auto(StringView) -> CronExpr raise QueueError`：按空白字段数自动分派 5 段 `parse` 与 6 段 `parse_with_seconds`。
  2. `CronLockGuard` 支持可选 `extend_fn`（或 `CronRunner` 配置 `lock_renew_interval_ms`），长任务运行期间在独立子协程周期续期并在结束/取消时停止（严格遵循 `protect_from_cancel` 非屏蔽子协程铁律）。
- **验收标准**：5/6 段自动识别及非法字段数单测；长任务续期与异常取消停止续期单测。

---

### Wave 5：大文件拆分、代码生成体量与仓库卫生

#### - [ ] `TASK-15` [P2] 大文件瘦身、膨胀评估与仓库卫生治理
- **定位**：全 Workspace
- **改造内容**：
  1. **不改包边界与 `.mbti`**，按职责拆分超大非测试 `.mbt`：
     - `packages/mcp/server.mbt`（3,687 行）
     - `packages/orm/query/query.mbt`（2,363 行）与 `hooks.mbt`（1,808 行）
     - `packages/gen/schema_gen.mbt`（2,251 行）、`orm_gen.mbt`（1,834 行）、`eden_mbt.mbt`（1,735 行）
     - `packages/ssr-qjs/bootstrap.mbt`（2,078 行）
     - `packages/ciallo/core/app.mbt`（1,982 行）与 `context.mbt`（1,721 行）
  2. **评估 `schema_gen` 膨胀比**（当前下游约 6.25×：1,661 行 DTO → 10,386 行生成代码），通过 `packages/ciallo/schema` 内置小型运行时辅助减少重复样板代码。
  3. **仓库卫生与文档同步**：
     - 清理残留 `packages/kit-blob/.mooncakes/` 目录，核查 `.gitignore`；
     - 为 `js/` 伴生工作区补充根级 ESLint/Prettier 与 `pnpm` 版本约束说明（对齐下游 `>=10`/`^12`）；
     - 修正 `AGENTS.md` 与 `docs/README.md` 中示例数量（写 6 个，实际 `examples/` 下为 8 个）；
     - 评估在 `ciallo-cli` 或 `scripts/` 提供生成下游 `moon.work` 本地联调 `members` 片段的辅助，降低手动维护 24 条路径的成本。
- **验收标准**：`moon info` 无意外 `.mbti` 变动；全量 CI 门禁绿灯。
