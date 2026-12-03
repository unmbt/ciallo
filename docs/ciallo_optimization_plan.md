# unmbt/ciallo 深度代码审计、功能完备化与全链路性能优化实施计划

> **审计基线**：`unmbt/ciallo` Workspace（23 个公开模块 + 3 个私有同源验证示例，共 412 个文件、61,241 行代码；工具链基线 `moon 0.1.20261126` / `moonc v1.0.0-rc1+`；架构决策覆盖 ADR-001 至 ADR-016）。
> **设计红线**：严格遵守 `AGENTS.md` 与 `docs/sdd.md` 的不可变约束——保持 Tier 0（`unmbt/webstd`）与纯核子包（`router`、`schema`、`openapi`、`mcp/protocol`、`orm/{ast,dialect,schema}`、`redis/resp`）零异步、零 I/O 四目标（`native`/`js`/`wasm`/`wasm-gc`）纯洁性；仅使用标准库 `moonbitlang/core/async*`；全仓统一 `Int32`/`UInt32`、`Nullable[T]`、`Int64String`、`Base64Bytes` 规范类型；绝不引入运行时反射 IoC 或 `eval`。

## 进度总览（TODO Tracker）

### P0 生产阻断项（Sprint 1）
- **2.1 `ciallo/core`、`schema` 与 `openapi` 核心细节加固**
  - [x] P0-1.1 修复 `App::fetch` 全函数契约破口（稀疏字段 `ctx.query("fields")` 异常逃逸）
  - [x] P0-1.2 支持 `FieldMask` 对 `Page[T]` 与 `CursorPage[T]` 分页包装器的透传投影
  - [x] P0-1.3 修复 `Schema` 数值校验的 IEEE-754 `2^63` 溢出、`NaN`/`Inf` 漏检、`uint64` 范围漏检与 `pattern`/`format` 校验缺失（含 `mcp` 同源点）
  - [x] P0-1.4 补齐流式强类型路由（SSE / NDJSON）的 Track 2 脱敏与 `App::get_ndjson_typed`
  - [x] P0-1.5 修复 `Context::sse_events` 断连时上游生产者协程泄漏
  - [x] P0-1.6 修复 Scalar UI 内联 `<style>` 与 `<script>` 的破坏性转义与 XSS 闭合风险
- **2.2 `webstd` 与多端 HTTP 适配器（`adapter-native` / `adapter-js`）合规修补**
  - [x] P0-2.1 `Url` 补齐 `hostname` / `port` 拆分与 IPv6 方括号解析，对齐 `UrlPattern` 匹配
  - [x] P0-2.2 `Headers` 与 `Response::redirect` 增加 CRLF / NUL 响应头注入防护
  - [x] P0-2.3 `SseDecoder` / `NdjsonDecoder` 有界缓冲、WHATWG `lastEventId` 持久性与 UTF-8 BOM 剥离
  - [x] P0-2.4 `FormData` 防冲突 Multipart 边界、`max_parts` / `max_part_headers_bytes` 防护与 RFC 5987 `filename*` 解码
  - [x] P0-2.5 `adapter-native` 与 `adapter-js` 生产边界对齐（`trust_proxy` 真实 IP、`1xx`/`204`/`304`/`HEAD` RFC 9110 合规、`adapter-js` 优雅停机与 `waitUntil` 排空）
- **2.3 数据套件（`orm` / `driver-d1` / `data-core` / `redis`）关键隐患根治**
  - [x] P0-3.1 收口 ORM `QueryHook` 绕过漏洞（`JOIN`、`preload_*`、`orm_gen`）、补全 `DbTx` 事务方法、`find_page` 子查询计数与 `Int64` 偏移、LIKE 通配符转义、`orm/plugin` `ctx.require(db_key)` + SQLCommenter 自动追踪
  - [x] P0-3.2 修复 `driver-d1` 64 位整数精度丢失与 Cloudflare D1 事务崩溃（Buffered Batch 语义）
  - [x] P0-3.3 修复 `data-core/pool` 统一超时预算与 `min_idle` 空闲连接保活
  - [x] P0-3.4 补全 `ciallo-redis` RESP3 协议帧（`!`/`=`/`(`/ `|`）并隔离 `RedisPubSub` 独占连接
- **2.4 企业级微包集群（`kit-*`）与 `mcp` 安全及并发加固**
  - [x] P0-4.1 W3C `TraceContext` 父子 Span 修正、`OtelBundle` 采样尊重与低基数模板名、`/metrics` `"<unmatched>"` 防 OOM 基数保护与 OpenMetrics 头修正
  - [x] P0-4.2 `kit-security` CORS `*`+凭据门禁、JWT 默认真实时钟强制过期校验、Argon2id 标准 Base64 PHC 互操作与防 DoS 资源上限
  - [x] P0-4.3 全仓真实时钟 `SystemClock`（`App`/`Logger`/`Queue`/`JwtGuard`）、`kit-id` CSPRNG 熵源与 `MemoryKv` TTL 过期清理闭环
  - [x] P0-4.4 `kit-resilience` 限流原子化（`RedisRateLimiter` Lua）、幂等租户隔离 + 禁缓 `5xx` + 取消防死锁解锁、`CircuitBreaker` 半开并发限流
  - [x] P0-4.5 `kit-queue` `RedisJobQueue` 生产级重构（UUIDv7、延迟集合、去重、`LMOVE`+Reaper+DLQ）与 `OutboxQueue` 复合索引及原子抢占
  - [x] P0-4.6 `mcp` 连接级会话状态隔离（`McpSessionState`）、`App` 导出工具完整支持与自递归排除、Stdio 反向 RPC 超时与可靠入队

### P1 核心生态拼图补齐（Sprint 2–3）
- [x] P1-1.1 落地 `packages/driver-pg`（纯 MoonBit PG Wire v3 + SCRAM-SHA-256 + 预编译缓存 + 取消传播 + JS 桥接）
- [x] P1-1.2 落地 `packages/driver-sqlite`（Native `sqlite3` WAL C FFI + Node `node:sqlite` / Bun `bun:sqlite`）
- [x] P1-2.1 落地跨平台 `@runtime.HttpClient`（`adapter-native` `native_http_client` + `adapter-js` `fetch_http_client`）
- [x] P1-2.2 落地 `ciallo-redis` 全运行时传输适配（Node/Bun TCP + Edge Upstash HTTP Pipeline）
- [x] P1-3.1 `packages/adapter-wasi` 升级为标准 `wasi:http@0.2.0` 组件桥接
- [x] P1-3.2 将 WebSocket 升级为一等公民路由 `App::ws`（含 `adapter-native` 与 `adapter-js` Node/Bun/CF Workers 适配）
- [x] P1-3.3 补齐 `adapter-js` Cloudflare Queues (`to_queue_handler`) 与 Cron Triggers (`to_scheduled_handler`) 导出器
- [x] P1-4.1 `ciallo-gen` 引入 `moonbitlang/parser` 重构 `schema_gen`/`orm_gen`/`wire_gen`
- [x] P1-4.2 完善 `eden --target mbt` 强类型 RPC SDK 并增强 `eden --target ts`（CRLF、`AbortSignal`、连字符标识符）
- [x] P1-4.3 补全 `orm_gen` 全套 CRUD/分页/自定义外键/`#orm.sql`、`packages/migrate` 索引/外键/SQLite 重建表/`rollback_migrations`/CLI、`kit-id` 全栈 Trait 对接

### P2 全链路高并发性能优化（Sprint 4）
- [x] P2-1 `App::fetch` 预编译管线计划（`CompiledRoutePlan`）、延迟路由构建与零观测开销短路
- [x] P2-2 Radix Router 零拷贝 `StringView` 游标匹配与静态子边首字节分发表
- [x] P2-3 `Schema` 预编译校验缓存（`CompiledSchema`）与 Track 2 JSON AST 原地脱敏
- [x] P2-4 `adapter-native` 单请求协程层级瘦身（从 3 协程降至 1 协程）
- [x] P2-5 ORM `SqlRow` $O(1)$ 列索引共享、`Headers` 原地操作与 `RespDecoder` 游标缓冲
- [x] P2-6 密码学热路径（SHA-256 / PBKDF2 Midstate / BLAKE2b / Argon2id Scratchpad）零分配重构
- [x] P2-7 MCP Server Schema/Header 预扫描缓存、工具列表预序列化缓存与 Legacy Batch 并发执行

### P3 SDD 工程治理、文档同步与 CI 门禁（贯穿全周期）
- [x] P3-1 对齐 `.moonset/release-state.json` 与联动组版本号基线
- [x] P3-2 同步全仓文档至 ADR-016 真实状态
- [x] P3-3 扩容 CI 矩阵（`eden-mbt`/`orm`/`wire`/`migrate` 检查、Bun 运行时、`wasmtime`、`moon bench`）

---

## 一、全景审计结论与优先级矩阵

通过对全仓 23 个公开包的逐行源码走查，`unmbt/ciallo` 的整体架构分层、9 阶段显式管线、双轨脱敏理念以及 MCP 2025/2026 双纪元协议栈设计已经非常扎实，但在**边界异常收敛、多租户/鉴权安全默认项、真实数据库/网络驱动闭环、代码生成器语法鲁棒性、以及高并发/密码学热路径内存分配**五个维度，仍存在亟需补齐的关键工程细节与优化空间。

