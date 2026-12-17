# unmbt/ciallo v0.5 企业级全栈与 MySQL 生态补全计划（v0.5 Round 3 / Next Plan）

> **版本归属**：归入 **`v0.5` 统一发版轨道**（`v0.5` 尚未发包，本计划作为 `v0.5` Round 3 合入，随 `v0.5.0` 一并发布，不单开 `v0.6`）  
> **基线状态**：承接 `v0.5` Round 1–2（ADR-001 ~ ADR-021）全部 33 个公开 MoonBit 模块与 `js/` 伴生工作区  
> **驱动场景**：支撑下游企业级前后端一体化项目 `unmbt/ciallo-admin`（MoonBit + pnpm Monorepo：`admin-server` + `job-server` + `admin-pc` + `admin-h5`；默认支持 **Node.js / Bun + Native** 双运行时）  
> **已锁定核心约定**：
> 1. 补齐官方 **MySQL 驱动**（`unmbt/ciallo-driver-mysql`，兼容 MySQL 5.7.26+ / 8.0+，覆盖 Native + Node.js/Bun）；
> 2. 前后端协议采用 **`ciallo` 原生 REST + RFC 9457 `ProblemDetails`**（不强套 Java 风格 `{ code, message, data }` 外壳），前端全面消费 `ciallo-gen eden --target ts --with-runtime` 产物实现全链路 `vue-tsc` 严格类型检查；
> 3. MoonBit 后端坚持惯用 **`snake_case` 字段名**，通过 `ciallo-gen` 自动映射 JSON/OpenAPI/TS 为 **`camelCase`**，对标现有管理前端零字段改名；
> 4. 支撑下游落地：认证与 RBAC（用户/角色树/菜单树/授权候选）、`job-server` 独立定时任务、字典管理、区划管理及大文件流式导入、统一文件管理、操作/行为审计日志、以及动态 HTTP 代理中心。  
> **当前状态**：`Completed (Waves 1–5 Completed & Verified)` — `TASK-01` ~ `TASK-12` 及 `ADR-022` ~ `ADR-025` 已全部落盘并通过全工作区门禁验收

---

## 0. 背景、能力映射与上下游边界

### 0.1 下游核心场景 → `ciallo` 现状与补全映射

| 下游业务域（`ciallo-admin`） | `ciallo` 已有能力 | 本计划需补齐的框架能力 |
| :--- | :--- | :--- |
| **全链路 TS 类型检查（`admin-pc` + `admin-h5`）** | `ciallo-gen schema`、`sync_openapi`、`eden --target ts --with-runtime`（含 `client.safe.*`、`FormData`、`Response`）、`@unmbt/ciallo-cli` | Struct `rename_all="camelCase"` 与字段 `#ciallo.rename`；Eden 按 Tag 分组、具名入参/出参类型导出、`onError`/`shouldRetry` 钩子；`@unmbt/ciallo-cli` 多应用 Monorepo 编排 |
| **持久化与多库支持（MySQL / PG / SQLite）** | `ciallo-data`、`ciallo-orm`（AST + `DialectKind::MySql` 雏形）、`driver-pg`、`driver-sqlite`、`migrate` | 官方 `unmbt/ciallo-driver-mysql`（纯 MoonBit Wire 协议 + Native/Node/Bun 传输）；`orm/dialect`、`migrate`、`kit-queue-outbox` MySQL 生产级兼容；`AuditHook` 填操作人、`BlockAttackHook` 防全表写、逻辑删除 `deleted = id` 策略 |
| **认证与 RBAC（替代 Sa-Token）** | `kit-security`（JWT/JWKS、加密 Cookie Session、Argon2id/PBKDF2、CORS、CSRF、Helmet、`require_roles`） | 基于 `KvStore` 的有状态 `TokenSessionBundle`（Bearer / 自定义头、踢人下线、按用户吊销、续期、`SafeAuth` 二级验证原语）；`require_permission` 细粒度权限守卫；CORS 开发态端口通配与严格预检 403 |
| **操作日志 / 行为日志 / 过载防护** | `kit-log`、`kit-otel`、`kit-actuator`、`kit-resilience`（`ConcurrencyLimiter`、`IdempotencyBundle`、`RateLimiter`）、`#ciallo.sensitive` | 入站 `concurrency_limit_guard`（503 + `X-Trace-Id`）；短时防重复提交 `RepeatSubmitGuard`；展示级部分掩码工具（手机/身份证/邮箱/银行卡）；`kit-config` `.env` 加载 |
| **`job-server` 独立定时调度服务** | `kit-queue`（5 段 `CronExpr::parse`/`matches`、`Scheduler::tick`）、`kit-queue-redis`、`kit-queue-outbox` | `CronExpr` 未来触发推算（`next_run`/`next_n_runs`、时区偏移、可选 6 段秒级）；实现 `Lifecycle` 的常驻 `CronRunner`（Native + Node/Bun）；`ciallo-redis` `RedisLock` 分布式锁与 `RedisKvStore` |
| **统一文件管理 & 在线预览** | `kit-blob`（`MemoryBlobStore`、`FsBlobStore`、R2）、`Context::read_uploaded_file` / `attachment_response` | `S3BlobStore`（纯 MoonBit SigV4 + `HttpClient`，支持 S3/MinIO/OSS/COS）；流式 `put_stream`/`get_stream`/`get_range`/`head`；`BlobRegistry` 多命名实例；RFC 9110 `Range` 解析与 `206`/`416` 响应辅助 |
| **HTTP 代理中心（`service-center`）** | `NativeHttpClient`、`FetchHttpClient`、`ResilientHttpClient`、`TracingHttpClient`、`webstd/crypto`（ChaCha20-Poly1305 / HMAC-SHA256） | 双端 `HttpClient` 通用流式上传与流式下载（修复当前仅 SSE/NDJSON 流式及 JS 出站全量缓冲问题）；Hop-by-Hop Header 过滤；`AeadKeyRing`（多 `keyId` 轮换 + AAD 信封）；有界权重 LRU 缓存 `WeightedCache`（带 `SingleFlight`） |
| **区划大文件导入（CSV / XLSX）** | `kit-compress/codec`（`inflate_raw` 防炸弹压缩比限制、`crc32`）、`orm` `insert_many` 批量写 | `kit-compress/codec` 补充流式 `InflateStreamDecoder`（有界解压），供业务仓按需构建大体积 XLSX 流式读取，不将电子表格业务解析塞入框架核心 |

### 0.2 外部生态选型调研与 `native / js / wasm` 多后端兼容性结论

针对“**是否直接引入社区成熟 MySQL 驱动包或 S3 对象存储包**”以及“**多编译目标（`native` / `js` / `wasm` / `wasm-gc`）支持情况**”，经核查 `mooncakes.io` 与 `ciallo` 现有架构约束（[`AGENTS.md`](../AGENTS.md) 严禁引入外部 `moonbitlang/async`、Tier 0/1/2 严格分层、`core/async*` 标准库优先），结论如下：

#### 1. MySQL 驱动选型：不引入社区 MoonBit 驱动包，采用「纯 MoonBit Wire + JS 可选 `mysql2` 桥接」双模架构

