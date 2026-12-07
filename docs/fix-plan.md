# unmbt/ciallo 缺陷核查与分阶段修复计划（Fix Plan & Tasks）

> **核查基线**：提交 `d0b9d23`（32 个公开模块 + 根工作区示例）  
> **文档用途**：基于逐包源码实证核查，剔除误报、修正技术细节与行号定位，将属实的缺陷、性能瓶颈与功能/治理缺口转化为可逐步执行的原子化 `TASK-*` 清单。

---

## 0. 源码核查结论总览

对原审计清单中全部 **22 项（含 1 项附带子问题）** 逐一核对源码后，核查结果如下：

- **确认属实**：21 项（其中 **17 项完全属实**，**4 项属实但需修正原描述中的协议/现状/流程偏差**），并在核查过程中新发现 **4 处同源漏修位点**（已并入对应 Task）。
- **确认误报（已剔除，1 项）**：
  - ~~`mcp/http` 域名白名单错位（原 `BUG-08` 附注）~~：经核查 `packages/mcp/protocol/validation_2026.mbt:1463-1516`，`validate_origin_header(origin_header, allowed_origin_hostnames)` 本身即接收**纯主机名白名单**（与 `localhost_allowed_origins() = ["localhost", "127.0.0.1", "[::1]"]` 一致），其内部先解析 `Origin` URL 提取小写主机名再比对。因此 `packages/mcp/http/http_mount.mbt:1121` 传入 `[host_name]` 能正常放行 `https://mcp.example.com`，不存在“恒定 403 拒绝”缺陷。
- **关键事实修正（已体现在下方 Tasks 中）**：
  1. **`BUG-03`（PG 参数上限成因修正）**：PostgreSQL 服务端 `exec_parse_message`/`exec_bind_message` 调用 `pq_getmsgint(..., 2)` 按无符号 `uint16`（上限 `65535`）读取，而非 > `32767` 即溢出负数；但 `packages/driver-pg/proto/wire.mbt:253, 272` 确实完全缺乏上界检查（超 `65535` 会静默回绕破坏 Wire v3 帧边界），且 PG 协议规范标称 `Int16`、部分代理/驱动遵循 `32767` 保守上限，故补齐上界校验并收紧保守默认上限至 `32767` 仍属高优先级修复。
  2. **`BUG-09`（`adapter-native` 边界澄清）**：`adapter-native/server.mbt:890+` 在 WS 升级**失败（非 101）**路径已正常透传 `resp.headers` 与 `resp.cookies`；仅 **101 成功升级**路径因 MoonBit 标准库 `moonbitlang/core/async/websocket::Conn::from_http_server(@http.RequestHeader, @http.ServerConnection)` 当前签名不接收额外响应头而无法直接透传。因此需将可立即修复的 `adapter-js`（Node + Bun）与受标准库约束的 `adapter-native` 分离处理。
  3. **`PERF-02`（现状澄清）**：`packages/kit-resilience/rate_limit.mbt:238-367` **已实现**基于 Lua 的 `RedisRateLimiter`，实际缺口在于：`RateLimiter::SlidingWindow` 仍是 $O(N)$ 全量时间戳数组、`packages/redis-plugin/plugin.mbt` 缺少 `EVALSHA` 桥接辅助函数，以及 `packages/kit-queue-redis/redis_queue.mbt` 仍使用 `EVAL` 发送整段 Lua 源码。
  4. **`GOV-01`（`moonset` 纪律修正）**：依据 `AGENTS.md`，**严禁手工修改或直接删除 `.moonset/release-state.json`**，必须通过 `moonset doctor` / `moonset status` / `moonset version` 流程推进发版状态。
- **核查补充的同源关联位点与精确行号**：
  - `SEC-01` 同源漏修：非编译路径 `packages/ciallo/schema/validate.mbt:1083-1144`（`normalize_json` / `normalize_schema_all_of_members`）存在与 `compiled_schema.mbt:1406` 完全相同的 `Record(..)` 跳脱敏漏洞。
  - `SEC-05` 遗漏位点：`packages/kit-resilience/idempotency.mbt:385`（`on_error` 钩子）存在第 3 处无令牌围栏的 `self.kv.delete(pending.lock_key)`。
  - `BUG-09` 关联位点：`packages/adapter-js/server.mbt:94` Bun `server.upgrade(req, ...)` 同样未透传 `webResp.headers`。
  - `GOV-02` 补充依赖：`.github/workflows/ssr-frameworks-e2e.yml` 除遗漏 `ciallo`/`gen`/`kit-static` 外，还遗漏了示例 `moon.mod` 实际依赖的 `packages/kit-compress/**` 与 `packages/testing/**`。
  - 行号/计数勘误：`BUG-10` 实际位于 `multipart_reader.mbt:457, 501-512`；`BUG-07` 复用目标位于 `packages/orm/dialect/dialect.mbt:84`；`PERF-06` `Context` 实际平铺 30 个字段（`context.mbt:24-55`）。

---

## 1. 任务总览与推进节奏

| Wave | 主题 | 包含任务 | 优先级 |
| :--- | :--- | :--- | :--- |
| **Wave A** | 安全漏洞、并发竞态与协议正确性修复 | `TASK-01` ~ `TASK-10` | P0 / P1 / P2（最高优先） |
| **Wave B** | 发版治理与 CI 门禁补齐 | `TASK-11` | P1（可与 Wave A 并行） |
| **Wave C** | 热路径与高并发性能优化 | `TASK-12` ~ `TASK-16` | P2 |
| **Wave D** | 生态功能完备化 | `TASK-17` ~ `TASK-20` | P2 / P3 |