| 优先级 | 演进维度 | 涉及核心模块 | 关键发现摘要 | 预期工程收益 | 建议排期 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **P0** | **管线正确性与协议边界止血** | `ciallo/{core,schema,openapi}`, `webstd/{url,http}`, `adapter-{native,js}` | `App::fetch` 稀疏字段异常逃逸、`FieldMask` 误裁 `Page[T]`、`Int64` `2^63` 浮点校验溢出、流式路由绕过 Track 2 脱敏、SSE 断连协程泄漏、Scalar CSS 转义损坏、CRLF 头注入、IPv6/端口 `UrlPattern` 失配、`204`/`HEAD` 违反 RFC 9110 | 100% 兑现 `App::fetch` 全函数契约与 Web 标准合规性，消除畸形输入崩溃与协程泄漏 | Sprint 1 |
| **P0** | **数据层与安全套件高危修复** | `orm`, `driver-d1`, `data-core`, `redis`, `kit-*`, `mcp` | ORM `JOIN`/`preload`/生成代码绕过 `QueryHook`（多租户/软删除泄漏）、D1 `Number` 损坏 Snowflake ID 且 `BEGIN` 运行时报错、RESP3 缺帧类型断连、`Pub/Sub` 污染共享连接、CORS `*` 反射凭据、JWT 缺省时钟跳过过期检查、默认 `FixedClock(0)` 致日志 `ts:0`、幂等键跨用户串台与取消死锁、`RedisJobQueue` 丢消息、`/metrics` 404 标签 OOM | 彻底堵死越权泄漏、精度损坏、连接串帧与内存打爆隐患，达到生产级安全水位 | Sprint 1 |
| **P1** | **核心基础设施与驱动闭环** | `driver-pg`, `driver-sqlite`, `runtime`, `kit-otel`, `redis`, `adapter-wasi`, `adapter-js` | 缺少真实 `driver-pg` 与 `driver-sqlite` 模块、缺少默认 `HttpClient` 实现（阻塞 OTLP 导出与 Eden MoonBit 客户端）、缺少 JS/Edge Redis 传输层、`adapter-wasi` 仅为内存桩、WebSocket 游离于 `App` 路由与鉴权之外、CF Queue/Cron 缺 JS FFI 胶水 | 打通 Native + Node/Bun + Cloudflare Workers + WASI Preview 2 真机全栈数据与网络闭环 | Sprint 2 |
| **P1** | **编译器级代码生成与迁移闭环** | `ciallo-gen`, `migrate`, `kit-id` | 手写行切分解析器遇复杂泛型/尾逗号易碎、`eden --target mbt` 仅为非强类型半成品、`orm_gen` 缺查询/删除/分页与灵活外键、`migrate` 缺 `down` 回滚与索引/外键 Diff 及 CLI 入口、`kit-id` 缺 `Schema`/`Json`/SQL Trait | 实现零手写样板的全栈端到端强类型契约，消除代码生成器的语法脆弱点 | Sprint 3 |
| **P2** | **全链路高吞吐与低延迟优化** | `ciallo/{core,router,schema}`, `adapter-native`, `orm/schema`, `redis/resp`, `webstd/crypto`, `kit-security`, `mcp` | 每请求重复分配 Hook/Trace 数组、路由注册 `O(R^2)` 重建、Radix 树切片拷贝、`SchemaRef` 重复展开、Track 2 双重 JSON 编解码、每请求 3 协程开销、`SqlRow` `O(N*C^2)` 查找、`RespDecoder` `O(N^2)` 拷贝、PBKDF2/Argon2id 数百万次临时数组分配 | 静态/JSON 路由吞吐提升 2~4x，单请求堆分配下降 60%+，密码哈希 GC 压力下降 95%+ | Sprint 4 |
| **P3** | **SDD 规范、发版与 CI 治理** | `.moonset`, `.changeset`, `.github/workflows`, `docs/*`, `README.md` | `.moonset/release-state.json` 残留与联动组版本偏斜、文档停留在 ADR-014/015 未同步 ADR-016、CI 未覆盖 `eden-mbt`/`orm`/`wire`/`migrate` 检查与 Bun 矩阵及 `moon bench` | 保证文档、契约、发版拓扑与多运行时 CI 100% 零漂移 | 贯穿全周期 |

## 二、细节修补与安全加固专项方案（P0 生产阻断项）

本章节所有问题均已定位至源码精确行号，修复方案优先保持现有 `.mbti` 公共签名向后兼容（仅做内部实现修正或可选带默认值的命名参数扩展）。

### 2.1 `ciallo/core`、`schema` 与 `openapi` 核心细节加固

#### 1. 修复 `App::fetch` 全函数契约破口（异常逃逸）
- [x] **P0-1.1** 将 `ctx.query("fields")` 与 `FieldMask::parse` 纳入请求异常捕获管线，返回标准 `400 Bad Request` RFC 9457 响应
- **定位**：`packages/ciallo/core/pipeline.mbt:452-458`
- **根因分析**：`App::fetch` 承诺永不向外抛出 `HttpError`（所有错误统一经第 9 阶段 `OnError` 转为 RFC 9457 `ProblemDetails`）。但在阶段 7 `MapResponse` 前处理稀疏字段集时，`if route_allow_sparse_fields { match ctx.query("fields") ... }` 位于 `try ... catch` 块之外。一旦客户端传入畸形百分号编码查询串（如 `GET /users?fields=id&bad=%ZZ`），`ctx.query` 延迟解析触发 `raise HttpError::BadRequest(...)` 将直接击穿 `App::fetch` 导致适配器层 500 断连。
- **实施方案**：将 `ctx.query("fields")` 与 `FieldMask::parse` 统一纳入请求异常捕获管线（或下沉至阶段 3 `Transform` 预解析并存入 `Context` 私有字段 `parsed_field_mask : @schema.FieldMask?`），解析失败时自动路由至 `run_on_error` 返回标准 `400 Bad Request` RFC 9457 响应。

#### 2. 支持 `FieldMask` 对 `Page[T]` 与 `CursorPage[T]` 分页包装器的透传投影
- [x] **P0-1.2** 实现分页包装器感知的 `FieldMask` 投影（自动下推到 `items` 且兼容显式 `items(...)`）
- **定位**：`packages/ciallo/schema/field_mask.mbt:75-116`、`packages/ciallo/core/pipeline.mbt:452-462`
- **根因分析**：列表接口通常返回 `Page[UserOut]`（根字段为 `items`、`total`、`page`、`page_size`）或 `CursorPage[UserOut]`（根字段为 `items`、`next_cursor`、`has_more`）。当前 `FieldMask::project` 直接在根 JSON 对象上匹配 `?fields=id,name`，由于根对象不含 `id`/`name`，最终返回空对象 `{}`，导致列表路由开启 `allow_sparse_fields=true` 后无法正常使用。
- **实施方案**：
  1. 在 `SchemaMeta` 或 `Page::schema` / `CursorPage::schema` 上标记分页容器元信息（或在 `FieldMask` 新增 `FieldMask::project_envelope_aware(self, json, schema?) -> Json`）。
  2. 当检测到根 Schema 为 `Page[T]` / `CursorPage[T]` 且用户未显式指定 `items(...)` 嵌套路径时，保留外层分页元数据字段（`total`、`page`、`page_size`、`next_cursor`、`has_more`），将 `FieldMask` 自动下推作用到 `items` 数组的每个元素上；若用户显式写了 `?fields=total,items(id,name)`，则按显式语法精确裁剪。

#### 3. 修复 `Schema` 数值校验的 IEEE-754 精度溢出、非有限数漏检与格式校验缺失
- [x] **P0-1.3** 修复 `as_exact_int64` `2^63` 饱和漏洞、`NaN`/`Inf` 漏检、`uint64` 范围检查、`pattern`/`format` 校验及 `mcp` 同源问题
- **定位**：`packages/ciallo/schema/validate.mbt:80-87, 129-138, 180-205, 209-250`（同源问题亦存在于 `packages/mcp/http/http_mount.mbt:87` 与 `packages/mcp/protocol/validation_2026.mbt:620, 1001, 1020`）
- **根因分析**：
  1. **IEEE-754 `2^63` 饱和漏洞**：`9223372036854775808.0`（`2^63`，超出 `Int64::max_value`）在 `Double::to_int64()` 时饱和为 `9223372036854775807L`，而 `(9223372036854775807L).to_double()` 因 53 位尾数舍入恰好等于 `9223372036854775808.0`，导致 `as_exact_int64` 误判越界浮点数为合法整数！且 JSON `Number` 超过 `±9007199254740991`（`2^53 - 1`）时本身已丢失整数精度。
  2. **`NaN` / `Infinity` 漏检**：`SchemaNode::Number(min~, max~)` 在比较上下界前未检查 `n.is_nan() || n.is_inf()`，导致程序内部构造的 `Json::number(@double.infinity)` 可绕过 `min`/`max` 校验（`NaN < min` 为 `false`）。
  3. **`uint64` `Int64String` 漏检**：`validate.mbt:129-138` 解析无符号 64 位整数字符串成功后直接 `return`，跳过了 `min`/`max` 范围检查。
  4. **`pattern` 与标准 `format` 形同虚设**：`SchemaMeta` 支持声明 `pattern` 与 `format`（如 `email`、`uuid`、`date-time`、`uri`、`ipv4`）并导出至 OpenAPI 3.1，但运行时 `validate_node` 仅检查了 `format == "byte"`，造成“文档契约严、运行时放行”的契约漂移。
- **实施方案**：
  ```moonbit
  ///| 严格安全整数提取：拒绝 NaN/Inf 及超出 [-2^63, 2^63) 的饱和边界
  fn as_exact_int64(n : Double) -> Int64? {
    if n.is_nan() || n.is_inf() {
      return None
    }
    // 2^63 = 9223372036854775808.0；-2^63 = -9223372036854775808.0
    if n >= 9223372036854775808.0 || n < -9223372036854775808.0 {
      return None
    }
    let i = n.to_int64()
    if i.to_double() == n { Some(i) } else { None }
  }
  ```
  - 对 JSON 数字形式的 `Int64` 额外检查 `n.abs() <= 9007199254740991.0`（强制超 `2^53-1` 走 `Int64String` 契约）；在 `webstd` 四目标纯核内置轻量零回溯格式校验器（RFC 5322 简化 `email`、RFC 9562 `uuid`、RFC 3339 `date-time`、IPv4/IPv6、`@url.Url::parse` 校验 `uri`），补齐 `uint64` 无符号上下界比较。

#### 4. 补齐流式强类型路由（SSE / NDJSON）的 Track 2 脱敏与 `get_ndjson_typed`
- [x] **P0-1.4** 为 `get_sse_typed`/`post_sse_typed`/`post_ndjson_typed` 补齐 Track 2 `normalize_json` 并新增 `App::get_ndjson_typed`
- **定位**：`packages/ciallo/core/app.mbt:883-978`
- **根因分析**：普通 `*_typed` 路由在注册期通过 `contains_dynamic_or_sensitive(out_schema)` 自动判断是否需要对出参执行 `normalize_json`（剥离 `#ciallo.sensitive` 字段或 `Json` 动态多余字段）。但 `get_sse_typed`、`post_sse_typed`、`post_ndjson_typed` 在事件序列化闭包中直接调用了 `ToJson::to_json(ev).stringify()`，若事件结构体包含敏感字段或内嵌动态 `Json`，将直接明文泄漏到流中；此外缺少对称的 `App::get_ndjson_typed`。
- **实施方案**：在路由注册期预计算 `let needs_norm = @schema.contains_dynamic_or_sensitive(event_schema)`；当 `needs_norm == true` 时，对每帧 `ToJson::to_json(item)` 先执行 `@schema.normalize_json_value(raw_json, event_schema)` 再 `.stringify()`；当 `needs_norm == false` 时保持零额外开销直出。同步新增 `App::get_ndjson_typed`。

