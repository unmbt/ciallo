# ADR-024: 分布式锁原语（`RedisLock` / `RedisKvStore`）与常驻 Cron 调度运行时（`CronRunner`）

- **状态**：Accepted
- **日期**：2026-12-17
- **关联规划**：[`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)（v0.5 Round 3 Wave 4：`TASK-09`、`TASK-10`）

## 1. 背景

下游企业级全栈项目（如 `unmbt/ciallo-admin` 中的 `admin-server` 与多实例 `job-server`）在定时任务调度、代理共享 Token 刷新与防重复提交场景下，同时需要两项基础设施闭环：

1. **Redis 分布式锁与统一 `KvStore` 适配器（`TASK-09`）**：
   - `unmbt/ciallo-redis` 虽已支持 `SET NX PX` 与 `LuaScript`（`EVALSHA`/`NOSCRIPT` 回退），但业务侧若自行拼装锁逻辑，容易忽略高熵 `owner_token` 生成、锁过期后误删/误续期他人锁的原子 CAS 校验，以及粘性取消（sticky cancellation）下的释放保护；
   - `unmbt/ciallo-redis-plugin` 的 `RedisKvStore` 需要与 `@runtime.KvStore` / `MemoryKv` 在全部 5 个契约方法（含 `put_if_absent`、`delete_if_equals` 及非正 TTL 边界）上保持严格一致，确保 `TokenSessionBundle`、`IdempotencyBundle`、`RepeatSubmitGuard`、`RateLimiter` 零胶水直连 Redis。
2. **6 段 Cron 未来触发推算与常驻 `CronRunner`（`TASK-10`）**：
   - `unmbt/ciallo-queue` 现有的 `CronExpr` 仅支持 5 段表达式与单点 `matches(CronTime)`，无法满足调度控制台“预览未来 5 次执行时间”和秒级调度需求；
   - 现有 `Scheduler` 仅提供被动 `tick`，缺少适配 Native / Node.js / Bun 常驻进程、实现 `@runtime.Lifecycle`、支持并发上限与单任务防重入、通过钩子解耦分布式锁与执行日志落库的常驻调度运行时。

## 2. 决策

### 2.1 `unmbt/ciallo-redis/client` 分布式锁：`RedisLock` 与 `RedisLockLease`

在 `packages/redis/client` 新增独立文件实现 `RedisLock` 与 `RedisLockLease`，并在根门面 `packages/redis/exports.mbt` 通过 `pub using @client { type RedisLock, type RedisLockLease }` 重导出（保持 `unmbt/ciallo-redis` 零 `unmbt/ciallo` 与 `unmbt/webstd` 依赖）：

- **公开 API 契约**：
  - `RedisLock::RedisLock(client : RedisClient, key_prefix~ : String = "") -> RedisLock`
  - `RedisLock::try_acquire(Self, key~ : StringView, ttl_ms~ : Int64) -> RedisLockLease? raise @codec.DataError`
  - `RedisLock::acquire(Self, key~ : StringView, ttl_ms~ : Int64, wait_timeout_ms~ : Int32, poll_interval_ms? : Int32) -> RedisLockLease? raise @codec.DataError`
  - `RedisLock::with_lock(Self, key~ : StringView, ttl_ms~ : Int64, wait_timeout_ms? : Int32, poll_interval_ms? : Int32, f : async () -> T) -> T?`
  - `RedisLockLease::extend_ttl(Self, ttl_ms~ : Int64) -> Bool raise @codec.DataError`（因 `extend` 为 MoonBit v1.0.0-rc1+ 保留字，遵循 `AGENTS.md` 保留字规避约定命名为 `extend_ttl`）
  - `RedisLockLease::release(Self) -> Bool raise @codec.DataError`
  - 只读观测方法：`RedisLockLease::key(Self) -> String`、`RedisLockLease::owner_token(Self) -> String`、`RedisLockLease::is_released(Self) -> Bool`
- **高熵唯一 `owner_token` 生成（三目标内建，零新增模块依赖）**：
  - **Native**：通过 `native-stub` 调用 OS CSPRNG（Windows `SystemFunction036`、macOS/BSD `arc4random_buf`、Linux `getrandom`/`/dev/urandom`）生成 128-bit 随机字节；
  - **JS（Node.js / Bun / Edge）**：调用 `globalThis.crypto.getRandomValues` 生成 128-bit 随机字节；
  - **Wasm**：结合 `@async.now()` 与单调递增序号经 SplitMix64 混淆生成 128-bit 令牌；
  - 所有目标统一拼接实例随机 ID、单调序号与单次随机十六进制串，杜绝跨实例或同进程并发令牌碰撞。
- **原子抢占、等待退避与防误删/防误续期 Lua 脚本**：
  - `try_acquire` 校验 `ttl_ms > 0L`（非法抛出 `DataError::ProtocolError`），下发 `SET <scoped_key> <owner_token> NX PX <ttl_ms>`；
  - `acquire` 立即尝试一次 `try_acquire`，失败后在 `wait_timeout_ms` 预算内以 `poll_interval_ms`（默认 `50ms`，受剩余预算截断）经 `@async.sleep` 轮询退避，超时返回 `None`；
  - `release` 与 `extend_ttl` 使用预计算 SHA-1 的内置 Lua 脚本，经 `RedisClient::evalsha_cached` 优先执行 `EVALSHA` 并在 `NOSCRIPT` 时透明回退 `EVAL`：
    - `release`：`if redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('DEL', KEYS[1]) else return 0 end`
    - `extend_ttl`：`if redis.call('GET', KEYS[1]) == ARGV[1] then return redis.call('PEXPIRE', KEYS[1], ARGV[2]) else return 0 end`
  - 锁一旦过期或已被其他实例重新抢占，旧持有人调用 `extend_ttl`/`release` 均原子返回 `false`，绝不误删或误续期他人租约；已释放的租约再次调用 `release`/`extend_ttl` 幂等返回 `false`。
- **取消安全 `with_lock`**：
  - 获取租约后在 `defer` 中使用 `@async.protect_from_cancel` 保护锁释放，并在其中按 `AGENTS.md` 铁律通过 `@async.with_task_group` 派生**非屏蔽子协程**执行带 `with_timeout_opt` 上界的 `lease.release()`，确保业务回调抛出异常或外层协程触发粘性取消时既能可靠归还锁、又不会因底层网络故障导致清理永久死锁。

### 2.2 `unmbt/ciallo-redis-plugin`：`RedisKvStore` 全量契约与 `lock_key`

- `RedisKvStore` 完整实现 `@runtime.KvStore` 全部 5 个方法：
  - `get` → `GET <scoped_key>`；
  - `put` → `ttl_sec > 0` 走 `SET <scoped_key> <val> EX <ttl_sec>`；`ttl_sec <= 0` 与 `MemoryKv` 保持一致立即执行 `DEL <scoped_key>`（避免向 Redis 下发非法 `EX 0` 错误）；无 TTL 走 `SET <scoped_key> <val>`；
  - `delete` → `DEL <scoped_key>`；
  - `put_if_absent` → `ttl_sec > 0` 走 `SET <scoped_key> <val> EX <ttl_sec> NX`；无 TTL 走 `SET <scoped_key> <val> NX`；`ttl_sec <= 0` 与 `MemoryKv` 保持一致仅检查键是否不存在而不持久化；
  - `delete_if_equals` → 预计算 SHA-1 的原子 Lua CAS 删除（`GET KEYS[1] == ARGV[1] -> DEL KEYS[1]`）。
- `packages/redis-plugin` 新增 `pub let lock_key : @runtime.ContextKey[@redis_client.RedisLock]` 并在 `bundle_client` 中与 `redis_key`、`kv_key` 一并注入，使下游 Web / Job 应用可直接通过 `ctx.state(@redis_plugin.lock_key)` 获取按 `namespace_prefix` 隔离的分布式锁管理器。

### 2.3 `unmbt/ciallo-queue`：6 段 `CronExpr` 推算与常驻 `CronRunner`

- **`CronExpr` 增强**：
  - 新增 `CronExpr::parse_with_seconds(StringView)` 支持 6 段 `sec min hour dom month dow`（同时保留 5 段 `CronExpr::parse` 100% 兼容，默认秒段固定为 `0`）；
  - 新增 `CronExpr::next_run_ms(Self, after_ms~ : Int64, tz_offset_mins~ : Int32 = 0) -> Int64?` 与 `CronExpr::next_n_runs_ms(Self, after_ms~ : Int64, count~ : Int32, tz_offset_mins~ : Int32 = 0) -> Array[Int64]`；
  - 采用纯日历算法（无平台时区数据库依赖，精准处理格里高利闰年、大小月、星期映射与固定分钟时区偏移如 UTC+8 `tz_offset_mins=480`），并设置有限年份搜索上界（如 4~8 年日历周期），保证 `0 0 30 2 *`（2 月 30 日）等不可达表达式在微秒级快速返回 `None` 而不死循环。
- **常驻 `CronRunner`（实现 `@runtime.Lifecycle`，绝不依赖 `unmbt/ciallo-redis`）**：
  - **静态与动态管理**：支持启动前注册及运行期热更新 `upsert_job` / `remove_job` / `pause_job` / `resume_job` / `trigger_now`，任意变更均唤醒后台循环重算下一次唤醒时刻；
  - **后台驱动循环**：通过 `Lifecycle::run_background` 接入 `App::start_lifecycles(group~)`（Native + Node.js / Bun），按最近待触发任务的剩余时间精准休眠，并通过 `@async.Cond`（严格遵守同步 `while` 谓词铁律）响应动态变更与停机信号；
  - **并发与防重入**：支持全局 `max_concurrent_jobs` 并发上限与单任务 `disallow_concurrent` 重入守卫；
  - **解耦钩子**：
    - `on_acquire_lock`：由应用组合层注入，可返回可选异步释放句柄，零侵入对接 `RedisLock` 或数据库租约锁；
    - `on_job_start` / `on_job_finish`：为每次触发分配独立 `trace_id`，回调携带耗时与执行结果/错误，供 `job-server` 落库 `sys_job_log`；
  - **优雅停机**：`on_stop()` 标记停止并不再派发新任务，在 `protect_from_cancel` 内通过 `with_task_group` 派生非屏蔽子协程，在 `shutdown_drain_ms` 上界内等待在途任务收尾。

## 3. 后果与约束

- **严格单向依赖 DAG**：`unmbt/ciallo-redis` 仅依赖 `unmbt/ciallo-data`，`unmbt/ciallo-queue` 仅依赖 `unmbt/ciallo`（及标准库），两者互不依赖；多实例定时任务锁由应用层（如 `apps/job-server`）通过 `CronRunner` 的 `on_acquire_lock` 回调桥接 `RedisLock` 组合而成。
- **Redis 3.0+ 向下兼容与默认 RESP2**：`RedisConfig` 默认 `protocol_version = 2`（避免向 Redis 3.0/4.x/5.x 发送 `HELLO 3` 报错），并在显式启用 `protocol_version = 3` 遇 `unknown command 'HELLO'` / `NOPROTO` 时自动降级至 RESP2 `AUTH`；`RedisLock` 与 `RedisKvStore` 全部仅使用 Redis 2.6.12+ 通用指令（`SET ... NX PX/EX`、`GET`、`DEL` 与 Lua `EVALSHA`/`EVAL`），不依赖任何 Redis 6+ 专属命令（如 `GETDEL`）。
- **分布式锁语义边界**：`RedisLock` 面向单主/哨兵/集群单分片 Redis 场景提供原子互斥与防误删保护，不实现多独立主节点 Redlock 法定人数协议；长耗时任务应结合 `RedisLockLease::extend_ttl` 心跳续期，关键资金或写入路径仍须辅以下游幂等键或数据库唯一约束。
- **全目标门禁**：`packages/redis`、`packages/redis-plugin` 与 `packages/kit-queue` 的所有新增能力与测试必须覆盖 `native`、`js`（Node.js + Bun）与 `wasm` 三个目标，并通过 `moon fmt --check`、`moon check --deny-warn` 与 `moon test`。