### 全局执行与验收红线（每个 Task 必须满足）
1. 严格遵守 `AGENTS.md` 中的 MoonBit v1.0.0-rc1+ 语法红线（`Int32`/`UInt32`/`T?`、禁止在 `protect_from_cancel` 同协程直接 `with_timeout_opt`、`@async.Cond` 必须配 `while` 循环等）。
2. 每个 Task 均须补齐针对性的回归单测/集成测试（黑盒 `_test.mbt` 显式限定 `@pkg.`）。
3. 变更完成后在受影响模块执行：
   - `moon fmt --check`
   - `moon check --deny-warn`
   - `moon test`（跨目标包同步验证 `--target js` / `--target native` / `--target wasm`）
4. 面向公开模块的修复/新增能力按 `moonset` 规范维护 `.changeset/*.md`（严禁手改版本号与 `.moonset/release-state.json`）。

---

## 2. Wave A：安全漏洞、并发竞态与协议正确性修复

### - [x] `TASK-01` [P0] 修复 `AllOf + Record` 双路径响应脱敏绕过并恢复 `AllOf` CoW 快路径（`SEC-01` + `PERF-03`）
- **定位**：
  - `packages/ciallo/schema/compiled_schema.mbt:1345-1410`
  - `packages/ciallo/schema/validate.mbt:1083-1144`
- **问题**：
  1. 编译路径（`normalize_compiled_all_of_members`）与非编译路径（`normalize_schema_all_of_members`）在遇到 `Record(value=val_schema)` 时均仅置位 `any_open.val = true` 而丢弃 `val_schema`，随后把未命中固定字段的键值原样拷贝输出，导致嵌套 DTO 中的 `#ciallo.sensitive` 或未声明字段明文泄露。
  2. 编译路径 `AllOf` 分支无条件新建 `merged` 并返回 `(Json::object(merged), true)`，导致 `changed = true` 向上传染，100% 破坏 CoW 零拷贝快路径。
- **改造步骤**：
  1. 在 `normalize_compiled_all_of_members` 与 `normalize_schema_all_of_members` 中区分“真正开放通配（`Any` / `additional_properties: true` / 未解析 `RefSlot`）”与“`Record(value)` 约束列表（`record_value_schemas : Array[...]`）”。
  2. 对对象中未命中固定属性（及同时受 `Record` 约束）的键值：若存在 `Record` 值 Schema，依次调用 `normalize_compiled_cow` / `normalize_json` 裁剪脱敏；仅当无 `Record` 约束且 `any_open == true` 时原样透传。
  3. 在 `compiled_schema.mbt` 中跟踪 `any_child_changed` 与键集合增删变化：仅当发生字段剥离或任一子值返回 `changed == true` 时构造新 `Map` 并返回 `(_, true)`；否则零分配返回 `(value, false)`。
- **验收标准**：
  - `AllOf([Object(fixed), Record(SensitiveChildDto)])` 在 `CompiledSchema::normalize` 与 `normalize_json` 双路径下均能正确剥离 `SensitiveChildDto` 中的敏感/未声明字段。
  - 纯净无多余字段的 `AllOf` 对象触发 `normalize_compiled_cow` 返回 `changed == false`（零新 `Map` 分配）。

---

### - [x] `TASK-02` [P0] 修复 `App::mount` 上下文断层、WS 提前清理与 `405` 路由遮蔽（`BUG-02`）
- **定位**：
  - `packages/ciallo/core/app.mbt:562-591, 1453-1499`
  - `packages/ciallo/core/pipeline.mbt:240-265, 381-430, 810-814`
  - `packages/ciallo/core/context.mbt:24-100, 174-183`
- **问题**：
  1. `App::mount` 直接调用 `child_app.fetch(...)` 创建全新 `Context`，导致父应用 `app.provide(...)` 注入的 `providers`、父级钩子写入的 `ctx.locals` 全部丢失；入站无 `traceparent` 时父子各自生成无关的根 `trace_id`。
  2. 子应用 `App::ws` 仅置位 `child_ctx.defer_cleanups_to_ws`，父级 `ctx.defer_cleanups_to_ws` 仍为 `false`，导致握手刚返 `101` 父级 `on_cleanup` 即提前销毁。
  3. `pipeline.mbt:383` 在检查 `router.allowed_methods` 之前匹配 `compiled_mounts`，令父路由同名路径的非匹配方法（如已有 `GET /api/health` + `mount("/api", child)`，收到 `POST /api/health`）绕过 `405` 落入子应用 `404`。
- **改造步骤**：
  1. 新增包内方法 `App::fetch_mounted(child_app, sub_req, parent_ctx)`：
     - 共享父级 `locals`（惰性确保初始化后共享同一 `ContextStore`）；
     - 合并 `providers`（子级显式注册优先，未命中回退父级 `providers`）；
     - 透传父级 `trace_ctx`（确保相同 `trace_id`，按需派生子 Span 或共享根链路）；
     - 若子应用完成 WS 升级（`child_ctx.defer_cleanups_to_ws && resp.status == 101`），将 `defer_cleanups_to_ws` 回传父级，并将父级未执行清理钩子安全移交 WS 会话结束时统一执行。
  2. 调整 `pipeline.mbt:381-415` 路由回退顺序：先查父级 `router.allowed_methods(req.url.path)`，仅当 `allowed.is_empty()` 时再尝试匹配 `self.compiled_mounts`（随后才是 `compiled_fallback`），确保父级精确路径的方法不匹配严格返回 `405` + `Allow`。
- **验收标准**：
  - 新增测试覆盖：① 父级 `provide` 与 `on_before_handle` `ctx.set` 在挂载子应用内可见；② 无 `traceparent` 请求下父子 `trace_id` 一致；③ 子应用 `child.ws(...)` 握手返回 `101` 时父级 `on_cleanup` 延迟至 WS 连接关闭后执行；④ 父级 `GET /api/health` + `mount("/api", child)` 收到 `POST /api/health` 返回 `405`。