#### 5. 修复 `Context::sse_events` 断连时上游生产者协程泄漏
- [x] **P0-1.5** 在 `Context::sse_events` 中通过 `with_task_group` + `producer_cancel` 在客户端断连时立即取消阻塞的生产者 Task
- **定位**：`packages/ciallo/core/context.mbt:565-616`
- **根因分析**：`Context::sse_events` 通过 `self.exec_ctx.wait_until(...)` 启动后台生产者循环调用 `next_event()`。当客户端断开连接触发 `ByteStream.cancel` 时，回调仅设置了 `cancelled.val = true` 并关闭 `queue`，但**没有取消正在 `next_event()` 内部阻塞等待（例如阻塞在 Redis Pub/Sub、LLM 下游流或数据库轮询）的生产者 `Task`**，导致连接断开后协程长期悬挂并阻塞 `drain_background()`。
- **实施方案**：参考 `packages/mcp/http/http_mount.mbt:827-880` 的模式，在 `wait_until` 内部用 `@async.with_task_group` 包裹生产者 `task`，将 `() => task.cancel()` 存入 `producer_cancel : Ref[(() -> Unit)?]`（配合 `cancelled_early : Ref[Bool]` 处理竞态），在 `ByteStream.cancel` 中立即触发 `task.cancel()`，让取消信号沿 `TaskGroup` 直达下游 I/O。

#### 6. 修复 Scalar UI 内联 `<style>` 的 CSS 破坏性转义
- [x] **P0-1.6** 新增 `escape_inline_style` / 安全内联 `<script>` `</` 转义，避免破坏 CSS 且阻断闭合标签 XSS
- **定位**：`packages/ciallo/openapi/scalar.mbt:31`
- **根因分析**：HTML5 规范中 `<style>` 属于 Raw Text 元素，浏览器不会解码其中的 `&gt;` 或 `&quot;`。当前 `custom_css` 被传入 `html_escape(css)`，导致子选择器 `body > .scalar-app` 和字体声明 `font-family: "Inter"` 变成语法错误的字面量 `&gt;` 与 `&quot;`。
- **实施方案**：新增专用 `escape_inline_style(css : String) -> String`，将 `</`（忽略大小写）替换为 `<\/`（防止 `</style>` 闭合注入），保留合法的 `>`、`"`、`'` 字符；同步对内联 `<script>` 中的配置 JSON 转义 `</` 为 `<\/` 防止字符串字段内含 `</script>` 触发 XSS。

### 2.2 `webstd` 与多端 HTTP 适配器（`adapter-native` / `adapter-js`）合规修补

#### 1. `Url` 补齐 `hostname` / `port` 拆分与 IPv6 方括号解析
- [x] **P0-2.1** 在 `Url::parse` 拆分 `[ipv6]:port` / `host:port`，提供 `Url::hostname` 与 `Url::port` 并同步修复 `UrlPattern`
- **定位**：`packages/webstd/url/url.mbt:237`、`packages/webstd/url/url_pattern.mbt:122`
- **根因分析**：`Url` 结构体仅保存了合并后的 `host`（例如 `"localhost:8080"` 或 `"[::1]:8080"`），没有拆分 `hostname` 与 `port`；而 `UrlPattern` 将 `url.host` 直接拿去匹配 `hostname` 模式，导致带端口 URL 在匹配 `hostname="localhost"` 时全部失败，且 IPv6 字面量中的冒号会被误判为端口分隔符。
- **实施方案**：参照 WHATWG URL 标准，在 `Url::parse` 中支持 `[ipv6]:port` 与 `host:port` 精确拆分，提供 `Url::hostname(self) -> String` 与 `Url::port(self) -> String`（默认端口按 `http`/`https`/`ws`/`wss` 规范化），并让 `UrlPattern` 分别匹配 `url.hostname()` 与 `url.port()`。

#### 2. `Headers` 与 `Response::redirect` 增加 CRLF / NUL 响应头注入防护
- [x] **P0-2.2** 为 `Headers` 增加 `try_set`/`try_append` 与安全清洗/校验，防护 `Response::redirect` 等 CRLF/NUL 注入
- **定位**：`packages/webstd/http/headers.mbt:79-114`、`packages/webstd/http/response.mbt:90-97`
- **根因分析**：`Cookie` 已校验制御字符，但 `Headers::Headers`、`Headers::set`、`Headers::append` 与 `Response::redirect(location)` 未拒绝名/值中的 `\r`、`\n`、`\x00` 及非法 RFC 9110 Header Token 字符。当宿主适配器拼接原始头或将未清洗输入放入 `Location` 时存在响应拆分风险。
- **实施方案**：新增 `Headers::try_set` / `Headers::try_append`（抛出 `HeaderError`），并在无异常版 `set`/`append` 中对含 `\r`/`\n`/`\x00` 的非法输入执行安全剥离或断言拦截（与 WHATWG Fetch `Headers` 行为对齐）。

#### 3. `SseDecoder` / `NdjsonDecoder` 有界缓冲、WHATWG `lastEventId` 持久性与 BOM 剥离
- [x] **P0-2.3** 为 `SseDecoder`/`NdjsonDecoder` 添加默认 1 MiB 缓冲上限、WHATWG `lastEventId` 持久状态与首帧 UTF-8 BOM 剥离
- **定位**：`packages/webstd/http/sse.mbt:98-290`
- **根因分析**：
  1. 若上游流持续发送不带换行符 `\n` 的字节块，`SseDecoder.buf` 与 `NdjsonDecoder.buf` 会无限增长直至进程 OOM。
  2. WHATWG Server-Sent Events 规范要求 `lastEventId` 在后续不含 `id:` 字段的事件上保持上一次的值（仅当收到空值 `id` 行时重置为空串），而当前实现每分发完一个事件就执行 `self.cur_id = None`。
  3. 流首包带 UTF-8 BOM（`\xEF\xBB\xBF`）时未剥离，导致首条字段名变成 `"\u{feff}data"` 被静默丢弃。
- **实施方案**：为 `SseDecoder::SseDecoder(max_buffer_bytes~ : Int32 = 1_048_576)` 与 `NdjsonDecoder::NdjsonDecoder(max_line_bytes~ : Int32 = 1_048_576)` 增加默认 1 MiB 缓冲上限（超限抛出 `StreamError::PayloadTooLarge`）；保留 `last_event_id : String?` 状态并在首帧自动剥离 UTF-8 BOM。

#### 4. `FormData` 密码学随机 Multipart 边界与 Part 数量防护
- [x] **P0-2.4** 防止 `FormData::encode_multipart` 固定边界碰撞，解析侧增加 `max_parts`/`max_part_headers_bytes` 及 RFC 5987 `filename*` 解码
- **定位**：`packages/webstd/http/form_data.mbt:143, 247`
- **根因分析**：`FormData::encode_multipart` 硬编码了固定边界 `"----cialloFormBoundary7MA4YWxkTrZu0gW"`，一旦上传文件内容恰好包含该字面量即破坏表单结构（甚至允许构造字段注入）；解析侧缺少 `max_parts` / `max_header_bytes` 限制及 RFC 5987 `filename*=UTF-8''...` 解码。
- **实施方案**：编码时检查载荷字节流自适应追加后缀或支持传入随机种子生成唯一边界；解析时默认限制 `max_parts = 1024`、`max_part_headers_bytes = 8192`，并支持 `filename*` 百分号 UTF-8 解码。

#### 5. `adapter-native` 与 `adapter-js` 生产边界对齐
- [x] **P0-2.5** 实现 `trust_proxy` 真实客户端 IP 提取、RFC 9110 `1xx`/`204`/`304`/`HEAD` 修正及 `adapter-js` 优雅停机与 `waitUntil` 排空
- **定位**：`packages/adapter-native/server.mbt:264, 377-380`、`packages/adapter-js/server.mbt:25-58, 163-168`
- **实施方案**：
  1. **真实客户端 IP 提取**：在 `adapter-native` 中当 `options.trust_proxy == true` 时，按 RFC 7239 `Forwarded` -> `X-Forwarded-For` 首跳解析客户端 IP 写入 `remote_addr_key`（否则直取 Socket 对端地址）；在 `adapter-js` 的 `serve`（Node/Bun）中读取 `nodeReq.socket.remoteAddress`（及 `trust_proxy` 头）写入 `remote_addr_key`，确保 `kit-resilience` IP 限流器生效。
  2. **RFC 9110 `204` / `HEAD` 头修正**：`adapter-native` 对 `1xx` / `204 No Content` / `304 Not Modified` 禁止写入 `Content-Length: 0`；对 `HEAD` 请求保留业务层计算出的真实 `Content-Length` 而仅省略响应体写出。
  3. **`adapter-js` 优雅停机与 `waitUntil` 排空**：在 `JsHttpServer` 中维护 `in_flight_promises : Set[Promise]` 追踪所有请求及 `exec_ctx.wait_until` 派生的异步任务，`close(shutdown_timeout_ms~)` 先停止接收新连接、等待在途请求与 `waitUntil` Promise 完成（超时后再强制 `closeAllConnections`），并提供可选 `install_signal_handlers=true` 自动监听 Node/Bun `SIGINT`/`SIGTERM` 执行 `app.stop_lifecycles()`。

### 2.3 数据套件（`orm` / `driver-d1` / `data-core` / `redis`）关键隐患根治

