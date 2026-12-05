# unmbt/ciallo 二期深度审计、功能完备化、性能跃升与现代双轨 SSR（Rabbita 纯原生 + QuickJS）架构实施计划

> **审计基线**：`unmbt/ciallo` Commit `218412b`（25 个公开模块 + 3 个私有同源验证示例，共 510 个文件、69,064 行 `.mbt` 代码；一期 `docs/ciallo_optimization_plan.md` 全部事项已收口落盘）。
> **架构红线**：严格遵守 `AGENTS.md` 与 `docs/sdd.md` 约束——保持 Tier 0（`unmbt/webstd`）与各四目标纯核子包零异步、零 I/O 纯洁性；异步底座仅依赖标准库 `moonbitlang/core/async*`；全仓统一 `Int32`/`UInt32`、`T?`、`Nullable[T]`、`Int64String`、`Base64Bytes`；新增 SSR 具象引擎包（纯 MoonBit 零 JS 引擎 [`unmbt/ciallo-ssr-rabbita`](https://github.com/moonbit-community/rabbita) 与基于 [`unmbt/quickjs`](https://mooncakes.io/docs/unmbt/quickjs) 的 `unmbt/ciallo-ssr-qjs`）严格定位于 Tier 2 独立模块，绝不反向污染 Tier 0/1，并完整保留 `native` / `js` / `wasm` 多后端同构部署优势。

## 进度总览（TODO Tracker）

### Sprint 1：P0 细节修补与高危边界加固（正确性 & 安全止血）
- [x] **P0-1** 修复 `ciallo-redis` Native `tls=true` 静默明文发包漏洞、补齐 ACL `username` 认证，并在 Auto-Pipeline 中剥离 RESP3 异步 `Push`（`>`）帧防串包
- [x] **P0-2** 修复 `adapter-native` `server.accept()` 先于 `sem.acquire()` 的句柄泄漏与队头阻塞，补齐 `keep_alive_timeout_ms` / `header_timeout_ms` 防 Slowloris 连接耗尽
- [x] **P0-3** 加固 `adapter-native` 与 `adapter-js` 的 `trust_proxy` 客户端 IP 解析（支持 `trusted_proxy_hops` 右起倒数可信跳与 `real_ip_header`，堵死伪造 `X-Forwarded-For` 首跳绕过限流）
- [x] **P0-4** 修复 `kit-otel` 导出器瞬时失败丢包、低流量无限积压无定时刷出，以及 `OtelBundle` 从阶段 4 起算导致漏计 `Request/Parse/Transform` 耗时与 `404`/`422` Span 耗时归零问题
- [x] **P0-5** 修复 `kit-actuator` `/metrics` 的 OpenMetrics 1.0 与 Prometheus 0.0.4 `# TYPE` 命名分歧，补充按路由维度 `http_request_duration_seconds` 直方图
- [x] **P0-6** 为 `ciallo-migrate` 增加多副本并发迁移分布式锁（PG Advisory Lock）与 `$tag$...$tag$` 美元引号词法切分
- [x] **P0-7** 在 `webstd/http` 补齐 [RFC 6265bis Cookie 前缀规范](https://digital-supporter.net/security/guide/cookie-prefix.php)（`__Host-` / `__Secure-` 大小写不敏感强校验与 RFC Token 字符集检查）

### Sprint 2：P1 全栈核心功能补全（现代 Web 必备基础设施）
- [x] **P1-1** 新增静态资源与内嵌虚拟文件系统能力（`unmbt/ciallo-static`：防穿越安全路径解析、MIME 表、[RFC 9110](https://httpwg.org/specs/rfc9110.html) `ETag`/`If-None-Match` `304`、`Range`/[`If-Range`](https://http.dev/if-range) `206 Partial Content`、预压缩 `.br`/`.gz` 静态直出）
- [x] **P1-2** 新增流式 HTTP 响应压缩微包（`unmbt/ciallo-compress`：`Accept-Encoding` 权重协商、`Vary` 去重合并、最小字节阈值与敏感流防 BREACH 策略）
- [x] **P1-3** 升级 `kit-security` 现代鉴权体系：支持 `EdDSA`（Ed25519）/ `ES256` / `RS256` 非对称 JWT + `SingleFlight` 远程 `JWKS` 自动轮换、`aud` 字符串数组兼容、[Fetch Metadata `Sec-Fetch-Site`](https://developer.mozilla.org/ja/docs/Glossary/Fetch_metadata_request_header) + 表单字段 CSRF 守卫，以及 ChaCha20-Poly1305 加密 `SessionCookie`
- [x] **P1-4** 扩展 `ciallo-gen` 支持带载荷代数数据类型（Tagged Union `enum` 导出 OpenAPI 3.1 `oneOf` + `discriminator`），并在 `ciallo-orm` 补齐批量 `insert_many` / `upsert`（`ON CONFLICT`）执行器与复合键游标分页

### Sprint 3：P2 全链路高并发性能跃升（I/O 复用与热路径减负）
- [x] **P2-1** 根治 `driver-sqlite` 写事务性能瓶颈：复用 `writer_pool` 消除每事务 `open_sqlite_conn` 重开文件与重跑 PRAGMA、在 C Stub 增加 `sqlite3_reset` LRU 预编译缓存、将阻塞式 `busy_timeout` 改造为非阻塞步进 + `@async.sleep` 退避
- [x] **P2-2** 重构 `adapter-native` `NativeHttpClient`：引入按 Origin 隔离的 Keep-Alive 连接池复用，消除每次出站请求重建 TCP + TLS 握手的延迟与端口耗尽风险，并修复同名请求头覆盖与响应 Cookie 扩展属性丢失
- [x] **P2-3** `adapter-native` 入站 Keep-Alive 零子协程热路径优化：将取消注册上提至连接级，消除每个 HTTP 请求创建 `TaskGroup` + `spawn` 子协程 + `active_request_cancels` 哈希表读写的固定开销
- [x] **P2-4** 在 `ciallo/schema` `CompiledSchema` 编译期预构建正则表达式 Thompson NFA 自动机缓存，并对 `Context` 冷门容器字段做惰性初始化瘦身

### Sprint 4：P3 现代化双轨 SSR 架构（`ciallo-ssr` + 零 QuickJS `ciallo-ssr-rabbita` + `ciallo-ssr-qjs`）
- [ ] **P3-1** 新建 `docs/decisions/017-dual-track-ssr-rabbita-and-quickjs.md`，确立「跨端统一编排核 `unmbt/ciallo-ssr`（Tier 1）+ 轨道 A 纯 MoonBit 零 JS 引擎 `unmbt/ciallo-ssr-rabbita`（Tier 2）+ 轨道 B WinterCG QuickJS 引擎 `unmbt/ciallo-ssr-qjs`（Tier 2）」架构
- [ ] **P3-2** 实现三目标同构 `packages/ssr`（`SsrEngine` Trait、`AssetManifest` 内存资产映射、`SsrRouteRules` `Prerender`/`SWR` + `SingleFlight` 缓存、进程内零拷贝 `App::fetch` Loopback 桥接、开发态热更新代理）
- [ ] **P3-3** 实现零 QuickJS 纯 MoonBit 引擎包 `packages/ssr-rabbita`（对接 [`moonbit-community/rabbita`](https://github.com/moonbit-community/rabbita)，提供三目标通用的 `Ciallo Loader + @html.Html::render_to_string + 防 XSS 初始状态注入` 极速同步模式与 Native/Wasm `App::render` 异步 Transcript 水合模式，在 Tier 2 彻底隔离 `moonbitlang/async` 与实验性标记）
- [ ] **P3-4** 直接基于 [`unmbt/quickjs`](https://mooncakes.io/docs/unmbt/quickjs)（`v0.4.0+`）实现 `packages/ssr-qjs`（`unmbt/quickjs@0.4.0` 前置原语已合入 `Wyatex/moonbit-quickjs` 的 `unmbt/release` 并发布；本项聚焦封装 `Pool[QjsWorker]` 运行时池与最小 WinterCG 宿主桥接）
- [ ] **P3-5** 实现单二进制前端资产与字节码打包工具链 `cmd/ciallo-qjs-pack`（与 `packages/ssr-qjs` 锁定同一 `unmbt/quickjs` 版本，将 Nuxt [Nitro](https://nitro.build/docs/configuration) / [Cloudflare Vinext](https://github.com/cloudflare/vinext) / Vite SSR 产物编译为 QuickJS 模块字节码表 + 预压缩静态资产数组；同时支持将 Rabbita `--target js` 客户端产物一键生成 `MemoryAssetSource` 内嵌代码）
- [ ] **P3-6** 提供双轨全栈同源示例：`examples/fullstack-rabbita`（100% 纯 MoonBit 零 JS 引擎单二进制 + CF Workers 同构水合）与 `examples/fullstack-ssr`（Nuxt 4 / Vinext + `unmbt/quickjs`），接入 CI 端到端渲染、流式 Suspense 与脱敏测试
- [ ] **P3-7（Sprint 4 验收通过后回馈上游）** 待 Sprint 4 全部 SSR 功能（含 `packages/ssr-qjs`、`cmd/ciallo-qjs-pack` 与端到端测试）验证稳定后，再从个人 fork [`Wyatex/moonbit-quickjs`](https://github.com/Wyatex/moonbit-quickjs) 的纯上游兼容分支 `feat/ssr-runtime-primitives`（保留 `justjavac/quickjs` 包名，支持维护者直接编辑 PR）按需拆分为小粒度 PR 回馈至上游 [`justjavac/moonbit-quickjs`](https://github.com/justjavac/moonbit-quickjs)（① 单调时钟超时中断；② 字节码编解码 + 模块命名空间 + 字节码 ESM 加载器；③ 二进制缓冲 + `Value::call` + `PromiseCapability` + `Value` 级宿主回调）

## 一、全景审计摘要：一期收口后的深水区问题矩阵

一期优化计划已将 `unmbt/ciallo` 的主干契约、三大 SQL 驱动、Redis 与双纪元 MCP 协议栈打磨成型。本次针对 Commit `218412b` 全部 55 个 `moon.pkg` 的逐行复盘，重点挖掘了**跨层隐蔽边界缺陷、现代全栈基础设施空白、底层 C/网络 I/O 热路径损耗**三大维度的深水区改进点：

| 优先级 | 演进域 | 定位模块与精确代码位置 | 核心问题诊断 | 实施收益量化预期 |
| :--- | :--- | :--- | :--- | :--- |
| **P0** | **传输安全与协议串帧** | `redis/client/{tcp_transport.mbt:48, client.mbt:101,184}` | `tls=true` 在 Native 被完全忽略导致密码明文裸奔；ACL 写死 `"default"`；RESP3 异步 `Push` 帧导致 Auto-Pipeline 响应整体错位串台 | 100% 修复云端托管 Redis/Valkey TLS 与 ACL 连接能力，根除高并发串数据事故 |
| **P0** | **连接生命周期与反代防伪** | `adapter-native/server.mbt:325,667,878`、`adapter-js/fetch_bridge.mbt:241` | `accept()` 在 `sem.acquire()` 之前导致满载取消泄漏 FD；空闲 Keep-Alive 与读头无超时可被 1024 空连接打死；`trust_proxy` 取 `X-Forwarded-For` 首跳可被客户端伪造绕过限流 | 抵御 Slowloris 慢速攻击与 IP 伪造攻击，高负载停机零句柄泄漏 |
| **P0** | **可观测性与迁移一致性** | `kit-otel/{exporter.mbt:70, bundle.mbt:110}`、`kit-actuator/metrics.mbt:185`、`migrate/runner.mbt:251,343` | OTLP 导出失败直接丢弃且无定时刷出；Span 漏计前 3 阶段且错误请求耗时为 `0`；Prometheus `# TYPE` 家族名不匹配；多实例启动迁移无分布式锁且 `$tag$` 切分破碎 | 监控指标 100% 被标准 Prometheus/OTel 采集，K8s 多副本滚动发布零迁移冲突 |
| **P1** | **现代 Web 与 SSR 基建拼图** | 新增 `kit-static`、`kit-compress`；扩展 `kit-security`、`gen`、`orm` | 全仓尚无静态文件/VFS 服务、无 `ETag`/`304`/`Range 206`、无 `gzip`/`br` 压缩、JWT 仅支持对称 `HS256` 无 `JWKS`、CSRF 不支持表单与 `Sec-Fetch-Site`、`schema_gen` 不支持带载荷枚举 ADT | 补齐从纯 API 框架迈向现代全栈/SSR 框架的全部 HTTP 语义与企业级 OIDC 鉴权拼图 |
| **P2** | **底层 I/O 与协程热路径提速** | `driver-sqlite/driver.mbt:306`、`adapter-native/{http_client.mbt:121, server.mbt:713}`、`schema/compiled_schema.mbt:69` | SQLite 每事务重开 DB 文件重跑 PRAGMA 且无预编译缓存；Native 出站 HTTP 每次新建客户端零复用；入站每请求固定孵化子协程与写 Map；正则未在编译期转 NFA | SQLite 写事务吞吐预计提升 **5x–10x**，出站 HTTPS 延迟降低 **60%+**，入站热路径分配再降 **30%+** |
| **P3** | **现代化双轨 SSR 与单文件打包** | 新增 `packages/ssr` + `packages/ssr-rabbita` + `packages/ssr-qjs` + `cmd/ciallo-qjs-pack` | 既缺少零 JS 虚拟机的纯 MoonBit（Rabbita）同构 SSR 接入方案，也缺少主流前端框架（Nuxt / Next-Vinext / Vite SSR）字节码单二进制内嵌宿主 | Rabbita 纯原生机器码直出 **< 50µs**（零 JS 引擎增量）；QuickJS 轨单二进制冷启动 **< 2ms**、引擎增量仅 **~500KB**，双轨均与 Cloudflare Workers/Bun 100% 同构 |

## 二、细节修补与高危边界加固方案（P0 生产阻断项）

### 2.1 `ciallo-redis`：补齐 Native TLS、ACL 用户名与 RESP3 Push 帧隔离（P0-1）

- **源码定位**：
  1. `packages/redis/client/tcp_transport.mbt:48-64`：`RedisConfig` 暴露了 `tls~ : Bool = false`，但 `open_tcp_transport` 仅调用 `@socket.Tcp::connect_to_host`，完全忽略 `config.tls`，开启 `tls=true` 连接云端 Redis 时在无加密通道上直接发送明文 `AUTH`。
  2. `packages/redis/client/client.mbt:11-20, 97-112`：`RedisConfig` 缺少 `username : String?` 字段，`HELLO 3 AUTH` 硬编码 `"default"`，`RESP2` 分支亦不支持双参数 `AUTH <username> <password>`。
  3. `packages/redis/client/client.mbt:181-200`：默认启用 `protocol_version = 3`（RESP3），但 `drive_flush_loop` 假定 `transport.recv_resp()` 返回的每一帧都严格对应 `batch[i]`。一旦服务端推送 RESP3 Out-of-Band `Push` 帧（`RespValue::Push(_)`，如客户端缓存失效通知或集群拓扑广播），当前与后续所有并发协程收到的返回值将整体错位一格。
- **实施方案**：
  1. 参照 `packages/driver-pg/tls_native.mbt` 模式，在 `packages/redis/client` 新增 `tls_native.mbt`（`#cfg(target="native")`），当 `config.tls == true` 时通过 `@tls.Tls::client(tcp, host=config.host, sni=true)` 升级加密传输；在 `--target wasm` 下若 `config.tls == true` 显式抛出 `DataError::ConnectionFailed("TLS is not supported on Wasm raw socket; use JS/Edge or TLS proxy")` 严禁静默降级明文。
  2. 在 `RedisConfig::RedisConfig` 增加可选参数 `username? : String`（默认 `None`，连接 `HELLO 3` 时回退 `"default"`）。
  3. 在 `RedisClient` 增加可选 `on_push : ((Array[@resp.RespValue]) -> Unit)?` 回调，并在 `drive_flush_loop` 读取响应时循环过滤 `RespValue::Push(items)`：
     ```moonbit
     async fn RedisClient::recv_command_reply(
       self : RedisClient,
     ) -> @resp.RespValue raise @codec.DataError {
       for ;; {
         let frame = self.transport.recv_resp()
         match frame {
           @resp.RespValue::Push(items) =>
             match self.on_push {
               Some(cb) => cb(items)
               None => ()
             }
           other => return other
         }
       }
     }
     ```

### 2.2 `adapter-native`：修正连接信号量顺序与补齐空闲/读头超时（P0-2）

- **源码定位**：`packages/adapter-native/server.mbt:3-40, 666-672, 878-885`
- **根因分析**：
  1. `server.mbt:878-879` 先执行 `let conn = server.accept()` 再执行 `sem.acquire()`。当并发连接满额（`max_connections = 1024`）时，第 1025 个连接已被从内核全连接队列取出但阻塞在 `sem.acquire()`；若此时服务收到 `SIGTERM` 取消，该连接尚未进入 `handle_connection` 的 `defer conn.close()` 作用域，直接造成套接字文件描述符泄漏。
  2. `server.mbt:667` 的 `conn.read_request()` 无任何超时包裹。攻击者只需建立 1024 个只连不发的空闲 TCP 连接（或发送半截 HTTP Header 的 Slowloris 请求），即可永久占满 `sem` 配额令整个服务拒绝响应。
- **实施方案**：
  1. 将信号量获取前置到 `accept()` 之前：`sem.acquire()` -> `errdefer sem.release()` -> `let conn = server.accept()`，让超出 `max_connections` 的突发连接留在操作系统内核 `SOMAXCONN` 队列中自然排队。
  2. 在 `NativeServerOptions` 新增 `keep_alive_timeout_ms~ : Int32 = 65_000`（需略大于主流负载均衡器 Nginx/ALB 默认 60s Keep-Alive）与 `header_timeout_ms~ : Int32 = 15_000`；在 `handle_connection` 第 1 次读取请求头使用 `header_timeout_ms`，后续复用轮次使用 `keep_alive_timeout_ms` 包裹 `@async.with_timeout_opt(timeout, () => conn.read_request())`，超时平滑关闭空闲连接并释放 `sem`。

### 2.3 `adapter-native` & `adapter-js`：反代可信跳数与防伪真实 IP 提取（P0-3）

- **源码定位**：`packages/adapter-native/server.mbt:319-367`、`packages/adapter-js/fetch_bridge.mbt:241-285`
- **根因分析**：当前 `trust_proxy = true` 时直接截取 `X-Forwarded-For` 的**第一个逗号前元素**（最左端跳）。在标准单层反代（如 Nginx `proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;` 或 AWS ALB）下，客户端伪造请求头 `X-Forwarded-For: 8.8.8.8` 后，后端收到的头为 `8.8.8.8, <真实攻击者IP>`，取首跳会导致 `kit-resilience` 的 IP 限流器被 100% 绕过。
- **实施方案**：
  1. 在 `NativeServerOptions` 与 `JsServeOptions` 新增 `trusted_proxy_hops~ : Int32 = 1` 与 `real_ip_header? : String`（支持边缘平台如 `CF-Connecting-IP`、`Fly-Client-IP`、`X-Real-IP` 最高优先级精确读取）。
  2. 解析 `X-Forwarded-For` 与 `Forwarded` 链时拆分为数组 `hops`，当 `trusted_proxy_hops > 0` 时从右向左跳过 `trusted_proxy_hops - 1` 个受控代理节点（即取 `hops[max(0, hops.length() - trusted_proxy_hops)]`），彻底免疫客户端左侧伪造注入。

### 2.4 `kit-otel`：可靠批量导出、定时刷出与全阶段 Span 计时修正（P0-4）

- **源码定位**：`packages/kit-otel/exporter.mbt:3-87`、`packages/kit-otel/bundle.mbt:107-151`
- **根因分析**：
  1. `OtlpBatchExporter::flush` 在发送前直接 `self.pending.clear()`，网络抖动失败时整批 Span 永久丢失；且没有后台定时刷出协程与 `max_queue_size` 上限，低 QPS 服务不到 32 条请求永不发包，Collector 宕机时若只调用 `enqueue` 则无限增长。
  2. `OtelBundle::install` 在 `on_before_handle`（阶段 4）才写入 `span_start_key`：正常请求丢失阶段 1–3（含大请求体读取与 Schema 校验）耗时；而在阶段 1–3 报错（`400`/`413`/`422`）或未匹配路由（`404`/`405`）时，因未经过阶段 4，回退 `self.clock.now_micros()` 导致错误 Span 耗时全部显示为 `0 µs`。
- **实施方案**：
  1. 在 `OtelBundle::install` 将 `ctx.set(span_start_key, self.clock.now_micros())` 前移至根级 `app.on_request`（阶段 1 入口），覆盖 100% 正常、早退与异常请求真实端到端耗时。
  2. 为 `OtlpBatchExporter` 增加 `max_queue_size~ : Int32 = 2048`（满额丢弃最旧 Span 并递增 `dropped_count` 指标）与 `flush_interval_ms~ : Int32 = 5000`；在 `Lifecycle::on_start` 启动可取消后台定时刷出协程，`on_stop` 先取消定时器再执行带单次退避重试的最终 `flush()`。

### 2.5 `kit-actuator` & `migrate` & `webstd/cookie` 标准合规加固（P0-5 ~ P0-7）

1. **`kit-actuator` 双格式指标协商与路由直方图（P0-5）**：
   - 修正 `packages/kit-actuator/metrics.mbt:184-188`：根据请求 `Accept` 头区分 OpenMetrics 1.0（`application/openmetrics-text; version=1.0.0; charset=utf-8`，带 `# EOF`）与 Prometheus Text 0.0.4（`text/plain; version=0.0.4; charset=utf-8`，`# TYPE ciallo_http_requests_total counter` 且省略 `# EOF`）。
   - 将单实例 `http_duration` 升级为按 `method` + 低基数 `route`（未命中固定归一为 `"<unmatched>"`）分桶的 `Map[String, HistogramData]`，直接支撑 Grafana 按接口统计 P95/P99 延迟。
2. **`ciallo-migrate` 分布式迁移锁与 `$tag$` 解析（P0-6）**：
   - 在 `packages/migrate/runner.mbt` 的 `apply_migrations` 与 `rollback_migrations` 入口，当 `driver.dialect() == Postgres` 时使用事务外会话级或专用锁连接执行 `SELECT pg_advisory_lock(7283945102938475109)`（`defer` 保底 `pg_advisory_unlock`），防止多 Pod 同时滚动启动争抢 DDL。
   - 升级 `split_sql_statements`（`runner.mbt:180-272`）：当扫描到 `$` 时识别完整 `$[A-Za-z_][A-Za-z0-9_]*$` 标签直至配对闭合标签，完美支持 PostgreSQL PL/pgSQL 触发器与存储过程迁移脚本。
3. **`webstd/http` Cookie 前缀与 Token 合规校验（P0-7）**：
   - 在 `packages/webstd/http/cookie.mbt:87-107` 严格落实 [RFC 6265bis 第 4.1.3 与 5.4 节](https://digital-supporter.net/security/guide/cookie-prefix.php)：对 `cookie.name.to_lower()` 检查——若以 `"__host-"` 开头，强制要求 `cookie.secure == true && cookie.path == Some("/") && cookie.domain.unwrap_or("").is_empty()`；若以 `"__secure-"` 开头，强制要求 `cookie.secure == true`；同时按 [RFC 9110 Token 语法](https://httpwg.org/specs/rfc9110.html) 校验 `cookie.name` 禁止分隔符 `()<>@,;:\"/[]?={}`，杜绝前缀绕过与解析歧义。

## 三、全栈核心功能补全方案（P1 现代 Web 基础设施）

### 3.1 静态资源服务与内嵌资产虚拟文件系统 `unmbt/ciallo-static`（P1-1）

当前 `ciallo` 专注纯 API 载荷，尚无静态文件分发与前端构建产物托管能力。新增轻量模块 `packages/kit-static`（`unmbt/ciallo-static`），同时服务于传统静态目录托管与后续第四章的 SSR 前端静态产物单二进制内嵌：

- **双后端统一抽象 `AssetSource` Trait**：
  - `MemoryAssetSource`（四目标纯核）：基于编译期生成的不可变 `Map[String, EmbeddedAsset]`（含原始字节、预压缩 `br_bytes`/`gzip_bytes`、预计算的强 `ETag` `"\"sha256-...\""` 与 MIME 类型），零磁盘 I/O 微秒级响应。
  - `FsAssetSource`（Native `@fs` / Node & Bun `fs`）：运行时目录挂载，内置路径规范化守卫（拒绝 `\0`、`\`、解码后含 `..` 段或软链接越出根目录）。
- **完整 [RFC 9110](https://httpwg.org/specs/rfc9110.html) 条件请求与分片传输**：
  - 支持 `If-None-Match`（弱/强 ETag 列表匹配返回 `304 Not Modified`）与 `If-Modified-Since`。
  - 支持单段 `Range: bytes=start-end` 与 [`If-Range`](https://http.dev/if-range) 校验（命中返回 `206 Partial Content` + `Content-Range: bytes start-end/total`；越界返回 `416 Range Not Satisfiable`），支撑前端音视频、Wasm 模块与大型分包断点续传。
  - 内置指纹资产缓存策略：对 `/_nuxt/*`、`/_next/static/*`、`/assets/*` 自动注入 `Cache-Control: public, max-age=31536000, immutable`。

### 3.2 流式响应压缩微包 `unmbt/ciallo-compress`（P1-2）

- **能力设计**：作为 `CapabilityBundle` 挂载于阶段 7 `MapResponse`：
  1. 解析 `Accept-Encoding`（支持 `q=` 权重排序：`br > gzip > deflate > identity`）。
  2. **智能跳过矩阵**：自动跳过响应体 `< 1024 Bytes`、已含 `Content-Encoding`、`Cache-Control: no-transform`、`text/event-stream`（或对 SSE 采用每事件 `Z_SYNC_FLUSH` 可选模式）、以及图片/音视频/Wasm 等高熵二进制 MIME。
  3. **安全的 `Vary` 合并**：提供 `Headers::append_vary("Accept-Encoding")` 辅助函数（同步复用于 `kit-security` 的 `CORS` 与 `CSRF`），确保同一响应头不会重复追加多个 `"Origin"` 或 `"Accept-Encoding"`。
  4. **跨端实现**：`--target js` 零依赖桥接 Web 标准 `CompressionStream("gzip" | "deflate")`；`--target native` 通过轻量 C Stub（或纯 MoonBit DEFLATE）实现缓冲与流式 `ByteStream` 压缩。

### 3.3 `kit-security` 现代 OIDC 鉴权、Fetch Metadata CSRF 与加密 Session（P1-3）

面向全栈与 SSR 场景，对 `packages/kit-security` 做三项关键升级：

1. **非对称 JWT（`EdDSA` / `ES256` / `RS256`）与远程 `JWKS` 自动发现**：
   - 修复 `JwtClaims::from_json_value`（`jwt.mbt:85-96`）：支持 `aud` 为单字符串或 `Array[String]`，并对 `exp`/`nbf`/`iat` 复用安全 `Int64` 边界提取。
   - 新增 `JwksVerifier`：结合 `@runtime.HttpClient` + `SingleFlight` 拉取并缓存 OIDC 提供商（Auth0 / Clerk / Supabase / Keycloak）的 `/.well-known/jwks.json`，遇到未知 `kid` 时带最小冷却间隔（如 30s 防击穿）自动刷新公钥集；JS 端直接调用 Web Crypto `crypto.subtle.verify`，Native 端对接纯 MoonBit Ed25519/P-256 或系统 TLS 原语。
2. **SSR 友好的多层 CSRF 防御（[MDN Fetch Metadata](https://developer.mozilla.org/ja/docs/Glossary/Fetch_metadata_request_header) + 签名表单令牌）**：
   - 现代 SSR 框架（Next Server Actions / SvelteKit Form Actions / Nuxt Form POST）大量依赖原生 `<form method="POST">` 渐进增强，无法强制要求前端 JS 设置 `X-CSRF-Token` 请求头。
   - 升级 `CsrfBundle` 采用双层现代模型：
     - **第一层（零状态浏览器元数据守卫）**：优先检查 `Sec-Fetch-Site`（若为 `"same-origin"` 或 `"none"` 且 `Origin` 与当前 Host/允许列表一致则直接放行；若为 `"cross-site"` 且不在白名单则立即 `403` 拦截），并注入 `Vary: Sec-Fetch-Site`。
     - **第二层（HMAC 签名 Double-Submit 回退）**：针对旧客户端或缺失 `Sec-Fetch-Site` 的请求，使用服务端密钥签发 `__Host-csrf` Cookie（`HMAC-SHA256(secret, session_id + ":" + random_nonce)`），同时支持从 `X-CSRF-Token` 请求头或 `application/x-www-form-urlencoded` / `multipart/form-data` 的 `_csrf` 隐藏字段读取校验，彻底堵死子域 Cookie Tossing 与无 `Origin` 头绕过漏洞（修复 `http_guards.mbt:289`）。
3. **无状态 AEAD 加密 `SessionBundle`**：
   - 基于 `webstd/crypto` 已有的 `ChaCha20` + Poly1305（或 HMAC-SHA256 Encrypt-then-MAC）实现支持密钥轮换（`keys : Array[Secret[Bytes]]`）的 `__Host-session` 加密 Cookie 提取器，让 SSR 页面无需每次查库即可安全读取登录态。

### 3.4 `ciallo-gen` 标签联合体（Tagged Union）与 ORM 批量写入（P1-4）

1. **`#ciallo.schema` 支持带载荷枚举（Tagged Union ADT）**：
   - 扩展 `packages/gen/schema_gen.mbt:65-69` 的 `ParsedKind`，新增 `TaggedEnum(tag_field~ : String, variants~ : Array[ParsedVariant])`（默认匹配 MoonBit `#derive(ToJson, FromJson)` 的标准枚举布局或 `#ciallo.serde(tag = "type")` 扁平判别字段），生成 `SchemaNode::Union` 并在 `ciallo/openapi` 中输出标准 OpenAPI 3.1 `oneOf` + `discriminator.propertyName`，让 `eden --target ts|mbt` 直接生成 TypeScript 可辨识联合类型（`type Event = { type: "created"; ... } | { type: "deleted"; ... }`）。
2. **`ciallo-orm` 批量 `insert_many` / `upsert` 与多列游标分页**：
   - 在 `packages/orm/query` 与 `orm_gen` 为实体生成 `insert_many(items : Array[NewUser], batch_size~ : Int32 = 500)`（自动按方言参数上限拆批：SQLite 32766 参数上限 / PG 65535 参数上限）与强类型 `upsert(conflict_cols~, update_cols~)`。

## 四、全链路高并发性能跃升方案（P2 热路径深挖）

### 4.1 根治 `driver-sqlite` 写事务重开句柄、零预编译缓存与事件循环阻塞（P2-1）

- **源码定位**：`packages/driver-sqlite/driver.mbt:291-317`、`packages/driver-sqlite/native_conn.mbt:269-274`、`packages/driver-sqlite/sqlite/sqlite_stub.c:128-198`
- **三大性能瓶颈剖析**：
  1. **每事务重开文件**：`SqliteDriver::begin_tx`（`driver.mbt:306`）在已持有 `acquire_tx_lock()` 互斥锁的情况下，没有借用已预热的 `self.writer_pool` 连接，而是每次调用 `open_sqlite_conn(self.config, false)` 重新执行 `sqlite3_open_v2`、重新设置 4 条 `PRAGMA`（含昂贵的 `journal_mode = WAL` 文件头检查），提交后再 `sqlite3_close_v2`！这导致写事务吞吐量被磁盘元数据系统调用严重拖累。
  2. **零 Statement 缓存**：`SqliteConn::query_rows` 与 `execute` 每次都重新调用 `sqlite3_prepare_v2` 编译 SQL 语法树并立即 `sqlite3_finalize`。
  3. **C 级同步睡眠卡死单线程协程调度器**：当 `PRAGMA busy_timeout = 5000` 遇到外部进程短时写锁时，C 函数 `sqlite3_step` 会在操作系统线程内同步 `usleep`，导致整个 Native 进程的所有并发 HTTP / SSE / Redis 协程在等待期间全部冻结。
- **实施方案**：
  1. **写事务直接租借 `writer_pool`**：将 `SqliteTx` 改为持有 `@pool.Lease[SqliteConn]`（由 `self.writer_pool.acquire()` 获取）；`commit()` 成功时正常归还租约至 `writer_pool`，若 `ROLLBACK` 失败则调用 `lease.mark_tainted()` 驱逐重建。单测预期文件型 SQLite 事务 QPS 提升 **5x–10x**。
  2. **连接内 `SqliteStmtCache`（LRU 64 条）**：在 `sqlite_stub.c` 暴露 `ciallo_sqlite_reset_and_clear(CialloSqliteStmt *sh)`（调用 `sqlite3_reset(stmt)` + `sqlite3_clear_bindings(stmt)`），在 `SqliteConn` 维护 `StmtLruCache`（驱逐或关闭连接时才调用 `ciallo_sqlite_finalize`）。
  3. **协作式异步 Busy 退避**：Native 侧不在 C 层设置阻塞式 `busy_timeout`，而是在 `SqliteConn` 循环中当 `c_sqlite_step` 返回 `SQLITE_BUSY` / `SQLITE_LOCKED` 时，在 MoonBit 层比较剩余超时预算并调用 `@async.sleep(backoff_ms)`（`1ms -> 2ms -> 5ms -> 10ms` 指数退避），把 CPU 完全让还给其他 HTTP 请求协程。

### 4.2 `adapter-native` `NativeHttpClient` Keep-Alive 连接池化（P2-2）

- **源码定位**：`packages/adapter-native/http_client.mbt:106-137`
- **根因分析**：`send_once` 每发一个请求都执行 `let client = @std_http.Client::Client()` 并在读完响应后立即 `client.close()`，无法复用底层 HTTP/1.1 Keep-Alive 与 TLS 会话，高并发调用下游微服务或 OTLP Collector 时每次损耗 2–3 个网络 RTT 且极易打满本地临时端口（`TIME_WAIT`）。同时第 118 行 `std_headers[CaseInsensitiveString(pair.0)] = pair.1` 会覆盖多值同名请求头，第 74–84 行 `std_cookie_to_webstd` 丢失了响应 `Set-Cookie` 中的 `SameSite` 与 `Partitioned` 属性。
- **实施方案**：
  1. 基于 `@ciallo_data/pool`（或在 `adapter-native` 内置轻量按 `origin` 分桶的空闲连接表 `Map[String, Array[IdleClientEntry]]`，默认每 Origin 最大 16 空闲连接、空闲存活 60s）复用 `@std_http.Client`。
  2. 修复请求头多值折叠（`cookie` 用 `"; "` 拼接，其余标准头用 `", "` 拼接）并补全 `std_cookie_to_webstd` 对 `c.extensions` 中 `SameSite=*` 与 `Partitioned` 的解析。

### 4.3 `adapter-native` 入站请求零协程派发热路径与 `CompiledSchema` NFA 预编译（P2-3 & P2-4）

1. **连接级取消替代每请求 `TaskGroup`（P2-3）**：
   - 在 `packages/adapter-native/server.mbt:713-730` 中，当前在 Keep-Alive 循环内每处理一个 HTTP 请求都要构造一次 `@async.with_task_group`、`spawn` 一个子协程并读写 `state.active_request_cancels` 字典。
   - **优化路径**：当 `options.request_timeout_ms is None`（默认常态）且无后台 `wait_until` 任务时，直接在当前连接协程内执行 `app.fetch`，将取消回调按 `conn_id` 在 `handle_connection` 入口注册一次（维护连接当前状态 `Idle | InFlight`），仅当实际调用了 `exec_ctx.wait_until` 时才懒加载创建 `TaskGroup`。这使得纯 JSON/缓存命中路由在 Keep-Alive 连接上实现**每请求零协程创建、零哈希表增删**。
2. **`CompiledSchema` 编译期预构建 Thompson NFA（P2-4）**：
   - 在 `packages/ciallo/schema/compiled_schema.mbt:22-27` 中，将 `CompiledNode::String` 的 `pattern : String?` 升级为 `compiled_pattern : CompiledPattern?`（在 `App::freeze()` 编译路由计划时一次性将正则表达式解析为不可变 NFA 状态数组），彻底消除请求期字符串正则重复解析开销。

## 五、现代化双轨 SSR 架构设计：Rabbita 纯原生直出与 QuickJS 字节码引擎（P3 专项设计）

针对两大核心全栈架构命题：
1. **“MoonBit 官方生态前端框架 [`rabbita`](https://github.com/moonbit-community/rabbita) 是否支持 SSR？能否完全不用 QuickJS 接入 `ciallo`？”**
2. **“面向主流 Vue/React 生态（Nuxt.js / Next.js），如何通过 [`unmbt/quickjs`](https://mooncakes.io/docs/unmbt/quickjs) 将前端产物转成字节码打包进 Native 单二进制？”**

经过对 `moonbit-community/rabbita@0.18.0` 与 `unmbt/quickjs@0.3.x` 源码的逐行实证，给出统一在 `unmbt/ciallo-ssr` 底座之上的**双轨互补 SSR 落地蓝图**。

### 5.1 核心架构研判：双轨互补定位与五大工程边界

**结论：`ciallo` 应当以同一套平台中立 `SsrEngine` 抽象同时提供「零 JS 引擎纯 MoonBit 轨道（`ciallo-ssr-rabbita`）」与「主流 TS/JS 生态内嵌轨道（`ciallo-ssr-qjs`）」，并严守以下五条工程边界：**

| 关键设计决策维度 | 错误路线（高维护黑洞 / 架构冲突） | `ciallo` 推荐路线（优雅、高性能、跨端同构） | 核心技术依据与源码实证 |
| :--- | :--- | :--- | :--- |
| **1. 纯 MoonBit UI 路线（Rabbita）** | 误以为前端 UI 只能跑在浏览器 JS 里，给 Rabbita 也套一层 QuickJS 虚拟机去渲染 | **零 QuickJS 双目标同源编译（`unmbt/ciallo-ssr-rabbita`）**：同一份 `.mbt` 视图包在服务端直接编译为 **Native 机器码 / Wasm** 进程内直出 HTML；在浏览器端编译为 `--target js` 静态包水合，前后端直接共享 `#ciallo.schema` MoonBit DTO | [`moonbit-community/rabbita@0.18.0`](https://github.com/moonbit-community/rabbita) 已声明 `supported_targets = "js+native+wasm"`，原生提供全目标同步 `@html.Html::render_to_string` 与 `native+wasm` 异步 `App::render` + 浏览器 `App::hydrate` |
| **2. Rabbita 运行时与异步底座隔离** | 在 `ciallo` 核心直接引入 `rabbita/server`（强耦合 `moonback`）或无隔离混跑 `moonbitlang/async` 与 `core/async` 双事件循环 | 独立为 Tier 2 包 `unmbt/ciallo-ssr-rabbita`（仅引 `rabbita` 与 `rabbita/html`，**绝不导入** `rabbita/server`）；主推 **「Ciallo Loader 进程内取数 + `@html.Html::render_to_string` 同步直出 + 内联初始状态 JSON」**，可选支持 Native/Wasm `App::render` | 既彻底规避 `moonbitlang/async` 与 `core/async` 双事件循环摩擦及 `rabbita/http` 本机 TCP 回环开销，又绕开 `App::render` 当前 `#cfg(not(target="js"))` 限制，使 Rabbita SSR 在 **Native + CF Workers (`js`) + Wasm** 三端 100% 通用 |
| **3. 主流 TS/JS 框架对接契约** | 在 QuickJS C 层模拟整套 Node.js API（`node:fs`、`node:http`、`node:vm`、`node:crypto`）去直接跑 `next start` | 统一锁定 **WinterTC / WinterCG 标准 Fetch Handler**（`export default { async fetch(req, env, ctx): Promise<Response> }`）作为唯一宿主契约 | **Nuxt 3/4** 原生基于 [Nitro](https://nitro.build/docs/configuration) + [`unenv`](https://blog.cloudflare.com/more-npm-packages-on-cloudflare-workers-combining-polyfills-and-native-code/) 可直接编译出零 Node 依赖的 WinterCG ESM 包；**Next.js** 应用通过 [Cloudflare Vinext](https://github.com/cloudflare/vinext) 同样编译为纯 WinterCG Fetch 产物；SvelteKit、Astro、SolidStart、[HonoX](https://hono.dev/docs/getting-started/cloudflare-workers-vite) 开箱即用 |
| **4. JS 引擎选型与无 JIT 提速** | 在 `ciallo` 仓内重复 vendor QuickJS C 源码，且单实例串行跑 VDOM 并发本地 TCP 请求 | 直接依赖 **[`unmbt/quickjs`](https://mooncakes.io/docs/unmbt/quickjs)**（内置 `compat/msvc_compat.h` 全平台适配且无 `quickjs-libc` 系统权限）；配合 **① 进程内 `env.CIALLO.fetch` 零网络内调 + ② `Pool[QjsWorker]` 多实例池 + ③ `SWR` + `SingleFlight` 缓存** | 开箱匹配 Windows（MSVC/GCC/Clang）+ Linux + macOS `moon build --target native` 零外部库安装；缓存命中时 100% 走 MoonBit 原生内存（`< 50µs`） |
| **5. 字节码打包与跨端同构** | 业务代码直接耦合 QuickJS API，导致项目无法再编译到 `--target js`（Cloudflare Workers / Bun） | **双层包解耦**：上层 `unmbt/ciallo-ssr`（三目标抽象层）+ 下层 Tier 2 引擎（`ciallo-ssr-rabbita` / `ciallo-ssr-qjs`）；JS 目标下 TS/JS 框架零开销走宿主 V8/JSC 原生 `import()` | 既兑现 Native“前端产物 + 静态资源 = 单个 `.exe`/ELF 二进制”的极致分发体验，又 100% 保住 `ciallo` 一套代码同时部署 Cloudflare Workers 的核心壁垒 |

> **关于 QuickJS 字节码安全与版本锁定的重要工程提醒**：根据 [QuickJS 官方安全模型](https://github.com/wasmerio/quickjs/security)，`JS_ReadObject(..., JS_READ_OBJ_BYTECODE)` 假定字节码完全可信且与引擎内部操作码版本严格绑定；同时如 [QuickJS-NG Issue #977](https://github.com/quickjs-ng/quickjs/issues/977) 所述，`JS_WriteObject` 序列化完整 ES Module 最稳妥（不宜单独序列化裸闭包函数）。因此 `packages/ssr-qjs` 与构建期 CLI `cmd/ciallo-qjs-pack` 必须锁定**同一版本的 `unmbt/quickjs` 依赖**来编译和加载前端 `.mjs` 模块字节码，彻底杜绝外部 `qjsc` 版本不一致导致的崩溃。

### 5.2 模块分层拓扑设计（严守 Tier 0/1/2 依赖治理）

在根 `moon.work` 新增三个公开 SSR 模块（1 个 Tier 1 抽象核 + 2 个互不依赖的 Tier 2 按需引擎）与两个全栈同源示例，严格保持 `unmbt/webstd` 与 `unmbt/ciallo` 零膨胀：

1. **`packages/ssr` → `unmbt/ciallo-ssr`（Tier 1 · 支持 `native` / `js` / `wasm` 三目标）**
   - **定位**：平台与前端框架双中立的现代 SSR 编排核心，仅依赖 `unmbt/webstd`、`unmbt/ciallo`、`unmbt/ciallo-static`、`unmbt/ciallo-data`（`SingleFlight`）。
   - **核心职责**：
     - 定义统一 `SsrEngine` Trait：`async fn render(Self, req : @http.Request, ctx : SsrRenderContext) -> @http.Response raise SsrError`（`ciallo-ssr-rabbita` 与 `ciallo-ssr-qjs` 均实现该 Trait，共享全部下游路由规则与缓存基建）。
     - **静态与动态分流管线**：优先匹配内嵌/磁盘静态资产（`/_rabbita/*`、`/_nuxt/*`、`/_next/static/*`、`/favicon.ico` 走 `ciallo-static` 直出 `ETag`/`304`/`br`），API 前缀（`/api/*`、`/_mcp`、`/openapi.json`）走 MoonBit 原生 9 阶段路由，页面请求交由 `SsrBundle` 调度。
     - **Nitro 风格 `SsrRouteRules`**：按 `UrlPattern` 配置路由级渲染策略——`Prerender`（构建期静态 HTML）、`Swr(ttl_secs~, stale_while_revalidate_secs~)`（基于 `@runtime.KvStore` + `SingleFlight` 实现毫秒级响应与后台 `exec_ctx.wait_until` 静默再生）、`Dynamic`（实时 SSR，自动透传 `Set-Cookie` 与流式 `Body::Stream`）、`Spa`（直出壳 HTML）。
     - **进程内 Loopback RPC 桥接**：向 SSR 引擎暴露 `dispatch_internal(req : @http.Request) -> @http.Response` 回调，自动继承外层请求的 W3C `traceparent`、`Cookie` 与 `Authorization` 请求头，SSR 内部数据请求直接在内存调用 `app.fetch` 零序列化往返。
     - **开发态 HMR 桥接（`DevProxyEngine`）**：开发阶段支持代理至 `warren dev` / [Vite 6 `FetchableDevEnvironment`](https://vite.dev/guide/api-environment-frameworks) / `nuxt dev` / `vinext dev` 享受毫秒级热更新；生产构建切换为内嵌原生引擎。
     - **JS / Edge 目标零开销适配器（`JsNativeModuleEngine`）**：在 `--target js` 下直接桥接 Cloudflare Workers / Bun / Node 导入的前端 ESM `entry.fetch(jsReq, env, ctx)`，在 V8 / JavaScriptCore JIT 上满速运行。

2. **`packages/ssr-rabbita` → `unmbt/ciallo-ssr-rabbita`（Tier 2 · 支持 `native` / `js` / `wasm` 三目标的纯 MoonBit 零 QuickJS 引擎）**
   - **定位**：100% 纯 MoonBit 全栈同构渲染桥接包，仅导入 `moonbit-community/rabbita` 与 `moonbit-community/rabbita/html`（**不导入** `rabbita/server`，零 `moonback` 依赖，零 QuickJS/C 依赖）。
   - **核心职责**：
     - 提供三目标通用的 **`RabbitaPageEngine`**（基于 Ciallo 强类型异步 Loader + `@html.Html::render_to_string` 同步 VDOM 序列化 + 防 XSS 转义初始状态 `<script id="__ciallo_state__" type="application/json">` 注入）。
     - 在 `#cfg(not(target="js"))`（`native` + `wasm`）下可选提供 **`RabbitaAppEngine`**（封装 `rabbita` 原生 `@rabbita.App::render(url~, head~, timeout~)`，自动生成 `<script id="__rabbita_transcript__">` 对接客户端 `App::hydrate()`），并在包内局部消化 `-alert_unstable`，确保上层业务工程 `moon check --deny-warn` 零警告通过。

3. **`packages/ssr-qjs` → `unmbt/ciallo-ssr-qjs`（Tier 2 · `--target native` 专属 QuickJS SSR 引擎 + 字节码打包 CLI）**
   - **定位**：基于 [`unmbt/quickjs`](https://mooncakes.io/docs/unmbt/quickjs)（`+native`）封装的 SSR 运行时池、WinterCG 宿主适配层与单文件原生打包工具链，**不在 `ciallo` 仓内重复 vendor QuickJS C 源码**。
   - **`unmbt/quickjs` 复用与上游协同扩展清单**：
     - **直接复用的现有能力**（`unmbt/quickjs` 当前公开 API）：`Runtime`（`new`、`destroy`、`new_context`、`set_memory_limit`、`set_max_stack_size`、`set_gc_threshold`、`run_gc`、`is_job_pending`、`execute_pending_job`）、`Context`（`eval` 含 `eval_type_module`/`eval_flag_compile_only`、`parse_json`、`json_stringify`、`global_object`、`exception_message`）与 `Value`（属性/数组索引读写与类型转换）；且该包仅编译精简 QuickJS 核心源码（不引入 `quickjs-libc.c` 的 `os`/`std` 文件与进程权限），天然具备强沙箱安全性。
     - **`unmbt/quickjs@0.4.0` 已补齐的 5 组 SSR 扩展原语**（已落地于个人 fork [`Wyatex/moonbit-quickjs`](https://github.com/Wyatex/moonbit-quickjs) 的 `feat/ssr-runtime-primitives` 与 `unmbt/release`，并已发布 `unmbt/quickjs@0.4.0`；**待 Sprint 4 端到端 SSR 验证通过后再向上游 `justjavac/moonbit-quickjs` 提交 PR**）：
       1. **字节码编解码与模块命名空间**：`Context::compile`（隔离 stub 模块加载器，支持任意顺序/虚拟/循环 import 独立编译 `.mjs`）、`write_object_bytecode`、`read_object_bytecode(rom_data?)`（在 `Runtime` 生命周期内安全固定 ROM 缓冲区，直至 `JS_FreeRuntime` 后释放）、`eval_function`、`eval_bytecode` 与 `module_namespace`（`JS_GetModuleNamespace`）；
       2. **字节码 ESM 模块加载器**：`Runtime::set_bytecode_module_loader(loader, rom_data?)`（内置 POSIX `./`/`../` 相对路径规范化、保留裸模块名并自动注入 `import.meta.url`）；
       3. **单线程可用墙钟超时中断器**：`InterruptFlag::set_timeout_ms` / `clear_timeout` / `is_timed_out` / `reset`（在 C 中断回调内检查单调时钟 `GetTickCount64` / `CLOCK_MONOTONIC`，单线程事件循环下也可强行打断 `while(true){}`）；
       4. **二进制缓冲、函数调用与 Promise 能力**：`new_array_buffer`、`new_uint8_array`、`Value::to_bytes`（兼容 `ArrayBuffer` / `TypedArray` 子视图 / 0 字节缓冲）、`Value::call` / `try_call`、`new_promise_capability`、`new_error` / `throw_error` 及 `is_function`/`is_array`/`is_error`/`is_array_buffer`/`is_typed_array`；
       5. **零 JSON 序列化的 `Value` 级宿主回调**：`Context::new_function` 与 `Context::define_function`（直接收发 `Uint8Array`、`Promise` 等原生 `Value` 并支持 `Err(msg)` 抛真实 JS `Error`）。
   - **包内目录结构**：
     - `qjs_worker.mbt` / `qjs_pool.mbt`：基于 `@quickjs.Runtime` / `@quickjs.Context` 封装 `QjsWorker`、`Pool[QjsWorker]` 与 `QjsSsrEngine`，严格遵守 `unmbt/quickjs` 的显式生命周期约束（先 `Value::destroy()` -> 再 `Context::destroy()` -> 最后 `Runtime::destroy()`）。
     - `wintercg_bootstrap.js`（预编译为内置字节码）：超轻量纯 JS WinterCG 标准层（`Headers`、`Request`、`Response`、`URL`、`URLSearchParams`、`TextEncoder`/`TextDecoder`、`ReadableStream`/`TransformStream`、`AbortController`、`console`、`crypto.getRandomValues`），底层重活（UTF-8、SHA-256/HMAC、随机熵、URL 解析、内部 `fetch`）通过 `unmbt/quickjs` 宿主回调桥接回 MoonBit 原生实现，避免在解释器里跑慢速纯 JS 编码逻辑！
     - `cmd/ciallo-qjs-pack/`：构建期 CLI 工具（与运行时锁定**同一版本** `unmbt/quickjs` 依赖），负责把前端构建目录一键转换为可编译进 Native 二进制的字节码模块表与压缩静态资产包（同时支持仅打包纯静态资产目录供 `ciallo-ssr-rabbita` 单二进制内嵌复用）。

### 5.3 轨道 A 深度设计：`unmbt/ciallo-ssr-rabbita` 零 QuickJS 纯 MoonBit 全栈闭环

#### 1. 双渲染模式协同设计（兼顾三目标同构与原生水合）
- **模式 A（推荐默认）：`RabbitaPageEngine` —— Ciallo 原生 Loader + `@html.Html::render_to_string` 同步极速直出**
  - **执行链路**：请求进入 `ciallo` 9 阶段管线（直接复用 `SessionBundle`/`Jwt` 鉴权、`Context`、ORM/Redis 连接池） -> 路由 Loader 在 `core/async` 协程中直接查询数据库产出强类型 `Props : ToJson + FromJson` -> 调用同源 `.mbt` 视图函数 `render_view(props)` 构造 `@html.Html` 树 -> 调用全目标纯同步 `@html.Html::render_to_string()` 输出 HTML，并将 `Props` 经斜杠转义（`</script>` -> `<\/script>`，对齐 `rabbita` `escape_slash=true` 安全语义）注入 `<script id="__ciallo_state__" type="application/json">`。
  - **核心优势**：① **零虚拟机的原生机器码速度**（单次页面序列化 `< 50µs`）；② **零双事件循环干扰**（完全不触发 `moonbitlang/async` 调度器，也无需像 `rabbita/http` 那样在 SSR 期间再发一次本机 Loopback HTTP 请求）；③ **`native` + `js`（Cloudflare Workers / Bun）+ `wasm` 三目标 100% 源码同构**！
- **模式 B（可选增强）：`RabbitaAppEngine` —— 原生 `#cfg(not(target="js"))` `App::render` 自动 Transcript 模式**
  - 针对已有重度使用 `rabbita` `create_resource` + `@http.get` 的现成 TEA 应用，在 `native`/`wasm` 下封装 `@rabbita.new(component).render(url~, head~, timeout~)`，服务端自动排空异步资源请求并生成 `<script id="__rabbita_transcript__">`，客户端零改动执行 `@rabbita.new(component).hydrate()`。

#### 2. 端到端纯 MoonBit 全栈同源示例（`examples/fullstack-rabbita`）
```moonbit
// 1. 前后端共享包（shared_ui/post_page.mbt，同时编译至 native/wasm 与前端 js）
#ciallo.schema
#derive(ToJson, FromJson, Eq, Debug)
pub(all) struct PostPageProps {
  posts : Array[PostDto]
  initial_filter : String
}

pub fn post_page_app(props : PostPageProps) -> @rabbita.App {
  @rabbita.elmish(
    model=init_model(props),
    update=update_post_page,
    view=view_post_page,
  )
}

// 2. 服务端入口（cmd/server/main.mbt —— 零 QuickJS、零 Node.js！）
let page_engine = @ssr_rabbita.RabbitaPageEngine::new(
  client_entry="/assets/client.js",
  stylesheets=["/assets/styles.css"],
)
..route("/posts", ctx => {
  let posts = post_repo.list_recent(ctx) // 直接进程内查库，零 HTTP 往返！
  let props = PostPageProps::{ posts, initial_filter: "all" }
  @ssr_rabbita.render_page(props, view=p => view_post_page_initial(p))
})

let fullstack_app = api_app.use_bundle(
  @ssr.SsrBundle::SsrBundle(
    engine=page_engine,
    assets=embedded_rabbita_assets(), // 编译进二进制的 client.js (.br/.gz) + styles.css
    api_prefixes=["/api", "/_mcp", "/openapi.json"],
    route_rules=[@ssr.SsrRouteRule::swr("/posts", ttl_secs=30, stale_secs=120)],
  ),
)
@ciallo_native.serve(fullstack_app)

// 3. 浏览器客户端入口（cmd/browser/main.mbt，moon build --target js --release）
fn main {
  let props : PostPageProps = @ssr_rabbita.read_initial_state()
  post_page_app(props).mount("app") // 或对接 HydrationHost 原地水合
}
```
- **纯 MoonBit 单二进制打包流水线**：① `moon build -C web_client --target js --release` 产出精简 `client.js`；② `ciallo-qjs-pack --public-dir ./web_client/dist --assets-only` 生成预压缩 `.br`/`.gz` 的 `MemoryAssetSource` `.mbt` 文件；③ `moon build --target native --release` 直接产出**零任何 JS 引擎体积开销**的纯原生全栈单可执行文件！

### 5.4 轨道 B 深度设计：`unmbt/quickjs` 与 MoonBit `core/async` 深度协同机制

#### 1. 跨边界低拷贝消息协议与流式 SSR（React Suspense / Vue `renderToWebStream`）
在 QuickJS 与 MoonBit 之间切忌频繁跨边界逐个读取 JS 对象属性。设计扁平化二进制/数组帧交换：
- **入站请求下发**：MoonBit 将 `@http.Request` 编码为紧凑元信息与请求体 `Bytes`（经 `unmbt/quickjs` 二进制缓冲接口传入 `Uint8Array`/`ArrayBuffer`），一次性传递给 `wintercg_bootstrap.js` 的入口分发器，在 QuickJS 内构造标准 `Request` 调用前端入口 `entry.fetch(req, env, ctx)`。
- **异步事件循环泵（Promise <-> `core/async` 协作）**：
  - 当 JS 内部调用 `await fetch('/api/users')`（或开启可选外网白名单 `HttpClient`）时，宿主桥接函数创建待决 `Promise` 并将请求 ID 与编码载荷压入挂起队列后立即返回该 `Promise`。
  - MoonBit 侧主循环读取挂起请求，在 `core/async` 协程中执行 `app.fetch(sub_req)`（或 `@runtime.HttpClient::send`），拿到响应后回填唤醒对应 `Promise`，紧接着循环驱动 `while runtime.is_job_pending() { let rc = runtime.execute_pending_job(); ... }` 推进微任务队列，直至顶层渲染 `Promise<Response>` 完成或产出流式分块！
- **流式 HTML 输出（Streaming SSR）**：若前端返回 `Response` 的 `body` 是 `ReadableStream`（如 React 19 `<Suspense>` 流式注水或 Nuxt Streaming），桥接层将其映射为 MoonBit `@http.Body::Stream(ByteStream)`，每 pull 一个 `Uint8Array` chunk 立即经 `adapter-native` `conn.flush_partial_data()` 刷向浏览器，首字节时间（TTFB）降至极致！

#### 2. 多实例运行时池与防卡死保护（`QjsPoolOptions`）
```moonbit
#derive(Debug, Eq)
pub(all) struct QjsPoolOptions {
  /// 运行时实例池大小（默认 4~8，配合连接池租约隔离并发请求）
  pool_size : Int32
  /// 单个 Runtime 最大堆内存上限（默认 64 MiB，防组件内存泄漏拖垮宿主）
  max_memory_bytes : Int64
  /// 最大调用栈字节数（默认 1 MiB）
  max_stack_bytes : Int64
  /// 单次同步 JS 执行片最大毫秒数（由 Runtime::set_interrupt_handler 强制打断死循环，默认 2000ms）
  max_exec_timeout_ms : Int32
  /// 处理 N 次请求后自动回收重建 Context 彻底归零碎片（默认 1000 次）
  recycle_after_requests : Int32
  /// 是否允许 SSR 代码访问非本地 /api/* 的外部公网 URL（默认 false 严格最小权限）
  allow_external_fetch : Bool
}
```
- **安全护栏**：`QjsWorker` 初始化时直接调用 `@quickjs.Runtime::set_memory_limit`、`set_max_stack_size`（`unmbt/quickjs` 已内置）及扩展的 `set_interrupt_handler` 施加硬限额；一旦某个畸形前端组件陷入 `while(true){}` 死循环，中断器在到期瞬间强制令解释器抛出不可捕获异常，由 `Pool` 自动 `mark_tainted` 并按 `Value -> Context -> Runtime` 顺序安全 `destroy()` 后重建干净实例，返回标准 `504 Gateway Timeout` `ProblemDetails`。

### 5.5 轨道 B 构建流水线：前端产物转 QuickJS 字节码并打包进 Native

无论是 **Nuxt 3/4**、**Next.js（经 Vinext）** 还是 **React/Vue + Vite SSR**，统一收敛为四步自动化流水线（可写入 `moon.mod` `rule` / `Justfile`）：

1. **Step 1 — 前端构建产出标准 `.output` 目录**：
   - **Nuxt 4 配置示例（`nuxt.config.ts`）**：使用轻量自定义 Nitro Preset（继承 `base-worker`，设置 `exportConditions: ["workerd", "worker", "import"]`，由 [`unenv`](https://blog.cloudflare.com/more-npm-packages-on-cloudflare-workers-combining-polyfills-and-native-code/) 自动抹平残留 Node 导入，输出 `.output/public` 与 `.output/server/index.mjs` + `chunks/*.mjs`）。
   - **Next.js 配置示例**：通过 [`npx vinext build`](https://github.com/cloudflare/vinext) 构建 App Router / Pages Router 应用，产出标准 WinterCG Worker 入口与客户端静态分包。
2. **Step 2 — 执行 `ciallo-qjs-pack` 编译模块字节码与压缩资产**：
   ```bash
   moon run packages/ssr-qjs/cmd/ciallo-qjs-pack -- \
     --server-dir ./web/.output/server \
     --entry index.mjs \
     --public-dir ./web/.output/public \
     --out-c ./cmd/server/ssr_embedded_blob.c \
     --out-mbt ./cmd/server/ssr_embedded.gen.mbt
   ```
   - **多 Chunk 模块字节码表机制（无需强行单文件 Rollup 合并）**：`ciallo-qjs-pack` 遍历 `--server-dir` 下所有 `.mjs` 文件，逐个调用 `ctx.eval(src, filename=module_name, flags=@quickjs.eval_type_module | @quickjs.eval_flag_compile_only)` 编译并通过 `unmbt/quickjs` 的字节码序列化接口（底层 `JS_WriteObject(..., JS_WRITE_OBJ_BYTECODE)`）导出二进制字节码；运行时通过 `@quickjs.Runtime::set_module_loader`（底层 `JS_SetModuleLoaderFunc`）按规范化相对路径在内存中 $O(1)$ 查表反序列化（`JS_ReadObject(..., JS_READ_OBJ_BYTECODE | JS_READ_OBJ_ROM_DATA)`）！
   - **`JS_READ_OBJ_ROM_DATA` 零拷贝常量段优势**：生成的字节码静态表位于 Native 可执行文件的 `.rodata` 只读数据段，开启 QuickJS 的 ROM 数据标志可避免将常量池字节码重复拷贝到每个 `Runtime` 堆内存中，大幅降低多 Worker 实例池的内存占用！
   - **静态资源预压缩落盘**：同时对 `--public-dir` 下的 `.js`/`.css`/`.svg`/`.html`/`.wasm` 预生成 Brotli（`.br`）与 Gzip（`.gz`）静态数据块及 SHA-256 `ETag`，写入同一份 `.rodata` 静态表。
3. **Step 3 — 业务代码一键挂载 `SsrBundle`（跨 Native 与 CF Workers 同源复用）**：
   ```moonbit
   // examples/fullstack-ssr/main.mbt
   let api_app = build_shared_api_app() // 原有 #ciallo.schema + ORM + MCP 后端路由

   let qjs_engine = @ssr_qjs.QjsSsrEngine::from_embedded(
     bundle=embedded_ssr_bundle(),
     options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(pool_size=4),
   )

   let fullstack_app = api_app.use_bundle(
     @ssr.SsrBundle::SsrBundle(
       engine=qjs_engine,
       assets=embedded_public_assets(),
       api_prefixes=["/api", "/_mcp", "/openapi.json", "/docs", "/healthz", "/metrics"],
       route_rules=[
         @ssr.SsrRouteRule::prerender("/about"),
         @ssr.SsrRouteRule::swr("/posts/*", ttl_secs=60, stale_secs=300),
       ],
     ),
   )

   @ciallo_native.serve(fullstack_app)
   ```
4. **Step 4 — 编译产出单文件原生可执行程序**：
   - 执行 `moon build --target native --release`，产出的单个可执行文件即同时包含：**MoonBit 高并发 HTTP/WS 服务器 + 9 阶段强类型 API + OpenAPI/MCP Server + SQLite/PG/Redis 驱动 + `unmbt/quickjs` 引擎 + Nuxt/Next 全量预编译字节码 + 预压缩前端静态资源**，拷贝到任意裸机或 `FROM scratch` / `distroless` 容器即可零 Node.js 依赖瞬间启动！

### 5.6 进阶全栈契约闭环：纯 MoonBit DTO 同源共享与 `ciallo-eden` TS 类型打通

双轨 SSR 在端到端类型安全上各有最佳契合点：
- **轨道 A（`ciallo-ssr-rabbita` 纯 MoonBit 同源零生成）**：前后端共享同一个 `moon.work` 内的 `#ciallo.schema` MoonBit DTO 包（同时支持 `wasm-gc` / `js` / `native` / `wasm` 四目标），Rabbita 组件后续交互也可直接通过 `ciallo-gen eden --target mbt` 生成的强类型 MoonBit 客户端调用 `/api/*`，100% 零跨语言胶水。
- **轨道 B（`ciallo-ssr-qjs` + `ciallo-eden --target ts`）**：由于后端已有 `ciallo-gen eden --target ts` 自动从 `openapi.json` 生成零依赖 TypeScript 客户端 `api.client.ts`（底层接收自定义 `fetch` 实现），在 Nuxt 插件（`plugins/ciallo.ts`）或 Next/Vinext Server Component 工具函数中只需一行代码即可打通：
  ```ts
  // 前端 SSR 与浏览器端 100% 共享同一套强类型 SDK！
  // 在 SSR (QuickJS / CF Worker) 内自动命中进程内零网络开销 App::fetch；在浏览器水合后自动走标准 HTTP fetch
  export const api = createEdenClient({
    baseUrl: import.meta.env.SSR ? "http://ciallo.internal" : window.location.origin,
    fetch: globalThis.fetch,
  });
  ```
- 由此形成 **「追求极致体积与纯血 MoonBit 体验选 `ciallo-ssr-rabbita`，复用 Vue/React 生态选 `ciallo-ssr-qjs`，底层共享同一套 `ciallo-ssr` 缓存/静态/内调管线」** 的完整全栈版图。

## 六、分阶段落地与验收门禁路线图

| 阶段 | 里程碑交付物 | 关键验收指标与自动化门禁 |
| :--- | :--- | :--- |
| **Sprint 1（第 1 周）** | 完成 **P0-1 ~ P0-7** 全部细节与安全补丁 | ① `ciallo-redis` Native TLS + ACL + RESP3 Push 并发混发单测全绿；② `adapter-native` 满连接取消零 FD 泄漏、空闲超时自动回收、`trusted_proxy_hops=1` 拦截伪造首跳单测全绿；③ `kit-otel` 404/422 Span 非零耗时与定时刷出单测通过；④ `webstd` `__Host-` / `__Secure-` RFC 6265bis 矩阵四目标全绿 |
| **Sprint 2（第 2 周）** | 交付 `ciallo-static`、`ciallo-compress` 及 `kit-security`/`gen`/`orm` P1 升级 | ① 静态资产 `ETag` `304`、`Range`/`If-Range` `206`/`416`、路径穿越拦截四目标/三目标测试全绿；② `JWKS` 验签轮换、`Sec-Fetch-Site` + 表单 `_csrf` 与加密 `SessionBundle` 单测全绿；③ `#ciallo.schema` 带载荷枚举通过 `eden` TS/MBT 双端严格类型检查 |
| **Sprint 3（第 3 周）** | 落地 **P2-1 ~ P2-4** 全链路性能优化并补齐基准回归 | ① `moon bench` 验证 `driver-sqlite` 写事务 QPS 提升 ≥ 5x 且 `SQLITE_BUSY` 期间不阻塞并行 HTTP ping 协程；② `NativeHttpClient` 连续 100 次同源请求仅建立 1 条底层连接；③ 全仓 `moon check --deny-warn` 零警告 |
| **Sprint 4（第 4–5 周）** | 落盘 ADR-017，交付 `unmbt/ciallo-ssr`、`unmbt/ciallo-ssr-rabbita`、`unmbt/ciallo-ssr-qjs`、`ciallo-qjs-pack` 及双轨全栈示例 | ① `packages/ssr-rabbita` 在 `native` + `js`（CF Workers）+ `wasm` 三目标测试全绿（含 `</script>` 状态转义防 XSS、零 JS 引擎单二进制直出 `< 100µs` 与浏览器端挂载水合）；② Windows（MSVC/MinGW）+ Linux + macOS 三端 `moon test --target native packages/ssr-qjs` 全绿（含死循环中断、内存上限驱逐、流式 `ReadableStream` SSR 与 `http://ciallo.internal` 零网络内调）；③ Nuxt 4 示例经 `ciallo-qjs-pack` 编译进单文件 Native 二进制冷启动 `< 5ms`、静态 `.br` 命中 `304` 且 CF Workers 同构运行通过 |

## 七、参考规范与外部技术资料

1. [RFC 9110 — HTTP Semantics (Conditional Requests, ETag & Range)](https://httpwg.org/specs/rfc9110.html)
2. [HTTP If-Range Header & Partial Content Specification Guide](https://http.dev/if-range)
3. [RFC 6265bis Cookie Name Prefixes (`__Host-` / `__Secure-`) Security Guide](https://digital-supporter.net/security/guide/cookie-prefix.php)
4. [MDN Web Docs — Fetch Metadata Request Headers (`Sec-Fetch-Site`)](https://developer.mozilla.org/ja/docs/Glossary/Fetch_metadata_request_header)
5. [`moonbit-community/rabbita` — Functional Web UI Framework for MoonBit (TEA, `Html::render_to_string`, `App::render` & `App::hydrate`)](https://github.com/moonbit-community/rabbita)
6. [`unmbt/quickjs` — MoonBit QuickJS Native Bindings Documentation (`mooncakes.io`)](https://mooncakes.io/docs/unmbt/quickjs)
7. [`Wyatex/moonbit-quickjs` — Personal Fork & `unmbt/quickjs` Release Repository](https://github.com/Wyatex/moonbit-quickjs)
8. [QuickJS Bytecode Trust Boundary & Security Policy](https://github.com/wasmerio/quickjs/security)
9. [QuickJS-NG Issue #977 — Bytecode Serialization Boundaries in `JS_WriteObject`](https://github.com/quickjs-ng/quickjs/issues/977)
10. [rquickjs & AWS LLRT WinterCG Modules Ecosystem](https://docs.rs/crate/rquickjs/latest/source/README.md)
11. [Nitro Server Configuration & Output Directory Architecture](https://nitro.build/docs/configuration)
12. [Cloudflare Workers — Nuxt & Nitro Module Preset Migration Guide](https://developers.cloudflare.com/workers/static-assets/migration-guides/vercel-to-workers/nuxt/)
13. [Cloudflare Unenv — Combining Polyfills and Native Runtime APIs](https://blog.cloudflare.com/more-npm-packages-on-cloudflare-workers-combining-polyfills-and-native-code/)
14. [Cloudflare Vinext — Next.js App & Pages Router Reimplemented on Vite for WinterCG](https://github.com/cloudflare/vinext)
15. [Introducing Vinext 1.0 — Portable Next.js Applications](https://blog.cloudflare.com/vinext-nextjs-on-vite/)
16. [Vite 6 Environment API for Frameworks (`FetchableDevEnvironment`)](https://vite.dev/guide/api-environment-frameworks)
17. [Hono + Vite Full-Stack SSR Architecture](https://hono.dev/docs/getting-started/cloudflare-workers-vite)
18. [A Guide to MoonBit C-FFI (`native-stub`, `moonbit_make_external_object`)](https://www.moonbitlang.com/pearls/moonbit-cffi)
19. [MoonBit Official FFI Documentation (`#borrow` & Memory Management)](https://docs.moonbitlang.com/ja/stable/language/ffi.html)