---

### - [x] `TASK-03` [P0] 补齐 PostgreSQL Wire v3 参数上界校验并收紧保守 `max_bind_params`（`BUG-03`）
- **定位**：
  - `packages/orm/driver/driver.mbt:40-45`
  - `packages/driver-pg/proto/wire.mbt:245-285`
  - `packages/driver-pg/driver.mbt:320-360`
- **问题**：
  - `encode_parse` / `encode_bind` 直接调用 `write_i16_be(body, len)` 而无上界检查，参数数超 16 位范围时会静默截断回绕（`len & 0xFFFF`）并写出畸形帧致 `08P01` 断连。
  - 虽然 PG 服务端以 `uint16`（`65535`）解析，但 PG Wire v3 文档定义为 `Int16` 且部分中间层/代理/驱动保守限制 `32767`，当前 `DialectKind::Postgres` 默认返回 `65535` 存在兼容性风险。
- **改造步骤**：
  1. 在 `packages/orm/driver/driver.mbt:43` 将 `DialectKind::Postgres` 的 `max_bind_params` 修正为保守安全的 `32767`（`MySql` 保持 `65535`）。
  2. 在 `packages/driver-pg/proto/wire.mbt` 定义常量 `pg_max_wire_params = 32767`（并提供校验或让 `encode_parse`/`encode_bind` 校验，或在 `driver-pg/driver.mbt` 编码前严格校验 `params.length() > 32767` 并提前 `raise DataError::ProtocolError`，同时在 `wire.mbt` 中防止无界回绕；注意保持现有公开函数签名兼容性，必要时新增 `try_encode_parse`/`try_encode_bind` 或评估 `raise` 变更影响）。
- **验收标准**：
  - ORM 批量插入/大 `IN` 列表在 Postgres 方言下自动按 `<= 32767` 分块。
  - `driver-pg` 收到超过上限的参数数组时，在写 Wire 帧之前即返回明确的 `DataError::ProtocolError`，不会向连接写入损坏帧。

---

### - [x] `TASK-04` [P1] 加固 `with_rollback_db` 单连接并发互斥与 PG 隐式 `SAVEPOINT` 防 `25P02`（`BUG-04`）
- **定位**：
  - `packages/orm/query/query.mbt:882-1051`
- **问题**：
  1. `SavepointProxyDriver` 与 `SavepointProxyTx` 共享单一 `outer : &@driver.SqlTx` 但没有任何互斥锁，HTTP 集成测试中并发请求共用 `scoped_db` 会交错读写底层单连接。
  2. 在 PostgreSQL 下，非嵌套事务的普通单句 `query_rows` / `execute` 若抛出 SQL 错误（如唯一约束冲突 `23505`），会直接把外层回滚事务推入 `25P02` 中止态，导致同一测试内的后续查询全部失败。
- **改造步骤**：
  1. 在 `SavepointProxyDriver` 与 `SavepointProxyTx` 中共享一个 `@async.Semaphore::Semaphore(1)`，序列化所有访问 `self.outer` 的底层操作（注意：锁粒度仅覆盖单次 `outer` 操作或隐式 savepoint 完整区间，**不可**跨整个嵌套 `SavepointProxyTx` 生命周期持锁，以免嵌套事务内再调查询产生死锁）。
  2. 在 `SavepointProxyDriver::query_rows` 与 `SavepointProxyDriver::execute` 中，当 `self.outer.dialect() == Postgres` 时，于持锁临界区内用唯一隐式保存点 `SAVEPOINT ciallo_rb_stmt_<n>` 包裹执行：成功则 `RELEASE SAVEPOINT`，失败则在 `protect_from_cancel` 内 `ROLLBACK TO SAVEPOINT` + `RELEASE SAVEPOINT` 后重新抛出原始错误。
- **验收标准**：
  - 模拟 PG 驱动下，在 `with_rollback_db` 内先执行一条抛错 SQL，再执行正常查询可成功返回（不再触发 `25P02`）。
  - 在 `with_rollback_db` 内并发发起多个 `query_rows`/`execute` 协程不会发生并发重入冲突。

---

### - [x] `TASK-05` [P1] 为 `IdempotencyBundle` 分布式锁增加持有者令牌围栏与可配置 TTL（`SEC-05`）
- **定位**：
  - `packages/kit-resilience/idempotency.mbt:195-227, 250-260, 354-391`
  - `packages/ciallo/runtime/`（`KvStore` 契约）
  - `packages/redis-plugin/plugin.mbt:71-93`
- **问题**：
  - 锁值写入的是请求 `fingerprint` 而非单次尝试唯一的 `owner_token`，TTL 硬编码上限 `60s`。
  - 共有 **3 处**（`on_cleanup` L219、`on_after_handle` L364、`on_error` L385）直接执行无条件 `self.kv.delete(lock_key)`：当慢请求超 60s 锁过期、新副本已重新抢锁后，旧请求结束时会误删新副本持有的锁。
- **改造步骤**：
  1. 为 `KvStore` 增补带默认实现的条件删锁方法 `delete_if_equals(key, expected_value) -> Bool`（`MemoryKv` 同步原子比对删除；`RedisKvStore` 使用 Lua 脚本 `if redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('DEL', KEYS[1]) else return 0 end` 原子比对删除）。
  2. 在 `IdempotencyBundle` 构造参数增加 `lock_ttl_secs~ : Int32 = 60`（允许慢业务合理配置）。
  3. 每次抢锁生成唯一 `owner_token`（如组合时钟、单调计数与随机/指纹前缀），`put_if_absent(lock_key, owner_token, ttl_sec=lock_ttl)`；将全部 3 处释锁路径统一替换为 `self.kv.delete_if_equals(lock_key, owner_token)`。