#### 1. 收口 ORM `QueryHook` 绕过漏洞与补全 `DbTx` 事务能力
- [x] **P0-3.1** 统一 `QueryHook` 到 AST 编译出口覆盖 `JOIN`/`preload`/`orm_gen`，补全 `DbTx` 全套方法、修正 `find_page`、转义 LIKE 并修复 `orm/plugin` `ctx.require(db_key)` + SQLCommenter
- **定位**：`packages/orm/query/query.mbt:389, 583-594, 822-983`、`packages/orm/query/preload.mbt:39, 100`、`packages/gen/orm_gen.mbt:625, 672`、`packages/orm/plugin/plugin.mbt:2, 178`、`packages/orm/ast/ast.mbt:318-348`
- **根因分析**：
  1. `TenantHook`（多租户 `tenant_id` 强制过滤）与 `SoftDeleteHook`（软删除 `deleted_at IS NULL`）仅在单表 `Db::find_all` / `Db::insert` / `Db::update` / `Db::delete` 中生效；一旦业务使用 `SelectBuilder1/2/3::all`（`JOIN` 查询）、`preload_has_many` / `preload_belongs_to` 关联预加载、或 `ciallo-gen orm` 生成的 `UserQueries::insert_*` / `update_*_by_id`（直接调底层 `exec_raw`），**所有安全与多租户 Hook 均被完全绕过**！
  2. `DbTx` 仅暴露了 `find_all`，事务闭包内无法调用 `insert`、`update`、`delete`、`find_page`、`find_cursor_page`。
  3. `Db::find_page` 将含 `DISTINCT` 或 `GROUP BY` 的查询简单替换为顶层 `SELECT COUNT(*)`（导致总行数错误），且 `offset = (eff_page - 1) * eff_size` 在大页码下存在 `Int32` 乘法溢出。
  4. `orm/plugin` 文档写 `ctx.require(db_key)`，代码却写 `app.provide(db_key, db)`（需 `ctx.state(db_key)`），且未将请求 `TraceContext` 自动注入 `Db` 生成带 `traceparent` 的 SQLCommenter。
  5. `Col::contains` / `starts_with` / `ends_with` 未转义用户输入中的 `%`、`_`、`\` 通配符。
- **实施方案**：
  - 将 Hook 拦截下沉至统一的 AST 编译出口 `DbCore::compile_and_apply_hooks(stmt, ctx)`，使单表、`JOIN`（遍历主表与各 `JoinClause` 目标表注入租户/软删谓词）、`preload_*` 以及 `orm_gen` 生成方法 100% 走同一 Hook 管道。
  - 抽取 `pub trait RepoExecutor`（或共享内核 `DbHandle`），让 `Db` 与 `DbTx` 对称提供 `find_all`、`find_one`、`find_page`、`find_cursor_page`、`insert`、`update`、`delete`。
  - `find_page` 当检测到 `stmt.distinct || !stmt.group_by.is_empty()` 时生成子查询 `SELECT COUNT(*) FROM (<subquery_without_order_limit>) AS _ciallo_cnt`，页偏移改用 `Int64` 计算并校验上界。
  - `Col::contains` 等内置 `escape_like_pattern(val)` 并生成 `LIKE $1 ESCAPE '\'`。
  - `orm/plugin` 在 `BeforeHandle` / `Request` 阶段通过 `ctx.set(db_key, base_db.with_trace_context(ctx.trace_context()))` 注入请求级派生句柄，同时保留 `app.provide` 供后台任务读取，实现 `ctx.require(db_key)` 与全自动 SQLCommenter `/* traceparent='...' */` 追踪。

#### 2. 修复 `driver-d1` 64 位整数精度丢失与 Cloudflare D1 事务崩溃
- [x] **P0-3.2** 修复 `driver-d1` 64 位安全绑定/还原与 Buffered Batch 事务语义（禁手动 `BEGIN`）
- **定位**：`packages/driver-d1/d1_driver.mbt:19, 342-345`
- **根因分析**：
  1. `ffi_d1_bind_int64` 使用 JS `Number(p.v)` 传递 `Int64`，一旦使用 `kit-id` 的 Snowflake ID 或时间戳（`> 9007199254740991`），低位比特立即被 IEEE-754 抹零损坏！
  2. Cloudflare Workers D1 运行时明确禁止通过 `.prepare("BEGIN").run()` 执行手动 SQL 事务语句（会直接抛出 `D1_ERROR: Cannot use BEGIN TRANSACTION`）。
- **实施方案**：
  - **64 位安全绑定**：在安全整数范围 `[-9007199254740991, 9007199254740991]` 内绑定 `Number`；超出范围时根据配置绑定 `BigInt` 或十进制字符串，并在结果集读取侧支持 `typeof val === 'bigint'` / 大整数安全还原为 MoonBit `Int64`。
  - **D1 事务语义适配**：在 `D1Driver` 中实现延迟批处理缓冲事务（Buffered Batch Transaction）或基于 D1 JS Session API 的封装——只读+纯写流水线收集为 `D1PreparedStatement[]` 一次性通过原子 `d1.batch(stmts)` 提交；若事务中途存在依赖前序写入结果的交互式读取，则在文档与错误码中明确提示切换至 Worker Durable Object SQLite 或使用单批次原子写，彻底杜绝生产环境 `BEGIN` 崩溃。

#### 3. 修复 `data-core/pool` 超时预算叠加与空闲连接保活
- [x] **P0-3.3** `Pool::acquire` 采用统一 `deadline_ms` 预算并在启动与驱逐后补足 `min_idle`
- **定位**：`packages/data-core/pool/pool.mbt:6, 223-260`
- **实施方案**：在 `Pool::acquire` 入口记录 `let deadline_ms = clock.now_millis() + config.acquire_timeout_ms.to_int64()`，每次等待槽位与执行底层 `driver.connect()` 均受剩余预算 `remaining_ms` 约束（在 `protect_from_cancel` 清理路径外使用非屏蔽子协程包裹 `connect()` 超时），并在池启动及连接驱逐后异步补足至 `config.min_idle`。

#### 4. 补全 `ciallo-redis` RESP3 协议帧并隔离 `Pub/Sub` 独占连接
- [x] **P0-3.4** 补全 RESP3 `!`/`=`/`(`/ `|` 四类帧解码并拆分独占连接 `RedisPubSub`
- **定位**：`packages/redis/resp/resp.mbt:142-276`、`packages/redis/client/client.mbt:773-827`
- **根因分析**：
  1. `RedisConfig` 默认发送 `HELLO 3` 启用 RESP3，但 `parse_resp_at` 未实现 RESP3 的 `BlobError`（`!<len>\r\n...`）、`VerbatimString`（`=<len>\r\n...`）、`BigNumber`（`(<num>\r\n`）和流内元数据 `Attribute`（`|<n>\r\n...` 后跟实际帧），遇到 Redis 7+ 返回上述帧即报协议错误断开连接。
  2. `RedisClient::subscribe` 直接在多路复用命令连接 `self.transport` 上并发 `read`/`write`，与后台 `drive_flush_loop` 争抢同一 TCP 流，且收到首个 `unsubscribe` 确认帧便退出（多频道退订时残留 `N-1` 个确认帧导致后续普通 `GET`/`SET` 响应全部错位串台）。
- **实施方案**：
  - 在 `RespValue`（标记 `#non_exhaustive`）或透明解码层完整支持 `!`、`=`、`(`、`|` 四类 RESP3 帧（对 `|` 属性帧递归解析键值对后挂载或透传紧随其后的主数据帧）。
  - 将订阅拆分为独立类型 `pub struct RedisPubSub`：通过 `client.connect_pubsub()` 创建独占 `RedisTransport` 连接，维护当前活跃订阅计数 `subscribed_count`，退订时严格消费完所有 `subscribed_count == 0` 的确认帧或在关闭时直接销毁该独占连接，彻底与命令 Auto-Pipelining 通道物理隔离。

### 2.4 企业级微包集群（`kit-*`）与 `mcp` 安全及并发加固

#### 1. W3C `TraceContext` 父子 Span 修正与 `/metrics` 防 OOM 基数保护
- [x] **P0-4.1** 修正入站 `traceparent` 子 Span 生成与 `OtelBundle` 采样/命名，保护 `/metrics` 未匹配路由基数与 OpenMetrics 头
- **定位**：`packages/ciallo/core/pipeline.mbt:8-11`、`packages/kit-otel/bundle.mbt:122-143`、`packages/kit-actuator/metrics.mbt:137-146, 210`
- **实施方案**：
  1. `extract_trace_context` 解析入站 `traceparent` 后立即调用 `incoming.child_span(clock)` 生成本机服务端独立 `span_id`，将上游 `span_id` 设为 `parent_span_id`；`OtelBundle` 尊重 `tc.sampled == false`（未采样请求不入队导出），Span 名称统一采用低基数路由模板 `"{meth} {route_pattern}"`。
  2. `MetricsRegistry::record_trace` 当 `summary.pattern` 为 `None`（如 `404 Not Found` 或 `405`）时，路由标签固定归一化为 `"<unmatched>"`，严禁回退到原始 `summary.path`（防止恶意随机路径扫描瞬间打爆内存 Map）；同时给自定义指标增加 `max_series : Int32 = 10_000` 熔断上限，并修正 OpenMetrics 导出头为 `# TYPE ciallo_http_requests counter`（符合 OpenMetrics 1.0 去掉 `_total` 后缀的规范）。

#### 2. `kit-security` 鉴权、CORS 与 Argon2id 标准互操作修复
- [x] **P0-4.2** 封禁 CORS `*`+凭据反射、JWT 默认 `SystemClock` 强制过期校验、修复 Argon2id PHC Base64 与防 DoS 资源上限
- **定位**：`packages/kit-security/http_guards.mbt:14, 38-39, 323-359`、`packages/kit-security/password.mbt:332-385`
- **实施方案**：
  1. **CORS 安全门禁**：当 `CorsOptions` 同时配置 `allow_credentials == true` 且 `allowed_origins` 包含 `"*"` 时，在构造/挂载期直接抛出 `AppBuildError::InvalidGuardConfig`（拒绝危险的任意 `Origin` 反射回显）。
  2. **JWT 强制过期校验**：将 `jwt_auth_guard` 的 `clock` 默认值改为真实系统时钟 `@runtime.SystemClock::SystemClock()`（移除 `clock == None` 时静默跳过 `exp`/`nbf` 校验的危险分支；测试需跳过过期时显式传 `FixedClock` 或 `leeway_sec`）。
  3. **Argon2id PHC 标准格式与防 DoS**：修正 PHC 字符串编解码为标准 RFC 4648 无 `=` 填充 Base64（字母表 `A-Za-z0-9+/`，同时在 `verify_password` 兼容读取历史 `base64url` 密文以便平滑迁移）；增加验证端资源上限参数（默认 `max_memory_kib = 262_144`、`max_iterations = 16`、`max_parallelism = 16`）并参与真实 `lanes = p` 计算，防止攻击者伪造超大 `m=4194304` 密文耗尽服务器内存。