| 候选方案 | 底层实现与依赖 | `native` | `js` (Node/Bun/CF) | `wasm` / `wasm-gc` | 结论 |
| :--- | :--- | :---: | :---: | :---: | :--- |
| `Hosi121/mysql` | C FFI（MariaDB Connector/C）+ 外部 `moonbitlang/async` | ✅（需装 C 库） | ❌ | ❌ | ❌ 仅 Native 且违反“禁外部 `moonbitlang/async`”红线 |
| `bikallem/mariadb` | C FFI（`tonyfettes/c` + libmariadb，同步阻塞） | ⚠️（阻塞事件循环） | ❌ | ❌ | ❌ Alpha 状态，阻塞协程且不支持多目标 |
| `moonbitstack/moonmysql` | 纯 MoonBit Wire + `moondb` + 外部 `moonbitlang/async` | ✅ | ⚠️（TCP 桥接不完整） | ⚠️（受外部 async 限制） | ❌ 依赖外部 `moonbitlang/async`，与 `ciallo-orm`/`ciallo-data/pool` 重叠产生双套连接池与错误体系 |
| **推荐：`unmbt/ciallo-driver-mysql` 双模方案（镜像 `driver-pg` + `redis`）** | `proto/` 四目标纯核（复用 `webstd/crypto` + 已有 `sha1`）；Native 走 `core/async/socket` + TLS；JS **默认走动态 `import("node:net")`/`node:tls` 跑纯 Wire（零 npm 依赖）**，并**同时提供 `JsMysqlDriver` 桥接成熟 npm `mysql2/promise` / Cloudflare Hyperdrive**；Wasm 提供 `proto/` + `MockMysqlTransport` + `with_connector` 注入 | ✅ | ✅（Node/Bun 零依赖直连 + 可选 `mysql2`/Hyperdrive 桥接） | ✅（四目标全编译单测；运行时可注入宿主传输） | ✅ **零外部 MoonBit 依赖**，与 `driver-pg` 架构、连接池、取消安全（`Lease::mark_tainted`）100% 统一 |

#### 2. S3 对象存储选型：不引入社区 S3 包，在 `ciallo-blob` 内置纯 MoonBit `S3BlobStore`

| 候选方案 | 底层实现与依赖 | `native` | `js` (Node/Bun/CF) | `wasm` / `wasm-gc` | 结论 |
| :--- | :--- | :---: | :---: | :---: | :--- |
| `mldong/moon-s3` | SigV4 + 自建 `AsyncHttpTransport` + 外部 `moonbitlang/async` | ✅ | ⚠️ | ⚠️ | ❌ 引入外部 `moonbitlang/async` 与独立 HTTP 栈，无法复用 `ciallo` 的 `@runtime.HttpClient`、流式背压、`ResilientHttpClient` 与 OTel 链路追踪 |
| `kaashyapan/s3` | 依赖外部 `moonbitlang/async/http` | ✅ | ❌ | ❌ | ❌ 仅 Native |
| `mizchi/s3-mbt` | 独立社区包 | ✅ | ⚠️ | ⚠️ | ⚠️ 无流式 `ByteStream`/`Range` 契约，引入外部依赖仍需重写适配层 |
| **推荐：`unmbt/ciallo-blob` 内置纯 MoonBit `S3BlobStore`** | 直接复用 `unmbt/webstd/crypto`（已有 `sha256_hex` + `hmac_sha256`）+ `unmbt/ciallo/runtime::HttpClient`（Native 走 `NativeHttpClient`、JS/Bun/CF 走 `FetchHttpClient`、WASI 走 `WasiHttpClient`） | ✅ | ✅（Node/Bun/CF Workers 均可用） | ✅（`kit-blob` 原生支持 `-all+native+js+wasm`） | ✅ **仅 ~300–400 行纯核代码**，零外部依赖，全自动复用 `TASK-12` 流式上传/下载、`Range`、熔断重试与 OTel 追踪；JS 侧如需兼容复杂云厂商 SDK 亦可另提供可选 `JsS3BlobStore` 桥接口 |

### 0.3 明确留在下游 `ciallo-admin` 的部分（Non-Goals / 边界守卫）

以下能力属于业务域或非 Web 核心格式库，**严禁上收进 `unmbt/ciallo`**：

- **业务垂直切片**：用户/角色树/菜单树/授权候选、数据字典、行政区划树与闭包表、操作日志/行为日志存储表与查询接口、文件元信息表与业务鉴权路由、HTTP 代理配置表/转换模板/代理分发路由；
- **电子表格与领域解析器**：区划 CSV/XLSX 业务字段映射、暂存代次投影、差异预览与闭包重算逻辑；
- **重型 BPMN 工作流引擎**（如 Flowable 等价物）：不在 `ciallo` 规划范围内；
- **前端 UI 业务层**：Naive UI / Vant 组件、Pinia Store、动态路由守卫、业务封装的 Toast/弹窗交互（仅留在 `ciallo-admin` 的 `packages/api-client` 与 `packages/web-common`）。

---

## 1. 总体分批路线、ADR 规划与任务矩阵

按 **“先打通全链路 TS 契约 → 再补齐 MySQL 数据底座 → 再完善企业安全与调度运行时 → 最后加固流式存储与流式出站代理”** 分 **5 个 Wave（12 个 Task）** 串行推进：

| Wave | Task | 优先级 | 归属 `ciallo` 模块 / 目录 | 关联 ADR | 核心交付 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Wave 1** | `TASK-01` | **P0** | `packages/gen/schema_gen.mbt` | 同步 Spec | Struct `#ciallo.serde(rename_all="camelCase")` 与字段级 `#ciallo.rename(...)` + 自动生成匹配 `ToJson`/`FromJson`/`Schema` |
| **Wave 1** | `TASK-02` | **P0** | `packages/gen/eden_ts.mbt`、`packages/ciallo/openapi/` | 同步 Spec | Eden TS 按 Tag 分组命名空间、具名操作 I/O 类型导出、`onError`/`shouldRetry`/`meta` 拦截重放钩子与自定义头支持 |
| **Wave 1** | `TASK-03` | **P0** | `js/ciallo-cli/` | 扩展 ADR-021 | `@unmbt/ciallo-cli` 多应用 Monorepo 配置（多后端/多 OpenAPI/多 Eden 输出、`--app` 过滤与双目标构建） |
| **Wave 2** | `TASK-04` | **P0** | `packages/driver-mysql/`（新建 `unmbt/ciallo-driver-mysql`） | **ADR-022** | 纯 MoonBit MySQL 5.7/8.0 Wire 驱动（Native + Node/Bun TCP/TLS、`mysql_native_password` + `caching_sha2_password`、连接池、预编译缓存、`GET_LOCK`） |
| **Wave 2** | `TASK-05` | **P0** | `packages/orm/dialect/`、`packages/migrate/`、`packages/kit-queue-outbox/` | **ADR-022** | MySQL 方言生产闭环：反引号转义、迁移元数据表 MySQL DDL、MySQL Schema Diff、迁移咨询锁与 Outbox DDL |
| **Wave 2** | `TASK-06` | **P1** | `packages/orm/query/`、`packages/orm/ast/` | 同步 Data Spec | `AuditHook` 填 `created_by`/`updated_by`、`BlockAttackHook` 防全表写、逻辑删除策略扩展（时间戳 / `deleted = id`） |
| **Wave 3** | `TASK-07` | **P0** | `packages/kit-security/` | **ADR-023** | 有状态 `TokenSessionStore` / `TokenSessionBundle`、`require_permission`/`require_any_permission`、`SafeAuth` 二级校验原语、CORS 端口通配与严格 403 预检 |
| **Wave 3** | `TASK-08` | **P1** | `packages/kit-security/`、`packages/kit-resilience/`、`packages/kit-config/` | **ADR-023** | `AeadKeyRing`（多密钥轮换 + AAD）、入站 `concurrency_limit_guard`（503）、`RepeatSubmitGuard`、展示级部分掩码工具、`.env` 解析 |
| **Wave 4** | `TASK-09` | **P1** | `packages/redis/` | **ADR-024** | `RedisLock` 分布式锁（`SET NX PX` + Lua 归属解锁 + 租约续期）与 `RedisKvStore`（直接实现 `@runtime.KvStore`） |
| **Wave 4** | `TASK-10` | **P1** | `packages/kit-queue/` | **ADR-024** | `CronExpr::next_run`/`next_n_runs`（含时区偏移与可选 6 段秒级）、常驻 `CronRunner`（实现 `@runtime.Lifecycle`，支持 Native + Node/Bun 动态调度与优雅停机） |
| **Wave 5** | `TASK-11` | **P1** | `packages/kit-blob/`、`packages/webstd/http/`、`packages/ciallo/core/` | **ADR-025** | `S3BlobStore`（SigV4）、流式 `put_stream`/`get_stream`/`get_range`/`head`、`BlobRegistry` 多实例、`Range` 头解析与 `206`/`416` 辅助 |
| **Wave 5** | `TASK-12` | **P1** | `packages/adapter-native/`、`packages/adapter-js/`、`packages/ciallo/runtime/`、`packages/data-core/`、`packages/kit-compress/` | **ADR-025** | 双端 `HttpClient` 全链路流式上传/下载与空闲超时、Hop-by-Hop 过滤、`WeightedCache`（有界字节权重 LRU + `SingleFlight`）、流式 `InflateStreamDecoder` |