- **验收标准**：
  - 单元测试模拟“请求 A 抢锁 → 锁 TTL 过期 → 请求 B 抢到同名锁 → 请求 A 晚到释锁”，验证请求 B 持有的锁**不会被删除**。

---

### - [x] `TASK-06` [P1] 收紧 `StaticBundle` SPA 回退判定并修复 `prefix="/"` Stage 1 误杀 API 路由（`BUG-06`）
- **定位**：
  - `packages/kit-static/static.mbt:206-217, 245-256, 328-381`
- **问题**：
  1. `accepts_html_fallback` 对无 `Accept`、空字符串、`*/*`、`text/*` 返回 `true`，导致前端 `fetch('/api/不存在')`（默认 `Accept: */*`）命中 SPA 回退被返回 `200 index.html`。
  2. `prefix="/"` 时，`StaticBundle` 在 Stage 1 对所有 `GET`/`HEAD` 请求调用 `safe_normalize_path`，失败即直接返回 `400`，在路由器之前误杀包含特殊编码或反斜杠的 API 路由。
- **改造步骤**：
  1. 修改 `accepts_html_fallback(req)`：仅当 `Accept` 请求头显式包含 `text/html` 或 `application/xhtml+xml`（且未被 `q=0` 拒绝）时返回 `true`；对缺失、`*/*`、`application/json` 等返回 `false`。
  2. 在 `StaticBundle` 的 Stage 1 钩子中：当 `options.prefix == "/"` 且 `safe_normalize_path` 返回 `None` 时返回 `None`（交由主路由器与业务路由处理，不再抢先拦截返回 `400`）；仅对明确非根静态前缀（如 `/assets`、`/static`）的路径穿越继续返回 `400`；同时保留独立函数 `serve_static_request` 对非法路径的安全拦截语义。
- **验收标准**：
  - 回归测试：`Accept: */*` 与无 `Accept` 请求不存在的 `/api/missing` 返回 `404`（RFC 9457 JSON），而浏览器导航 `Accept: text/html,application/xhtml+xml,...` 请求 `/dashboard/settings` 正常返回 `200 index.html`。
  - `prefix="/"` 下含特殊字符的非静态路由正常进入主路由器，不再被 Stage 1 抢先返回 `400`。

---

### - [x] `TASK-07` [P1] 修复 `expand_named_sql` UTF-16 代理对破坏与 SQL 词法边界（`BUG-07`）
- **定位**：
  - `packages/orm/query/query.mbt:1775-1882`
  - 参考实现：`packages/orm/dialect/dialect.mbt:74-98`（`write_sql_code_unit`）
- **问题**：
  1. `expand_named_sql` 在 L1792/1800/1811/1878 直接对 UTF-16 code unit 调用 `unsafe_to_char()`，破坏 Emoji 和生僻字等非 BMP 字符。
  2. 未识别双引号标识符 `"..."`、反引号标识符 `` `...` ``、PostgreSQL dollar-quoted 字符串 `$tag$...$tag$`，且会将 PG 数组切片 `arr[1:end_idx]` 中的 `:end_idx` 误判为命名参数。
- **改造步骤**：
  1. 引入与 `dialect.mbt:84` 一致的代理对安全写入辅助函数（正确成对拷贝 `0xD800..0xDBFF` + `0xDC00..0xDFFF`），替换所有单码元 `unsafe_to_char()` 写入。
  2. 补齐词法状态：`DoubleQuote`（支持 `""` 转义）、`Backtick`（支持 `` `` `` 转义）、PostgreSQL `DollarQuote(tag)`（支持 `$$...$$` 与 `$tag$...$tag$`）。
  3. 识别 PG 数组切片上下文（当 `:` 前一非空白字符为数字/标识符/右括号且处于 `[...]` 内部，如 `arr[1:end_idx]` 或 `arr[start:end_idx]`）时跳过命名参数展开，原样保留 `:`。
- **验收标准**：
  - 单元测试覆盖：含 Emoji/CJK 扩展字符的 SQL 注释与字面量、`"col:name"`、`` `col:name` ``、`$$hello :not_a_param$$`、`$body$ :skip $body$`、`SELECT arr[1:end_idx] FROM t WHERE id = :id` 全部正确展开且不损坏字符。

---

### - [x] `TASK-08` [P1] 为 `mcp/http` `first_signal.get()` 增补 `defer` 取消守卫（`BUG-08`）
- **定位**：
  - `packages/mcp/http/http_mount.mbt:813-986`
- **问题**：
  - 后台 `exec_ctx.wait_until(...)` 启动 MCP 执行任务后，当前请求协程在 `first_signal.get()`（L893）等待期间缺少 `defer` 守卫。若客户端在非 SSE 普通 `tools/call` 执行期间断连或请求超时，当前协程被粘性取消退出，但 `cancelled_early.val` 未置位且 `cancel_bg` 未调用，后台工具任务会作为孤儿持续泄漏运行。
- **改造步骤**：
  1. 在 `exec_ctx.wait_until(...)` 之前定义 `let mut handed_off_to_sse = false` 与 `let mut completed_json = false`。
  2. 注册 `defer` 守卫：当 `!handed_off_to_sse && !completed_json` 时，置位 `cancelled_early.val = true`，调用 `cancel_bg.val`（若已就绪），并关闭 `sse_q.close(clear=true)`。
  3. 在 `CompletedJson` 分支置 `completed_json = true`，在 `UpgradedToSse` 成功构造 `ByteStream` 并返回前（之后改由 `stream.cancel` 接管）置 `handed_off_to_sse = true`。