#### 3. 全仓真实时钟（`SystemClock`）、CSPRNG 熵源与 `MemoryKv` TTL 闭环
- [x] **P0-4.3** 实现三目标 `SystemClock` 并设为默认时钟，补齐 `kit-id` 宿主安全随机种子，修复 `MemoryKv` TTL 过期与抽样清理
- **定位**：`packages/ciallo/runtime/runtime.mbt:511`、`packages/kit-log/logger.mbt:217, 238`、`packages/kit-id/{uuid_v7.mbt,ulid.mbt}`、`packages/kit-queue/{memory,redis_queue,outbox}.mbt`
- **实施方案**：
  1. 在 `ciallo/runtime` 提供跨三目标开箱即用的 `SystemClock`（Native 调用 `gettimeofday`/`clock_gettime` 微秒级 C stub 或 `@env.now()`，JS 调用 `Date.now()` + `performance.now()`，Wasm 调用 WASI `clock_time_get` 或 `@env.now()`），将 `App`、`Logger`、`Queue`、`JwtGuard` 的默认时钟全部从 `FixedClock(0)` 切换为 `SystemClock`（彻底消灭生产日志 `ts: 0`）。
  2. 在 `kit-id` 提供基于宿主安全随机源（Native `/dev/urandom` / Windows `BCryptGenRandom` C stub、JS `crypto.getRandomValues`、WASI `random_get`）的默认种子初始化，消除多实例重启后的 UUIDv7 / ULID 碰撞风险。
  3. 修复 `MemoryKv`：存储 `(Bytes, Int64?)`（值 + 过期毫秒时间戳），在 `get` 时执行惰性过期清理，每写入 `N` 次（如 256 次）触发一次轻量抽样扫描驱逐过期键，防止限流器与幂等中间件在单机模式下内存无限膨胀。

#### 4. `kit-resilience` 并发原子性、租户隔离与取消防死锁
- [x] **P0-4.4** 增加 `RedisRateLimiter` 原子脚本、幂等 `scope_key_fn` + 禁缓 `5xx` + 取消解锁兜底、`CircuitBreaker` 半开限流
- **定位**：`packages/kit-resilience/rate_limit.mbt:72-105`、`packages/kit-resilience/idempotency.mbt:143-241`、`packages/kit-resilience/circuit_breaker.mbt:77`
- **实施方案**：
  1. **限流原子化**：在 `MemoryKv` 单协程路径保持同步无切换更新；对分布式 Redis 场景提供基于内置 `EVALSHA` Lua 脚本的 `RedisRateLimiter`（原子完成令牌补充、扣减与 `PEXPIRE`）。
  2. **幂等中间件加固**：支持 `scope_key_fn : (Context) -> String`（默认拼接已认证主体 ID 或 `Authorization` SHA-256 摘要 + 请求方法 + 路径 + `Idempotency-Key`），防止用户 B 猜中幂等键读取用户 A 的响应缓存；仅缓存 `2xx` / `4xx` 确定性结果（绝不缓存 `5xx` 瞬态故障）；将 `InFlight` 锁释放放入管线顶层 `defer @async.protect_from_cancel(...)` 兜底钩子中，防止请求协程因客户端断连取消而永久卡死在 `409 Conflict (In-Flight)`！
  3. **熔断半开限流**：在 `CircuitBreaker` 的 `HalfOpen` 状态增加 `half_open_max_calls : Int32 = 1` 与 `in_flight_probes` 计数，超额并发请求直接快速失败，避免下游刚恢复瞬间被洪峰再次冲垮。

#### 5. `kit-queue` 可靠消费、延迟调度与 Outbox 并发抢占
- [x] **P0-4.5** 重构 `RedisJobQueue`（UUIDv7/延迟队列/幂等/`LMOVE`+Reaper+DLQ）与加固 `OutboxQueue` 索引和并发抢占
- **定位**：`packages/kit-queue/redis_queue.mbt`、`packages/kit-queue/outbox.mbt:83`
- **实施方案**：
  1. **`RedisJobQueue` 生产级重构**：
     - 任务 ID 默认采用 `UuidV7`（彻底消除进程重启后 `rjob-1` 计数器归零导致的覆盖冲突）。
     - `delay_ms > 0` 的任务写入延迟有序集合 `{ns}:delayed`（score 为到期时间戳），Worker 循环先通过一段原子 Lua 脚本将到期任务批量迁入 `{ns}:ready`；
     - `idempotency_key` 通过 `{ns}:idem:{key}` `SET NX EX` 原子拦截重复投递；
     - 消费端改用 `LMOVE {ns}:ready {ns}:processing LEFT RIGHT` + 租约超时回收（Processing Reaper），处理成功 `LREM`，超过 `max_attempts` 后原子推入死信队列 `{ns}:dlq` 供运维重放。
  2. **`OutboxQueue` 多 Worker 安全**：DDL 默认补充复合索引 `CREATE INDEX idx_ciallo_outbox_poll ON _ciallo_outbox (status, available_at_ms, created_at_ms)`；PostgreSQL 方言使用 `UPDATE _ciallo_outbox SET status = 'processing', locked_at_ms = $1 WHERE id IN (SELECT id FROM _ciallo_outbox WHERE status = 'pending' AND available_at_ms <= $1 ORDER BY created_at_ms LIMIT $2 FOR UPDATE SKIP LOCKED) RETURNING *` 实现零锁竞争多实例并发拉取，SQLite/D1 使用单语句条件 `UPDATE ... RETURNING *` 抢占。

#### 6. `mcp` 会话状态隔离、App 导出工具契约对齐与 Stdio 可靠背压
- [x] **P0-4.6** 抽离 `McpSessionState` 隔离连接级状态、修复 `App` 导出顶层数组/标量/`SchemaRef`/自递归、补齐 Stdio 超时与可靠入队
- **定位**：`packages/mcp/server.mbt:119-126, 2408-2550, 2909, 3345`、`packages/mcp/protocol/schema_export.mbt:203, 247, 350`、`packages/mcp/stdio/transport.mbt:178-213`
- **实施方案**：
  1. **连接级会话状态解耦**：将 `subscribed_uris`、`min_log_level` 与 `notification_sink` 从 `McpServer` 全局可变字段抽离到传输层 `McpSessionState`（`serve_io` 每条管道独享一份实例；无状态 HTTP 模式下通过现代 `_meta["io.modelcontextprotocol/logLevel"]` 与 `subscriptions/listen` 独立流承载），使同一个 `McpServer` 实例可安全并发挂载到多个 Stdio 管道与 HTTP 端点而不串台。
  2. **App 导出工具完整支持**：`extract_output_schema` 放开顶层数组与标量 Schema（现代 2026 路径原样输出，2025 Legacy 路径自动走已有的 `wrap_output_schema_for_legacy`）；`mount_http` 自动将实际挂载路径 `path` 加入排除列表防止 `/api/mcp` 自递归导出；解决嵌套 `SchemaRef` 展开时内联或生成局部 `$defs`，确保 `McpTool.input_schema` 自包含可校验。
  3. **Stdio 反向 RPC 超时与可靠入队**：`transport.mbt:200` 将 `outbox.try_put` 改为带超时的异步 `send_frame_reliable`，并为 `reply_q.get()` 增加 `client_request_timeout_ms : Int32 = 30_000` 保护，防止客户端挂起导致 Worker 槽位永久泄漏。

## 三、功能完备化演进蓝图（P1 核心生态拼图补齐）

### 3.1 落地官方生产级 SQL 驱动包（`driver-pg` 与 `driver-sqlite`）

当前 `packages/orm` 与 `examples` 仅拥有内存 Mock 驱动与 `driver-d1`，补齐以下两个 Tier 2 独立模块即可完整兑现 `v0.2` 数据闭环承诺：

#### 1. `packages/driver-pg`（`unmbt/ciallo-driver-pg`）
- [x] **P1-1.1** 实现 `unmbt/ciallo-driver-pg`（PG Wire v3 + SCRAM-SHA-256 + 预编译缓存 + 取消传播 + JS Serverless 桥接）
- **目标后端**：`native`、`wasm`（基于 `moonbitlang/core/async/socket` 纯 MoonBit PostgreSQL v3 前端协议实现）+ `js`（桥接 `pg` / Neon Serverless WebSocket / Hyperdrive）。
- **核心架构**：
  1. **纯 MoonBit PG Wire v3 状态机**（`pg/proto`，四目标纯包可独立单测）：完整实现 `StartupMessage`、`CleartextPassword` / **`SCRAM-SHA-256`**（直接复用 `webstd/crypto` 的 `pbkdf2_hmac_sha256` + `hmac_sha256`！）、扩展查询流水线（`Parse` -> `Bind` -> `Describe` -> `Execute` -> `Sync`）、`RowDescription` / `DataRow` / `CommandComplete` / `ErrorResponse`（映射 SQLSTATE `23505` -> `DbError::UniqueViolation`、`23503` -> `ForeignKeyViolation`、`40001` -> `SerializationFailure`）。
  2. **语句预编译缓存与取消传播**：每条物理连接内置 LRU Prepared Statement 缓存（上限默认 256 条），重复 SQL 跳过 `Parse`/`Describe` 直接发 `Bind+Execute`；当请求 `TaskGroup` 取消时，连接池自动将该 `Lease` 标记 `mark_tainted()` 并在后台非屏蔽短超时协程发送 PG `CancelRequest`（80877102）报文中止服务端慢查询。
  3. **TLS 支持**：Native 端提供轻量 OpenSSL / SecurityFramework / SChannel 可选 TLS Socket 包装（或优先支持云原生 VPC Unix Socket / PgBouncer / Hyperdrive 直连）。

#### 2. `packages/driver-sqlite`（`unmbt/ciallo-driver-sqlite`）
- [x] **P1-1.2** 实现 `unmbt/ciallo-driver-sqlite`（Native `sqlite3` WAL C FFI + Node `node:sqlite` / Bun `bun:sqlite`）
- **目标后端**：`native`（C FFI 绑定系统/内置 `sqlite3.c` Amalgamation）+ `js`（自动探测运行时：Node 22.5+ 使用内置零依赖 `node:sqlite` `DatabaseSync`，Bun 使用内置 `bun:sqlite`）。
- **核心架构**：
  1. 连接初始化默认开启生产最佳实践：`PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;`。
  2. 读写分离池模型：支持 `1 Writer + N Readers` 连接池配置（写事务串行免 `SQLITE_BUSY` 抖动，读查询并发打满多核）。
  3. 完整映射扩展错误码（`SQLITE_CONSTRAINT_UNIQUE` (2067) / `PRIMARYKEY` (1555) -> `UniqueViolation`，`SQLITE_CONSTRAINT_FOREIGNKEY` (787) -> `ForeignKeyViolation`）。

### 3.2 内置跨平台 `@runtime.HttpClient` 与 JS/Edge Redis 传输层