### 全局执行与验收红线（每个 Task 必须遵守）

1. 严格遵守 [`AGENTS.md`](../AGENTS.md) 中的 **MoonBit v1.0.0-rc1+** 语法红线：
   - 规范类型名 `Int32` / `UInt32` / `T?`，`Int64`/`UInt64` 在 Schema 中映射 `Int64String`，可空 JSON 值用 `Nullable[T]`，二进制用 `Base64Bytes`；
   - 构造器统一 `Type::Type(...)`，`trait`/`impl` 必须带 `fn`，公开可演进枚举标 `#non_exhaustive`，`extern "js"` 边界仅使用 `FixedArray[T]` / `Bytes`；
   - 严禁破坏模块 DAG（`webstd` 仅依赖 `core`；`ciallo` 纯核与 `webstd` 严禁引入 `core/async*`；Tier 2 绝不反向污染 Tier 0/1）。
2. **SDD 先行**：涉及公共 API 变更先更新 `docs/spec/architecture-and-contracts.md` / `docs/spec/data-suite-contracts.md`；新增模块或跨模块架构演进先落盘对应 ADR（`ADR-022` ~ `ADR-025`）。
3. **零警告全矩阵门禁**：
   - MoonBit 侧：`moon fmt --check`、`moon info`、`moon check --deny-warn`、`moon test`（覆盖各模块声明目标，JS 目标同时跑 **Node.js + Bun**）；
   - JS 侧：`pnpm --dir js -r typecheck`、`pnpm --dir js -r build`、`pnpm --dir js -r test`；
   - 发版治理：每个 Wave 完成后通过 `.changeset/*.md` 记录变更，严禁手改版本号或 `.moonset/release-state.json`，新增公开模块必须配套 `SKILL.md` 与 `README.mbt.md`。

---

## 2. Wave 1：全链路 TS 类型闭环与多应用 Monorepo 编排（P0）

### - [x] `TASK-01` [P0] `ciallo-gen schema` 支持 Struct `rename_all="camelCase"` 与字段级 `#ciallo.rename(...)`

- **定位**：`packages/gen/schema_gen.mbt`、`packages/gen/ast_codegen_test.mbt`、`packages/gen/wave_d_codegen_test.mbt`
- **现状痛点**：
  - `schema_gen.mbt` 当前仅在 `enum` 变体上支持 `#ciallo.rename(...)` 并自动生成 `ToJson`/`FromJson`；struct 字段指令白名单目前仅有 `string, int, number, array, sensitive, desc, description`。
  - 下游 `ciallo-admin` 后端使用 MoonBit 惯用 `snake_case` 字段（如 `page_num`、`dept_id`、`keep_alive`），而前端沿用 `camelCase`（`pageNum`、`deptId`、`keepAlive`）；若缺少自动重命名，将导致要么破坏 MoonBit 命名风格，要么被迫重构全部前端字段。
- **接口与指令设计**：
  1. **Struct 级属性**：支持 `#ciallo.serde(rename_all="camelCase")`（同时预留 `"snake_case"`、`"kebab-case"`、`"PascalCase"`），支持与 `#ciallo.schema` 组合书写。
  2. **字段级属性**：允许在 struct 字段上标注 `#ciallo.rename("customKey")`（优先级高于 `rename_all`）。
  3. **代码生成一致性**：
     - 当 struct 使用了 `rename_all` 或任一字段使用 `#ciallo.rename(...)` 时：
       - 若源码仍挂载 `#derive(ToJson)` 或 `#derive(FromJson)`，编译期生成器直接报精确行号诊断（与 enum 现行规则一致），防止序列化键名与 OpenAPI Schema 漂移；
       - `ciallo-gen` 在 `*.schema.gen.mbt` 中同步生成三套完全一致的实现：`impl @schema.Schema`（`ObjectField.name` 使用映射后的 wire 名）、`impl @json.ToJson`（含 `#ciallo.sensitive` 兼容与 `Int64String`/`Nullable[T]` 正确编码）、`impl @json.FromJson`（缺失可选字段填 `None`、字段路径错误精确回报 wire 键名）；
       - 同时支持带泛型参数 `struct PageResult[T]` 与自引用树结构（如 `children : Array[MenuTreeResp]`）。
  4. **Query 参数绑定对齐**：`Context::query_as[Q]()` 与 `RouteOptions::with_query` 底层复用 `@schema.Schema` + `@json.FromJson`，上述生成将自动让 Query 参数（如 `?pageNum=1&pageSize=10`）与 JSON Body 同步支持 `camelCase`。
- **验收标准**：
  - 单测覆盖：`snake_case -> camelCase` 转换边界（含缩写/数字后缀如 `user_id` → `userId`、`h5_url` → `h5Url`）、字段级 `#ciallo.rename` 覆写、泛型 struct `PageResult[T]`、可选字段 `T?`、`Nullable[T]`、`Int64`（`Int64String`）、自引用树 struct、以及与 `#derive(ToJson, FromJson)` 冲突诊断；
  - 回归保证：未标注 `rename_all`/`rename` 的既有 struct 生成字节 100% 向后兼容。

---

### - [x] `TASK-02` [P0] `ciallo-gen eden --target ts --with-runtime` 增强：Tag 分组、具名 I/O 类型与错误/重放拦截钩子

- **定位**：`packages/gen/eden_ts.mbt`、`packages/gen/eden_ts_runtime_test.mbt`、`packages/gen/eden_typed_params_test.mbt`
- **现状痛点**：
  - 所有操作方法平铺在 `createClient` 返回对象根级，80+ 管理后台接口难以按领域检索；
  - 操作级 `params` / `query` / `body` / `response` 内联在函数签名中，前端表格、Store、表单校验复用类型时不得不写冗长的 `Parameters<ReturnType<typeof createClient>['xxx']>[0]`；
  - 缺少错误拦截与可控重放钩子：`admin-pc` 需要统一处理 401 登录过期广播、全局错误提示（支持单次 `meta` 控制 `unErrMsg` 静默）、以及 403 二级安全验证弹窗通过后自动重放原请求一次。
- **接口与生成设计（`with_runtime=true` 增量演进，保持既有根级扁平调用兼容）**：
  1. **具名操作类型映射表 `Operations` + 辅助工具类型**：
     - 导出 `export interface CialloOperations { [opName]: { params: ...; query: ...; body: ...; response: ... } }`；
     - 导出便捷泛型工具类型 `OpParams<K>`、`OpQuery<K>`、`OpBody<K>`、`OpResponse<K>`（以及 `components.schemas` 全量具名 `export type`），让前端零手写 `api.d.ts`。
  2. **按 OpenAPI `tags` 自动生成分组命名空间（可选或默认挂载 `client.tags.<tagName>.<op>`）**：
     - 保留原有根级 `client.<op>` 与 `client.safe.<op>` 100% 兼容；
     - 当 OpenAPI 操作包含 `tags` 时，同时挂载按首 Tag 规范化为 camelCase 的分组对象（如 `client.systemUser.page(...)` 与 `client.safe.systemUser.page(...)`），遇到与根方法重名时安全隔离在分组命名空间下。
  3. **请求元信息 `meta`、错误钩子与单次可控重放**：
     - 扩展 `RequestOptions` 新增 `meta?: Record<string, unknown>`、`timeoutMs?: number`；
     - 扩展 `RequestContext` 透传 `meta?: Record<string, unknown>`；
     - 扩展 `ClientOptions`：
       ```ts
       export interface ErrorContext {
         request: RequestContext;
         status: number;
         problem: ProblemDetails | null;
         response?: Response;
         error: unknown;
         attempt: number;
       }
       export type ErrorHook = (ctx: ErrorContext) => void | Promise<void>;
       export type RetryHook = (ctx: ErrorContext) => boolean | Promise<boolean>;
       ```
       - 在非 2xx 或网络异常时：若配置 `shouldRetry` 且返回 `true`（默认上限 `maxRetries = 1`，**对已消费的一次性流/非重放请求可通过 `meta` 禁用**），重新构造请求头并重放一次（完美承接 403 二级密码验证通过后重放，且支持 401 刷新）；
       - 最终失败前触发 `onError(errCtx)`，供前端统一触发 401 登出与全局错误提示（根据 `errCtx.request.meta?.silent` 决定是否静默）；
       - `ClientOptions` 新增 `getAuthToken?: () => string | null | undefined | Promise<string | null | undefined>` 与 `authHeaderName?: string`（默认 `Authorization` + `Bearer ` 前缀）及 `filterQueryValue?: (key: string, value: unknown) => boolean`，免除下游手写认证头注入与空查询值清洗。