- **验收标准**：
  - 回归测试：启动一个阻塞的 MCP tool，在 `first_signal.get()` 阶段主动取消外层请求（如 `with_timeout_opt`），验证后台 tool 协程立即收到取消信号并退出，无孤儿任务残留。

---

### - [x] `TASK-09` [P1] 修复 `adapter-js`（Node/Bun）WS 升级头透传与 RFC 6455 §8.1 UTF-8 校验，并核查 `adapter-native`（`BUG-09`）
- **定位**：
  - `packages/adapter-js/server.mbt:92-99, 313-359, 517-547`
  - `packages/adapter-native/server.mbt:868-888`
- **问题**：
  1. `adapter-js` Node 端 WS 帧解码在 L317（Close reason）、L329（单帧 Text）、L353（分片 Text）均使用默认 `new TextDecoder()`（未开 `fatal: true`），遇到非法 UTF-8 不会按 RFC 6455 §8.1 返回 `1007` 并关闭。
  2. `adapter-js` Node 端 `upgrade` 处理在 101 成功路径硬编码响应头，丢弃 `webResp.headers`（如 `Sec-WebSocket-Protocol`、安全头）与 `Set-Cookie`；在非 101 失败路径丢弃 `WWW-Authenticate`、`Retry-After`、`Set-Cookie` 等除 `Content-Type` 外的全部响应头。
  3. `adapter-js` Bun 端 `server.upgrade(req, { data: ... })`（L94）同样未透传 `webResp.headers`。
  4. `adapter-native`：失败路径（非 101）已正确透传全部响应头与 Cookie；仅 101 成功路径受限于标准库 `@std_ws.Conn::from_http_server(@http.RequestHeader, @http.ServerConnection)` 不支持自定义握手响应头。
- **改造步骤**：
  1. `adapter-js` Node 端：复用 `const utf8FatalDecoder = new TextDecoder("utf-8", { fatal: true })`，在 Text 帧与 Close reason 解码时 `try/catch`，解码失败立即调用 `adapter.close(1007, "invalid_utf8")` 并终止解析。
  2. `adapter-js` Node 端：
     - 101 成功响应：在固定 `Upgrade`/`Connection`/`Sec-WebSocket-Accept` 之外，遍历 `webResp.headers`（含 `getSetCookie()` 多条 `Set-Cookie`），过滤逐跳/重复头及 CRLF 后写入握手响应；
     - 非 101 失败响应：完整写出 `webResp.headers`（含 `WWW-Authenticate`、`Retry-After`、`Set-Cookie` 等，覆盖 `Content-Length` 与 `Connection: close`）。
  3. `adapter-js` Bun 端：从 `webResp.headers` 构造非逐跳响应头传入 `server.upgrade(req, { data: ..., headers })`。
  4. `adapter-native` 调研与处理：检查 `moonbitlang/core/async/websocket` 是否有下层构造（如已握手 `Conn::from_conn` 或 `extra_headers` 参数）；若标准库暂不提供，则在 `adapter-native` 文档/测试中明确记录该限制并建跟踪项，避免破坏标准库帧编解码一致性。
- **验收标准**：
  - Node.js 与 Bun 集成测试验证：① 鉴权钩子在 WS 101 握手时设置的自定义头与 `Set-Cookie` 客户端可见；② 401/429 拒绝升级时 `WWW-Authenticate` / `Retry-After` 完整返回；③ 发送非法 UTF-8 文本帧（如 `[0xFF, 0xFE]`）服务端以 `1007` 关闭连接。

---

### - [x] `TASK-10` [P2] 修复 `MultipartReader` Preamble 滑动丢弃后行首边界误判（`BUG-10`）
- **定位**：
  - `packages/webstd/http/multipart_reader.mbt:445-527`（具体位于 L457、L501-512）
- **问题**：
  - `Preamble` 阶段在 `self.avail() > dlen + 2` 丢弃前缀并 `self.compact()` 后，下一轮仍用 `idx == 0 || self.buf[self.pos + idx - 1] == b'\n'` 判定行首。当被丢弃的最后一个字节不是 `\n` 时，紧随其后落到 `idx == 0` 的行中伪 `--boundary` 会被误判为有效起始边界。
- **改造步骤**：
  1. 在 `Preamble` 循环外声明 `let mut preamble_at_line_start = true`（流起始位置视为行首）。
  2. 执行 `drop_n` 滑动丢弃前，更新 `preamble_at_line_start = self.buf[self.pos + drop_n - 1] == b'\n'`。
  3. 将 L457 行首判定修正为 `let valid_start = if idx == 0 { preamble_at_line_start } else { self.buf[self.pos + idx - 1] == b'\n' }`。
- **验收标准**：
  - 回归测试：构造超长无换行 Preamble（在 `compact()` 丢弃边界恰好对齐行中伪 `--boundary\r\n`，后接真实 `\r\n--boundary\r\n`），验证 `MultipartReader` 不会在伪边界处提前切分，而是准确解析后续真实 Part。

---

## 3. Wave B：工程治理与 CI 门禁补齐

### - [x] `TASK-11` [P1] 补齐新公开包 `CHANGELOG.md`、规范校验 `moonset` 状态并补全 SSR E2E 触发路径（`GOV-01` + `GOV-02`）
- **定位**：
  - `packages/ssr/CHANGELOG.md`（新增）
  - `packages/ssr-rabbita/CHANGELOG.md`（新增）
  - `packages/ssr-qjs/CHANGELOG.md`（新增）
  - `packages/kit-queue-redis/CHANGELOG.md`（新增）
  - `packages/kit-queue-outbox/CHANGELOG.md`（新增）
  - `.moonset/release-state.json`（只读诊断，由 `moonset` 命令管理）
  - `.github/workflows/ssr-frameworks-e2e.yml:4-24`