#### 1. 开箱即用的双端 `HttpClient` 实现
- [x] **P1-2.1** 在 `adapter-native` 与 `adapter-js` 落地真实 `native_http_client` / `fetch_http_client`
- **痛点**：`@runtime.HttpClient` 目前仅有接口定义与 `testing` 中的 Mock，导致 `kit-otel` 的 `OtlpBatchExporter` 和 `ciallo-eden` 生成的 MoonBit 客户端无法在真实环境直接发包。
- **实施方案**：
  - 在 `packages/adapter-native` 提供 `pub fn native_http_client(timeout_ms~ : Int32 = 30_000, max_response_bytes~ : Int64 = 16_777_216L) -> @runtime.HttpClient`（底层调用 `moonbitlang/core/async/http` 客户端，自动传播 `TaskGroup` 取消与重定向控制）。
  - 在 `packages/adapter-js` 提供 `pub fn fetch_http_client(timeout_ms~ : Int32 = 30_000) -> @runtime.HttpClient`（底层桥接全局 Web `fetch` + `AbortController`，当 MoonBit 协程取消时立即触发 `controller.abort()` 中断底层连接）。

#### 2. `ciallo-redis` 全运行时传输适配
- [x] **P1-2.2** 落地 Node/Bun TCP Transport 与 Edge `UpstashHttpTransport`
- **痛点**：`packages/redis/client/tcp_transport_js.mbt` 目前直接抛出 `"TCP Redis transport is not supported on JS target"`，导致 Node.js / Bun / Cloudflare Workers 用户无法连接 Redis。
- **实施方案**：
  - **Node.js / Bun TCP 传输**：利用 `@js_async` 封装 `node:net`（及 `node:tls` 支持 `rediss://`）流式 Socket 实现 `RedisTransport`，无缝复用现有的零锁 Auto-Pipelining 引擎。
  - **Edge Serverless HTTP 传输**：新增 `UpstashHttpTransport`（通过 `@runtime.HttpClient` 调用 `/pipeline` 端点将一批排队的 RESP 命令合并为单次 HTTP POST 往返），让 Cloudflare Workers 无需 TCP 权限也能零改动使用 `RedisClient` 与 `RedisKey` SingleFlight！

### 3.3 WASI Preview 2 真实组件绑定、统一路由级 WebSocket 与 Edge Worker 胶水

#### 1. `packages/adapter-wasi` 升级为标准 `wasi:http@0.2.0` 组件桥接
- [x] **P1-3.1** 为 `adapter-wasi` 新增 `wasi:http@0.2.0` / `wasi:io/streams@0.2.0` Canonical ABI 桥接
- **实施方案**：保留现有纯内存 `WasiIncomingRequest` 作为单元测试辅助器，新增 `wasm` 目标下的 Canonical ABI 导入/导出层（对接 `wasi:http/types@0.2.0`、`wasi:io/streams@0.2.0`、`wasi:io/poll@0.2.0`），将 `incoming-request` 零拷贝流式包装为 `@http.Body::Stream`，并将 `@http.Response`（含 SSE 分块流）逐块写入 `outgoing-body` + `outgoing-response::finish`，使 `ciallo` 应用可直接编译为标准 Wasm Component 部署于 `wasmtime serve`、Spin 与 Fermyon Cloud。

#### 2. 将 WebSocket 升级为一等公民路由 `App::ws`
- [x] **P1-3.2** 定义中立 `WsMessage`/`WsPeer` 契约、新增 `App::ws` 路由并打通 `adapter-native` 与 `adapter-js`
- **痛点**：目前 WebSocket 独立散落在 `adapter-native/websocket.mbt` 与 `adapter-js/websocket.mbt` 中，既不能使用 `router` 提取 `:room_id` 路径参数，也无法复用 `App` 的 JWT 鉴权 Guard、CORS 校验、依赖注入 `ctx.state` 与 `Trace` 观测，且 `adapter-js` 仅支持 Cloudflare `WebSocketPair`（不支持 Node/Bun）。
- **实施方案**：
  1. 在 `webstd/http`（或 `ciallo/runtime`）定义平台中立的 `WsMessage`（`Text(String)` / `Binary(Bytes)` / `Ping(Bytes)` / `Pong(Bytes)` / `Close(UInt16, String)`）与 `WsPeer` 读写关闭契约，并在 `Response` 支持 `101 Switching Protocols` 升级载荷挂载。
  2. 在 `ciallo/core` 新增 `App::ws(self, path, options~, async fn(Context, WsPeer) -> Unit raise)`：握手请求完整走过阶段 1 (`Request`) -> 阶段 4 (`BeforeHandle` 鉴权/限流) -> 阶段 5 升级握手，鉴权失败直接返回标准 RFC 9457 `401`/`403`！
  3. 适配器层：`adapter-native` 对接 `core/async/websocket`；`adapter-js` 在 Cloudflare Workers 走 `WebSocketPair`，在 Node.js / Bun 自动挂载 `httpServer.on('upgrade', ...)`（Bun 原生 `ServerWebSocket` / Node RFC 6455 帧编解码）。

#### 3. 补齐 `adapter-js` Cloudflare Queues 与 Cron Triggers 导出器
- [x] **P1-3.3** 新增 `to_queue_handler` 与 `to_scheduled_handler` FFI 桥接函数
- **实施方案**：在 `packages/adapter-js` 新增 `to_queue_handler(consumer)` 与 `to_scheduled_handler(scheduler)` FFI 桥接函数，将 JS `MessageBatch` 每条消息的真实 `.ack()` / `.retry({ delaySeconds })` 回调映射进 `kit-queue` 的处理结果，并绑定 `ctx.waitUntil` 确保异步排空不被 Isolate 提前冻结。

### 3.4 `ciallo-gen` 基于官方 `moonbitlang/parser` 重构与全能力补齐

#### 1. 用 `moonbitlang/parser` 替换手写字符串切分
- [x] **P1-4.1** 引入 `moonbitlang/parser` 重构 `packages/gen/{schema_gen,orm_gen,wire_gen}.mbt`
- **定位**：`packages/gen/{schema_gen.mbt,orm_gen.mbt,wire_gen.mbt}`
- **痛点**：当前代码生成器基于按行 `.split("\n")` 与手工括号匹配，遇到结构体字段含多类型参数泛型（如 `Map[String, Array[Int32]]`）、尾随逗号、跨行属性注解、`UInt32` / `UInt64` `#ciallo.int` 约束、`Nullable[String]` 内部 `#ciallo.string(min_len=1)` 透传时容易漏解析或生成非法代码。
- **实施方案**：`ciallo-gen` 属于 Tier 2 构建期 CLI 工具（`-all+wasm+native`），按架构规范引入官方纯 MoonBit 语法解析库 `moonbitlang/parser` 直接读取 AST（`Impl::TopTypeDef`、`Attribute`、`Type`），100% 精确还原所有结构体、枚举、可见性修饰符、文档注释 `///`（自动导出为 OpenAPI 字段 `description`！）与嵌套类型树。

#### 2. 将 `eden --target mbt` 打造为完整强类型 MoonBit RPC SDK
- [x] **P1-4.2** 完善 `eden_mbt.mbt` 强类型 DTO/错误/流式客户端生成并增强 `eden_ts.mbt`
- **定位**：`packages/gen/eden_mbt.mbt`
- **实施方案**：对齐 TypeScript 端的体验水准，从 `openapi.json` 生成完整的自包含 MoonBit 客户端代码：
  1. 根据 `components.schemas` 自动生成带 `#derive(Debug, Eq, ToJson, FromJson)` 的请求/响应结构体与枚举（处理 `Int64String`、`Nullable[T]`、`Base64Bytes` 映射）。
  2. 为每个 Operation 生成强类型异步方法：路径参数自动执行 `@url.percent_encode`，可选查询参数构建安全 Query String，状态码 `>= 400` 自动解码为强类型 `EdenApiError::Problem(@ciallo.ProblemDetails)`，SSE / NDJSON 操作生成基于 `SseDecoder` / `NdjsonDecoder` 的流式迭代器 `EdenStream[EventDto]`。
  3. 同步增强 `eden_ts.mbt`：SSE 分帧正则改为 `/\r?\n\r?\n/` 兼容代理 CRLF 折行；标识符转换安全处理连字符参数（如 `x-request-id` -> `xRequestId`）；每个请求方法 `options?` 支持传入 `signal?: AbortSignal` 与自定义 `headers?: Record<string, string>`。

#### 3. 补全 `orm_gen`、`migrate` 与 `kit-id` 生态闭环
- [x] **P1-4.3** 补全 `orm_gen`、`packages/migrate` 与 `packages/kit-id` 全栈生态闭环
- **`orm_gen.mbt`**：
  - 为每个 `#orm.entity` 完整生成：`insert_*`、`find_*_by_id`、`update_*_by_id`、`delete_*_by_id`（开启 `#orm.soft_delete` 时自动生成软删除 UPDATE + `hard_delete_*_by_id`）、`list_*_page`、`list_*_cursor`；
  - 支持任意主键类型（`Int64`、`Int32`、`String`、`Uuid`、`Ulid`、`Snowflake`）与 `#orm.belongs_to(target=..., fk=...)` / `#orm.has_many(target=..., fk=..., table=...)` 自定义外键及表名，彻底移除硬编码 `Int64` 与简单加 `"s"` 复数拼接。
  - 落地 `#orm.sql("SELECT ...")` 注解扫描，构建期校验占位符与函数签名并生成零手写 `SqlRow` 解码代码。
- **`packages/migrate` & `ciallo-gen migrate`**：
  - 扩展 `SchemaSnapshot` 建模索引（普通/唯一索引）、外键约束（`ON DELETE CASCADE/RESTRICT/SET NULL`）与复合主键；
  - 为 SQLite / D1 方言实现标准 12 步安全重建表 DDL 生成器（应对修改列类型/非空/外键）；
  - 在 `packages/migrate/runner.mbt` 新增 `rollback_migrations(steps~ : Int32 = 1)`（按逆序执行 `.down.sql` 并校验 checksum），删除重复的私有 `sha256.mbt` 统一改调 `@crypto.sha256_hex`；
  - 在 `ciallo-gen` CLI 挂载完整的 `migrate diff | status | apply | down | verify | seed` 子命令。
- **`packages/kit-id` 全栈 Trait 对接**：
  - 为 `Uuid`、`Ulid`、`Snowflake` 实现 `ToJson`、`FromJson`（`Uuid`/`Ulid` 走标准字符串，`Snowflake` 走 `Int64String` 防前端精度丢失）、`@ciallo.Schema`、`@ciallo.FromParam`（支持路由 `ctx.param_as("id") : Uuid` 直接提取！）以及 `ciallo-data` 的 `ToSqlValue` / `FromSqlValue`。

## 四、全链路高并发性能优化工程方案（P2 热路径压榨）

在功能和安全性收口后，针对压测火焰图中最核心的 CPU 与 GC 分配热点，制定以下七大确定性优化工程：