- **验收标准**：
  - `packages/gen` 单测与快照覆盖：`CialloOperations` 工具类型、Tag 分组命名空间、`shouldRetry` 403 重放一次（含重放上限保护与防无限循环）、`onError` + `meta.silent`、`getAuthToken` 与 `timeoutMs`；
  - 生成的 TS 文件通过 `tsc --strict --noEmit`（零 `any`、零隐式类型错误）。

---

### - [x] `TASK-03` [P0] `@unmbt/ciallo-cli` 支持多后端 / 多前端 Monorepo 编排

- **定位**：`js/ciallo-cli/src/{config.ts,commands.ts,cli.ts}`、`js/ciallo-cli/test/cli.test.mjs`、`docs/decisions/021-cli-orchestration-and-npm-release.md`（补充修订说明）
- **现状痛点**：
  - `ciallo.config.json` 仅支持单个 `gen.openapiTestPkg`、单个 `gen.eden` 与单个 `build.{native,js,cf}`，无法直接编排包含 `admin-server` + `job-server` 双后端与 `admin-pc` + `admin-h5` + `packages/api-client` 的 Monorepo。
- **接口与配置设计（向后兼容单应用配置）**：
  1. 在 `CialloConfig` 中新增可选 `apps?: Record<string, CialloAppConfig>`（保留顶层 `gen`/`build` 单应用写法 100% 兼容）；
  2. `gen.eden` 支持单个 `EdenGenConfig` 或 `EdenGenConfig[]`（支持将 OpenAPI 输出到共享包 `packages/api-client/src/generated/` 或多份客户端）；
  3. CLI 新增 `--app <name>` 参数（如 `ciallo gen --app admin-server`、`ciallo build native --app job-server`；不传时按配置顺序执行全部 `apps`）；
  4. 新增 `ciallo gen --check` 对所有配置应用的迁移嵌入、Schema、OpenAPI 与 Eden TS 做漂移门禁检查，便于 CI 一键拦截前后端契约不一致。
- **验收标准**：
  - `js/ciallo-cli` 新增多应用配置解析、`--app` 过滤、`eden` 数组输出与 `--check` 漂移检测单测，全量通过 `pnpm --dir js -r typecheck/build/test`。

---

## 3. Wave 2：MySQL 官方驱动与 ORM / 迁移生产闭环（P0）

### - [x] `TASK-04` [P0] 新增官方驱动模块 `packages/driver-mysql`（`unmbt/ciallo-driver-mysql`）

- **定位**：新建 `packages/driver-mysql/`（加入根 `moon.work` 与 `.changeset` 体系）+ 新建 `docs/decisions/022-mysql-driver-and-dialect-completeness.md`
- **模块 DAG 与结构设计（严格镜像 `packages/driver-pg` + `packages/redis` 传输模式）**：
  - 依赖仅限于 Tier 0/1 数据基座：`unmbt/webstd`、`unmbt/ciallo-data`、`unmbt/ciallo-orm`（绝不依赖 `unmbt/ciallo` Web 核或任何外部 `moonbitlang/async` / 第三方 C 驱动库）；
  - `supported_targets = "-all+native+js+wasm+wasm-gc"`，协议子包 `packages/driver-mysql/proto` 为全四目标纯同步编解码核；
  - 目录布局：
    - `proto/`：MySQL Packet Framing（含 >16MiB 多包拆分/重组与 `sequence_id` 管理）、Initial Handshake v10 解析、`mysql_native_password`（复用纯 MoonBit SHA-1）与 `caching_sha2_password`（MySQL 8.0 Fast Auth + RSA 公钥加密 / TLS 明文通道回退）、`COM_QUERY`（文本协议）、`COM_STMT_PREPARE` / `COM_STMT_EXECUTE` / `COM_STMT_CLOSE`（二进制协议，含 NULL bitmap 与全类型编解码：`TINY/SHORT/LONG/LONGLONG/FLOAT/DOUBLE/DECIMAL/VARCHAR/BLOB/JSON/DATE/DATETIME/TIMESTAMP`）、`OK`/`ERR`/`EOF` 包与 SQLSTATE 错误码映射；
    - `transport.mbt` + `transport_socket.mbt`（Native `core/async/socket` + TLS）+ `transport_js.mbt`（**双轨支持**：① 默认按 `packages/redis/client/tcp_transport_js.mbt` 模式用动态 `import("node:net")`/`import("node:tls")` 直跑纯 MoonBit Wire，Node.js/Bun 零 npm 依赖且不污染 Cloudflare Workers 静态打包；② 同步提供 `JsMysqlDriver` 桥接成熟 npm **`mysql2/promise` Pool/Client** 或 **Cloudflare Hyperdrive / PlanetScale**，镜像 `driver-pg` 的 `JsPgDriver`）+ `MockMysqlTransport`；
    - `config.mbt`：`MysqlConfig`（含 `from_url("mysql://...")`、`charset="utf8mb4"`、`timezone`、`ssl_mode: Disable|Prefer|Require`、`connect_timeout_ms`、`statement_cache_size`、`pool: @pool.PoolConfig`）；
    - `driver.mbt`：`MysqlConnection` + `MysqlDriver`（复用 `unmbt/ciallo-data/pool` 连接池 + `min_idle` 保活 + `Lease::mark_tainted` + 取消传播 + 每连接 LRU Prepared Statement 缓存 + 事务 `START TRANSACTION` / `SAVEPOINT` / `ROLLBACK TO SAVEPOINT` / `COMMIT` / `ROLLBACK` + 咨询锁 `GET_LOCK` / `RELEASE_LOCK`）；
    - 实现 `@driver.SqlDriver` 与 `@driver.SqlTx`（`dialect() -> MySql`，`max_bind_params() -> 65_535`，`ExecResult.last_insert_id` 与 `rows_affected` 精确返回）。
- **核心兼容与安全要点**：
  - **MySQL 5.7.26 与 MySQL 8.0+ 双基线兼容**：同时支持 `mysql_native_password`（5.7 默认）与 `caching_sha2_password`（8.0 默认），默认 `CLIENT_PROTOCOL_41 | CLIENT_SECURE_CONNECTION | CLIENT_DEPRECATE_EOF | CLIENT_PLUGIN_AUTH | CLIENT_CONNECT_WITH_DB | CLIENT_FOUND_ROWS`（按需可配），显式关闭 `CLIENT_MULTI_STATEMENTS` 杜绝堆叠注入（迁移执行单句拆分已在 `migrate` 完成）；
  - **取消与污染连接处理**：查询中途取消或读写超时必须 `lease.mark_tainted()` 并关闭底层连接（可选发 `KILL QUERY <conn_id>`），严禁把半包连接归还连接池；
  - **错误精准映射**：将 MySQL 错误码 `1062` → `UniqueViolation`、`1451`/`1452` → `ForeignKeyViolation`、`1213`/`1205` → `SerializationFailure`/`Deadlock`、`1048`/`1406`/`1264` → `ConstraintViolation`。