- **改造步骤**：
  1. 为上述 5 个 v0.4 / Wave 3 公开包补齐规范初始 `CHANGELOG.md`（与现有 27 包格式保持一致）。
  2. 运行 `moonset doctor` 与 `moonset status --verbose` 检查 `.moonset/release-state.json`（停留在 `sourceHead: a328e79`，仅含旧 25 包）对下一次 Release PR 的影响；严格通过 `moonset` 工具链（而非手工编辑或直接 `rm`）确保发版状态一致并记录必要变更集。
  3. 在 `.github/workflows/ssr-frameworks-e2e.yml` 的 `push.paths` 与 `pull_request.paths` 中补充所有被 `examples/fullstack-nuxt` 与 `examples/fullstack-vinext` 依赖的模块路径：
     - `packages/ciallo/**`
     - `packages/gen/**`
     - `packages/kit-static/**`
     - `packages/kit-compress/**`
     - `packages/testing/**`
- **验收标准**：
  - 全仓 32 个公开包 100% 具备 `CHANGELOG.md`。
  - `moonset doctor` 通过，且 `.github/workflows/ssr-frameworks-e2e.yml` 的 `paths` 与两个示例 `moon.mod` 依赖完全对齐。

---

## 4. Wave C：热路径与高并发性能优化

### - [x] `TASK-12` [P2] 抽离 `RedisClient` 独立后台刷出协程，解除单请求取消对并发批次的连坐断连（`PERF-01`）
- **定位**：
  - `packages/redis/client/client.mbt:329-365, 459-484`
  - `packages/redis-plugin/plugin.mbt:131-150`
- **问题**：
  - `drive_flush_loop` 直接运行在同批次首个调用者协程中；只要该首请求带短超时并被取消，即触发 `poison_and_close_transport` 掐断 TCP 连接并连坐同批其余全部健康并发请求。
- **改造步骤**：
  1. 为 `RedisClient` 增加唤醒条件变量（如 `wakeup_cond : @async.Cond`）与常驻后台刷出循环方法 `RedisClient::run_flusher()`（或由 `RedisLifecycle::run_background` / 专用连接任务组托管），支持“后台驱动模式”并在 `close()` 时优雅退出。
  2. 在后台驱动模式下，所有业务调用协程在 `enqueue_raw` 中统一仅 `pending.push(item)` → `wakeup_cond.signal()` → `while item.outcome is Pending { item.cond.wait() }`；单个调用者超时取消仅退出自身等待，绝不中断底层 TCP 读写循环与同批其他命令。
  3. 保持无后台宿主时的安全回退策略（或提供带 `TaskGroup` 托管的 `RedisClient::connect_with_group` / `RedisPool` 多连接分片池），避免破坏现有轻量单测用法。
- **验收标准**：
  - 并发回归测试：同 tick 并发发起 10 个 Redis 命令，其中第 1 个命令设置极短超时取消，验证其余 9 个命令全部正常收到回包且底层连接未断连、未触发重连。

---

### - [x] `TASK-13` [P2] 优化 `RateLimiter::SlidingWindow` 为 $O(1)$ 双窗口计数器并升级 Redis Lua 为 `EVALSHA`（`PERF-02`）
- **定位**：
  - `packages/kit-resilience/rate_limit.mbt:140-199`
  - `packages/redis-plugin/plugin.mbt`
  - `packages/kit-queue-redis/redis_queue.mbt:295-400`
- **问题**：
  1. `RateLimiter::SlidingWindow` 将每次请求时间戳存为完整 JSON 数组，每次检查均全量 `parse`/`stringify`，复杂度随 `limit` 呈 $O(N)$（单窗口总开销 $O(\text{limit}^2)$）。
  2. `kit-resilience` 已内置 `RedisRateLimiter`，但 `redis-plugin` 尚未提供开箱即用的 `EVALSHA` 桥接函数。
  3. `RedisJobQueue` 每次 `poll`/`ack`/`nack`/`reap_expired` 均使用 `EVAL` 重复发送 1–2 KiB Lua 源码。
- **改造步骤**：
  1. 将 `RateLimiter::SlidingWindow` 改造为 $O(1)$ **双窗口加权计数器**（仅保存 `prev_count`、`curr_count`、`window_start_ms` 3 个标量），按当前窗口经过比例加权估算请求数。
  2. 在 `packages/redis/client` 或 `packages/redis-plugin` 提供通用 `evalsha_cached(client, script, sha1_hex, keys, args)` 原语：首次直接 `EVALSHA`，仅当服务端返回 `NOSCRIPT` 时回退 `EVAL` 加载脚本。
  3. 在 `packages/redis-plugin/plugin.mbt` 导出 `redis_eval_lua(client)` 适配器对接 `@resilience.RedisRateLimiter`，并将 `packages/kit-queue-redis/redis_queue.mbt` 全部 4 处 `EVAL` 升级为 `EVALSHA` + `NOSCRIPT` 自动回退。
- **验收标准**：
  - `SlidingWindow` 在 `limit = 5000` 下单次 KV 载荷保持恒定 < 128 字节且通过窗口边界限流精度测试。
  - `RedisJobQueue` 单元测试验证首次/热态下发送 `EVALSHA`，模拟 `NOSCRIPT` 时自动无缝回退 `EVAL` 成功。

---

### - [x] `TASK-14` [P2] 优化 `MetricsRegistry::record_trace` 热路径分配与查找开销（`PERF-04`）
- **定位**：
  - `packages/kit-actuator/metrics.mbt:46-105, 148-260`
- **问题**：
  - 每请求对 HTTP Method 和静态路由模板重复执行 2 次 `escape_label_value`、2 次字符串插值分配，且 `http_requests` 做 `contains` + `get` + `set` 三次查表，`phase_durations` 使用 `Map[String, HistogramData]` 字符串查找。