### 4.1 `App::fetch` 预编译管线计划（`CompiledRoutePlan`）与零分配快路径
- [x] **P2-1** 延迟单次构建路由树、路由级预合并 Hook 位图快照、零观测开销短路
- **现状瓶颈**：
  1. `packages/ciallo/core/pipeline.mbt:232-235` 每次请求即使在 `app.freeze()` 之后，仍会调用 4 次 `extract_hooks` 动态新建 4 个闭包 `Array`；即使没有任何 `trace_listeners`（未挂载 OTel / Metrics），每次请求仍分配 `events : Array[TraceStageEvent]` 并在每个阶段进出时调用共 ~10 次 `clock.now_micros()`。
  2. `packages/ciallo/core/app.mbt:657` 每次调用 `.get()`/`.post()` 注册路由都执行 `rebuild_router` 全量重插所有历史路由，应用启动期复杂度为 $O(R^2)$。
- **优化实施**：
  1. **延迟单次构建路由树**：路由注册期仅 `self.routes.push(entry)` 并置 `self.router_dirty = true`；在 `freeze()`（或首次 `fetch`）时一次性构建 Radix `Router`（启动复杂度从 $O(R^2)$ 降至 $O(R)$）。
  2. **路由级预合并 Hook 快照**：在 `freeze()` 时为每条已注册路由预合并其继承链与局部作用域下的 9 阶段 Hook 只读切片，并计算 `stage_mask : UInt32` 位图（标记哪些阶段非空）。运行时若某阶段位为 `0`，直接单条位运算指令跳过，**每请求减少 5~7 次 `Array` 堆分配**。
  3. **零观测开销短路**：当 `self.trace_listeners.is_empty()` 时，完全跳过 `events` 数组构造与阶段级 `clock.now_micros()` 系统调用，仅在需要生成响应 `traceparent` 头时按需生成 ID。

### 4.2 Radix Router 零拷贝 `StringView` 游标匹配与首字节分发表
- [x] **P2-2** Radix 路由匹配改用零拷贝游标推进并按首字节排序/二分查找静态子边
- **现状瓶颈**：`packages/ciallo/router/router.mbt:146-165, 205-228, 393-419` 在每次 `match_route` 时会调用 `normalize_path` 构造新字符串、对通配段调用 `split("/")` 分配数组、并在每次 Radix 树边跳转时执行 `rem[common:].to_owned()` 产生多个短生命周期子串。
- **优化实施**：
  1. 匹配全过程改用零分配 `(path : String, offset : Int)` 字节/字符游标或 `StringView` 切片推进，仅在最终命中含 `:param` / `*wildcard` 节点时才对捕获区间调用一次 `.to_string()`。
  2. 每个 Radix 节点的静态子边按首字节 `first_byte : Byte` 升序排列（子节点数 $> 4$ 时采用二分查找或紧凑小表查找），消除线性遍历静态兄弟分支的比较开销。

### 4.3 `Schema` 预编译校验器与 Track 2 AST 原地脱敏（消除双重 JSON 往返）
- [x] **P2-3** `SchemaRef` 惰性单次编译缓存 + Track 2 JSON AST 直通单次序列化
- **现状瓶颈**：
  1. `packages/ciallo/schema/schema.mbt:93` 与 `validate.mbt:303, 603` 中，`SchemaRef::resolve()` 每次调用都会重新执行构造函数生成整棵 `SchemaNode` 树；校验含 1,000 个元素的 `Array[UserDto]` 时会重复构造 1,000 次 `UserDto` 的 `SchemaNode` 与 `known : Map[String, Bool]` 哈希表！
  2. `packages/ciallo/core/pipeline.mbt:107-164` 与 `app.mbt:725-735` 中，命中 Track 2 脱敏或 `?fields=` 稀疏投影的强类型路由会经历：`DTO -> ToJson -> .stringify() 变字符串 -> @json.parse 重新解析回 Json -> normalize/project -> .stringify() 再变字符串`，多出整整一轮无谓的 JSON 序列化与反序列化！
- **优化实施**：
  1. **编译态 Schema 缓存（`CompiledSchema`）**：在 `SchemaRef` 内部增加惰性单次求值缓存槽 `cached : Ref[SchemaNode?]`（四目标纯同步安全），并为 `Object` 节点预构建不可变的 `field_index : Map[String, ObjectField]`，使数组批量校验的对象图分配降至 **0**。
  2. **JSON AST 直通管道**：在 `Response` 内部（或 `TypedHandler` 管道内）对 `needs_track2 || allow_sparse_fields` 的路由直接保留 `ToJson::to_json(dto)` 产出的 `Json` 值，在内存 AST 上一步完成 `normalize_json` 与 `FieldMask::project`，最后仅在写出响应体时执行**唯一一次** `.stringify()`，将大对象 JSON 响应延迟直接砍半。

### 4.4 `adapter-native` 单请求协程层级瘦身
- [x] **P2-4** 将 `adapter-native` 单请求协程数从 3 降至 1（改由 Server 级取消注册表驱动停机取消）
- **现状瓶颈**：`packages/adapter-native/server.mbt:502-521` 每处理一个 HTTP 请求，都会额外嵌套创建 2 层 `@async.with_task_group` 并 `spawn_bg` 一个专门阻塞在 `shutdown_cond.wait()` 上的守护协程——即 10,000 QPS 下每秒要额外创建和销毁 20,000 个 TaskGroup 与 10,000 个空转监听协程。
- **优化实施**：改由 Server 级维护一个轻量侵入式/紧凑 `active_request_cancels : Map[Int64, () -> Unit]` 注册表。正常请求执行路径仅保留单层 `TaskGroup`（用于承载 `exec_ctx.wait_until` 与超时控制），请求开始时 `O(1)` 注册取消闭包、结束时 `defer` 移除；仅当真正收到 `SIGTERM`/`SIGINT` 且排空超时到期时，由 Server 主停机协程统一遍历触发仍在途请求的取消函数。常态下每请求协程数从 **3 个降至 1 个**。

### 4.5 ORM `SqlRow` $O(1)$ 列索引共享、`Headers` 原地操作与 `RespDecoder` 游标缓冲
- [x] **P2-5** 优化 `SqlRow` 列索引共享、`Headers` 零分配快路径与原地修改、`RespDecoder` 游标缓冲
- **ORM `SqlRow` 解码加速**（`packages/orm/schema/schema.mbt:240-254`）：目前 `SqlRow` 每行独立持有 `columns : Array[String]`，每次取列执行线性扫描 + `to_owned()`，解码 $N$ 行 $\times$ $C$ 列复杂度为 $O(N \cdot C^2)$。改为同一批结果集所有行共享同一个只读 `ColumnIndex(Map[String, Int32])`，并在 `ciallo-gen orm` 生成的实体解码器中支持按确定性 SELECT 列序直接调用 `row.get_at(0)`、`row.get_at(1)` **$O(1)$ 下标直读**，消除全部字符串哈希查找！
- **`Headers` 零分配快路径**（`packages/webstd/http/headers.mbt:9-20, 79-129`）：`ascii_lower` 先做一次无分配扫描，若全为小写 ASCII 直接原样返回原 `String`（HTTP/2、Fetch、Node.js 传入的请求头本身已是全小写，命中率 > 95%）；`Headers::set` / `remove` 改用原地双指针覆写 + `truncate` 替代新建 `kept` 数组。
- **`RespDecoder` 消除 $O(N^2)$ 字节搬移**（`packages/redis/resp/resp.mbt:289-323`）：当前每次 `feed` 和每次 `next_frame` 都把剩余未消费字节全量拷贝到新 `Array[Byte]`（大 Pipeline 返回 1 MB 包含 10,000 条回复时产生数十 MB 重复拷贝）。改为维护 `(buf : Array[Byte], mut head : Int32)` 读游标：`next_frame` 仅推进 `head = next_pos`，当 `head == buf.length()` 时直接 `buf.clear(); head = 0` 归零复用底层容量，仅当 `head > 4096 && head * 2 >= buf.length()` 时才做一次原地前移压缩，复杂度严格降至均摊 **$O(N)$**。

### 4.6 密码学热路径（SHA-256 / PBKDF2 / BLAKE2b / Argon2id）零分配重构
- [x] **P2-6** 实现 SHA-256/PBKDF2 Midstate 复用、BLAKE2b 原地压缩与 Argon2id Scratchpad 零分配复用
- **现状瓶颈**：
  1. `packages/webstd/crypto/crypto.mbt:83-234`：`sha256` 每次将完整输入复制到新 `FixedArray[Byte]`；`pbkdf2_hmac_sha256` 在单次迭代中调用 `hmac_sha256`（每次重算 64 字节 key 异或、分配 3~4 个缓冲区与消息调度表 `w`），OWASP 推荐的 600,000 次迭代会产生**超过 700 万次临时数组堆分配**！
  2. `packages/webstd/crypto/blake2b.mbt:61-154`：逐字节闭包喂入且每 128 字节块重新分配 `m` / `v` 数组。
  3. `packages/kit-security/password.mbt:108-167`：`argon2_compress_block` 每次块压缩都新建 `r`、`z` 等 128 元 `FixedArray[UInt64]`（约 3 KB），执行一次标准 64 MiB (`m=65536, t=3`) Argon2id 哈希要调用约 20 万次块压缩，瞬间制造 **~600 MB 短命垃圾内存**！
- **优化实施**：
  1. **流式无拷贝 `Sha256State` + PBKDF2 Midstate 复用**：实现原地处理 64 字节视图的 `sha256_compress_block(state : FixedArray[UInt32], w : FixedArray[UInt32], block, offset)`；在 `pbkdf2_hmac_sha256` 循环外**仅预计算一次** `ipad_state`（前 64B 已压缩完毕的 8 个 `UInt32` 寄存器）与 `opad_state`，内层 600,000 次循环复用同一组栈/预分配 `cur_state[8]`、`w[64]` 与 `u_block[64]` 原地迭代，**堆分配从 720 万次降至常数 < 10 次，吞吐预计提升 8~15 倍**。
  2. **Argon2id Scratchpad 预分配复用**：为每个 Lane/Pass 预分配一套 `scratch_r : FixedArray[UInt64]`（128）与 `scratch_z : FixedArray[UInt64]`（128）作为可变工作缓冲传入 `argon2_compress_block_into(dst, x, y, xor_mode, scratch_r, scratch_z)`，实现压缩内循环 **0 字节堆分配**。