- **验收标准**：
  - 协议子包 `proto` 四目标全量单测覆盖帧编解码、认证算法（5.7 + 8.0 测试向量）、二进制/文本行解码、错误映射；
  - `MockMysqlTransport` 全量覆盖连接池、事务/Savepoint、预编译 LRU 淘汰、取消断连；
  - 实库集成测试（通过环境变量 `CIALLO_TEST_MYSQL_URL` 门控，类似 `driver-pg/live_postgres_test.mbt`）在 **Native + Node.js + Bun** 三运行时实测通过 MySQL 5.7 / 8.0 CRUD、事务、并发与 `GET_LOCK`。

---

### - [x] `TASK-05` [P0] 补齐 `orm/dialect`、`migrate` 与 `kit-queue-outbox` 的 MySQL 生产级兼容

- **定位**：`packages/orm/dialect/dialect.mbt`、`packages/migrate/{runner.mbt,schema_diff.mbt}`、`packages/kit-queue-outbox/`
- **现状痛点**：
  - [packages/migrate/runner.mbt](file:///d:/project/moonbit/unmbt/ciallo/packages/migrate/runner.mbt#L55-L100) 对非 Postgres 方言全部回退到双引号 `"_ciallo_migrations"` + `TEXT PRIMARY KEY` + `INTEGER`——在 MySQL 5.7/8.0 默认 `sql_mode` 下会直接报错（双引号不能引表名、无前缀长度的 `TEXT` 不能作主键、`INTEGER` 存毫秒时间戳会溢出）；
  - `migrate/schema_diff.mbt` 与 `kit-queue-outbox` 的 DDL 尚未完整覆盖 MySQL 语法与咨询锁。
- **改造内容**：
  1. **`packages/migrate/runner.mbt`**：
     - 新增 `DialectKind::MySql` 分支：使用反引号 `` `_ciallo_migrations` `` / `` `_ciallo_seeds` ``、`VARCHAR(191) PRIMARY KEY`、`VARCHAR(255) NOT NULL`、`CHAR(64) NOT NULL`、`BIGINT NOT NULL`、`ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`；
     - 迁移互斥锁接入 `driver.acquire_advisory_lock(...)`（Postgres 走 `pg_advisory_lock`，MySQL 走 `GET_LOCK`）；
     - `split_sql_statements` 核验反引号、MySQL `#` 行注释与转义引号 `\'` 处理。
  2. **`packages/migrate/schema_diff.mbt`**：补齐 `DialectKind::MySql` 的 `ALTER TABLE` / `CREATE INDEX` / `DROP INDEX ... ON ...` / 外键 DDL 渲染。
  3. **`packages/orm/dialect/dialect.mbt`**：全面核验 `MySql` 分支下的反引号标识引用、`LIMIT ? OFFSET ?`、`ON DUPLICATE KEY UPDATE`、`FOR UPDATE` / `FOR SHARE`、`RETURNING` 不支持时的清晰报错或提示、`INSERT ... VALUES` 批量插入编译。
  4. **`packages/kit-queue-outbox`**：核验 `outbox_table_ddl(MySql)` 与 `poll_and_dispatch` 在 MySQL 下的锁定/更新 SQL 兼容性（5.7 无 `SKIP LOCKED` 时的兼容路径与 8.0 路径）。
- **验收标准**：
  - `orm/dialect`、`migrate`、`kit-queue-outbox` 补充 MySQL 专项单测，并在真实 MySQL 上通过 `apply_migrations` / `migration_status` / `verify_migrations` / `rollback_migrations` / `run_seeds` 与 Outbox 投递测试。

---

### - [x] `TASK-06` [P1] `ciallo-orm/query` 企业级 Hook 增强：操作人审计、防全表写与逻辑删除策略

- **定位**：`packages/orm/query/hooks.mbt`、`packages/orm/query/hooks_preload_test.mbt`、`packages/orm/exports.mbt`
- **现状痛点**：
  - `AuditHook` 仅填充 `created_at_col` / `updated_at_col`，尽管 `QueryContext` 已有 `actor_id : String?`，但未自动注入 `created_by_col` / `updated_by_col`；
  - 缺少 MyBatis-Plus `BlockAttackInnerInterceptor` 风格的防全表更新/删除保护；
  - `SoftDeleteHook` 仅支持 `deleted_at IS NULL` 时间戳模式，未支持 MySQL 下防唯一索引冲突的 `deleted = 0 / deleted = id` 整型逻辑删除模式。
- **接口设计**：
  1. **扩展 `AuditHook`**（保持原构造器向后兼容）：
     ```moonbit
     pub fn AuditHook::AuditHook(
       created_at_col? : String,
       updated_at_col? : String,
       created_by_col? : String,
       updated_by_col? : String,
       timestamp_unit~ : TimestampUnit = TimestampUnit::Micros, // Micros | Millis
     ) -> AuditHook
     ```
     - `INSERT` 时若 `ctx.actor_id` 为 `Some(actor)` 且列未显式提供，则注入 `created_by_col` / `updated_by_col`；无身份时不伪造系统用户（不写或写 NULL）；
     - `UPDATE` 时覆盖 `updated_at_col` 与 `updated_by_col`，不篡改创建字段。
  2. **新增 `BlockAttackHook`**（实现 `QueryHook`）：
     - 在 `on_before_update` / `on_before_delete` 中检查 `where_clause` 是否为 `None`（或恒真表达式如 `1 = 1`），无明确 `WHERE` 且未显式放行时拒绝执行并抛出 `DataError::QueryRejected("full-table update/delete blocked")`。
  3. **扩展 `SoftDeleteHook` 策略枚举**（向后兼容默认时间戳模式）：
     - 支持 `SoftDeleteStrategy::TimestampNull`（默认，`<col> IS NULL` / `SET <col> = now`）与 `SoftDeleteStrategy::ZeroOrId(id_col~ : String)`（`<col> = 0` / `SET <col> = <id_col>`，适配 MySQL 联合唯一索引 `(code, deleted)`）。
- **验收标准**：
  - 单测覆盖 `AuditHook` 审计人填充/匿名跳过/毫秒与微秒单位、`BlockAttackHook` 拦截无 `WHERE` 的 `UPDATE`/`DELETE`、`SoftDeleteHook` 双模式改写与 `skip_soft_delete=true` 绕过。

---

## 4. Wave 3：有状态 Token 会话、细粒度权限守卫与企业安全防护（P0/P1）

### - [x] `TASK-07` [P0] `ciallo-security` 补齐有状态 Token 会话、细粒度权限守卫与 CORS 增强

- **定位**：`packages/kit-security/` + 新建 `docs/decisions/023-stateful-token-session-and-enterprise-guards.md`
- **现状痛点**：
  - `kit-security` 目前仅有无状态 JWT 和加密 Cookie Session，管理后台缺少可主动踢人下线、禁用用户即时生效、支持 `Authorization: Bearer` 与自定义头（如 `satoken`）的有状态会话机制；
  - 仅有 `require_roles`，缺少面向 `"module:resource:action"` 权限点的统一守卫与二级安全密码一次性校验原语；
  - `mount_cors` 不支持开发态 `http://localhost:[*]` 端口通配，且未对非白名单 `OPTIONS` 预检显式返回 `403`。
- **接口设计**：
  1. **有状态 Token 会话体系（基于 `@runtime.KvStore`，天然兼容 `MemoryKv` 与 `RedisKvStore`）**：
     ```moonbit
     #derive(Eq, @debug.Debug, @json.FromJson, @json.ToJson)
     pub(all) struct TokenSessionRecord {
       token_id : String
       subject : String
       roles : Array[String]
       permissions : Array[String]
       revision : Int64
       issued_at_ms : Int64
       expires_at_ms : Int64
       last_active_ms : Int64
       metadata : Map[String, @json.Json]
     }

     pub struct TokenSessionManager { ... }
     pub async fn TokenSessionManager::issue(...) -> (String, TokenSessionRecord)
     pub async fn TokenSessionManager::verify(Self, token : StringView) -> TokenSessionRecord?
     pub async fn TokenSessionManager::revoke(Self, token : StringView) -> Unit
     pub async fn TokenSessionManager::revoke_subject(Self, subject : StringView) -> Unit
     pub async fn TokenSessionManager::grant_safe_token(Self, token_id : StringView, scope~ : String, ttl_secs~ : Int32) -> Unit
     pub async fn TokenSessionManager::consume_safe_token(Self, token_id : StringView, scope~ : String) -> Bool
     ```
     - Token 格式采用高熵 CSPRNG 不透明令牌，KV 中仅存其 SHA-256 哈希键（防止 KV 泄露直接劫持会话）；
     - 维护 `subject -> token_hash 集合` 索引，支持禁用用户/重置密码时一键吊销该用户全部端会话；
     - 支持活跃续期（sliding TTL，节流刷新避免每次请求都写 KV）与并发登录策略（单端互踢 / 多端共存）。
  2. **`TokenSessionBundle` & 权限/二级校验守卫**：
     - `pub let token_session_key : @runtime.ContextKey[TokenSessionRecord]`；
     - 支持从多请求头顺序提取（默认 `Authorization: Bearer <token>`，可追加兼容头如 `satoken`），校验失败不污染上下文，受保护路由统一返回 `401`；
     - 新增权限加载器回调（允许实时按 `subject` + `revision` 加载最新权限，支持权限变更即时生效）；
     - 新增守卫：`require_authenticated()`、`require_permission(perm : String)`、`require_any_permission(perms : Array[String])`、`require_all_permissions(perms : Array[String])`、`require_safe_once(scope~ : String)`（未通过时返回标准 `403` RFC 9457 `ProblemDetails`，带 `code: "SAFE_AUTH_REQUIRED"` 供前端 Eden `shouldRetry` 精准识别并弹出二级验证）。
  3. **`mount_cors` 增强**：
     - `CorsOptions` 新增 `reject_disallowed_preflight~ : Bool = false`（开启后非法来源的 `OPTIONS` 预检直接返回 `403`）与 `allow_localhost_any_port~ : Bool = false`（支持 `http(s)://localhost:[*]` 与 `http(s)://127.0.0.1:[*]` 模式，仅限精确本地回环主机）。
- **验收标准**：
  - 覆盖登录签发、滑动续期、单令牌登出、按 `subject` 全端踢人下线、权限码放行/403 拒绝、`SafeAuth` 一次性消费与重放防复用、以及 CORS 本地通配端口与非法预检 403 单测（Native + Node + Bun + Wasm）。

---

### - [x] `TASK-08` [P1] 加密密钥环（`AeadKeyRing`）、入站并发保护、防重复提交、展示脱敏与 `.env` 加载

- **定位**：`packages/kit-security/`、`packages/kit-resilience/`、`packages/kit-config/`
- **现状痛点**：
  - HTTP 代理中心需要加密存储第三方配置密钥与共享 Token（支持多 `keyId` 轮换与实体级 AAD 绑定），`webstd/crypto` 已有底层 `chacha20_poly1305_encrypt/decrypt`，但缺少开箱即用的密钥环与信封格式；
  - `kit-resilience` 已有 `ConcurrencyLimiter` 与 `IdempotencyBundle`，但缺少面向 HTTP 路由的 503 过载保护 Guard 与免显式 `Idempotency-Key` 头的短时防重复提交 Guard；
  - 缺少展示级部分掩码工具（如 `138****1234`）和开发态 `.env` 加载。
- **接口设计**：
  1. **`AeadKeyRing`（`packages/kit-security`）**：
     - 封装多 `keyId` 密钥环（主加密密钥 + 历史解密密钥列表），使用 `ChaCha20-Poly1305`（96-bit CSPRNG nonce + AAD），输出自描述版本信封（如 `v1:<key_id>:<b64url_nonce>:<b64url_ct_tag>`），支持平滑密钥轮换、AAD 篡改拒绝与零明文日志泄露（底层密钥由 `@config.Secret[Bytes]` 包裹）。
  2. **入站并发过载保护 Guard（`packages/kit-resilience`）**：
     - `pub fn concurrency_limit_guard(limiter : ConcurrencyLimiter, bypass? : (@core.Context) -> Bool) -> @core.AroundHook`：
     - 满额立即拒绝并返回 `503 Service Unavailable` RFC 9457 `ProblemDetails`（保留 `X-Trace-Id` 与 CORS 头），默认可配置豁免 `/healthz`、`/readyz` 与 `OPTIONS` 预检；请求结束或取消时 `defer` 精确归还名额。
  3. **短时防重复提交 Guard（`packages/kit-resilience`）**：
     - `pub fn repeat_submit_guard(kv~ : &@runtime.KvStore, interval_ms~ : Int32 = 3000, key_builder~ : async (@core.Context) -> String) -> @core.EarlyHook`：
     - 通过 `kv.put_if_absent(key, "1", ttl_sec=...)` 原子抢占，重复提交返 `409 Conflict` / `429 Too Many Requests` RFC 9457 响应。
  4. **展示级部分掩码工具（`packages/kit-security` 或 `packages/ciallo/schema`）**：
     - 提供 Unicode 安全的纯函数：`mask_phone`、`mask_id_card`、`mask_email`、`mask_bank_card`、`mask_name`、`mask_keep(s, head~, tail~)`（按码点切片而非 UTF-16 code unit，避免截断 emoji/生僻字代理对）。
  5. **`.env` 解析器（`packages/kit-config`）**：
     - `pub fn parse_dotenv(StringView) -> Map[String, String] raise ConfigError` 与 `ConfigLoader::with_dotenv(StringView, prefix? : String)`（支持引号、`#` 注释、`export ` 前缀，环境变量优先级高于 `.env`）。
- **验收标准**：
  - 全目标单测覆盖密钥轮换加密/解密/AAD 篡改失败、并发满额 503 与异常归还名额、防重复提交原子抢占、Unicode 掩码边界与 `.env` 解析。

---

## 5. Wave 4：`job-server` 调度运行时与分布式锁（P1）

### - [x] `TASK-09` [P1] `ciallo-redis` 补齐 `RedisLock` 分布式锁与 `RedisKvStore` 适配器

- **定位**：`packages/redis/`、`packages/redis-plugin/` + 新建 `docs/decisions/024-cron-runner-and-distributed-lock.md`
- **现状痛点**：
  - `ciallo-redis` 已支持 `SET NX PX` 与 `LuaScript`，但下游多实例 `job-server`、代理共享 Token 刷新和防重复提交都不得不重复手写分布式锁与 `KvStore` 包装。
- **接口设计**：
  1. **`RedisLock` / `RedisLockLease`（`packages/redis/client`）**：
     ```moonbit
     pub struct RedisLock { ... }
     pub async fn RedisLock::try_acquire(Self, key~ : StringView, ttl_ms~ : Int64) -> RedisLockLease? raise @codec.DataError
     pub async fn RedisLock::acquire(Self, key~ : StringView, ttl_ms~ : Int64, wait_timeout_ms~ : Int32, poll_interval_ms? : Int32) -> RedisLockLease? raise @codec.DataError
     pub async fn RedisLockLease::extend_ttl(Self, ttl_ms~ : Int64) -> Bool raise @codec.DataError // 规避 MoonBit v1.0.0-rc1+ 保留字 extend
     pub async fn RedisLockLease::release(Self) -> Bool raise @codec.DataError
     ```
     - 使用高熵唯一 `owner_token` + `SET key token NX PX ttl_ms`；
     - `release` 与 `extend` 均使用内置 Lua 脚本原子比对 `GET KEYS[1] == ARGV[1]` 后再 `DEL`/`PEXPIRE`，杜绝误删他人锁；
     - 提供 `with_lock(key~, ttl_ms~, f)` 便捷辅助，内置 `defer @async.protect_from_cancel(...)` 确保任务异常或取消时安全释放锁。
  2. **`RedisKvStore`（`packages/redis-plugin`）**：
     - 实现 `@runtime.KvStore` 全量方法（`get`/`put`/`delete`/`put_if_absent` 走 `SET NX EX`/`delete_if_equals` 走原子 Lua CAS 删除），使 `TokenSessionBundle`、`IdempotencyBundle`、`RepeatSubmitGuard`、`RateLimiter` 可零胶水直连 Redis。
- **验收标准**：
  - 覆盖互斥抢占、等待超时、续期成功/过期续期失败、非持有者释放返回 `false`、`RedisKvStore` 全部 `KvStore` 契约测试（Native + Node + Bun）。

---

### - [x] `TASK-10` [P1] `ciallo-queue` 补齐 Cron 未来时间推算与常驻 `CronRunner`

- **定位**：`packages/kit-queue/`（关联 `ADR-024`）
- **现状痛点**：
  - `CronExpr` 只有 5 段解析与 `matches(CronTime)`，无法推算“未来 5 次执行时间”（`admin-server` 调度控制台刚需），且 `Scheduler` 只有被动 `tick`，缺少适合 Native / Node.js / Bun 常驻进程的后台驱动循环。
- **接口设计**：
  1. **`CronExpr` 增强**：
     - 新增 `CronExpr::parse_with_seconds(StringView)`（支持 6 段 `sec min hour dom month dow`），保留现有 5 段 `CronExpr::parse` 兼容；
     - 新增 `CronExpr::next_run_ms(Self, after_ms~ : Int64, tz_offset_mins~ : Int32 = 0) -> Int64?` 与 `CronExpr::next_n_runs_ms(Self, after_ms~ : Int64, count~ : Int32, tz_offset_mins~ : Int32 = 0) -> Array[Int64]`（纯算法支持闰年/大小月/星期，无平台时区数据库依赖，上限搜索窗口防止非法日期如 2 月 30 日死循环）。
  2. **常驻 `CronRunner`（实现 `@runtime.Lifecycle`）**：
     - 支持静态注册与运行期动态管理（`upsert_job` / `remove_job` / `pause_job` / `resume_job` / `trigger_now`）；
     - 通过 `run_background()` 接入 `App::start_lifecycles(group~)`：按最近下一次触发时间精确休眠唤醒，并发执行到期任务（支持 `max_concurrent_jobs` 限流与单任务 `disallow_concurrent` 防重入）；
     - 开放生命周期/可观测钩子：`on_acquire_lock`（可无缝接入 `RedisLock` 或 DB 租约锁）、`on_job_start` / `on_job_finish`（携带独立 `trace_id`、耗时与错误，供 `job-server` 落库 `sys_job_log`）；
     - 优雅停机：`on_stop()` 停止触发新任务并按 `shutdown_drain_ms` 等待在途任务收尾（严格遵守 `AGENTS.md` `protect_from_cancel` + 非屏蔽子协程超时铁律）。
- **验收标准**：
  - 单测覆盖 5 段/6 段 Cron 解析、跨月/闰年/跨年/东八区（`tz_offset_mins=480`）未来 5 次触发推算、`2/30` 不可达日期快速返回 `None`、`CronRunner` 并发上限、防重入、手动触发与优雅停机排空（Native + Node + Bun）。

---

## 6. Wave 5：流式对象存储（S3/Range）与流式 HTTP 代理底层能力（P1）

### - [x] `TASK-11` [P1] `ciallo-blob` 升级：S3 驱动、流式读写、HTTP Range（206/416）与多实例注册表

- **定位**：`packages/kit-blob/`、`packages/webstd/http/`、`packages/ciallo/core/` + 新建 `docs/decisions/025-streaming-blob-and-http-proxy-runtime.md`
- **现状痛点**：
  - `BlobStore` 仅有整包 `Bytes` 接口（`put`/`get`/`delete`），缺少 S3/MinIO/OSS 驱动、大文件流式传输、元数据探测 `head`、HTTP `Range` 分片读取及多命名实例路由。
- **接口设计**：
  1. **`BlobMeta` 与流式扩展方法**（通过 Trait 默认方法或扩展 Trait `StreamingBlobStore` 保持既有 `BlobStore` 实现 100% 源码兼容）：
     - `head(key) -> BlobMeta?`（返回 `content_type`、`size : Int64`、`etag : String?`、`last_modified_ms : Int64?`）；
     - `put_stream(key~, content_type~, content_length? : Int64, stream : @http.ByteStream) -> BlobMeta`；
     - `get_stream(key~, range? : ByteRange) -> (BlobMeta, @http.ByteStream)?`（流式分块读取，Fs 与 S3 均固定 64KiB 有界缓冲，不整包入内存）。
  2. **`S3BlobStore`（纯 MoonBit AWS SigV4 + `@runtime.HttpClient`，全多目标支持）**：
     - 复用 `webstd/crypto` 的 `sha256_hex` 与 `hmac_sha256` 实现标准 AWS Signature Version 4（支持 `UNSIGNED-PAYLOAD` 用于流式上传与 `x-amz-content-sha256`）；
     - 支持 `endpoint`、`region`、`bucket`、`path_style~ : Bool`（兼容 MinIO / 阿里云 OSS / 腾讯云 COS / Cloudflare R2 S3 API）、`access_key_id`、`secret_access_key : @config.Secret[String]`；
     - 天然覆盖 **`native`（`NativeHttpClient`）+ `js`（Node/Bun/CF `FetchHttpClient`）+ `wasm`（`WasiHttpClient` / `MockHttpClient`）** 三端零外部依赖运行，并无缝复用 `ResilientHttpClient` 与 `TracingHttpClient`。
  3. **`BlobRegistry`（多命名实例管理）**：
     - 按 `instance_id` 注册多个 `&BlobStore` 并声明默认实例，支持切换默认实例后仍能按历史记录的 `instance_id` 精确读写/删除旧文件。
  4. **RFC 9110 HTTP `Range` 解析与 `206`/`416` 响应辅助（`webstd/http` + `ciallo/core`）**：
     - `parse_byte_range(header : StringView, total_size : Int64) -> RangeResult`（区分 `None` / `Single(start, end)` / `Unsatisfiable`）；
     - `Context::stream_file_response(meta~, stream~, filename~, inline_disposition~, range_header~)`：自动产出 `Accept-Ranges: bytes`、`Content-Range`、`206 Partial Content`、`416 Range Not Satisfiable`、`ETag`/`304 Not Modified` 与 `X-Content-Type-Options: nosniff`。
- **验收标准**：
  - 单测覆盖 SigV4 官方测试向量签名核验、`S3BlobStore`（Mock `HttpClient`）PUT/GET/HEAD/DELETE/Range、大文件流式分块读写（验证有界内存）、`BlobRegistry` 多实例切换、`Range` 边界解析（首段/尾段/后缀范围/越界 416）。

---

### - [x] `TASK-12` [P1] 双端流式出站 `HttpClient`、Hop-by-Hop 过滤、有界权重缓存与流式 Inflate

- **定位**：`packages/adapter-native/http_client.mbt`、`packages/adapter-js/http_client.mbt`、`packages/ciallo/runtime/`、`packages/webstd/http/`、`packages/data-core/`、`packages/kit-compress/codec/`（关联 `ADR-025`）
- **现状痛点**：
  - 源码核查确认：[adapter-native/http_client.mbt](file:///d:/project/moonbit/unmbt/ciallo/packages/adapter-native/http_client.mbt#L37-L40) 与 [adapter-js/http_client.mbt](file:///d:/project/moonbit/unmbt/ciallo/packages/adapter-js/http_client.mbt#L100-L146) 仅对 `text/event-stream` / `application/x-ndjson` 返回流式响应，其余类型全部缓存在内存；且 `FetchHttpClient` 对出站 `Body::Stream` 先调用 `read_all_bytes()` 全量读入内存。这会阻塞 HTTP 代理中心的流式文件上传/下载/预览（大文件 OOM）与背压控制。
  - 缺少按字节权重限制的内存 LRU 缓存（供代理查询缓存、配置快照与 RBAC 缓存复用）与流式 `Inflate` 解压器（供大体积 XLSX 解压防 OOM）。
- **接口与机制设计**：
  1. **双端 `HttpClient` 全链路流式传输（`send_streaming` / `HttpSendOptions`）**：
     - 在 `@runtime.HttpClient` 新增带默认实现的 `async fn send_with_options(Self, @http.Request, HttpSendOptions) -> @http.Response raise RuntimeError`：
       - `HttpSendOptions` 包含 `follow_redirects : Bool`、`stream_response : Bool`、`total_timeout_ms : Int32?`、`idle_read_timeout_ms : Int32?`、`max_response_bytes : Int64?`、`decompress : Bool`；
       - **`NativeHttpClient`**：`stream_response=true` 时直接将上游响应体包装为带 `ByteStream::with_cleanup` 的流（固定 64KiB 块读取、流读完或提前取消自动关闭/回收连接、全程支持单调剩余超时预算与空闲读超时）；
       - **`FetchHttpClient`（Node.js / Bun）**：出站 `Body::Stream` 包装为 Web `ReadableStream` 并附带 `duplex: "half"` 实现真流式上传（避免 `read_all_bytes()`）；入站 `stream_response=true` 直接桥接 `resp.body` 为 `ByteStream::with_cleanup`（取消时同步触发 `reader.cancel()` 与 `AbortController.abort()`）。
  2. **RFC 9110 Hop-by-Hop 头部过滤工具（`webstd/http`）**：
     - `filter_hop_by_hop_headers(headers : Headers, extra_strip? : Array[String]) -> Headers`：自动解析 `Connection` 头部点名的字段并剥离 `connection`、`keep-alive`、`proxy-authenticate`、`proxy-authorization`、`te`、`trailer`、`transfer-encoding`、`upgrade` 等逐跳头，供 HTTP 代理安全透传端到端头。
  3. **有界字节权重缓存 `WeightedCache[K, V]`（`packages/data-core`）**：
     - 按条目估算字节权重控制总容量（`max_weight_bytes`、`max_entry_bytes`、`ttl_ms`），LRU 淘汰 + 内置 `SingleFlight`（并发同键只执行一次回源装载，失败不缓存）+ `clear()` / `invalidate(key)`；
     - 满足 HTTP 代理 D05 查询缓存与配置版本失效要求。
  4. **流式 `InflateStreamDecoder`（`packages/kit-compress/codec`）**：
     - 面向大体积压缩条目（如区划导入 XLSX 内工作表 XML / SharedStrings），支持分块 `push(BytesView) -> Array[Bytes]`、`finish()`，内置 `max_output_bytes` 与 `max_ratio` 炸弹防护（严格有界内存）。
- **验收标准**：
  - Native 与 Node/Bun 双运行时集成测试验证：流式上传大请求体不 OOM、流式下载大响应体背压生效、客户端中断时上游连接及时中止释放、慢响应触发 `idle_read_timeout_ms`、`WeightedCache` 权重淘汰与 `SingleFlight` 合并、`InflateStreamDecoder` 对压缩炸弹快速报错。

---

## 7. 模块 DAG 核查、ADR 索引与工程治理门禁

### 7.1 模块依赖 DAG 校验

- **新增模块**：仅新增 1 个独立驱动模块 `packages/driver-mysql`（`unmbt/ciallo-driver-mysql`），拓扑位置与 `packages/driver-pg` 完全平级：
  ```text
  Tier 0: unmbt/webstd, unmbt/ciallo-id
  Tier 1: unmbt/ciallo, unmbt/ciallo-native, unmbt/ciallo-js, unmbt/ciallo-data, unmbt/ciallo-orm, unmbt/ciallo-testing
  Tier 2: unmbt/ciallo-driver-pg, unmbt/ciallo-driver-mysql (NEW), unmbt/ciallo-driver-sqlite, unmbt/ciallo-driver-d1,
          unmbt/ciallo-migrate, unmbt/ciallo-redis, unmbt/ciallo-redis-plugin, unmbt/ciallo-gen, unmbt/ciallo-kit-*
  ```
- **零反向污染保证**：
  - `unmbt/ciallo-security` 仅依赖 `@runtime.KvStore` 接口，绝不反向依赖 `unmbt/ciallo-redis`；由 `unmbt/ciallo-redis-plugin` 提供 `RedisKvStore` 实现桥接；
  - `unmbt/ciallo-blob` 的 `S3BlobStore` 仅依赖 `@runtime.HttpClient` 与 `unmbt/webstd/crypto`，绝不反向依赖 `adapter-native` 或 `adapter-js`；
  - `unmbt/ciallo-queue` 的 `CronRunner` 通过锁回调注入分布式锁，绝不反向依赖 `unmbt/ciallo-redis`。

### 7.2 需新增 / 同步的 SDD 与 ADR 清单

1. **新增 ADR（按递增编号）**：
   - `docs/decisions/022-mysql-driver-and-dialect-completeness.md`（Wave 2）
   - `docs/decisions/023-stateful-token-session-and-enterprise-guards.md`（Wave 3）
   - `docs/decisions/024-cron-runner-and-distributed-lock.md`（Wave 4）
   - `docs/decisions/025-streaming-blob-and-http-proxy-runtime.md`（Wave 5）
2. **同步更新文档**：
   - `docs/decisions/README.md`、`docs/README.md`、`AGENTS.md`（将模块数更新为 34 个公开模块并登记 ADR-022 ~ ADR-025）；
   - `docs/spec/architecture-and-contracts.md`、`docs/spec/data-suite-contracts.md`、`docs/spec/requirements.md`；
   - `packages/driver-mysql/{README.mbt.md,SKILL.md}` 与根 `moon.work`。

### 7.3 全量验收门禁

每个 Wave 合入前必须全部通过：
```bash
# MoonBit 全工作区格式化、接口快照、零警告检查与多目标测试（含 Node.js + Bun）
moon fmt --check
moon info
moon check --deny-warn
moon test

# JS 伴生包（含 @unmbt/ciallo-cli）
pnpm --dir js -r typecheck
pnpm --dir js -r build
pnpm --dir js -r test

# 发版配置与拓扑健康检查
moonset doctor
moonset status --verbose
```

---

## 8. 下游 `unmbt/ciallo-admin` 里程碑解锁映射

为控制迭代风险，下游 `ciallo-admin` 可按 Wave 逐步解锁并作为集成回归验证靶场：

| 完成 Wave | 在 `ciallo-admin` 解锁的能力与验证闭环 |
| :--- | :--- |
| **Wave 1 + Wave 2** | 搭建 `ciallo-admin` Monorepo（`moon.work` + `pnpm-workspace.yaml`），接入 MySQL 5.7/8.0 + SQLite 单测，跑通 `snake_case → camelCase` 自动生成与 `packages/api-client` → `admin-pc` / `admin-h5` 全链路 `vue-tsc` 零手写 DTO 闭环 |
| **Wave 3** | 完整落地认证登录/登出/踢人、`SafeAuth` 二级验证弹窗重放、RBAC（用户/角色树/菜单树/授权候选）、字典管理、操作审计日志、行为日志与入站 503 并发过载保护 |
| **Wave 4** | 落地独立 `apps/job-server`（Native + Node/Bun 双入口）与 `admin-server` 任务调度控制台（Cron 校验 + 未来 5 次触发预览 + 分布式锁互斥跑批 + 执行日志） |
| **Wave 5** | 落地统一文件管理（Local + S3/MinIO 多实例、大文件流式上传与 `Range` 在线预览）、全国区划管理及大文件流式 CSV/XLSX 导入、以及动态 HTTP 代理中心（`service-center` + 流式代理透传 + `AeadKeyRing` 凭据加密 + `WeightedCache` 查询缓存） |