- **改造步骤**：
  1. 将 `phase_durations` 替换为固定长度 9 的 `FixedArray[HistogramData?]`，按 `LifecyclePhase` 枚举下标 $O(1)$ 零分配寻址（仅在 `render_text` 渲染时映射静态阶段名）。
  2. 为 `http_requests` 与 `http_durations` 引入结构化只读键（如 `ReqMetricKey { meth, route, status }` / `DurMetricKey { meth, route }` 或两级索引），并在条目结构体中缓存首次转义拼接好的 `formatted_labels : String`，避免每请求重复转义与字符串分配，同时将 `contains`+`get`+`set` 合并为单次查找更新（保留 `max_series` 基数上限保护）。
- **验收标准**：
  - 现有 Prometheus / OpenMetrics 输出格式与 `max_series` 防 OOM 行为 100% 兼容，所有 `kit-actuator` 单测通过且基准测试分配量显著下降。

---

### - [x] `TASK-15` [P2] 避免 `CsrfBundle` 与 `IdempotencyBundle` 全量缓冲 `multipart/form-data` 上传流（`PERF-05`）
- **定位**：
  - `packages/kit-security/http_guards.mbt:412-439, 538-555`
  - `packages/kit-resilience/idempotency.mbt:155-185`
- **问题**：
  - 全局启用 `CsrfBundle`（未走 `Sec-Fetch-Site: same-origin` 且未带 `X-CSRF-Token` 头）或请求带 `Idempotency-Key` 时，Stage 4 会调用 `ctx.bytes()` 一次性读入整块 `multipart/form-data` 上传体，破坏 `MultipartReader` 恒定内存流式上传能力。
- **改造步骤**：
  1. `CsrfBundle`：在 `CsrfOptions` 增加开关（如 `allow_multipart_form_field~ : Bool = false` 或 `max_multipart_csrf_bytes`），默认对 `multipart/form-data` 要求通过 `X-CSRF-Token` 头或 `Sec-Fetch-Site` 校验，避免盲目调用 `ctx.bytes()` 全量缓冲大文件；开启表单字段兼容时严格受限于有界上限，不吞噬大流。
  2. `IdempotencyBundle`：增加策略配置（如 `skip_multipart_body_hash` 或仅对非 `multipart/form-data` 执行 `ctx.bytes()` 缓冲），当检测到 `Content-Type: multipart/form-data` 时避免将大上传流一次性载入内存（或默认跳过流式大上传缓冲并仅基于元数据/头或明确返回配置行为，保留请求体流供业务 `ctx.multipart_reader()` 消费）。
- **验收标准**：
  - 集成测试验证在同时挂载 `CsrfBundle` + `IdempotencyBundle` 的 `App` 上，`multipart/form-data` 大流路由仍可直接通过 `ctx.multipart_reader()` 流式读取而不触发全量 `ctx.bytes()` 缓冲。

---

### - [x] `TASK-16` [P2] `Context` 冷热字段拆分与 `Router` 标准方法位掩码固定槽位（`PERF-06`）
- **定位**：
  - `packages/ciallo/core/context.mbt:24-100`
  - `packages/ciallo/router/router.mbt:375-400, 579-639`
- **问题**：
  1. `Context` 单结构体平铺 30 个字段，95% 普通请求不触碰的冷字段（`cached_queries`、`cached_cookies`、`cached_coerced_*`、`header_ops`、`pending_cookies`、`parsed_field_mask`、`ast_*`、`cleanup_hooks` 等）每次请求均被分配与初始化。
  2. `RouteNode.handlers` 使用 `Map[@http.Method, RouteEntry[T]]`，每次路由匹配与 `allowed_methods` 均走哈希表。
- **改造步骤**：
  1. 将 `Context` 拆分为极简热结构（保留高频热字段：`app`、`req`、`params`、`env`、`exec_ctx`、`providers`、`body_state`、`cold : ColdContext?` 等）+ 按需惰性分配的 `priv struct ColdContext`（通过 `fn Context::cold_mut(self)` 惰性初始化，读路径对 `None` 直接短路零分配）。
  2. 在 `RouteNode[T]` 中将标准 HTTP 方法（`GET`/`POST`/`PUT`/`DELETE`/`PATCH`/`HEAD`/`OPTIONS`/`CONNECT`/`TRACE`）存入固定长度 `FixedArray[RouteEntry[T]?]` + `method_mask : UInt32`，仅 `Method::Custom(_)` 落入可选 `custom_handlers : Array[(String, RouteEntry[T])]?`；同步改造 `add`、`lookup_handler`（`HEAD` 回退 `GET` 变两次数组下标访问）与 `collect_methods_cursor`。
- **验收标准**：
  - `packages/ciallo` 全部单测及全仓集成测试零回归，`moon bench --build-only` 通过，热点请求 benchmark 吞吐/分配指标正向提升。

---

## 5. Wave D：生态功能完备化

### - [ ] `TASK-17` [P2] 补齐 `ciallo-gen` `eden_mbt` 联合/表单类型与 `wire_gen` 可选参数及冲突检测（`FEAT-01`）
- **定位**：
  - `packages/gen/eden_mbt.mbt:133-194, 766-815`
  - `packages/gen/wire_gen.mbt:200-361`