### 4.7 MCP Server Schema/Header 预扫描缓存与 Batch 并发执行
- [x] **P2-7** 注册期缓存 `x-mcp-header` 与工具列表 JSON，并发分发 Legacy JSON-RPC Batch
- **优化实施**：
  1. 在 `McpServer::register_tool` 与 `McpServer::from_app` 注册期一次性执行 `scan_x_mcp_headers_full(input_schema)` 并将 `Array[XMcpHeaderDecl]` 缓存在 `RegisteredTool` / `McpTool` 结构体上（同时若发现非法 `x-mcp-header` 声明可在注册期提前告警或拦截），消除每次 `POST /mcp` `tools/call` 递归遍历整棵 JSON Schema 树的开销。
  2. 在 `McpServer` 内部缓存 `cached_modern_tools_json : Array[Json]?` 与 `cached_legacy_tools_json : Array[Json]?`，仅当增删改启停工具时置空失效，`tools/list` 分页直接切片读取缓存。
  3. 在 `mcp/http/http_mount.mbt:1385` 的 Legacy JSON-RPC Batch 分支使用带并发上限（如 `Semaphore(16)`）的 `@async.with_task_group` 并发分发批内各子请求并按原序收集结果。

## 五、SDD 工程治理、文档同步与四阶段落地路线图

### 5.1 工程治理与 CI 门禁升级清单（P3）

1. [x] **P3-1 发版状态与联动组对齐（`.moonset` & `.changeset`）**：
   - 检查根目录下已提交的 `.moonset/release-state.json` 与各包 `moon.mod` 当前版本号（目前 `ciallo-js`/`ciallo-native`/`ciallo-log`/`ciallo-mcp` 为 `0.2.0`，同联动组的 `ciallo`/`ciallo-gen`/`ciallo-testing` 仍为 `0.1.1`），通过一次规范的 `moonset` changeset 收口使联动组版本基线重新拉齐，并在文档中明确 `release-state.json` 的生命周期约定。
2. [x] **P3-2 全仓文档同步至 ADR-016 真实状态**：
   - 更新 `README.md`、`docs/README.md`、`AGENTS.md`、`docs/sdd.md`、`docs/spec/requirements.md` 与 `docs/decisions/README.md`：将 ADR 索引补齐至 ADR-016（MCP 2026-07-28 四包分层与双纪元协议栈），将 `v0.2` / `v0.3` 各模块状态更新为真实已落盘基线并登记上述 P1 驱动项。
3. [x] **P3-3 CI 矩阵全面扩容（`.github/workflows/ci.yml`）**：
   - **Codegen 全子命令防漂移**：除现有的 `schema --check` 和 `eden --target ts --check` 外，新增对示例工程运行 `eden --target mbt --check`、`orm --check`、`wire --check` 与 `migrate verify` 的自动校验；
   - **多 JS 运行时矩阵**：在 Node.js 之外新增 **Bun** 运行时测试步骤（验证 `adapter-js`、`driver-sqlite`、`mcp/stdio` 在 Bun 下的兼容性）及 `wasmtime` WASI HTTP 冒烟测试；
   - **性能基准防退化**：为核心热路径（`router`、`schema/validate`、`pipeline`、`webstd/crypto`、`redis/resp`）补充 `*_wbtest.mbt` / `moon bench` 基准套件，在 CI 中编译校验基准代码零腐烂并定期产出延迟/吞吐基线报告。

### 5.2 分阶段实施路线图（Sprint 1 → Sprint 4）

严格遵循 `docs/sdd.md` 的「更新 `spec` 契约 → 编写失败的红灯测试 → 最小无警告实现 → `moon info && moon fmt` → `moon check --deny-warn` & `moon test` 全目标验收」五步循环推进：

| 迭代阶段 | 核心目标 | 交付包与工作项清单 | 阶段退出验收门禁（Exit Criteria） |
| :--- | :--- | :--- | :--- |
| **Sprint 1**<br/>P0 正确性与安全止血 | 零破坏签名修复全部安全、精度、泄漏与协议漏洞 | 1. `ciallo/{core,schema,openapi}`：`App::fetch` 稀疏字段异常收口、`Page[T]` `FieldMask`、流式 Track 2 脱敏、SSE 断连取消、IEEE-754 `Int64`/`NaN` 与 `format` 校验、Scalar CSS 转义<br/>2. `webstd` + `adapter-{native,js}`：`Url` `hostname`/`port`、CRLF 头防护、SSE/NDJSON 有界缓冲与 `lastEventId`、`trust_proxy` 真实 IP、`204`/`HEAD` 合规、`adapter-js` 优雅排空<br/>3. `orm` + `driver-d1` + `redis`：`QueryHook` 全路径覆盖、`DbTx` 完整方法、`find_page` 子查询计数、D1 大整数与 `batch()` 事务、RESP3 全帧与 `RedisPubSub` 独占连接<br/>4. `kit-*` + `mcp`：`SystemClock` + CSPRNG、CORS/JWT/Argon2id 加固、`/metrics` 基数保护、幂等防串台与取消解锁、`RedisJobQueue` 可靠消费 + `Outbox` 原子抢占、MCP 会话状态隔离 | 新增 >= 45 个边界回归单测（覆盖 `%ZZ` 畸形查询、`2^63` 浮点、多租户 `JOIN` 防越权、SSE 断连零残留协程、404 扫描常量指标数、RESP3 全部帧类型）；四目标 `moon test` 与 `--deny-warn` 全绿 |
| **Sprint 2**<br/>P1 驱动与网络底座闭环 | 打通真实数据库、出站 HTTP 与多端 Redis | 1. 新建 `packages/driver-pg`（纯 MoonBit PG v3 + SCRAM-SHA-256 + 预编译缓存 + 取消传播 + JS Serverless 桥接）<br/>2. 新建 `packages/driver-sqlite`（Native `sqlite3` WAL C FFI + Node `node:sqlite` / Bun `bun:sqlite`）<br/>3. `adapter-native` 与 `adapter-js` 落地真实 `HttpClient` 实现，打通 `kit-otel` 与 `eden` 客户端<br/>4. `ciallo-redis` 落地 Node/Bun TCP Transport 与 Edge Upstash HTTP Pipeline Transport | Docker PostgreSQL 16 + 真机 SQLite（含 `with_rollback_tx`）+ Redis 7 集成测试全绿；`OtlpBatchExporter` 真实 HTTP 投递验证通过 |
| **Sprint 3**<br/>P1 代码生成、迁移与跨端扩展 | AST 级代码生成、完整数据库迁移与 WASI / WS 一等公民化 | 1. `ciallo-gen` 接入 `moonbitlang/parser` 重构 `schema`/`orm`/`wire` 前端<br/>2. `eden --target mbt` 强类型 DTO + 错误契约 + 流式 SDK 完整生成；`eden --target ts` CRLF/`AbortSignal` 补强<br/>3. `orm_gen` 全套 CRUD/分页/双向预加载/`#orm.sql` 落地；`kit-id` 实现全套 JSON/Schema/SQL/Param Trait<br/>4. `ciallo-migrate` 补齐索引/外键 Diff、SQLite 重建表、`rollback_migrations` 与 CLI 六大子命令<br/>5. `App::ws` 统一路由级 WebSocket + `adapter-wasi` `wasi:http@0.2.0` 组件绑定 + CF Queue/Cron FFI | `ciallo-gen --check` 全子命令幂等零 diff；`tsc --noEmit --strict` 与生成版 MoonBit SDK 端到端对打通过；`wasmtime serve` 跑通 WASI HTTP + SSE 流 |
| **Sprint 4**<br/>P2 性能压榨与发版收口 | 核心热路径零分配改造、基准压测与治理同步 | 1. `App::freeze` 预编译 Hook 掩码与增量路由构建；Radix `StringView` 零拷贝游标<br/>2. `SchemaRef` 单次编译缓存 + Track 2 JSON AST 原地裁剪；`adapter-native` 单请求单协程化<br/>3. `SqlRow` $O(1)$ 列索引、`Headers` 原地修改、`RespDecoder` 游标缓冲<br/>4. SHA-256/PBKDF2 Midstate 复用与 Argon2id 零分配缓冲；MCP 预序列化缓存与并发 Batch<br/>5. 同步全套 SDD 文档至 ADR-016，完善 CI 矩阵，通过 `unmbt/moonset` 执行拓扑发版演练 | `moon bench` 建立量化基线（PBKDF2/Argon2id 零热循环堆分配，Track 2 消除二次 JSON 解析，Radix 静态匹配零字符串分配）；`moonset status` / `moonset publish --dry-run` 零警告通过 |

### 5.3 核心验收门禁命令速查

每次完成子任务提交前，按顺序执行以下标准验证链：

```bash
# 1. 接口快照刷新与代码格式门禁
moon info && moon fmt --check

# 2. Tier 0 纯核与纯协议子包四目标严格零警告检查 + 测试
for t in native js wasm wasm-gc; do
  moon check --target $t --deny-warn --manifest-path packages/webstd/moon.mod
  moon test  --target $t --manifest-path packages/webstd/moon.mod
done

# 3. Workspace 全量目标静态检查与测试套件
moon check --deny-warn
moon test --target native
moon test --target js
moon test --target wasm

# 4. 代码生成幂等性与前端 TypeScript 严格模式门禁
moon build packages/gen/cmd/ciallo-gen --target wasm
GEN_WASM="_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm"
moonrun "$GEN_WASM" schema examples/shared-api/dto.mbt -o examples/shared-api/dto.schema.gen.mbt --check
moonrun "$GEN_WASM" eden --from examples/shared-api/openapi.json --target ts -o examples/shared-api/api.client.ts --check
moonrun "$GEN_WASM" eden --from examples/shared-api/openapi.json --target mbt -o examples/shared-api/eden_client/client.gen.mbt --check
moonrun "$GEN_WASM" orm examples/shared-api/persistence/models.mbt -o examples/shared-api/persistence/models.orm_gen.mbt --check
moonrun "$GEN_WASM" wire examples/shared-api/persistence -o examples/shared-api/persistence/providers.wire_gen.mbt --check
moonrun "$GEN_WASM" migrate diff --schema examples/shared-api/persistence/models.mbt --dialect pg -o examples/shared-api/persistence/migrations/0001_init.up.sql --down examples/shared-api/persistence/migrations/0001_init.down.sql --snapshot-out examples/shared-api/persistence/migrations/schema.snapshot.json --check
moonrun "$GEN_WASM" migrate verify --dir examples/shared-api/persistence/migrations --state examples/shared-api/persistence/migrations/ledger.json --dialect pg

# 5. 工作流安全检查与 moonset 发版拓扑预演
moon run scripts/lint-workflows.mbtx
moonset status --verbose
moonset publish --dry-run
```
