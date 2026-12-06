# unmbt/ciallo 全景架构设计、性能缺陷、功能漏洞与演进路线深度审计报告

> **审计对象**：`unmbt/ciallo` Workspace 全量源码（30 个公开模块 + 5 个工作区验证示例 + 2 个独立前端框架 E2E 示例，覆盖 `v0.1` ~ `v0.4` 及 `ADR-001` ~ `ADR-017`）  
> **审计时间**：2026-12-06  
> **工具链基线**：`moonc v1.0.0-rc1+` / `moon 0.1.20261126+`  
> **审计方法**：6 路领域专项源码精读 + 主控交叉验证（全部结论均核实至具体 `.mbt` / `.c` / `.js` / `.yml` 实现行号，不依赖文档声明假设）  
> **修复进度**：**Wave 0（23/23 项 P0）、Wave 1（余下 2/2 项 P0 `ADAPT-05`/`GEN-01` + 全部 P0/P1 工具链、跨端契约、协议加固与数据驱动修复）、Wave 2（全部 P1/P2 热路径零分配优化与单线程事件循环解耦）与 Wave 3（架构演进、功能补全与真实基础设施 CI 门禁）已全部完成**（通过多路子智能体对抗审查与全仓四端 `moon check --deny-warn` / `moon test` / `moon fmt --check` / `bench-gate.mbtx` 门禁）

---

## 目录