- **改造步骤**：
  1. `eden_mbt.mbt`：
     - 扩展 `oa_schema_to_mbt_type` 支持 `allOf`（合并生成强类型 DTO 或具名结构）、`oneOf` / 多分支 `anyOf`（生成带编解码的枚举或结构化类型，不再一律退化为弱类型 `Json`）；
     - 扩展请求体解析支持 `multipart/form-data`（生成 `@http.FormData` 入参）与 `application/x-www-form-urlencoded`（生成表单编码入参并设置对应 `Content-Type`）。
  2. `wire_gen.mbt`：
     - 保留外部可选参数（`param? : Type`），在生成的 `wire_container(...)` 签名中以可选标签参数透传并在调用 Provider 时使用 `param?=param` 转发；
     - 在生成 `WiredContainer` 字段时检测归一化后字段名冲突（`seen_field_names`），碰撞时抛出携带文件与行号的 `GenError::InvalidSource`；
     - 支持按标注或签名汇总实现 `@runtime.Lifecycle` / `@runtime.HealthCheck` 的组件集合辅助方法。
- **验收标准**：
  - 新增 `eden_mbt` 与 `wire_gen` 黄金快照测试，生成的 `.mbt` 代码直接通过 `moon check --deny-warn`。

---

### - [ ] `TASK-18` [P2] 为 `SsrBundle` 实现按需增量静态再生 On-Demand ISR（`FEAT-02`）
- **定位**：
  - `packages/ssr/swr.mbt`
  - `packages/ssr/`（`SsrBundle` 公开 API）
- **改造步骤**：
  1. 响应缓存写入时解析响应头 `X-Ciallo-Cache-Tag`（支持逗号分隔多标签），维护 `path -> cache_keys` 与 `tag -> cache_keys` 的反向索引（内存 + `KvStore` 兼容，带容量上界防 OOM）。
  2. 为 `SsrBundle` 增补公开异步 API：
     - `pub async fn SsrBundle::revalidate_path(self, path : StringView) -> Int32`（失效该规范路径下含全部 query/vary 变体的缓存项）；
     - `pub async fn SsrBundle::revalidate_tag(self, tag : StringView) -> Int32`（批量失效关联该业务标签的全部缓存项）。
  3. 同步失效 `prerender_mem` 与外部 `KvStore` 中的对应条目，并确保不会与正在进行中的 `SingleFlight` 产生旧值回填污染（如递增代数版本号或在写入前校验失效代次）。
- **验收标准**：
  - 集成测试验证：命中 `HIT` 后调用 `revalidate_path("/posts/42")` 或 `revalidate_tag("product:99")`，下一次请求立即触发 `MISS` 重新渲染最新内容。

---

### - [ ] `TASK-19` [P3] 为 `adapter-wasi` 补齐出站 HTTP 客户端与 `install_wasi_random()` 熵源桥接（`FEAT-03`）
- **定位**：
  - `packages/adapter-wasi/wit/world.wit`
  - `packages/adapter-wasi/wasi_abi_wasm.mbt` & `wasi_abi_nonwasm.mbt`
  - `packages/kit-id/entropy_wasm.mbt`
- **改造步骤**：
  1. 更新 `packages/adapter-wasi/wit/world.wit`，导入 `wasi:http/outgoing-handler@0.2.0` 与 `wasi:random/random@0.2.0`。
  2. 实现 `wasi:random/random@0.2.0#get-random-bytes` Canonical ABI 绑定，并仿照 `install_wasi_wall_clock()` 提供 `pub fn install_wasi_random() -> Unit`（wasm 目标自动注册至 `@ciallo_id.set_wasm_entropy_source(...)` 及 `kit-security` 熵源，非 wasm 目标为空操作）。
  3. 实现基于 `wasi:http/outgoing-handler@0.2.0#handle` + `wasi:io/poll` 的 `WasiHttpClient`（实现 `@runtime.HttpClient` trait，支持流式请求/响应体读写与超时控制）。
- **验收标准**：
  - `--target wasm` 编译通过无警告；`WasiHttpClient` 与 `install_wasi_random()` 具备对应的 Canonical ABI 白盒/组件测试。

---

### - [ ] `TASK-20` [P3] 实现类型化 WebSocket `App::ws_typed` / `WsHub` 与入站解压 `RequestDecompressBundle`（`FEAT-04`）
- **定位**：
  - `packages/ciallo/core/app.mbt:1453-1499`（及 `packages/ciallo/core/` 新增 `ws_hub.mbt`）
  - `packages/kit-compress/compress.mbt`（及 `packages/kit-compress/codec/inflate.mbt`）
- **改造步骤**：
  1. `ciallo/core`：
     - 新增 `App::ws_typed[InMsg : @schema.Schema + @json.FromJson, OutMsg : @schema.Schema + ToJson]`，自动对入站 `WsMessage::Text` 执行 JSON 解析与 Schema 校验，对出站消息执行 `CompiledSchema::normalize` 脱敏与序列化；
     - 新增 `WsHub` 房间/主题广播原语（支持 `join`/`leave`/`broadcast`，每连接配独立有界发送队列并在背压超时/满载时自动剔除慢连接防 OOM）。
  2. `kit-compress`：
     - 在 `codec/inflate.mbt` 为 `gzip_decompress` / `zlib_decompress` 增加有界解压上限参数（`max_output_bytes` + 最大膨胀比 `max_ratio`），防止 Zip Bomb 耗尽内存；
     - 在 `packages/kit-compress/compress.mbt` 封装 `RequestDecompressOptions` 与 `RequestDecompressBundle`（在路由解析前识别 `Content-Encoding: gzip | deflate`，校验上限并替换为解压后 `Body::Bytes`，超限返回 RFC 9457 `413 Payload Too Large`，格式破损返回 `400 Bad Request`）。
- **验收标准**：
  - `App::ws_typed` 与 `WsHub` 单测覆盖强类型收发、敏感字段脱敏、非法载荷拒收与慢连接背压剔除。
  - `RequestDecompressBundle` 单测覆盖正常 `gzip`/`deflate` JSON 请求体透明解压、畸形流返回 `400`、高压缩比 Zip Bomb 在触及 `max_output_bytes` 时立即中止并返回 `413`。