- [0. 全景评估摘要与 Top P0 阻断级问题总表](#0-全景评估摘要与-top-p0-阻断级问题总表)
  - [0.1 既有架构核心优势肯定](#01-既有架构核心优势肯定)
  - [0.2 系统性短板宏观画像](#02-系统性短板宏观画像)
  - [0.3 全局 P0 阻断级缺陷速查矩阵（25 项）](#03-全局-p0-阻断级缺陷速查矩阵25-项)
- [1. 架构设计缺陷与演进瓶颈（Architecture Design）](#1-架构设计缺陷与演进瓶颈architecture-design)
  - [1.1 9 阶段扁平管线与注册时刻词法快照的表达力局限](#11-9-阶段扁平管线与注册时刻词法快照的表达力局限)
  - [1.2 `ContextKey` 全局可变共享槽与 `Env`/`Context` 穿透断层](#12-contextkey-全局可变共享槽与-envcontext-穿透断层)
  - [1.3 单线程协作式运行时下的同步 CPU / 磁盘 I/O 阻塞失守](#13-单线程协作式运行时下的同步-cpu--磁盘-io-阻塞失守)
  - [1.4 Workspace 模块依赖倒置与 `moonset` 联动组爆炸半径](#14-workspace-模块依赖倒置与-moonset-联动组爆炸半径)
  - [1.5 四后端（Native / JS / WASI / Wasm-GC）跨平台抽象裂缝](#15-四后端native--js--wasi--wasm-gc跨平台抽象裂缝)
- [2. 性能缺陷与热路径开销（Performance Bottlenecks）](#2-性能缺陷与热路径开销performance-bottlenecks)
  - [2.1 `webstd` 密码学、URL、Headers 与流式解码器分配风暴](#21-webstd-密码学urlheaders-与流式解码器分配风暴)
  - [2.2 `ciallo` 路由、Schema 校验、Track 2 脱敏与 `FieldMask` 热路径开销](#22-ciallo-路由schema-校验track-2-脱敏与-fieldmask-热路径开销)
  - [2.3 数据层性能杀手：语句缓存 0% 命中、事务绕过池与连接池阻塞](#23-数据层性能杀手语句缓存-0-命中事务绕过池与连接池阻塞)
  - [2.4 企业微包、MCP 与 QuickJS SSR 引擎吞吐及内存瓶颈](#24-企业微包mcp-与-quickjs-ssr-引擎吞吐及内存瓶颈)
- [3. 功能缺陷、并发/安全漏洞与协议合规差距（Functional & Security Defects）](#3-功能缺陷并发安全漏洞与协议合规差距functional--security-defects)
  - [3.1 `webstd` 与 `ciallo` 核心层缺陷](#31-webstd-与-ciallo-核心层缺陷)
  - [3.2 三大运行时适配器与测试套件缺陷（`native` / `js` / `wasi` / `testing`）](#32-三大运行时适配器与测试套件缺陷native--js--wasi--testing)
  - [3.3 全栈数据套件与数据库/缓存驱动缺陷（`data` / `orm` / `migrate` / `pg` / `sqlite` / `d1` / `redis`）](#33-全栈数据套件与数据库缓存驱动缺陷data--orm--migrate--pg--sqlite--d1--redis)
  - [3.4 11 个 `ciallo-kit` 企业微包缺陷](#34-11-个-ciallo-kit-企业微包缺陷)
  - [3.5 `ciallo-mcp` 与双轨 SSR（`ssr` / `ssr-rabbita` / `ssr-qjs`）缺陷](#35-ciallo-mcp-与双轨-ssrssr--ssr-rabbita--ssr-qjs缺陷)
  - [3.6 `ciallo-gen` 代码生成器、CI 矩阵、治理与示例工程缺陷](#36-ciallo-gen-代码生成器ci-矩阵治理与示例工程缺陷)
- [4. 功能补全与生态增强清单（Missing Features & Additions）](#4-功能补全与生态增强清单missing-features--additions)
- [5. 分阶段收敛与优化路线图（Prioritized Execution Roadmap）](#5-分阶段收敛与优化路线图prioritized-execution-roadmap)

---

## 0. 全景评估摘要与 Top P0 阻断级问题总表

### 0.1 既有架构核心优势肯定

在进入缺陷剖析前，需要客观指出 `unmbt/ciallo` 已建立起当前 MoonBit 生态中最完整、工程纪律最严密的全栈架构底座：

1. **清晰的四层单向 DAG 与零反射编译期设计**：Tier 0（`unmbt/webstd` 四目标零 `core/async` 纯核）→ Tier 1（`unmbt/ciallo` 9 阶段管线、三大平台适配器、`ciallo-ssr`、`ciallo-testing`）→ 数据套件与 `ciallo-kit`/`ciallo-mcp`/具象 SSR 引擎，坚持无运行时 IoC 反射与无动态 `eval`。
2. **启动期冻结优化方向正确**：`App::freeze()` 预编译 `CompiledRoutePlan` 并通过 `stage_mask : UInt32` 位掩码跳过空生命周期阶段，搭配 `Router` 首字节二分查找与 `ByteStream::with_cleanup` 幂等流回收原语，热路径骨架扎实。
3. **契约驱动（SDD）与工程化意识领先**：统一采用 `Int32`/`UInt32`、`Nullable[T]`（解决 `PATCH` 三态）、RFC 9457 `ProblemDetails`、双轨响应脱敏、MCP `2026-07-28`/`2025-11-25` 双纪元四包分层以及 Rabbita + QuickJS 双轨 SSR。

### 0.2 系统性短板宏观画像

通过对约 9.1 万行手写源码与 FFI 桩代码的逐行深挖，项目当前的缺陷并非零散拼写失误，而是集中体现在以下 **5 类系统性工程深水区**：

```mermaid
flowchart TD
  ROOT["unmbt/ciallo 现存五大系统性风险域"]
  ROOT --> R1["1. 粘性取消与多路复用状态机撕裂<br/>(Redis 响应串号 / SingleFlight 连坐 / QJS 脏实例回池 / MCP 孤儿协程)"]
  ROOT --> R2["2. 单线程事件循环阻塞与内存无界增长<br/>(Argon2id / SQLite fsync & busy_timeout / OTel 同步刷出 / MemoryKv & WS OOM)"]
  ROOT --> R3["3. 安全边界默认失守与协议语义偏差<br/>(308 开放重定向 / Union 脱敏逃逸 / Wasm 零熵伪随机 / Forwarded 伪造 / SSR 丢 Set-Cookie)"]
  ROOT --> R4["4. 代码生成器与真实运行时严重断层<br/>(migrate CLI 空跑假驱动 / 递归 Schema 爆栈 / Tagged Enum 缺 ToJson / 复合主键退化)"]
  ROOT --> R5["5. 模拟测试掩盖真实宿主与生产环境故障<br/>(PG 事务绕过池 + 25P02 假提交 / SQLCommenter 0% 缓存命中 / WASI 缺真实 ABI / CI 零真库)"]
```

### 0.3 全局 P0 阻断级缺陷速查矩阵（25 项）

以下 **25 项 `P0` 级缺陷**会直接引发**跨用户数据串号、静默数据丢失/损坏、权限与脱敏绕过、远程 OOM/进程崩溃或核心 CLI 功能假执行**，建议在任何新特性开发前优先止血：

| ID | 状态 | 所属模块 | 精确源码位置 | 故障现象与核心根因摘要 |
| :--- | :--- | :--- | :--- | :--- |
| **CORE-01** | ✅ 已修复 (Wave 0) | `ciallo/core` | [`pipeline.mbt:301-312`](../packages/ciallo/core/pipeline.mbt#L301-L312) | **308 开放重定向漏洞**：开启 `strict_trailing_slash_redirect` 时请求 `GET //evil.com/phish/` 会签发 `Location: //evil.com/phish`，浏览器将其解析为跳转外部攻击者域名（`POST` 连带请求体转发）。 |
| **CORE-02** | ✅ 已修复 (Wave 0) | `ciallo/schema` | [`compiled_schema.mbt:680-688`](../packages/ciallo/schema/compiled_schema.mbt#L680-L688) | **Track 2 响应脱敏在 `Union` 下明文泄露敏感字段**：无判别器 `Union` 用严格 `validate` 匹配分支，当对象含待剔除的 `password_hash` 时所有分支因 `additional_properties=false` 报错，回退至第 687 行**原样返回含密码的原始 JSON**。 |
| **CORE-03** | ✅ 已修复 (Wave 0) | `webstd/http` | [`sse.mbt:376-379`](../packages/webstd/http/sse.mbt#L376-L379) | **`NdjsonDecoder` 连续 `\r` 无限内存增长 OOM**：`b == b'\r'` 分支完全跳过 `max_line_bytes` 检查直接 `pending.push(b)`，持续发送 `\r` 流即可打爆进程内存。 |
| **CORE-04** | ✅ 已修复 (Wave 0) | `ciallo/router` | [`router.mbt:463-506`](../packages/ciallo/router/router.mbt#L463-L506) | **通配路由 `*filepath` 跨段解码 `%2F` 与空后缀 404**：整段调用 `percent_decode` 把 `%2F` 还原为路径分隔符 `/` 破坏段边界；且 `/*wild`、`/files/*wild` 无法匹配 `/` 与 `/files`。 |
| **ADAPT-01** | ✅ 已修复 (Wave 0) | `adapter-native` | [`websocket.mbt:62,72,81-99`](../packages/adapter-native/websocket.mbt#L62-L99) | **Native WebSocket 三大崩服/死锁/OOM 缺陷**：① 多协程并发 `send` 触发标准库 `guard write_opcode is None else { abort(...) }` **直接杀死整个进程**；② 单协程调 `send(Ping)` 挂起等 Pong **永久死锁**；③ `msg.read_all()` 无消息大小上限致 OOM。 |
| **ADAPT-02** | ✅ 已修复 (Wave 0) | `adapter-native` | [`server.mbt:32,574,865`](../packages/adapter-native/server.mbt#L574) | **RUDY 慢速请求体耗尽连接池 + 请求头无上限 OOM**：默认无请求总超时且 `conn.read()` 读 Body 分块无超时，1024 个发完头后停发 Body 的连接即可永久占满 `max_connections`；`read_request` 对单行/总头大小无上限。 |
| **ADAPT-03** | ✅ 已修复 (Wave 0) | `adapter-native` & `js` | [`server.mbt:239,457`](../packages/adapter-native/server.mbt#L457)<br>[`fetch_bridge.mbt:318`](../packages/adapter-js/fetch_bridge.mbt#L318) | **`trust_proxy` 优先信 `Forwarded` 绕过 `X-Forwarded-For` 且不验对端 CIDR**：在 Nginx/ALB（仅写 `X-Forwarded-For` 不删 `Forwarded`）后，客户端发 `Forwarded: for=127.0.0.1;host=evil.com` 即可伪造内网 IP 与毒化 `req.url.host`。 |
| **ADAPT-04** | ✅ 已修复 (Wave 0) | `adapter-js` | [`fetch_bridge.mbt:376,444`](../packages/adapter-js/fetch_bridge.mbt#L376-L448)<br>[`server.mbt:387-403`](../packages/adapter-js/server.mbt#L387-L403) | **JS 适配器三大阻断缺陷**：① `Promise::from_async` 未传 `js_req.signal`，客户端断连从不取消 `App::fetch` 协程；② `204`/`205`/`304`/`HEAD` 带空串 `""` 调 `new Response` 触发全平台 `TypeError` 500；③ Node `nodeReq.on("data")` 零背压灌爆内存且未读流泄漏协程。 |
| **ADAPT-05** | ✅ 已修复 (Wave 1) | `adapter-wasi` | [`wasi_abi_wasm.mbt:1-63`](../packages/adapter-wasi/wasi_abi_wasm.mbt#L1-L63)<br>[`runtime.mbt:519`](../packages/ciallo/runtime/runtime.mbt#L519) | **WASI P2 缺真实 Canonical ABI 且默认时钟无法实例化**：全包无任何 `extern "wasm"` 导入导出与 `cabi_realloc`；且 `SystemClock` 在 `wasm` 下导入 `moonrun` 私有符号，在 Wasmtime/Spin 中直接报 `unknown import` 拒绝加载。 |
| **DATA-01** | ✅ 已修复 (Wave 0) | `redis/client` | [`client.mbt:196-255`](../packages/redis/client/client.mbt#L196-L255) | **Redis 单连接多路复用取消致 Follower 永久死锁 + 跨用户响应串号**：`drive_flush_loop` 跑在首个请求协程内；`batch` 从 `pending` 移出写出后，若首协程超时取消，`defer` 仅清理空 `pending`（同批其余协程永久死锁在 `cond.wait()`），且未关闭底层 TCP，残留 RESP 帧被后续其他用户请求直接读走（Data Bleed）！ |
| **DATA-02** | ✅ 已修复 (Wave 0) | `orm/driver` & `driver-pg` | [`driver.mbt:29-41`](../packages/orm/driver/driver.mbt#L29-L41)<br>[`transport_js.mbt:417-447`](../packages/driver-pg/transport_js.mbt#L417-L447) | **`JsPgDriver` 会话级迁移锁彻底失效并永久死锁**：默认 `acquire_advisory_lock` 通过池执行两次独立 `query_rows`；加锁后连接立即归还 `pg.Pool`，解锁落在另一连接静默失败，导致迁移锁永久泄漏且同库重入失锁。 |
| **DATA-03** | ✅ 已修复 (Wave 0) | `driver-pg` | [`driver.mbt:712-724,761-775`](../packages/driver-pg/driver.mbt#L712-L775) | **PG 事务双重致命缺陷**：① `PgDriver::begin_tx` 完全绕过 `self.pool`，每笔事务重做 TCP+TLS+SCRAM 握手后直接销毁，且总连接数翻倍（`2 * max_connections`）打爆云数据库；② 事务处于 `25P02`（`tx_status == b'E'`）中止态时，`PgTx::commit` 未拦截 PG 返回的 `CommandComplete("ROLLBACK")`，**静默丢弃数据却向业务返回提交成功**；③ 默认具名预处理语句在 PgBouncer/Neon/Supabase 事务池下直接报 `42P05`/`26000` 崩溃（PgBouncer `?statement_cache_size=0` 归入 Wave 1）。 |
| **DATA-04** | ✅ 已修复 (Wave 0) | `driver-d1` & `orm` | [`d1_driver.mbt:509-522`](../packages/driver-d1/d1_driver.mbt#L509-L522)<br>[`batch_and_cursor.mbt:7`](../packages/orm/query/batch_and_cursor.mbt#L7) | **D1 事务击穿与 100 参数上限崩溃**：① `D1Tx::query_rows` 在 `staged.is_empty()` 时直接无事务执行，首句 `INSERT/UPDATE ... RETURNING` 立即落盘无法被 `rollback()` 撤回；② `D1Driver` 套用 SQLite `32766` 参数上限，超过 Cloudflare D1 **单句 100 参数硬限制**时批量写入直接崩溃。 |
| **DATA-05** | ✅ 已修复 (Wave 0) | `migrate` | [`runner.mbt:381-405`](../packages/migrate/runner.mbt#L381-L405)<br>[`schema_diff.mbt:328,449`](../packages/migrate/schema_diff.mbt#L449-L502) | **迁移三大删库/脏库隐患**：① SQLite `PRAGMA foreign_key_check;` 返回违规行而非报错，`tx.execute` 直接丢弃结果提交脏数据；② `PRAGMA foreign_keys = OFF` 与 `begin_tx` 跨池分离执行，新连接 `ON DELETE CASCADE` 可连根误删关联子表；③ `diff_schemas` 将列/表重命名生成 `ADD` + `DROP` 无预警清空数据。 |
| **KIT-01** | ✅ 已修复 (Wave 0) | `kit-id` | [`entropy_wasm.mbt:1-16`](../packages/kit-id/entropy_wasm.mbt#L1-L16)<br>[`ulid.mbt:166-200`](../packages/kit-id/ulid.mbt#L166-L200) | **Wasm/Wasm-GC 零熵常量伪随机 + 全端可逆 `xorshift64*`**：`entropy_wasm.mbt` 硬编码常量种子 `0x9e3779b97f4a7c15UL`，多实例同毫秒 100% 碰撞；且全四端仅在构造时采样一次 64-bit 种子跑可逆 `xorshift64*`，观测 1 个 ULID 或 2 个 UUIDv7 即可反推全部历史/未来 ID。 |
| **KIT-02** | ✅ 已修复 (Wave 0) | `kit-resilience` & `runtime` | [`runtime.mbt:528-590`](../packages/ciallo/runtime/runtime.mbt#L528-L590)<br>[`idempotency.mbt:108,159`](../packages/kit-resilience/idempotency.mbt#L159-L200) | **内存限流/幂等无界 OOM + 分布式幂等并发双花**：① `MemoryKv` 无容量上限且每 256 次写全表扫描，百万随机 Key 攻击直接 OOM 锁死；② `IdempotencyBundle.in_flight` 仅单机内存互斥，未向 Redis 写 `IN_FLIGHT` 原子锁，多实例并发同 Key 直接穿透导致重复扣款。 |
| **KIT-03** | ✅ 已修复 (Wave 0) | `kit-queue` | [`redis_queue.mbt:128,285`](../packages/kit-queue/redis_queue.mbt#L128-L139)<br>[`outbox.mbt:145-190`](../packages/kit-queue/outbox.mbt#L145-L190) | **毒丸任务无限 Crash-Loop 永不进 DLQ**：`RedisJobQueue::poll` 仅在本地内存 `attempts + 1`，Redis `:processing` 仍存 `attempts=0`，Worker 崩溃后被 Reaper 以 `attempts=0` 无限重推杀死全部节点；`OutboxQueue` 无 `attempts`/退避/死信列，首条失败即 100% DB 死循环阻塞整表。 |
| **KIT-04** | ✅ 已修复 (Wave 0) | `kit-static` | [`static.mbt:135-169`](../packages/kit-static/static.mbt#L135-L169) | **SPA `fallback_file` 挂载于 Stage 1 吞噬全站所有 GET API**：在路由匹配之前运行，开启 `fallback_file="/index.html"` 后，`GET /api/users` 查无静态文件即直接返回 `200 index.html`；且先于 `prefix` 判断执行全局路径校验误杀其他路由。 |
| **SSR-01** | ✅ 已修复 (Wave 0) | `ssr` | [`loopback.mbt:97-105`](../packages/ssr/loopback.mbt#L97-L105) | **SSR 进程内调用丢弃 `Set-Cookie` 导致刷新令牌永久掉线**：`loopback_fetch` 调用 `/api/auth/me` 完成单次有效 Refresh Token 轮换后，未将 `sub_resp.cookies` 回写外层浏览器 HTML 响应，用户下次刷新直接会话失效。 |
| **SSR-02** | ✅ 已修复 (Wave 0) | `ssr-qjs` | [`worker.mbt:576-598`](../packages/ssr-qjs/worker.mbt#L576-L598)<br>[`ssr_qjs.mbt:737-770`](../packages/ssr-qjs/ssr_qjs.mbt#L737-L770) | **QuickJS CPU 超时中断被 JS `try/catch` 捕获后脏实例回池**：当 JS 渲染边界捕获 `InternalError: interrupted` 返回兜底响应时，`reset_request_state` 第 580 行**无条件覆写 `self.slice_timed_out = false`**，将模块全局变量处于半修改不一致态的脏 `QjsWorker` 放回连接池污染后续请求。 |
| **GEN-01** | ✅ 已修复 (Wave 1) | `gen` (`cmd/ciallo-gen`) | [`main.mbt:70-258,859-908`](../packages/gen/cmd/ciallo-gen/main.mbt#L170-L215) | **`ciallo-gen migrate` 五大执行子命令完全不连真实数据库**：`status\|apply\|down\|verify\|seed` 硬编码使用内存桩 `MemoryMockDriver` 读写本地 `.ciallo-migrate-state.json`，**丢弃全部 `CREATE/ALTER/INSERT` SQL 却打印迁移成功**！ |
| **GEN-02** | ✅ 已修复 (Wave 0) | `gen` (`schema_gen`) | [`schema_gen.mbt:1021-1072`](../packages/gen/schema_gen.mbt#L1021-L1072) | **递归 `#ciallo.schema` 100% 栈溢出崩溃**：生成的 `contains_dynamic_or_sensitive` 对 `Array[Node]`、`Nullable[Node]` 或互递归 `A <-> B` 无任何断环守卫，注册或调用 `*_typed` 路由必触发无限递归 Stack Overflow。 |
| **GEN-03** | ✅ 已修复 (Wave 0) | `gen` (`schema_gen`) | [`schema_gen.mbt:439-488,750-849`](../packages/gen/schema_gen.mbt#L750-L849) | **自定义枚举标签/重命名导致服务端与客户端 100% 协议撕裂**：`schema_gen` 只生成 `Schema` 不生成 `ToJson`/`FromJson`；使用 `#ciallo.serde(tag="type")` 或 `#ciallo.rename` 时，Stage 3 按 `"type"` 校验通过，Stage 5 `#derive(FromJson)` 仍找 `"$tag"` 必报 `422`。 |
| **GEN-04** | ✅ 已修复 (Wave 0) | `gen` (`orm_gen`) | [`orm_gen.mbt:926-933,1119-1208`](../packages/gen/orm_gen.mbt#L926-L933) | **复合主键 CRUD 退化为单列过滤破坏全表数据**：`find_pk_field` 仅取第 1 个 `#orm.pk` 字段，导致 `update_*_by_id` / `delete_*_by_id` 生成 `WHERE tenant_id = $1` 批量覆写或误删整租户数据。 |
| **GOV-01** | ✅ 已修复 (Wave 0) | `.moonset` & CI | [`.moonset/release-state.json`](../.moonset/release-state.json)<br>[`moonset-release.yml:34-58`](../.github/workflows/moonset-release.yml#L34-L58) | **发版状态机失步风险**：`master` 同时存在停留在 25 包旧指纹的 `release-state.json` 与 4 个新增 30 包的未消费 `.changeset/*.md`，而发布工作流检测到 `release-state.json` 存在即直接走 `publish` 分支。 |

---

## 1. 架构设计缺陷与演进瓶颈（Architecture Design）

### 1.1 9 阶段扁平管线与注册时刻词法快照的表达力局限

- **涉及源码**：[`packages/ciallo/core/app.mbt:380-472, 573-650, 829-940`](../packages/ciallo/core/app.mbt#L380-L472)、[`packages/ciallo/core/pipeline.mbt:256-260, 338-341, 490-555`](../packages/ciallo/core/pipeline.mbt#L256-L260)
- **深层设计问题**：
  1. **缺失洋葱包裹原语（`AroundHook` / `next`）**：9 阶段管线将中间件彻底拆平为独立的 `EarlyHook`（前置短路）、`ContextHook`、`ResponseHook` 与 `ErrorMapper` 列表。这种纯线性拆分使框架**无法表达需要包裹下游执行生命周期的横切关注点**——例如：请求级自动事务（进入 `Handle` 前 `BEGIN`、正常返回 `COMMIT`、异常回滚 `ROLLBACK`）、单路由超时预算包裹 `with_timeout(ms, () => next(ctx))`、并发信号量守卫 `sem.acquire() + defer sem.release()`、或性能剖析 Span 栈。当前的 `Context::on_cleanup` 为同步闭包 `() -> Unit`，无法执行异步数据库 `commit`/`rollback`。
  2. **“注册时刻快照”导致 `Scope::Global` 存在严重顺序陷阱**：`App::route`（[`app.mbt:925-933`](../packages/ciallo/core/app.mbt#L925-L933)）在注册路由的瞬间即将当前 `App` 累积的钩子列表浅拷贝进 `RouteEntry`（ADR-017 `GAP-01` 文档本身亦不得不警告用户“严禁在 `build_api_routes()` 之后挂载 `CompressBundle`”）。更隐蔽的分裂在于：若用户先注册 `app.get("/users", h)`，后注册 `app.on_error(scope=Global, mapper)`、`app.on_map_response(scope=Global, cors)` 或 `app.on_trace(scope=Global, tracer)`，**已注册路由完全不会执行这些 `Global` 钩子，但 `404`/`405` 请求却会走 `self.frozen_error_mappers` / `self.frozen_map_hooks`**，造成命中路由与未命中路由行为割裂。
  3. **`App::on_request` 击穿 `guard_group` 与子插件边界**：`on_request` 无作用域隔离，`use_plugin`（[`app.mbt:678-680`](../packages/ciallo/core/app.mbt#L678-L680)）将子插件的 `request_hooks` 无条件提升至根应用全局列表。在 `app.guard_group(prefix="/admin", sub => sub.on_request(...))` 内挂载的 Stage 1 钩子会静默拦截 `/public` 等全站所有请求。
  4. **`App::fallback` 全局唯一且缺少子应用前缀剥离挂载 `App::mount`**：全应用仅允许单一 `fallback_entry`（[`app.mbt:618-650`](../packages/ciallo/core/app.mbt#L618-L650)），无法原生按路径前缀分治（如 `/admin/*` 走后台 SPA、`/docs/*` 走文档回退、`/api/*` 走 RFC 9457 404）；同时缺少将 `/v2/*` 剥离前缀后整体委托给独立子 `App`（或独立 `Handler`）的 `App::mount("/v2", sub_app)` 组合原语。
- **架构改进建议**：
  - **延迟合并根级 `Global` 钩子**：在 `App::freeze()` 编译 `CompiledRoutePlan` 时，统一将根 `App` 上标记为 `Scope::Global` 的钩子合并至所有 `RouteEntry`（消除全局中间件与路由注册的先后顺序心智负担），同时保留 `Local`/`Scoped` 的词法声明语义；
  - **按需引入零开销 `AroundHook`**：增加可选阶段或路由级 `wrap(async (Context, Next) -> Response)`，仅在路由挂载了 `wrap` 时设置 `STAGE_AROUND` 位掩码构造调用链，无 `wrap` 路由维持 0 额外闭包分配；
  - 在 `guard_group` 内禁止调用全局 `on_request`（或自动编译为带前缀守卫的 Stage 1 钩子），并增补 `App::mount(prefix, child_app)`。

---

### 1.2 `ContextKey` 全局可变共享槽与 `Env`/`Context` 穿透断层

- **涉及源码**：[`packages/ciallo/runtime/runtime.mbt:15-21, 68-109, 228-232`](../packages/ciallo/runtime/runtime.mbt#L15-L21)、[`packages/ciallo/core/context.mbt:421-441, 475-498`](../packages/ciallo/core/context.mbt#L421-L441)
- **深层设计问题**：
  1. **全局单槽类型擦除的多线程竞争隐患与闭包分配**：为在不依赖 `unsafe` 的前提下实现异构 `ContextStore`，`ContextKey[T]` 内置了全局共享可变引用 `priv slot : Ref[T?]`。每次 `ContextStore::set`（[`runtime.mbt:85-95`](../packages/ciallo/runtime/runtime.mbt#L85-L95)）都必须堆分配一个闭包 `() => key.slot.val = Some(value)`；每次 `get`（[`runtime.mbt:98-109`](../packages/ciallo/runtime/runtime.mbt#L98-L109)）通过调用闭包向全局 `key.slot` 写入再读出清零。一旦未来 MoonBit Native 支持多线程工作窃取调度器并跨线程共享只读 `App.providers` 或 `Env`，两个线程同时读取同一全局 `ContextKey`（如 `db_key`、`remote_addr_key`）将在 `key.slot.val` 上发生**直接数据竞争（跨请求串值或误读 `None`）**。
  2. **`Env::with_binding` 按连接全量克隆 `Map`**：[`runtime.mbt:228-232`](../packages/ciallo/runtime/runtime.mbt#L228-L232) 每次在适配器注入 `remote_addr_key` 或 `ws_upgrade_slot_key` 时均调用 `self.bindings.clone()` 复制整张哈希表。
  3. **硬编码特权键破坏正交性**：[`context.mbt:428-438`](../packages/ciallo/core/context.mbt#L428-L438) 在 `Context::get` 中硬编码了 `if key.same_key(@runtime.remote_addr_key) { self.env.get_binding(key) } else { None }`，而 `Context::get_state` 仅查 `app_providers` 不查 `env.bindings`！导致宿主在 `EnvBuilder::bind` 中注入的任何自定义平台句柄（如 Cloudflare Durable Object Stub、客户端 TLS 证书信息等）完全无法通过统一的 `ctx.get` / `ctx.state` 读取。
- **架构改进建议**：
  - 利用 MoonBit 开放错误类型 `Error`（`priv suberror AnyBox[T] { Box(T) }` 或局部受体槽）替代全局可变 `key.slot : Ref[T?]`：存储直接保存 `Error` 载荷枚举值，读取时通过模式匹配还原 `T`，**同时实现零闭包分配与 100% 多线程无锁并发安全**；
  - 将 `Env` 连接级覆盖改为轻量不可变链表叠加层（`Overlay(id, val, parent)`），避免每请求克隆基础 `Env` Map；
  - 打通 `Context::get_state` 的三级回退链：`locals -> app_providers -> env.bindings`，移除 `remote_addr_key` 硬编码特判。

---

### 1.3 单线程协作式运行时下的同步 CPU / 磁盘 I/O 阻塞失守

`moonbitlang/core/async`（Native/JS/Wasm）是**单线程事件循环协作式协程模型**：同一进程内一旦有任何同步函数耗时超过数毫秒，整个进程的所有并发 HTTP 请求、Keep-Alive 读取、WebSocket 收发、SSE 心跳与 `/healthz` 存活探针将全部冻结。审计发现多达 **6 处核心组件违反了这一运行时铁律**：

| 阻塞源模块 | 精确源码位置 | 阻塞机制与线上后果 |
| :--- | :--- | :--- |
| **`kit-security` (`Argon2id` / `PBKDF2`)** | [`password.mbt:330-469, 594-626`](../packages/kit-security/password.mbt#L330-L469) | 纯 MoonBit 同步执行内存硬哈希（合规 64 MiB Argon2id 单次耗时百毫秒级，`PBKDF2` 验签甚至无迭代上限校验），并发几次登录即可造成全站 CPU DoS。 |
| **`driver-sqlite` (Native & JS)** | [`native_conn.mbt:538,620`](../packages/driver-sqlite/native_conn.mbt#L538)<br>[`js_conn.mbt:20`](../packages/driver-sqlite/js_conn.mbt#L20) | Native 慢 SQL 全表扫描与 WAL Checkpoint `fsync` 在主线程同步调 C `sqlite3_step`；JS 端直接设 `PRAGMA busy_timeout = 5000`，遇写锁在 C++ 层同步死睡 5 秒冻结整个 Node/Bun！ |
| **`kit-static` (`FsAssetSource`)** | [`fs_native.mbt:49-113`](../packages/kit-static/fs_native.mbt#L49-L113)<br>[`fs_js.mbt:19-40`](../packages/kit-static/fs_js.mbt#L19-L40) | JS 端调同步 `fs.readFileSync` + Base64 + JSON 往返；双端每次请求把最多 $3\times 64\text{ MiB}$ 文件读入内存并同步重算全量 SHA-256。 |
| **`kit-log` (`StderrSink`)** | [`stderr_stub.c:5-11`](../packages/kit-log/stderr_stub.c#L5-L11) | 每行日志同步 `fwrite` + `fflush(stderr)`，容器日志管道背压满时直接挂起整个工作进程。 |
| **`kit-otel` (`OtlpBatchExporter`)** | [`exporter.mbt:99-131, 187-212`](../packages/kit-otel/exporter.mbt#L99-L131) | 每满 32 条 Span 直接在**当前业务请求协程内**同步执行无超时的 HTTP `flush()`，Collector 慢时后续请求集体卡死在 `flush_cond.wait()`。 |
| **`data-core` (`Pool::replenish_one`)** | [`pool.mbt:269-302, 474`](../packages/data-core/pool/pool.mbt#L269-L302) | 在业务请求 `with_conn` 的 `defer` 归还路径中调用 `with_task_group`（会阻塞等待子协程退出！），迫使当前 HTTP 请求硬等最多 1000ms 完成后台 TCP/TLS/SCRAM 补建连接后才能返回。 |

---

### 1.4 Workspace 模块依赖倒置与 `moonset` 联动组爆炸半径

- **涉及源码**：[`.changeset/config.json:7-43`](../.changeset/config.json#L7-L43)、`packages/{gen,testing,kit-id,kit-queue}/moon.mod`
- **拓扑治理缺陷**：
  1. **Group 1（Web 核 `0.3.0`）与 Group 2（数据套件 `0.2.0`）形成双向夹心耦合**：Group 2 的 `ciallo-orm` 依赖 Group 1 的 `ciallo`；但 Group 1 中的 `ciallo-gen` 和 `ciallo-testing` 又反向依赖 Group 2 的 `ciallo-orm` / `ciallo-migrate` / `ciallo-data`！
  2. **轻量基础微包被重型 SQL/Redis 依赖反向污染**：
     - `unmbt/ciallo-id`（[`packages/kit-id/moon.mod:20-24`](../packages/kit-id/moon.mod#L20-L24)）：一个基础 UUIDv7/ULID/Snowflake 包，因为内联了 `FromParam` 与 `ToSqlValue`/`FromSqlValue` 实现，强迫所有纯 CLI/算法/前端用户连带拉取整套 `ciallo` Web 框架 + `ciallo-data` + `ciallo-orm`！
     - `unmbt/ciallo-testing`（[`packages/testing/moon.mod:20-21`](../packages/testing/moon.mod#L20-L21)）：仅为 11 行的 `orm_rollback.mbt` 强绑 `ciallo-data` + `ciallo-orm`。
     - `unmbt/ciallo-queue`（[`packages/kit-queue/moon.mod:29-36`](../packages/kit-queue/moon.mod#L29-L36)）：即使仅使用内存队列或 Cloudflare Queues，也无条件强拉 `ciallo-orm` + `ciallo-redis`。
  3. **Group 3 联动组爆炸半径失控**：将 11 个 `kit-*`、`ciallo-mcp`、`ciallo-wasi` 及 3 个 `ssr-*` 共 **16 个职责正交的公开模块**绑在同一 `linked` 组，修改一行 `ssr-qjs` C 桩就会触发 16 个包集体空发新版本。
- **架构改进建议**：
  - 将 `orm_rollback` 迁入独立子模块或 `ciallo-orm/testing`；将 `kit-queue` 拆分为核心抽象与 `queue-redis` / `queue-outbox`（或子包按需导入）；为 `kit-id` 评估拆分纯核 `ciallo-id`（零依赖四目标）与全栈桥接，解除跨组夹心并将 Group 3 拆分为 `kit`、`mcp`、`wasi`、`ssr` 独立演进组。

---

### 1.5 四后端（Native / JS / WASI / Wasm-GC）跨平台抽象裂缝

1. **`adapter-wasi` 停留在宿主模拟层而非真实 WASI Preview 2 组件**：[`packages/adapter-wasi/wasi_abi_wasm.mbt`](../packages/adapter-wasi/wasi_abi_wasm.mbt) 无任何 `extern "wasm"` Canonical ABI 绑定与 `cabi_realloc`；且核心默认 `@runtime.SystemClock` 在 `wasm` 目标下导入 `moonbitlang/async::time/get_ms_since_epoch`（`moonrun` 专有宿主接口），在标准 Wasmtime / Spin 组件运行时中根本无法完成实例化。
2. **SSR 双端 WinterTC 内调接口不一致**：[`packages/ssr/js_engine.mbt:68-93`](../packages/ssr/js_engine.mbt#L68-L93)（`--target js`）仅将内调注入 `env.fetch` / `env.CIALLO_LOOPBACK.fetch` 而不拦截 `globalThis.fetch`；而 [`packages/ssr-qjs/ssr_qjs.mbt:1475`](../packages/ssr-qjs/ssr_qjs.mbt#L1475)（`--target native`）拦截了 `globalThis.fetch` 却传入空 `env = {}` 且 `ctx.waitUntil` 为空操作，导致同一份前端 SSR 入口代码需要写两套兼容分支。
3. **传输原语契约能力不足**：`ByteStream` 缺可选 `content_length : Int64?` 提示（已知长度文件流被迫走 chunked）；`WsPeer` 缺 `Sec-WebSocket-Protocol` 协商与背压水位查询；`HttpClient::send` 缺请求级超时与 `follow_redirects : Bool` 控制（直接导致 `DevProxyEngine` 错误吞掉上游 `302` 重定向且 Native 下缓冲整页 HTML）。

---

## 2. 性能缺陷与热路径开销（Performance Bottlenecks）

### 2.1 `webstd` 密码学、URL、Headers 与流式解码器分配风暴

1. **[P1] `poly1305_mac` 使用任意精度 `BigInt` 导致 30 万次/MB 堆分配与时序侧信道**
   - **定位**：[`packages/webstd/crypto/aead.mbt:2-69, 89-98`](../packages/webstd/crypto/aead.mbt#L2-L69)
   - **剖析**：每处理 16 字节块均在循环内分配 `FixedArray[Byte]` → `Bytes` → 反转 `FixedArray[Byte]` → `Bytes` → `BigInt`，并执行非常量时间的 `(acc + n) * r % p` 大数乘除（1 MiB 数据产生 >32 万次堆对象分配，直接拖垮 `SessionBundle` 与 PASETO v4 吞吐，且暴露密钥 `r` 的时序特征）；同时 `build_aead_mac_data` 将 `aad` 与完整 `ciphertext` 重新拼接拷贝，令峰值内存翻倍。
   - **优化方案**：改用恒定时间 `UInt64` 5×26-bit limb 流式状态机 `Poly1305State`（`update(BytesView)` + `finalize()`），实现**零堆分配、零密文二次拷贝与恒定时间安全**。
2. **[P1] `Url` 百分号解码缺失纯 ASCII 零分配快路径 + `query_first` 全量解析浪费**
   - **定位**：[`packages/webstd/url/url.mbt:68-114, 376-425, 535-540`](../packages/webstd/url/url.mbt#L68-L114)、[`url_pattern.mbt:36-153`](../packages/webstd/url/url_pattern.mbt#L36-L153)
   - **剖析**：`percent_decode_impl` 即使面对纯数字/英文参数（如 `"12345"`，不含 `'%'`、`'+'`、`'\0'`），也无条件执行 `@utf8.encode` → `@buffer.Buffer` → `to_bytes` → `@utf8.decode` 四次堆分配；`Url::query_first("page")` 调用 `query_params()` 解码全部参数建 `Map` 后只取 1 个键即丢弃；`UrlPattern` 未在构造期预编译分段 Token，每次匹配重复 `split` 分配。
   - **优化方案**：入口先单趟扫描 `StringView`，无转义需求直接 `input.to_owned()` 返回；`query_first` 直接在 `raw_query` 上游标定位目标键后单次解码；`UrlPattern::UrlPattern` 构造期预编译段数组。
3. **[P2] `Headers` 线性全表扫描、`Response` 双重克隆与 `SseDecoder`/`NdjsonDecoder` 逐字节拷贝**
   - **定位**：[`packages/webstd/http/headers.mbt:90-104, 153-181`](../packages/webstd/http/headers.mbt#L153-L181)、[`response.mbt:32-87`](../packages/webstd/http/response.mbt#L32-L87)、[`sse.mbt:224-268, 363-386`](../packages/webstd/http/sse.mbt#L224-L268)
   - **剖析**：`Headers::get` 每次必扫完整个数组（可加 64-bit 小写首尾字符 Bloom 位图快速短路未携带的 `cookie`/`traceparent`）；`Response::json`/`text` 默认参数先建空 `Headers` 再 `headers.clone()` 双重分配；`SseDecoder::feed` / `NdjsonDecoder::feed` 在 `pending` 为空时未直接在 `chunk : BytesView` 上按 `\n` 切片，而是逐字节 `push` 进 `Array[Byte]` 再写入 `Buffer` 三重拷贝。

---

### 2.2 `ciallo` 路由、Schema 校验、Track 2 脱敏与 `FieldMask` 热路径开销

1. **[P1] `params_schema`/`query_schema` 及动态 `ctx.json_as()` 每请求重编译正则 NFA 与 `SchemaNode`**
   - **定位**：[`packages/ciallo/core/app.mbt:147-207`](../packages/ciallo/core/app.mbt#L147-L207)、[`pipeline.mbt:434-455`](../packages/ciallo/core/pipeline.mbt#L434-L455)、[`context.mbt:367-402`](../packages/ciallo/core/context.mbt#L367-L402)
   - **剖析**：`CompiledRoutePlan` 仅预编译了请求体 `body_validator` 和响应 `response_compiled`，**漏掉了 `params_schema` 和 `query_schema`**！每次请求命中带路径/查询契约的路由（或非 `*_typed` 路由调用 `ctx.json_as()`/`ctx.query_as()`），都会走解释型 `@schema.validate_json`，遇到 `pattern` 时**每请求现场重新构建 Thompson NFA 状态机**！
   - **优化方案**：在 `CompiledRoutePlan` 中预编译 `params_compiled` 与 `query_compiled`，并为 `ctx.json_as()`/`query_as()` 增加基于 `schema_id` 的惰性 `CompiledSchema` 缓存。
2. **[P2] Track 2 `CompiledSchema::normalize` 无写时拷贝（CoW）快路径 + `FieldMask` 字符串分配风暴 + `Router` 冗余分配**
   - **定位**：[`packages/ciallo/schema/compiled_schema.mbt:635-666`](../packages/ciallo/schema/compiled_schema.mbt#L635-L666)、[`field_mask.mbt:151-158, 269-283`](../packages/ciallo/schema/field_mask.mbt#L151-L158)、[`format_pattern.mbt:1205-1278`](../packages/ciallo/schema/format_pattern.mbt#L1205-L1278)、[`router.mbt:496-510`](../packages/ciallo/router/router.mbt#L496-L510)
   - **剖析**：
     - `normalize` 即使面对完全合规、无多余敏感键的 `Json` 树，也会递归新建每一层 `Map` 与 `Array`；若子节点均未变更且 `map.length() == matched_known_count`，可直接零分配返回原节点；
     - `FieldMask::contains` / `sub_mask` 接收 `StringView` 后每次调 `.to_owned()` 查 `Map[String, ...]`，投影一页 100 条 10 字段数据白白产生 1,000+ 次短命 `String` 分配；
     - `CompiledPattern::matches` 每次将整串复制到 `Array[Char]`，且 `^` 锚定首字符失配后仍空转跑完剩余字符；
     - `Router::match_route` 对纯静态路由也每次分配 `Ref`，对带参路由分配两个临时 `Array`；`pipeline.mbt:684` 对 `HEAD` 文本响应调用 `@utf8.encode(s).length()` 整串编码后再丢弃（应改为零分配 UTF-8 字节长度计算）。

---

### 2.3 数据层性能杀手：语句缓存 0% 命中、事务绕过池与连接池阻塞

1. **[P1] `SQLCommenter` 动态 `traceparent` 100% 击穿 PG 与 SQLite 预编译语句缓存**
   - **定位**：[`packages/orm/query/query.mbt:134-149`](../packages/orm/query/query.mbt#L134-L149)、[`packages/driver-pg/driver.mbt:281-315`](../packages/driver-pg/driver.mbt#L281-L315)、[`packages/driver-sqlite/native_conn.mbt:472`](../packages/driver-sqlite/native_conn.mbt#L472)
   - **剖析**：当启用 `TelemetryConfig(sql_commenter=true)` 时，`decorate_sql` 在传给驱动前将每请求唯一的 `/* traceparent='00-...' */` 拼入 SQL 尾部。`PgConnection` 的 `StmtLruCache` 与 `SqliteStmtCache` 均以完整 `sql` 字符串做 Key——导致**缓存命中率瞬间跌至 0%**，每次请求都打满 LRU 触发 `Close('S') + Parse + Describe` 往返重编译！
   - **优化方案**：将 `SqlDriver` 执行签名升级为传递 `raw_sql`（用于预编译缓存 Key 与 Extended Query `Parse`）+ 可选注释元数据（仅在 Simple Query 或数据库日志侧生效，或在 `SQLCommenter` 中对预编译路径仅附加静态 `route` + `loc`）。
2. **[P0/P1] `PgDriver::begin_tx` 100% 绕过连接池 + `Pool` LIFO 栈底僵死与归还阻塞**
   - **定位**：[`packages/driver-pg/driver.mbt:761-775`](../packages/driver-pg/driver.mbt#L761-L775)、[`packages/data-core/pool/pool.mbt:180, 269-302, 322, 474`](../packages/data-core/pool/pool.mbt#L269-L302)
   - **剖析**：
     - `PgDriver::begin_tx` 从不借用 `self.pool`，每笔事务新建 TCP + TLS 1.3 + 4096 轮 SCRAM-SHA-256 物理连接（增加 50–300ms 延迟且丢失全部预编译缓存），提交后立即关闭；
     - `Pool` 采用纯 LIFO 栈且无后台清扫协程，峰值回落后栈底空闲连接永不被弹出检查 `idle_timeout_ms`；反之低谷期全部过期后，首个业务请求在 `acquire` 循环内串行执行 N 次网络关连导致自身超时；
     - `Pool::release` 调 `replenish_one` 内部 `with_task_group` 同步阻塞当前业务请求等待后台建连；
     - `Db::find_page`（[`packages/orm/query/query.mbt:882-912`](../packages/orm/query/query.mbt#L882-L912)）分两次独立借还池连接跑 `COUNT(*)` 与分页 `SELECT`（无一致读快照且双倍池开销）。

---

### 2.4 企业微包、MCP 与 QuickJS SSR 引擎吞吐及内存瓶颈

1. **`kit-compress` 流式编码器每 Chunk 分配 128 KiB**：[`packages/kit-compress/codec/deflate.mbt:219`](../packages/kit-compress/codec/deflate.mbt#L219) 的 `write_deflate_fixed_block` 在每次 `push` 数据块时都执行 `FixedArray::make(32768, -1)`（128 KiB），1,000 条小消息的 NDJSON 流会白白分配 **128 MiB** 堆数组且跨块丢失 LZ77 滑动字典。应将哈希表与 32 KiB 窗口复用于 `GzipStreamEncoder` 实例内。
2. **`ssr-qjs` 零 GC 调度与跨请求引用环累积**：[`packages/ssr-qjs/ssr_qjs.mbt:24-33, 169-175`](../packages/ssr-qjs/ssr_qjs.mbt#L169-L175) 全包从未调用 `worker.rt.run_gc()`，也未设置 `max_requests_per_worker`；而 [`bootstrap.mbt:386-393`](../packages/ssr-qjs/bootstrap.mbt#L386-L393) 中 React 19 高频创建的 `MessageChannel`（`port1._peer <-> port2._peer`）与 [`bootstrap.mbt:945-964`](../packages/ssr-qjs/bootstrap.mbt#L945-L964) 向长生命周期信号追加监听器的 `AbortSignal.any` 会持续堆积环状垃圾与旧请求闭包，直至撞上 64 MiB 内存上限触发 OOM 销毁重建抖动。
3. **`ciallo-qjs-pack` 静态资产 3 倍常驻内存与 `.map` 打包膨胀**：[`packages/ssr-qjs/pack/pack.mbt:413-459`](../packages/ssr-qjs/pack/pack.mbt#L413-L459) 在 `--assets-only` 下生成 `.rodata` 字面量 + `FixedArray` + `Bytes` 三份副本，且 [`fs_pack.mbt:32-43`](../packages/ssr-qjs/pack/fs_pack.mbt#L32-L43) 未过滤 `*.js.map`/`*.css.map`，将数十 MB 源码映射打入生产二进制并公开下载。
4. **`mcp` JSON-RPC 批处理与校验路径热点**：[`packages/mcp/http/http_mount.mbt:235-275, 1380`](../packages/mcp/http/http_mount.mbt#L235-L275) 先全量遍历校验整个 Batch 数组后才检查 `items.length() > 100`；[`validation_2026.mbt:1173, 1199`](../packages/mcp/protocol/validation_2026.mbt#L1173-L1199) 即使校验成功也为每个嵌套属性/元素拼接路径字符串；[`stdio/framing.mbt:58, 99`](../packages/mcp/stdio/framing.mbt#L58-L100) 逐字节 `push` 读行并在写出时用 `msg.stringify() + "\n"` 复制整串。
5. **`kit-log` 与 `kit-actuator` 每请求重复分配**：[`packages/kit-log/plugin.mbt:43`](../packages/kit-log/plugin.mbt#L43) 每请求无条件克隆 `base_fields` 与敏感键表；[`packages/kit-actuator/metrics.mbt:169-189`](../packages/kit-actuator/metrics.mbt#L169-L189) 每请求用两个 `StringBuilder` 重复拼接 Prometheus 标签串。

---

## 3. 功能缺陷、并发/安全漏洞与协议合规差距（Functional & Security Defects）

### 3.1 `webstd` 与 `ciallo` 核心层缺陷

1. **[P0] `strict_trailing_slash_redirect` 协议相对 URL 开放重定向（[`packages/ciallo/core/pipeline.mbt:301-312`](../packages/ciallo/core/pipeline.mbt#L301-L312)）**
   - **根因**：`Url::parse` 将请求路径 `//evil.com/phish/` 原样存入 `req.url.path`；`strip_trailing_slashes` 仅删除尾部 `'/'`，直接产出 `308 Location: //evil.com/phish`（浏览器按 RFC 3986 §4.2 跳转至外部域名 `evil.com`，`POST` 请求还会携带请求体跳转）。
   - **修复**：重定向目标构造前将前导连续 `'/'` 折叠为单个 `'/'`（如 `"/" + clean_path.trim_start(chars="/").to_owned()`）。

2. **[P0] Track 2 出参脱敏在无判别器 `Union` 分支静默逃逸泄露敏感字段（[`packages/ciallo/schema/compiled_schema.mbt:680-688`](../packages/ciallo/schema/compiled_schema.mbt#L680-L688)、[`validate.mbt:834-840`](../packages/ciallo/schema/validate.mbt#L834-L840)、[`field_mask.mbt:307-314`](../packages/ciallo/schema/field_mask.mbt#L307-L314)）**
   - **根因**：`normalize_compiled_rec` 在遍历 `Union` 分支时调用严格校验 `validate_compiled_rec(value, variant, ...)`。由于 `SchemaNode::object` 默认 `additional_properties = false`，当待脱敏对象恰恰包含多余数据库字段（如 `password_hash`、`secret`）时，所有分支均因 `unexpected additional property` 判定失败，最终落入第 687 行原封不动返回未裁剪的 `value`！
   - **修复**：新增忽略未知额外字段的结构形状匹配器 `matches_shape_for_normalization(value, variant)` 选择分支后再执行 `normalize_compiled_rec`；若全部不匹配，兜底清空未知 `Object` 属性而非透传原文。

3. **[P0] `NdjsonDecoder` 连续 `\r` 字节绕过行长度上限触发 OOM（[`packages/webstd/http/sse.mbt:376-385`](../packages/webstd/http/sse.mbt#L376-L385)）与 `SseDecoder::finish` 违背 WHATWG 规范（[`sse.mbt:307-326`](../packages/webstd/http/sse.mbt#L307-L326)）**
   - **根因**：① `NdjsonDecoder::process_byte` 在 `b == b'\r'` 分支无任何长度检查直接 `self.pending.push(b)`，发送纯 `\r` 流即可耗尽内存；② `SseDecoder::finish` 在流异常中断（未收到 `\n\n` 空行）时强行派发半截残缺事件且吞掉 `PayloadTooLarge` 错误，违反 WHATWG HTML §9.2.6（EOF 未闭合事件必须丢弃）。
   - **修复**：`NdjsonDecoder` 仅容忍单字节末尾 `\r`（`self.pending.length() <= self.max_line_bytes` 且前字节非 `\r`），超出立抛 `PayloadTooLarge`；`SseDecoder::finish` 清空缓冲但不调用 `dispatch`。

4. **[P0] 通配符路由 `*filepath` 跨段解码 `%2F` 及空后缀匹配失败（[`packages/ciallo/router/router.mbt:424-426, 463-506`](../packages/ciallo/router/router.mbt#L463-L506)）**
   - **根因**：① 单段 `:param` 先切段再解码可防 `%2F` 穿越，但多段 `*wild` 将 `[pos, end)` 整片交给 `@url.percent_decode`，使 `safe%2F..%2Fsecret` 被解码为 `safe/../secret`；② 注册 `GET /*path` 或 `GET /files/*path` 后，访问 `/` 或 `/files` 因 `start_pos > end` 提前返回 `None` 而不命中 `wildcard_child`。
   - **修复**：对 `wildcard` 参数按 `'/'` 切分逐段解码（拒绝单段内含 `%2F` 解码出的 `'/'` 或保留段边界）；在 `pos > end` 且当前节点无直接处理器时回退检查 `node.wildcard_child`（绑定 `""`）。

5. **[P1] 正则 `pattern` 遇不支持语法静默放行全部非法输入，且 `{N}`（`N > 256`）静默编译为字面量（[`packages/ciallo/schema/format_pattern.mbt:790, 823, 1188-1202`](../packages/ciallo/schema/format_pattern.mbt#L1188-L1202)）**
   - **根因**：① 遇到 `\b`、`\xHH`、`\uHHHH`、`\p{...}`、先行断言或未闭合括号时，`self.supported` 置 `false` 且 `matches` 恒返回 `true`（安全白名单校验彻底失效且启动期零报错）；② 量词上限 `> 256`（如 `^[A-Za-z0-9]{512}$`）时 `parse_brace_quantifier` 回退游标返回 `None`，导致外层把 `"{512}"` 编译为 5 个普通字面字符！
   - **修复**：在 `App::freeze()` 对语法错误或超界量词显式抛 `AppBuildError`（并在 `ciallo-gen` 编译期拦截），同时在 NFA 中补齐 `\xHH`、`\uHHHH`、`\b`/`\B` 及有界计数器状态（消除 256 展开上限）。

6. **[P1] 非 2xx 自定义 JSON 响应被 200 成功 Schema 误裁剪为空对象 `{}`（[`packages/ciallo/core/pipeline.mbt:601-635`](../packages/ciallo/core/pipeline.mbt#L601-L635)）**
   - **根因**：Stage 7 仅检查 `failed_err is None` 而未检查 `response.status`。当守卫或 Handler 直接返回 `Response::json(err_body, status=403)`（未走 `raise HttpError`）时，管线拿 200 的 `response_schema` 裁剪该 403 响应，删光所有错误字段只剩 `{}`。
   - **修复**：仅在 `response.status >= 200 && response.status < 300`（或等于 `entry.options.status`）时执行成功态 `response_schema` 脱敏与 `FieldMask` 裁剪。

7. **[P1] `App::ws` 生命周期提前清理、假 `101`、`HEAD` 误升级与 OpenAPI 污染（[`packages/ciallo/core/app.mbt:992-1021, 1382`](../packages/ciallo/core/app.mbt#L992-L1021)、[`pipeline.mbt:239`](../packages/ciallo/core/pipeline.mbt#L239)）**
   - **根因**：① `App::fetch` 返回 `101` 瞬间即触发 `defer ctx.run_cleanups()`，早于适配器运行 `WsHandler(ctx, peer)`；② 缺少 `ws_upgrade_slot_key`（如在 `TestClient` 或不支持升级的宿主）时静默返回空 `101` 而非 `501`；③ 未拦截 `HEAD` 回退命中 `GET` WS 路由，且未按逗号切分多值 `Upgrade: websocket, ...`；④ `openapi_document` 将 WS 路由当作普通 `GET 200 application/json` 导出，连带污染 `eden` 与 `ciallo-mcp`。
   - **修复**：`RouteEntry` 增加 `is_websocket : Bool`（默认从普通 HTTP OpenAPI 操作中隔离）；在 `App::ws` 强制校验 `req.meth == Get`、多值 token 匹配 `"websocket"`，缺失 `ws_upgrade_slot_key` 时抛 `501`；将 `ctx.run_cleanups()` 延迟至 `WsHandler` 退出后执行。

8. **[P1] 自环 `SchemaRef` 与深层 `FieldMask` 递归爆栈、`Context` 缓存污染与死配置（[`openapi.mbt:435, 477`](../packages/ciallo/openapi/openapi.mbt#L477-L482)、[`validate.mbt:65, 613`](../packages/ciallo/schema/validate.mbt#L65-L70)、[`field_mask.mbt:36, 112`](../packages/ciallo/schema/field_mask.mbt#L112-L120)、[`context.mbt:50, 367-402`](../packages/ciallo/core/context.mbt#L367-L402)）**
   - **根因**：① 直接自环 `SchemaRef("A", () => Ref("A", ...))` 在 `resolve_node`/`unwrap_schema_ref` 无 `visited` 保护直接爆栈，`FieldMask::parse` 对深层点号路径 `a.b.c...` 无深度上限（默认如 32 层）且未闭合括号静默返回全量字段；② `ctx.cached_coerced_query` 不按 `schema_id` 隔离，前置钩子调 `ctx.query_as() : AuthQuery` 会污染后续 Handler 的 `ctx.query_as() : ListQuery`；③ `ctx.route_status_default` 只写不读，导致 `RouteOptions(status=202)` 对 `ctx.ok()` 完全无效；④ `SchemaMeta.default` 仅进文档不在运行期注入，`Double` 的 `NaN`/`Infinity` 在 Track 1 输出字符串违背 OpenAPI `number`。

9. **[P1] `Url`、`Cookie`、`FormData`、`Headers` 与 `base64url` 标准合规漏洞**
   - **`Url::parse`**（[`packages/webstd/url/url.mbt:268-293, 348-363, 457-472`](../packages/webstd/url/url.mbt#L457-L472)）：相对路径含 `://`（如 `/proxy/https://a.com`）误判 scheme 抛 `InvalidUrl`；允许 `http://evil.com@good.com/` 注入 `hostname()`（SSRF 混淆）；大写域名未归一化小写；IPv6 允许 `[192.0.2.1::]`；`UrlPattern` 将主机名参数 `:tenantId` 破坏为全小写且中间通配符 `/a/*/b` 恒失配。
   - **`Cookie`**（[`packages/webstd/http/cookie.mbt:73-135, 279-298`](../packages/webstd/http/cookie.mbt#L279-L298)）：`parse_cookies` 同名 Cookie 后值覆盖前值（违反 RFC 6265 §5.4 精确路径在前原则，可被父路径 Cookie Shadowing 劫持）；`SameSite=None` 与 `Partitioned` 未强制要求 `Secure=true`；非法 Cookie `to_set_cookie_header` 静默返回 `""`。
   - **`FormData` Multipart**（[`packages/webstd/http/form_data.mbt:167-185, 243, 248, 398-434`](../packages/webstd/http/form_data.mbt#L398-L434)）：后续分界搜索 `--boundary` 而未强制要求前导 `\r\n`（文件内容含 `--boundary` 即静默截断丢弃后续字段）；`extract_boundary` 不支持带引号含分号的 `boundary="a;b"`；`sanitize_boundary_base` 放行 `;` 存在头参数注入且循环内调 `sb.to_string().length()` 呈 $O(N^2)$。
   - **`Headers` & `TransformStream` & `crypto`**：`Headers` 放行 `0x01..0x1F`/`0x7F` 控制字符且未裁剪首尾 OWS；`TransformStream::pipe`（[`transform_stream.mbt:61-77`](../packages/webstd/http/transform_stream.mbt#L61-L77)）转换抛错时漏调上游 `source.cancel` 导致资源泄漏；`base64url_decode`（[`crypto.mbt:488`](../packages/webstd/crypto/crypto.mbt#L488-L548)）未拒绝非零填充位；`parse_traceparent`（[`runtime.mbt:438`](../packages/ciallo/runtime/runtime.mbt#L438)）拒绝高于 `00` 版本的扩展长度。

---

### 3.2 三大运行时适配器与测试套件缺陷（`native` / `js` / `wasi` / `testing`）

1. **`packages/adapter-native` 关键缺陷**
   - **[P0] WebSocket 并发 `send` 崩服、`Ping` 死锁与无上限接收 OOM**（[`websocket.mbt:61-99`](../packages/adapter-native/websocket.mbt#L61-L99)）：
     - `@std_ws.Conn` 不保护跨帧消息生命周期，业务协程与广播协程并发调 `NativeWsConn::send` 直接命中 `abort("cannot start a new message...")` 杀死进程（须在 `NativeWsConn` 加容量为 1 的 `send_sem : @async.Semaphore`）；
     - `@std_ws.Conn::ping` 发出后挂起当前协程等待并发 `recv` 收到 Pong，在单协程循环内调 `send(Ping)` 100% 死锁，且 `payload > 125B` 直接崩溃；
     - `recv` 调用无上限 `msg.read_all()` 可被 2GB 帧打爆内存，且底层服务端未强制拒绝客户端 `masked == 0` 未掩码帧（违反 RFC 6455 §5.1）。
   - **[P0] RUDY 慢速 Body 耗尽连接数、请求头无上限 OOM 与 `TE`+`CL` 走私**（[`server.mbt:32, 545, 574, 865`](../packages/adapter-native/server.mbt#L545-L584)）：
     - `conn.read()` 读请求体分块需增加 `body_read_timeout_ms`（默认 `15_000ms`）；入口需拒绝同时携带 `Transfer-Encoding` 与 `Content-Length` 的请求（RFC 9112 §6.3 返 `400` 并断连），并限制 URL 与请求头总字节数（返 `414`/`431`）；裸读 `ctx.request().body` 流需统一受 `max_body_bytes` 约束并置 `BodyState::StreamConsumed`。
   - **[P0] `trust_proxy` 无条件优先解析 `Forwarded` 绕过 `X-Forwarded-For` 且缺对端 CIDR 校验**（[`server.mbt:239-255, 358-369, 457-486`](../packages/adapter-native/server.mbt#L457-L486)）：
     - 应将代理头解析策略改为显式枚举 `ProxyHeaderStrategy`（默认 `XForwardedOnly`，不混用未剥离的 `Forwarded`），校验直连 `socket_ip` 属于 `trusted_proxy_cidrs`，并用严格 IPv4/IPv6 语法校验替代宽松的 `is_safe_ip_token`。
   - **[P1] `NativeHttpClient` 安全与流生命周期缺陷 + 优雅停机瑕疵**（[`http_client.mbt:383, 597-696, 761`](../packages/adapter-native/http_client.mbt#L597-L696)、[`server.mbt:79, 887, 1047`](../packages/adapter-native/server.mbt#L1047-L1117)）：
     - `NativeHttpClient` 默认允许 `https://` 经 `307`/`308` 降级重定向至明文 `http://` 重发敏感 Body，跨源重定向漏删 `proxy-authorization`，流式响应收到头后 `timeout_ms` 即失效且未用 `Body::stream_with_cleanup` 兜底回收连接，出站池无最大并发连接上限；
     - 停机排空期间 `server.close()` 位于 `conn_group` 退出之后（监听端口在排空期仍完成新 TCP 握手），活跃 WebSocket 占用 `in_flight` 永远拖满 `shutdown_timeout_ms`，`next_conn_id : Int32` 在 21 亿次连接后溢出回绕。

2. **`packages/adapter-js` 关键缺陷**
   - **[P0] 客户端断连不取消协程、`204/304/HEAD` 非空 Body 抛 `TypeError` 500、Node 请求流零背压**（[`fetch_bridge.mbt:172, 376, 444-448`](../packages/adapter-js/fetch_bridge.mbt#L376-L448)、[`server.mbt:370-403`](../packages/adapter-js/server.mbt#L370-L403)）：
     - `Promise::from_async` 必须传入 `abort_signal?=js_req_abort_signal(js_req)`，且 Node `serve()` 需将 `nodeRes.on("close")` 绑定至 `AbortController`；
     - 状态码为 `1xx`/`204`/`205`/`304` 或 `HEAD` 请求时必须强制走 `js_make_empty_response`（传 `null` body）；
     - Node 入站流改用 `stream.Readable.toWeb(nodeReq)`（恢复 TCP 背压），并将 `fetch_bridge.mbt:172` 的 `ReadableStream::from_js` 改为按需惰性读取 + `defer` 关闭，消除 401/429 早退时的协程泄漏。
   - **[P1] 跨 JS 运行时 WebSocket 分裂与 Node 手写帧解析漏洞**（[`server.mbt:104-116, 188-365, 490-517`](../packages/adapter-js/server.mbt#L188-L365)、[`websocket.mbt:38, 131, 281`](../packages/adapter-js/websocket.mbt#L125-L143)）：
     - `to_fetch_handler` 在 Deno 或外部 `Bun.serve` 下对 `App::ws` 静默返回 `200 OK`；`to_fetch_handler_with_ws` 硬调 `WebSocketPair` 在 Node/Bun 必崩；Bun 漏绑 `ws.ping`/`pong`；`JsWsPeer` 满 1024 帧用 `try_put` 静默丢包；
     - Node `attachNodeWsSocket` 每分片 `appendBuf` 触发 $O(N^2)$ 内存拷贝、`TextDecoder` 未开 `{ fatal: true }` 放行坏 UTF-8、未校验 `RSV != 0` 与控制帧 `<= 125B`（存在 16MB Ping/Pong 反射放大），且停机时被活跃 WS 拖满超时。
   - **[P2] Node `trust_proxy` 忽略 `X-Forwarded-Proto/Host`，`FetchHttpClient` 全量缓冲请求流且漏解析 `getSetCookie()`**（[`server.mbt:373`](../packages/adapter-js/server.mbt#L373)、[`http_client.mbt:124, 186-205`](../packages/adapter-js/http_client.mbt#L186-L205)）。

3. **`packages/adapter-wasi` 与 `packages/testing` 关键缺陷**
   - **[P0/P1] `adapter-wasi` 缺真实 Wasm ABI、句柄泄漏与 `4096B` Trap**（[`wasi_abi_wasm.mbt`](../packages/adapter-wasi/wasi_abi_wasm.mbt)、[`handler.mbt:66`](../packages/adapter-wasi/handler.mbt#L66)、[`component_bridge.mbt:63-81, 112, 171, 185, 212`](../packages/adapter-wasi/component_bridge.mbt#L63-L226)）：
     - 补齐 `extern "wasm"` `wasi:http@0.2.0` / `wasi:clocks/wall-clock@0.2.0` 绑定与 `cabi_realloc`；
     - 修复 `component_bridge.mbt` 未 `drop` `incoming_req` / `pollable`、在流式响应写出前过早 `close_input_once()`、向 `blocking-write-and-flush` 传入 `> 4096` 字节导致宿主 Trap，以及 `catch { _ => None }` 静默吞掉流异常的问题。
   - **[P1] `ciallo-testing` 事务回滚无法隔离 `App` 路由、不支持 `App::ws` 且 ESM 下 `require` 崩溃**（[`orm_rollback.mbt:5-11`](../packages/testing/orm_rollback.mbt#L5-L11)、[`test_client.mbt:32-91`](../packages/testing/test_client.mbt#L32-L91)、[`sync_fs_js.mbt:4`](../packages/testing/sync_fs_js.mbt#L4)）：
     - `with_rollback_tx` 仅交出 `DbTx`，而 `App` 路由从 `@orm_query.Db` 连接池另借连接（PG 看不见未提交夹具数据且真实提交污染库，SQLite 直接写锁死锁）——需提供将 `begin_tx` 映射为 `SAVEPOINT` 的单连接代理驱动 `with_rollback_db`；
     - `TestClient` 需注入内存双工 `ws_upgrade_slot_key` 支持 `client.ws(...)`，按 RFC 6265 校验 Cookie `Domain`/`Path`/`Secure`/`Expires`（修复空值误删），并将 `sync_fs_js.mbt` 的同步 `require("node:fs")` 改为异步 `import("node:fs/promises")` 兼容 ESM。

---

### 3.3 全栈数据套件与数据库/缓存驱动缺陷（`data` / `orm` / `migrate` / `pg` / `sqlite` / `d1` / `redis`）

1. **[P0] `ciallo-redis` 单连接多路复用取消引发 Follower 永久死锁与跨请求数据串号（[`packages/redis/client/client.mbt:196-319`](../packages/redis/client/client.mbt#L196-L319)）**
   - **完整故障链**：协程 A 触发 `drive_flush_loop`，在 `L219-220` 执行 `let batch = self.pending.copy(); self.pending.clear()` 并将同批 A/B/C 命令写入 Socket；当协程 A 在 `L241` 等待 `recv_command_reply()` 时因自身 HTTP 超时被粘性取消（`try ... catch` 不捕获取消），`L197` 的 `defer` 仅检查已空的 `self.pending`，**导致 `batch` 内的协程 B、C 永久死锁在 `cond.wait()`**；更致命的是底层 TCP 未关闭，A/B/C 的响应滞留缓冲区，**后续协程 D 发 `GET` 会直接读出协程 A 的私密响应帧**！
   - **修复**：将 Socket 收发泵移入独立于请求生命周期的后台守护协程（取消仅将 `PendingItem` 标为 `abandoned` 由 Reader 读出丢弃以保持 RESP 帧同步）；一旦发生半写或网络异常，立即关闭毒化连接、唤醒 `batch` 与 `pending` 全部等待者并支持下次自动重连（重跑 `HELLO 3` / `AUTH` / `SELECT`）；在 `send_command` 中拦截 `MULTI`/`SUBSCRIBE`/`BLPOP` 等污染共享连接状态的命令；修复 [`upstash_transport.mbt:23-41, 82`](../packages/redis/client/upstash_transport.mbt#L23-L41) 的非 UTF-8 `Bytes` 崩溃、缺失 `Upstash-Encoding: base64` 二进制损坏及实例级 `self.replies` 取消残留串包；为 `RespDecoder` 增加单帧最大字节数与嵌套深度上限。

2. **[P0/P1] `driver-pg` 事务、连接池代理兼容、锁与编解码缺陷**
   - **会话级迁移锁在 `JsPgDriver` 失效死锁**：[`packages/orm/driver/driver.mbt:29-41`](../packages/orm/driver/driver.mbt#L29-L41) 默认用两次独立池查询跑 `pg_advisory_lock` / `unlock`，[`transport_js.mbt`](../packages/driver-pg/transport_js.mbt) 未重写该方法，加锁连接归还 `pg.Pool` 后解锁落在其他连接上静默失败；
   - **事务绕过池 + `25P02` 假提交 + 局部超时残帧错位**（[`driver.mbt:657-682, 712-775`](../packages/driver-pg/driver.mbt#L712-L775)）：改为从 `self.pool` 租借连接执行 `BEGIN`，在 `commit` 前校验 `conn.tx_status != b'E'` 且响应非 `CommandComplete("ROLLBACK")`，若事务内 `!conn.wire_synced` 则立即置 `poisoned` 并在回滚时断连销毁；
   - **云端 PgBouncer / Neon / Supabase 兼容与 TLS**：[`config.mbt:38, 145-168`](../packages/driver-pg/config.mbt#L145-L168) 需支持解析 `?statement_cache_size=0` / `?pgbouncer=true`（走匿名语句消除 `42P05`），区分 `sslmode=require`（仅加密）与 `verify-full` 并透传 `@tls.TrustedRoot`，同时基于标准库 `@tls.Tls::server_endpoint_channel_binding` 补齐 `SCRAM-SHA-256-PLUS`；
   - **Wire 溢出与 `JsPgDriver` 同名列覆盖**：[`proto/wire.mbt:113, 272, 527`](../packages/driver-pg/proto/wire.mbt#L113-L122) 用有符号 `Int16` 编解码参数数（上限 `32767`，而 `orm` 误设为 `65535`）；[`proto/codec.mbt:128`](../packages/driver-pg/proto/codec.mbt#L128-L174) 未支持 `NUMERIC (1700)` 转 `Double`；`StmtLruCache` 遇 `0A000` 计划失效未自动驱逐重试；[`transport_js.mbt:75-98`](../packages/driver-pg/transport_js.mbt#L75-L98) 未使用 `rowMode: 'array'` 导致 `JOIN` 同名列后者静默覆盖前者！

3. **[P0/P1] `driver-sqlite`、`driver-d1`、`orm` 与 `migrate` 关键缺陷**
   - **`driver-sqlite`**：[`driver.mbt:104-109`](../packages/driver-sqlite/driver.mbt#L104-L109) 的 `acquire_tx_lock` 完全未套 `with_timeout_opt`（长事务下永久死等）；[`config.mbt:138-142`](../packages/driver-sqlite/config.mbt#L138-L142) 的 `is_read_only_sql` 用 `contains("UPDATE")`/`contains("DELETE")` 判断 `WITH` CTE，把含 `updated_at`/`deleted_at` 列的只读查询全部误判去抢全局写锁（Native 应直接调 `sqlite3_stmt_readonly`）；[`js_conn.mbt:20, 111`](../packages/driver-sqlite/js_conn.mbt#L20) 需将 `busy_timeout` 改为 `0` + 异步退避，并用数组行模式防止 JOIN 同名列覆盖。
   - **`driver-d1`**（[`d1_driver.mbt:35-45, 237-271, 509-530`](../packages/driver-d1/d1_driver.mbt#L509-L530)）：拦截 `D1Tx::query_rows` 中的任何写语句（防 `INSERT ... RETURNING` 击穿缓冲立即落盘），将 `max_bind_params` 设为 `100`（修复 `insert_many` 与 `preload` 超限崩溃），修复 `BLOB` 列被 `JSON.stringify` 误标为 `SqlValue::Json` 的解码崩溃，改用 `stmt.raw({ columnNames: true })` 修复同名列覆盖，并明确文档化 `D1Tx` 为非隔离写批处理（`rows_affected` 在批提交前不可见）。
   - **`orm` 钩子与表达边界**（[`hooks.mbt:11-76, 131-155`](../packages/orm/query/hooks.mbt#L11-L76)、[`dialect.mbt:76, 239, 444`](../packages/orm/dialect/dialect.mbt#L444-L445)）：`SoftDeleteHook` 漏实现 `on_before_update`（已软删记录仍可被 `update`），软删除改写为 `UpdateAst` 后绕过了 `AuditHook`（不更新 `updated_at`）；`TenantHook` 对 `RIGHT/FULL JOIN` 将租户条件放在 `ON` 导致跨租户行泄露；`OnConflict` 空目标列时静默篡改为 `DO NOTHING`；`Expr::Raw` 把引号内与 JSONB `?` 误替换为占位符。
   - **`migrate`**（[`runner.mbt:381-405, 540-573`](../packages/migrate/runner.mbt#L381-L405)、[`schema_diff.mbt:195, 306, 449-502`](../packages/migrate/schema_diff.mbt#L449-L502)）：将 SQLite `PRAGMA foreign_keys = OFF` + 事务 + `query_rows("PRAGMA foreign_key_check;")`（断言结果行为空！）严格绑定在单条独占物理连接上；为 `run_seeds` 加迁移锁并为多进程 SQLite/D1/MySQL 提供锁机制；修复 `quote_id` 未转义内部引号；对新建表外键执行拓扑排序（或后置 `ALTER TABLE ADD CONSTRAINT` 破环）；对 `DROP TABLE`/`DROP COLUMN`/疑似重命名强制输出破坏性变更告警拦截。
   - **`data-core` 并发底座**（[`pool.mbt:180, 355-370, 502`](../packages/data-core/pool/pool.mbt#L355-L370)、[`telemetry.mbt:146-195`](../packages/data-core/telemetry/telemetry.mbt#L146-L195)）：修复 `SingleFlight` Leader 超时取消连坐杀死全部健康 Follower 的问题（引入 `LeaderCancelled` 状态由存活 Follower 接管重试）；修复 `Pool` 健康检查前超时误销毁健康连接、插队饥饿（Barging）以及裸 `Pool::acquire` 漏还连接无 `SourceLoc` 泄漏检测的问题。

---

### 3.4 11 个 `ciallo-kit` 企业微包缺陷

1. **`kit-id`（伪随机熵失效与时钟借位自毁）**
   - **[P0] `wasm`/`wasm-gc` 硬编码零熵常量 + 全四端可逆 `xorshift64*`**（[`entropy_wasm.mbt:1-16`](../packages/kit-id/entropy_wasm.mbt#L1-L16)、[`uuid_v7.mbt:162-207`](../packages/kit-id/uuid_v7.mbt#L162-L207)、[`ulid.mbt:166-200`](../packages/kit-id/ulid.mbt#L166-L200)）：`entropy_wasm.mbt` 初值固定为 `0x9e3779b97f4a7c15UL`，分布式实例 100% 碰撞；且全平台仅采样一次 64 位种子跑线性可逆 `xorshift64*`（观测 1 个 ULID 即反推完整内部状态），背离了文档宣称的 CSPRNG。应统一改为基于 `@crypto.chacha20_xor` 的密码学密钥流生成器，Wasm 无随机源注入时显式要求外部 `seed`/`entropy`（WASI 对接 `wasi:random`），Native `/dev/urandom` 读取失败时严禁回退常数。
   - **[P1] `SnowflakeGenerator` 同毫秒第 4098 次调用必抛 `ClockMovedBackwards` 崩溃**（[`snowflake.mbt:67-83`](../packages/kit-id/snowflake.mbt#L67-L83)）：第 4097 次调用借位令 `self.last_ms = ts + 1L`，第 4098 次因真实时钟 `ts < self.last_ms` 误触发时钟回拨异常！应区分真实物理时钟回拨（对比 `last_wall_ms`）与序列溢出借位（保持 `ts <= self.last_ms` 时继续递增）。

2. **`kit-security`（认证、会话、CSRF 与哈希防护漏洞）**
   - **[P1] JWT 缺 `exp` 默认永久有效 + `Pbkdf2` 验签无迭代上限 + `es256_sign` 手传 `nonce_k` 私钥泄露风险**（[`jwt.mbt:254-263, 370`](../packages/kit-security/jwt.mbt#L254-L263)、[`password.mbt:608-622`](../packages/kit-security/password.mbt#L608-L622)、[`jwks.mbt:260-265`](../packages/kit-security/jwks.mbt#L260-L265)）：`validate_jwt_claims` 默认须要求 `require_exp = true` 且 `leeway_secs = 5L`，`verify_jwt_*` 默认注入 `SystemClock`，拒绝未知 `"crit"` 头，并为 `JwksVerifier::fetch_jwks` 加超时与异常流关闭；`Pbkdf2Hasher::verify_password` 必须校验 `iters <= max_iterations` 防 `$pbkdf2-sha256$i=2147483647$` 挂死进程；`Argon2id` 应改用单块扁平 `FixedArray[UInt64]` 并在 `defer` 中清零敏感缓冲；`es256_sign` 应内置 RFC 6979 确定性 Nonce 消除重用恢复私钥风险。
   - **[P1] `CsrfBundle` 三重实战缺陷**（[`http_guards.mbt:240-259, 341-347, 420-453, 496-504`](../packages/kit-security/http_guards.mbt#L420-L504)、[`session.mbt:349`](../packages/kit-security/session.mbt#L349)）：
     1. 默认 `CsrfOptions` 为未签名 `csrf_token`（非 `__Host-`），在 `Sec-Fetch-Site: same-site` 下可被同站点子域 Cookie Tossing 绕过；
     2. TLS 卸载反代后 `req.url.scheme` 为 `"http"`，浏览器发来 `Sec-Fetch-Site: same-origin` + `Origin: https://...` 时被误判 `403` 拒绝；
     3. 开启会话绑定时，`CsrfBundle` 将 HMAC 绑在原始 `__Host-session` 密文串上，而 `SessionBundle` 每次 `sess.set(...)` 都换新 Nonce 重加密整个 Cookie，导致其他已打开标签页的 CSRF Token 瞬间全部 `403` 失效（应在 `Session` JSON 内部维护稳定 `_sid`，仅在新增 `sess.regenerate()` 时轮换）。
   - **[P2] CORS 缓存串扰**：[`http_guards.mbt:50-62, 101-143`](../packages/kit-security/http_guards.mbt#L101-L143) 在配置具体域名白名单时，对不匹配/无 `Origin` 请求漏加 `Vary: Origin`，且未检查 `Access-Control-Request-Method` 区分普通 `OPTIONS` 与预检。

3. **`kit-resilience`、`kit-queue`、`kit-static`、`kit-otel`、`kit-actuator`、`kit-log`、`kit-config`、`kit-problem` 缺陷**
   - **`kit-resilience`**：① 为 `MemoryKv` 增加 `max_entries` LRU 淘汰与渐进抽样过期清理，消除随机 Key OOM 与 256 次写全表扫描；② `IdempotencyBundle`（[`idempotency.mbt:93, 151, 159-200, 229`](../packages/kit-resilience/idempotency.mbt#L151-L200)）需在 `KvStore`/Redis 写入 `SET NX` 分布式处理锁防多节点双花，指纹必须纳入 `req.url.raw_query`，载荷冲突状态码按 IETF 草案改为 `422`（在途冲突返 `409`），并序列化保留 `resp.cookies`；③ [`retry_timeout.mbt:54-59, 164, 184`](../packages/kit-resilience/retry_timeout.mbt#L54-L59) 每次调用将抖动种子重置为同一常数引发千协程同频惊群，默认误重试非幂等 `POST`，且 5xx 未关闭 `resp.body` 流；④ `RedisRateLimiter` 静默忽略 `SlidingWindow` 配置且每次传裸 Lua 源码未用 `EVALSHA`；`CircuitBreaker` 缺滑动窗口失败率与半开 `epoch` 校验。
   - **`kit-queue`**：① [`redis_queue.mbt:128, 285, 298`](../packages/kit-queue/redis_queue.mbt#L128-L139) 必须在 Lua `poll` 脚本内持久化递增 `attempts` 并生成唯一 `lease_token`（防止崩溃毒丸 `attempts=0` 无限死循环及超时慢 Worker `ack` 误删新 Worker 租约的 ABA Bug），在 Redis 网络命令成功后再删本地 `in_flight`；② [`outbox.mbt:4-11, 145-190`](../packages/kit-queue/outbox.mbt#L145-L190) 必须增加 `attempts`/`max_attempts`/`last_error` 与指数退避 `available_at_ms` 及 `'DEAD_LETTERED'` 状态，隔离单条失败消息防止整表死循环；③ [`scheduler.mbt:86, 125`](../packages/kit-queue/scheduler.mbt#L86-L131) 修复 Cron `DOM`/`DOW` 并集逻辑（`||`）、非法表达式报错及单任务异常隔离。
   - **`kit-static`**：[`static.mbt:135-169`](../packages/kit-static/static.mbt#L135-L169) 先匹配 `options.prefix` 再调 `safe_normalize_path`，并将 SPA `fallback_file` 迁至 `App::fallback`（仅对 `Accept: text/html` 且无资源扩展名路径生效，停止在 Stage 1 吞噬 API 路由）；重构 `FsAssetSource` 支持 `stat` 先行响应 `304`/`HEAD` 与分块文件流，修复 Windows 根路径大小写敏感比对。
   - **`kit-otel` / `kit-actuator` / `kit-log` / `kit-config` / `kit-problem`**：
     - `OtlpBatchExporter::record`（[`exporter.mbt:99-109`](../packages/kit-otel/exporter.mbt#L99-L109)）改为纯内存环形队列入队 + 异步唤醒后台带超时 Flusher（Edge 走 `wait_until`），绝不阻塞业务请求协程；
     - `/readyz`（[`actuator.mbt:49-69`](../packages/kit-actuator/actuator.mbt#L49-L69)）在 `spawn_bg` 内捕获探针异常转为 `503` 组件失败态而非炸出 `500`，修复 `+Inf` 格式与默认脱敏报错详情；
     - `kit-log`（[`logger.mbt:111`](../packages/kit-log/logger.mbt#L111)、[`plugin.mbt:38, 43`](../packages/kit-log/plugin.mbt#L38-L43)）将 `"token"` 精确相等改为包含匹配（覆盖 `access_token`/`refresh_token`/`csrf_token`/`x-api-key`/`session_id`），清洗 `X-Request-Id` 控制字符防日志/ANSI 注入，并将日志上下文前移至 Stage 1；
     - `kit-config`（[`toml.mbt:137, 174`](../packages/kit-config/toml.mbt#L137-L213)）修复多行 TOML 数组崩溃、`Int64 -> Double` 大整数精度丢失与 `camelCase` 环境变量映射；
     - `kit-problem`（[`problem.mbt:219-236`](../packages/kit-problem/problem.mbt#L219-L236)）修复 `into_http_error` 静默丢弃错误因果链 `chain`、`issues` 与 `type_uri` 的问题。

---

### 3.5 `ciallo-mcp` 与双轨 SSR（`ssr` / `ssr-rabbita` / `ssr-qjs`）缺陷

1. **`packages/mcp` 协议与安全缺陷**
   - **[P1] 本地 HTTP 默认关闭 `Origin`/`Host` 校验（DNS Rebinding 远程代码/工具执行风险）**（[`http_mount.mbt:1038-1065`](../packages/mcp/http/http_mount.mbt#L1038-L1065)）：`McpHttpOptions` 默认 `allowed_origins=None, allowed_hosts=None`。本地开发服挂载 `mount_http` 时，恶意网页可通过 DNS Rebinding 直接跨域调用本地文件/命令类 MCP 工具。默认策略应对携带 `Origin` 头的环回请求强制校验同源或要求显式开启 `allow_any_origin=true`。
   - **[P1] HTTP 传输层无持久会话且 `2025-11-25` 双向原语失效**（[`http_mount.mbt:845, 994, 1117, 1369`](../packages/mcp/http/http_mount.mbt#L1117-L1131)）：每次 `POST` 新建即弃 `McpSessionState`，未签发 CSPRNG `Mcp-Session-Id`、不支持 `DELETE` 销会话与 `Last-Event-ID` 断线补发，`logging/setLevel` 与 `resources/subscribe` 返回 `200` 后状态立即蒸发，且 `2025-11-25` 下 `sampling`/`elicitation`/`roots` 在 HTTP 端全部报错 `-32603`。
   - **[P1] OAuth 2.1 挑战头被吞没**：[`server.mbt:2701-2782`](../packages/mcp/server.mbt#L2701-L2782) 中 `from_app` 将子路由返回的 `401` + `WWW-Authenticate` 转为 `200 OK` + `CallToolResult(isError=true)`，阻断标准 MCP 客户端触发 OAuth 授权流。
   - **[P2] HTTP 断连泄漏后台工具协程与取消空操作**：[`http_mount.mbt:824-898`](../packages/mcp/http/http_mount.mbt#L824-L898) 在阻塞等待 `first_signal.get()` 期间若客户端断连，缺少 `defer` 触发 `cancel_bg`，导致 `wait_until` 内的慢工具沦为孤儿任务；且 HTTP 端忽略 `notifications/cancelled`，`SubscriptionFilter` 无单流 URI 数量上限。

2. **`packages/ssr`、`ssr-rabbita` 与 `ssr-qjs` 关键缺陷**
   - **[P0] `loopback_fetch` 丢弃内部 API `Set-Cookie` 导致单次刷新令牌掉线 + 透传 `Accept-Encoding` 引发 gzip 乱码崩溃**（[`loopback.mbt:58-105`](../packages/ssr/loopback.mbt#L58-L105)）：内调响应的 `cookies` / `Set-Cookie` 必须收集并合并回外层 SSR `Response.cookies`（同时自然触发 SWR 防串号守卫绕过共享缓存！），且内调前必须剥离 `accept-encoding`、逐跳头、`host` 与旧 `content-length`。
   - **[P0] `QjsWorker` CPU 超时中断被 JS `try/catch` 吞没后脏实例回池**（[`worker.mbt:576-598`](../packages/ssr-qjs/worker.mbt#L576-L598)、[`ssr_qjs.mbt:737-770`](../packages/ssr-qjs/ssr_qjs.mbt#L737-L770)）：`reset_request_state` 第 580 行**无条件执行 `self.slice_timed_out = false`**！一旦前端渲染框架外层 `try/catch` 捕获了 `InternalError: interrupted` 并返回降级 HTML，半修改状态的脏 `QjsWorker` 会逃过 `tainted` 驱逐直接放回空闲池。必须在 `reset_request_state` 入口及每次 `with_cpu_slice` 后优先检查 `if self.slice_timed_out { return false }`，并增加 `max_requests_per_worker` 轮换与周期性 `rt.run_gc()`。
   - **[P1] `RabbitaAppEngine` 的 `__rabbita_transcript` 存在 HTML5 双重转义态 DOM 逃逸漏洞**（[`app_engine.mbt:360-383`](../packages/ssr-rabbita/app_engine.mbt#L360-L383)）：上游 `rabbita` 仅做 `stringify(escape_slash=true)` 而未转义 `<`、`>`、`U+2028`、`U+2029`；当数据含无斜杠的 `"<!-- <script>"` 时，HTML5 解析器进入 *Script data double escaped state*，令闭合 `</script>` 失效并吞噬后续整个页面 DOM（甚至触发 Script Gadget XSS）。必须在 `app_engine.mbt` 对该脚本块内容二次执行 `escape_html_json`。
   - **[P1] SWR 忽略响应 `Vary` 缓存投毒、`DevProxyEngine` 缺 WS HMR 与吞 `302`、`ReadableStream` 取消丢微任务、`ciallo-qjs-pack` 掩盖缺模块错误**：
     - [`swr.mbt:176-189, 209, 313, 797`](../packages/ssr/swr.mbt#L176-L206)：当响应含未列入 `cache_vary_headers` 的 `Vary` 头时必须绕过共享缓存，命中时回包必须补写 `Vary`；对 Query 参数排序归一化，并为 `wait_until` 后台刷新构造脱离已清理 `ctx` 的独立上下文；
     - [`dev_proxy.mbt:21-32, 88`](../packages/ssr/dev_proxy.mbt#L21-L32)：禁止自动跟随上游 `302` 重定向，补齐 `X-Forwarded-*` 头与开发态 WebSocket HMR 升级代理；
     - [`worker.mbt:631-655`](../packages/ssr-qjs/worker.mbt#L631-L655) & [`bootstrap.mbt:1444-1472, 748`](../packages/ssr-qjs/bootstrap.mbt#L1444-L1472)：`reader.cancel()` 后必须泵完挂起微任务，补齐 `TransformStream` 的 `cancel` 传播与背压，补齐 `URL` 的 `hostname`/`port`/`href` setter；
     - [`esm_pack.mbt:355-371`](../packages/ssr-qjs/pack/esm_pack.mbt#L355-L371)：`ciallo-qjs-pack` 打包期必须对字节码模块图做真实链接校验（拦截拼错相对路径或不支持的 `node:crypto` 等裸说明符），并在 `--assets-only` 默认排除 `*.map` 文件。

---

### 3.6 `ciallo-gen` 代码生成器、CI 矩阵、治理与示例工程缺陷

1. **[P0] `ciallo-gen migrate` 五大数据库命令实为内存假执行（[`packages/gen/cmd/ciallo-gen/main.mbt:70-258, 859-908`](../packages/gen/cmd/ciallo-gen/main.mbt#L170-L215)）**
   - **根因**：`migrate status|apply|down|verify|seed` 底层硬编码构造 `@driver.MemoryMockDriver`，仅把 `_ciallo_migrations` 元记录写进本地 `.ciallo-migrate-state.json`，**所有真实建表/改表 DDL 与种子数据 `INSERT` 被全部丢弃且无 `--url` 参数**，却向终端输出成功提示！`orm introspect` 也仅能读本地 JSON 快照而非真实数据库。
   - **修复**：新增原生独立执行器 CLI（如 `packages/migrate/cmd/ciallo-migrate`），按 `--url postgres://... | sqlite://...` 接入真实 `PgDriver` / `SqliteDriver`；在纯 Wasm 代码生成器 `ciallo-gen` 中仅保留离线 `migrate diff`（或将状态模拟命令重命名为显式的离线校验命令，严禁伪装成已执行数据库变更）。

2. **[P0/P1] `schema_gen`、`orm_gen`、`wire_gen` 与 `eden` 核心生成缺陷**
   - **`schema_gen`**：① 递归/互递归类型 `contains_dynamic_or_sensitive` 无断环守卫必爆栈（[`schema_gen.mbt:1021-1072`](../packages/gen/schema_gen.mbt#L1021-L1072)）；② 自定义 `#ciallo.serde(tag=...)` / `#ciallo.rename(...)` 未生成配套 `ToJson`/`FromJson`，与 `#derive(ToJson, FromJson)` 100% 冲突必报 `422`；③ 泛型 `schema_id` 含 `<`/`>` 非法字符违反 OpenAPI 3.1 组件名规范；④ `NewtypeStruct` 与枚举变体载荷字段上的约束被静默丢弃；⑤ 未知指令（如 `#ciallo.min_len`）与未知参数（`min_length`）零告警静默跳过。
   - **`orm_gen`**：① 复合主键 CRUD 仅取首列过滤造成整租户误改/误删（[`orm_gen.mbt:926-933, 1131-1208`](../packages/gen/orm_gen.mbt#L926-L933)）；② 单文件扫描导致跨文件关联 `preload_*` 丢失 `tenant_col`/`soft_delete_col` **绕过租户隔离与软删除**，多文件跑 `migrate diff` 误生成 `DROP TABLE`；③ `JsonCol[T]` 被误映射为 `TEXT`，`default=...` 与 `AuditHook` 被全列显式 `INSERT` 覆盖失效，`version_col` 未透传导致乐观锁失效，`delete_*_by_id` 硬写 `1L` 绕过 `SoftDeleteHook`，`#orm.sql` 挂真实函数引发重定义冲突，`extract_attr_kv` 存在键名子串碰撞。
   - **`wire_gen`**（[`wire_gen.mbt:78-85, 114-125, 181-185`](../packages/gen/wire_gen.mbt#L181-L185)）：外部入参仅按类型 `pty` 去重（两个 `String` 配置项被合并为同一个参数串位注入！），忽略同步 `raise` 构造器导致生成代码无法编译，抹除默认参数且不支持 `Lifecycle` 自动收集。
   - **`eden` SDK**（[`eden_ts.mbt:58-107, 123`](../packages/gen/eden_ts.mbt#L58-L107)、[`eden_mbt.mbt:671-701, 764`](../packages/gen/eden_mbt.mbt#L762-L773)）：`eden_mbt` 将已解析的 `Int32`/`Bool`/枚举查询与路径参数全部擦除为 `String`；`eden_ts` 流生成器 `for await` 提前 `break` 未调 `reader.cancel()` 泄漏连接、缺 EOF 尾缓冲刷新、将 `null` 查询参数序列化为 `"null"`；无 `hide_from_openapi` 导致 `/docs` HTML 与 `App::ws` 生成错误客户端代码。

3. **[P1/P2] CI 矩阵真实性缺口、示例反模式与规格漂移**
   - **CI 零真实外部基础设施验证**（[`.github/workflows/ci.yml`](../.github/workflows/ci.yml)）：未挂载 `postgres` 与 `redis` 服务容器（`driver-pg` 与 `redis` 从未在 CI 对打真实服务端）、未用 Cloudflare `workerd` 验证真实边缘沙箱、未用 `wasmtime serve` 验证真实 WASI P2 HTTP 组件、`moon bench` 无回归阈值且漏跑 `driver-sqlite`。
   - **示例工程反模式与断链**：新克隆仓库直接跑 `moon test` 会因 `examples/*/moon.mod` 硬编码引用尚未构建的 `_build/.../ciallo-gen.wasm` 失败；`examples/fullstack-nuxt` 与 `fullstack-vinext` 未纳入根 `moon.work`、完全弃用 `#ciallo.schema`/`*_typed` 手搓弱类型 JSON（缺字段返 `400` 违背框架 `422` 规范），且 [`fullstack-nuxt/scripts/run-e2e.mjs:25-35`](../examples/fullstack-nuxt/scripts/run-e2e.mjs#L25-L35) 竟拿 `fullstack-ssr/openapi.json` 校验自身客户端；全仓 **0 个示例**覆盖真实 SQL 驱动、Redis、MCP、WebSocket 或 `ciallo-kit` 安全/可观测套件。
   - **文档与代码漂移**：`DialectKind::MySql` 在公开 API 和 CLI 中暴露，但 `schema_diff.mbt:488` 对列修改为空操作静默丢 DDL；`packages/gen/SKILL.md` 与 `README.mbt.md` 仍停留在 `v0.1`；`driver-pg` 实际实现了纯 MoonBit PG Wire v3，需新建递增 ADR 正式更新 `ADR-010` 历史条款并同步刷新 `requirements.md` 的 Non-Goals。

---

## 4. 功能补全与生态增强清单（Missing Features & Additions）

在修复现有缺陷的基础上，对标 Hono / ElysiaJS / Rust Axum + Tower / Drizzle / Nitro 生态，`ciallo` 建议补充以下高价值能力：

| 领域 | 建议新增/补全能力 | 核心工程价值与落点模块 |
| :--- | :--- | :--- |
| **Web 标准与流式上传** | **流式 `MultipartReader`（零全量缓冲上传）** + 文件名路径净化 | 解决当前 `FormData::parse_multipart` 上传 100MB 文件需 >200MB 内存的问题，支持恒定 64KiB 缓冲直传 S3/R2 或磁盘（`unmbt/webstd/http`）。 |
| **现代密码学原语** | **`XChaCha20-Poly1305`**（底层 `hchacha20` 已备齐）、**`AES-128/256-GCM`**、**`HMAC-SHA512`**、**`HKDF`（RFC 5869）** 与 **RFC 6979 确定性 ECDSA** | 打通 WebCrypto 互操作、JWT JWE、WebPush 加密、安全密钥派生与无随机源依赖的安全签名（`unmbt/webstd/crypto` & `kit-security`）。 |
| **HTTP 协议与开发体验** | **RFC 9110 内容协商（`Accept*` 权重解析）**、**一键 `Server-Timing` 响应头**、**入站请求解压 `RequestDecompressBundle`** | 直接将内置 9 阶段微秒级 `TraceSummary` 映射至浏览器 DevTools Waterfall；支持移动端/SDK 发送 `Content-Encoding: gzip` 压缩请求体（`webstd` / `ciallo` / `kit-compress`）。 |
| **OpenAPI 3.1 & Eden 完备化** | 多认证模型（Cookie / ApiKey / OAuth2 / OIDC）、多请求体类型（`multipart/form-data` / `urlencoded`）、`AllOf`/`OneOf`/`AnyOf`、`hide_from_openapi`、强类型参数 `eden_mbt` | 消除上传接口、Cookie 会话接口与内部 HTML/WS 路由无法准确生成 OpenAPI 及双端强类型 SDK 的盲区（`ciallo/openapi` & `ciallo-gen`）。 |
| **ORM 高阶查询能力** | **`insert_returning` / `update_returning` / `delete_returning` 高层解码 API**、对称 `SelectBuilder` 组合结构体投影、子查询/`EXISTS`/CTE/窗口函数/`FOR UPDATE SKIP LOCKED`、部分唯一索引 `ON CONFLICT (...) WHERE ...` | 补齐软删除唯一索引 UPSERT、写后原样返回新行、复杂报表统计与悲观锁场景，减少退回手写 `raw_query` 的频率（`ciallo-orm`）。 |
| **原生数据库 CLI** | 独立可执行 **`ciallo-migrate` CLI**（直连 PG / SQLite / D1 执行 `apply`/`down`/`status`/`seed` 与真实数据库 `introspect --url`）+ `--dry-run` SQL 预览 | 补齐从模型定义到生产库变更落地的最后一公里真实闭环（`packages/migrate`）。 |
| **MCP 2025/2026 纵深** | 有界 LRU + CSPRNG `Mcp-Session-Id` 有状态 HTTP 模式、`Last-Event-ID` 环形重放缓冲、RFC 9728 OAuth 2.1 受保护资源发现与 `WWW-Authenticate` 透传 | 让远程 HTTP MCP Server 达到与本地 `stdio` 同等的双向交互、断线续传与企业级 OAuth 鉴权完整度（`ciallo-mcp`）。 |
| **全链路可观测与测试** | W3C `baggage` 透传、`ParentBased`/`Ratio` 采样器、ORM/Redis `QueryObserver` 自动桥接 OTel Span、`TestClient::ws` 内存 WebSocket 测试与 `with_rollback_db` 保存点代理 | 实现 HTTP → SSR Loopback → SQL/Redis 单条 Trace 瀑布图贯通，以及零端口、零脏数据的 WebSocket + 连接池事务集成测试（`kit-otel` & `ciallo-testing`）。 |
| **旗舰全栈参考应用** | 新增 **`examples/enterprise-fullstack`**（串联 `#ciallo.schema` + `SqliteDriver` WAL + `orm_gen` + `wire` + `Session/CSRF` + `Actuator/OTel` + `MCP` + `SSR`） | 作为 AI 智能体与外部开发者的黄金标准模板，彻底消除手搓弱类型 JSON 的不良示范。 |

---

## 5. 分阶段收敛与优化路线图（Prioritized Execution Roadmap）

遵循仓库 `AGENTS.md` 与 `docs/sdd.md` 的契约先行与门禁纪律，建议按以下 **4 个波次（Wave 0 ~ Wave 3）** 有序收敛：

### Wave 0：安全、数据完整性与崩溃止血（P0 Hotfix，最高优先级）— ✅ 已完成（23/23）
- [x] **1. 核心与路由止血**：修复 `308` 开放重定向含 `//`/`\`/控制字符防护（`CORE-01`）、Track 2 `Union` 敏感字段逃逸与嵌套联合/数组兜底裁剪（`CORE-02`）、`NdjsonDecoder` `\r` OOM 与 `SseDecoder::finish` EOF 合规（`CORE-03`），以及 `*filepath` 跨段 `%2F` 解码拦截与空后缀匹配（`CORE-04`）。
- [x] **2. 适配器崩服与并发止血**：为 `NativeWsConn` 增加发送信号量、写毒化防护、Ping 超时/125B 限制与接收上限断连（`ADAPT-01`），补齐累计 `body_read_timeout_ms` 截止时间、UTF-8 URL/Header 上限（`414`/`431`）与 `TE`+`CL` 拦截并覆盖 `ws_routes`（`ADAPT-02`；注：原生 `read_request()` 头部解析阶段仍受标准库解析器边界约束），收敛双端 `ProxyHeaderStrategy`（默认 `XForwardedOnly`）+ 对端 `trusted_proxy_cidrs` + 拒绝 IPv6 `%` Zone ID 注入（`ADAPT-03`），为 `adapter-js` 补齐 `js_req.signal` / Node `close` 取消传播、`1xx/204/205/304/HEAD` 空 Body 守卫与 `Readable.toWeb` 背压及流式清理（`ADAPT-04`）。
- [x] **3. 数据串号与静默丢数据止血**：修复 `RedisClient` 管线取消毒化断连、同步唤醒全部在途/待发协程、重连/关闭防竞态、禁用状态/阻塞命令及 `RespDecoder` 行/体/元素/深度上限（`DATA-01`）；修复 `JsPgDriver` 独占连接迁移锁与 `$1::bigint` 参数化绑定（`DATA-02`）、`PgDriver::begin_tx` 池复用、`!wire_synced` 快速失败与 Native/JS 双端 `25P02` 提交拦截（`DATA-03`）；修复 `D1Tx` 写/多语句穿透与 `100` 参数上限后置钩子分片（`DATA-04`）；修复 SQLite 单连接 `begin_tx_sqlite_no_fk`、含注释 PRAGMA 解析与 `foreign_key_check` 结果断言及 `diff_schemas` 破坏性变更预警（`DATA-05`）。
- [x] **4. 微包、SSR 与生成器止血**：升级 `kit-id` RFC 8439 ChaCha20 CSPRNG 与全端 Fail-Closed 熵源（`KIT-01`），为 `MemoryKv` 加有界 LRU 压缩与原子 `put_if_absent` 并为 `IdempotencyBundle` 加 Fail-Closed 分布式 `SET NX` 锁与 Cookie 保留（`KIT-02`），修复 `RedisJobQueue`/`OutboxQueue` 头部锚定 `attempts` 持久化、过期租约防重放围栏与毒丸退避/死信（`KIT-03`），迁移 `StaticBundle` SPA 回退至 `App::fallback` 并修复前缀边界（`KIT-04`）；修复 SSR `loopback_fetch` `Set-Cookie` 回写（联动 SWR `BYPASS`）与头清洗（`SSR-01`）、`QjsWorker` `slice_timed_out` 脏标记保留（`SSR-02`）；修复 `schema_gen` 递归断环（`GEN-02`）、自定义枚举 `ToJson`/`FromJson` 生成含 `Nullable[T]?` 三态保留（`GEN-03`）、`orm_gen` 复合主键 `*_by_pk`（`GEN-04`）及 `.github/workflows/moonset-release.yml` 已打标状态保护与 `.changeset/wave0-p0-hotfix.md` 记录（`GOV-01`）。

### Wave 1：真实工具链打通、跨端契约统一与协议加固（P0/P1 Core）— ✅ 已完成
- [x] **1. 迁移 CLI 与代码生成器加固**：拆分落地真实连接 Postgres / SQLite 的原生 `ciallo-migrate` CLI（支持 `status|apply|down|verify|seed`、严格只读 `--dry-run` 与规范 SQLite/PG URL 解析，`GEN-01`），移除 `ciallo-gen` 假驱动执行并新增 `migrate verify-offline`；升级 `ciallo-gen` 为包目录级多文件符号解析（跨文件 ORM 关系继承与重复 `schema_id` 拦截）、严格 `#ciallo.*`/`#orm.*`/`#wire.*` 指令与参数报错、引号/转义/注释与非 BMP UTF-16 安全解析，修复 OAS 3.1 `components.schemas` 键规范化、`NewtypeStruct`/枚举负载约束、`JsonCol`/`Snowflake`/`version_col`/`default`（含 `DEFAULT VALUES`）与 `soft_delete` 委派、`wire_gen` 同类型多参区分与 `raise`/可选参数、`eden_ts` 流式 `finally` 释放与单空格 `data:` 裁剪（`GEN-05`、`GEN-06`、`GEN-07`、`GEN-08`）。
- [x] **2. WASI Component Model Canonical ABI 与无私有导入时钟**：在 `adapter-wasi` 补齐真实 `--target wasm` `extern "wasm"` `wasi:http@0.2.0` / `wasi:io@0.2.0` / `wasi:clocks/wall-clock@0.2.0` 绑定、`Int64` 溢出防护 + 临时区回收的 `cabi_realloc`、修正 `error-code` 判别式（19/35/38）与 `u8`/align-8/40B 内存布局、4096B 写上限 + poll 循环 + 全错误路径资源 `drop` / 流式取消守卫与 hop-by-hop 响应头过滤；按目标拆分 `@runtime.SystemClock` 并暴露 `set_wasm_clock_provider`/`install_wasi_wall_clock`，彻底剥离 `--target wasm` 对 `moonrun` 私有导入的依赖（`ADAPT-05`）。
- [x] **3. SSR / MCP / 安全套件协议加固**：修复 `RabbitaAppEngine` `__rabbita_transcript` 全文引号感知净化（防御 HTML5 双重转义态 XSS、前驱诱饵与 `<script/>` 自闭合标签）；补齐 `ciallo-ssr` SWR `Vary` 对齐与按 Key 稳定规范化查询参数、`Context::detach_for_background` + `run_background_cleanups`、`DevProxyEngine` 非自动重定向（`HttpClient::send_no_redirect`）+ `Location` 重写 + `X-Forwarded-*` 注入 + 双向 WebSocket HMR 代理；加固 `ciallo-mcp/http` 默认 fail-closed 回环 DNS-Rebinding 防护、空 `Origin` 拦截与单条/Batch OAuth `401`/`403` `WWW-Authenticate` 透传；为 `kit-security` 增加稳定 `_sid`、`Session::peek_id()`、`Session::regenerate()` 与独立 `id_generator`，修复 `CsrfBundle` 会话绑定与最右反代跳识别，并补齐 `adapter-native`/`adapter-js` `Forwarded` / `X-Forwarded-Proto` URL 规范化。
- [x] **4. 数据驱动生产化加固**：`driver-pg` 支持 `?statement_cache_size=0` / `pgbouncer=true` / `prepare_statements=false` / `connect_timeout`，零缓存走匿名语句、`26000`/`0A000` 驱逐（含服务端 `Close`）+ 防死循环单次重试、无符号 `read_u16_be`、`CachedStmt.col_index`，以及 `JsPgDriver` `rowMode: "array"` + OID 类型解码（含布尔字符串）+ 消除双次执行；`driver-d1` 切换 `stmt.raw({ columnNames: true })` 数组行模式、BLOB 字节解码、`res?.success === false` 校验、保存点回滚语义与只读 `WITH` CTE；`driver-sqlite` 修复 `acquire_tx_lock` 外层 `while` 截止时间与 `defer` 粘性取消信号交接、新增 C FFI `sqlite3_stmt_readonly` 校验与词法感知 `is_read_only_sql`，以及 JS 侧 `PRAGMA busy_timeout = 0` + 协作式异步退避 + `bun:sqlite`/`node:sqlite` 数组行模式与 `stmt.finalize()` 回收。

### Wave 2：热路径零分配优化与单线程事件循环解耦（P1/P2 Perf）— ✅ 已完成
- [x] **1. `SQLCommenter` 动态 `traceparent` 剥离与预编译缓存命中率恢复**：在 `ciallo-data/telemetry` 新增词法感知 `strip_sql_commenter_traceparent`（保留静态 `route`/`loc` 标签、免疫字面量与嵌套注释），并接入 `PgConnection::run_extended`（缓存启用态）与 `SqliteConn::query_rows`/`execute`，恢复 PG/SQLite 100% 预编译语句缓存命中率。
- [x] **2. 核心与标准库热路径零分配优化**：将 `poly1305_mac` 与 `chacha20_poly1305_*` 重写为恒定时间 5×26-bit `UInt64` 流式 `Poly1305State`（零块分配与零密文二次拷贝）；补齐 `percent_decode` 纯 ASCII 快路径、`Url::query_first` 零 `Map` 游标扫描（保持与 `query_params()` 严格错误语义一致）及 `UrlPattern` 构造期分段预编译；在 `CompiledRoutePlan` 预编译 `params_schema`/`query_schema` 并为 `ctx.json_as()`/`ctx.query_as()` 引入 `SchemaRef` 安全边界的 `CompiledSchema::compile_cached`；为 `CompiledSchema::normalize` 增加写时拷贝（CoW）免分配快路径与重复字段去重、`FieldMask` 改为排序二分 `StringView` 零分配查表与深度上限、`CompiledPattern::matches` 增加 ASCII 快路径与 `^` 锚定提前短路、`HEAD` 响应改为零分配 `utf8_byte_length`；在 `GzipStreamEncoder`/`ZlibStreamEncoder` 内复用 64 KiB LZ77 滑动窗口与 128 KiB 哈希表并跨块共享压缩字典。
- [x] **3. 单线程事件循环彻底解耦与并发自愈**：将 `OtlpBatchExporter` 改造为 $O(1)$ 有界环形队列 + 纯同步非阻塞 `record()` + `export_timeout_ms` 超时 + 失败强制退避的统一单点后台刷出 + 非屏蔽子协程停机排空与 Edge `wait_until` 兜底；将 `Pool` 的 `min_idle` 补齐与 LIFO 栈底过期清扫抽离至 `Pool::run_background`/`start_background`，经 `SqlDriver::run_background` → `Db::run_background` → `OrmLifecycle` 自动接入 `PgDriver`/`SqliteDriver` 与 `QjsSsrEngine`，同时修复 `sweep_expired`/`close` 粘性取消泄漏与健康检查前超时误毁连接；重构 `FsAssetSource` 支持 `stat` 先行（选定变体 `ETag`/`Last-Modified` 校验，零文件读响应 `304`/`416`/`HEAD`）与 Native/JS 异步分块流式传输及 Windows 根路径兼容；为 `QjsWorker` 引入周期 `rt.run_gc()`（`gc_interval_requests`）与 `max_requests_per_worker` 平滑轮换、清理 `MessagePort`/`AbortSignal.any` 监听引用并在 `ciallo-qjs-pack` 排除 `*.js.map`/`*.mjs.map`/`*.cjs.map`/`*.css.map`；为 `SingleFlight` 引入 `LeaderCancelled` 存活 Follower 自动晋升接管机制。

### Wave 3：架构演进、功能补全与真实基础设施 CI 门禁（P2/P3 Evolution）— ✅ 已完成
- [x] **1. 管线组合演进、无锁上下文键与模块单向解耦**：在 `App::freeze()` 统一延迟合并根级 `Scope::Global` 钩子（按唯一 `Int64` 钩子 ID 去重，保留 `Local`/`Scoped` 词法隔离）；按需引入零开销 `AroundHook`（`STAGE_AROUND` 位掩码）、段边界前缀守卫 `guard_group` `on_request`、前缀剥离 `App::mount(prefix, child)` 及 `App::ws` 隐藏 OpenAPI / `501` 缺失适配器 / 延迟清理；重构无锁 `ContextKey[T]`（`ValueBox[T]` + `%identity`）、$O(1)$ 不可变 `Env::with_binding` 叠加层与三级 `Context::get_state`（`locals -> app_providers -> env.bindings`）；解耦 `unmbt/ciallo-id` 为 Tier 0 零依赖纯核（`Schema`/`FromParam` 与 `ToSqlValue`/`FromSqlValue` 迁入 `ciallo/schema` 与 `ciallo-orm/schema`）、纯化 `unmbt/ciallo-testing`（`with_rollback_tx`/`with_rollback_db` 迁入 `ciallo-orm/testing`）、拆分 `ciallo-queue` / `ciallo-queue-redis` / `ciallo-queue-outbox`，并细化 `.changeset/config.json` 为严格单向联动组。
- [x] **2. 流式 Multipart、高阶 ORM、全栈测试与 OpenAPI 3.1 / Eden 完备化**：在 `unmbt/webstd/http` 补齐零全量缓冲流式 `MultipartReader`/`MultipartPart`、`sanitize_filename` 与引号感知 boundary 解析并接入 `Context::multipart_reader`；在 `unmbt/ciallo-orm` 补齐 `Db`/`DbTx` 的 `insert_returning`/`update_returning`/`delete_returning` 解码 API、CTE（`WITH`/`WITH RECURSIVE`）、`Exists`/`InSubquery`/`ScalarSubquery`、窗口函数 `Window`、`LockMode`（`FOR UPDATE SKIP LOCKED`）、部分唯一索引 `OnConflict.target_where`、引号感知 `Expr::Raw`（`??` 转义）及单连接 `SAVEPOINT` 代理 `with_rollback_db`；在 `unmbt/ciallo-testing` 补齐内存双工 `TestClient::ws`、RFC 6265 Cookie Jar 与 ESM 异步 `node:fs/promises`；补齐 OpenAPI 3.1 多认证（Bearer/ApiKey/Cookie/OAuth2/OIDC）、多媒体请求体（JSON/Multipart/FormUrlEncoded/Raw/Multi）、`AllOf`/`OneOf`/`AnyOf`、`hide_from_openapi` 及 `eden_mbt` 强类型路径/查询参数与 `eden_ts` `allOf`/`FormData`/`URLSearchParams`。
- [x] **3. 真实基础设施 CI 门禁、性能回归门禁、示范重构与规格同步**：在 `.github/workflows/ci.yml` 接入真实 `postgres:17`（含 `driver-pg` 与 `ciallo-migrate` 真库 E2E）、`redis:7`、`workerd`（Miniflare）、Wasmtime 及 `scripts/bench-gate.mbtx` 性能回归门禁（纳入 `driver-sqlite`）；重构 `examples/fullstack-nuxt` 与 `examples/fullstack-vinext` 为 `#ciallo.schema` + `*_typed` 强契约并修复各自独立 `openapi.json` + `lib/api.client.ts` 校验；新增旗舰参考示例 `examples/enterprise-fullstack`（串联 `#ciallo.schema` + `SqliteDriver` + `insert_returning` + `with_rollback_db` + `SessionBundle` + `ActuatorBundle` + `OtelBundle` + `App::ws`/`TestClient::ws` + `McpServer` + `SsrBundle`）；新建 [ADR-018](./decisions/018-pipeline-composition-lockfree-context-and-module-decoupling.md) 并同步更新 `docs/decisions/README.md`、`docs/spec/requirements.md` 与 `packages/gen/{SKILL.md,README.mbt.md}`。
