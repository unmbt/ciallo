# ADR-027: 统一 `DistributedLock` 契约、`KvStore` 原子续期与 `CronRunner` 租约续期

- **状态**：Accepted
- **日期**：2026-12-19
- **关联规划**：[`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)（`v0.5` Round 4 Wave 4：`TASK-13`、`TASK-14`）
- **关联决策**：[ADR-012](012-int32-nullable-cancel-safety-and-v01-slimming.md)、[ADR-024](024-cron-runner-and-distributed-lock.md)

## 1. 背景

在 ADR-024 落地 `RedisLock` 与常驻 `CronRunner` 后，下游工程（如 `unmbt/ciallo-admin` 与多实例 `job-server`）在生产与本地开发双态切换中仍暴露三处缺口：

1. **缺少后端无关的 `DistributedLock` 统一契约**：单机/测试环境使用 `MemoryKv` 或 SQLite/MySQL/Postgres，生产环境使用 Redis，下游被迫手写胶水包装器统一 `try_acquire` / `extend_ttl` / `release`；
2. **`KvStore` 缺少原子条件更新/续期原语**：`KvStore` 仅有 `put_if_absent` 与 `delete_if_equals`，基于 `KvStore` 的锁续期只能执行非原子 `get` + `put`，在租约过期瞬间存在覆写他人锁的 TOCTOU 竞态；
3. **`CronRunner` 长任务缺少内置自动续期**：`CronLockGuard` 仅持有一个 `release` 回调，任务耗时超过初始 TTL 时需业务自行管理心跳协程，容易遗漏取消停止或违反 `protect_from_cancel` 非屏蔽子协程铁律。

## 2. 决策

### 2.1 `DistributedLock` 与 `DistributedLockLease` 归属 `unmbt/ciallo/runtime`

鉴于 `unmbt/ciallo` 现有模块 DAG：
- `unmbt/ciallo`（Tier 1）不依赖 `unmbt/ciallo-data`；
- `unmbt/ciallo-redis` 保持零 `unmbt/ciallo` 依赖（ADR-006 / ADR-024）；
- `unmbt/ciallo-queue` 仅依赖 `unmbt/ciallo`，不依赖 `unmbt/ciallo-data`；
- `unmbt/ciallo-orm` 与 `unmbt/ciallo-redis-plugin` 均同时依赖 `unmbt/ciallo` 与各自数据层。

因此与 `KvStore`、`HealthCheck`、`Lifecycle` 保持一致，将 `DistributedLock` 与 `DistributedLockLease` 定义在 **`unmbt/ciallo/runtime`**（错误类型统一为 `RuntimeError`，不使用关联类型以遵守 ADR-003），并由 `unmbt/ciallo` 根门面通过 `pub using` 重导出：

- `DistributedLockLease`：`key()`、`owner_token()`、`is_released()`、`async extend_ttl(ttl_ms~) -> Bool raise RuntimeError`、`async release() -> Bool raise RuntimeError`；
- `DistributedLock`：`async try_acquire(key~, ttl_ms~) -> &DistributedLockLease? raise RuntimeError`；
- 通用辅助函数：`acquire_distributed_lock`（有界轮询退避）与 `with_distributed_lock`（`defer @async.protect_from_cancel` 内通过 `with_task_group` 派生**非屏蔽子协程**执行带超时的 `release()`，遵守 ADR-012）；
- **三套官方实现**：
  1. **`KvDistributedLock`**（`unmbt/ciallo/runtime`）：基于支持原子 CAS（`supports_atomic_cas() == true`）的 `&KvStore`，使用 `unmbt/ciallo-id` `UuidV7Generator`（CSPRNG）生成高熵 `owner_token`；若传入未声明原子 CAS 能力的 `&KvStore`（如默认 `false` 的外部非原子 KV），`try_acquire`/`extend_ttl`/`release` 强制 fail-closed 抛 `RuntimeError::Unavailable`；因 `KvStore` 以秒级 `ttl_sec : Int32` 为粒度，`ttl_ms` 向上取整为秒（`ceil(ttl_ms / 1000)`，非正值抛 `RuntimeError::IoFailure`）；
  2. **`SqlLeaseLock`**（`unmbt/ciallo-orm/plugin`）：基于 `@query.Db` 与租约表（默认 `ciallo_distributed_locks`，列 `lock_key` / `owner_token` / `expires_at_ms`），提供 `create_table_sql()` / `ensure_table()` 覆盖 PostgreSQL / MySQL / SQLite 三方言；通过 `raw_exec` 绕过业务 `QueryHook`（防止被 `SoftDeleteHook`/`TenantHook` 误改写）：
     - PostgreSQL / SQLite：`INSERT ... ON CONFLICT ("lock_key") DO UPDATE SET ... WHERE "tbl"."expires_at_ms" <= :now_ms`，单条语句原子抢占与过期接管；
     - MySQL 5.7/8.0：`INSERT ... ON DUPLICATE KEY UPDATE` 配合 `IF(expires_at_ms <= :now_ms, :new_val, old_val)`（不使用已弃用的 `VALUES()`），随后 `SELECT` 校验 `owner_token` 规避 `CLIENT_FOUND_ROWS` 导致的 `rows_affected` 歧义；
     - `extend_ttl`：`UPDATE <tbl> SET expires_at_ms = :new_expires WHERE lock_key = :k AND owner_token = :t AND expires_at_ms > :now_ms`；
     - `release`：`DELETE FROM <tbl> WHERE lock_key = :k AND owner_token = :t AND expires_at_ms > :now_ms`（过期租约返回 `false`，与 Redis / `MemoryKv` 对齐）；
  3. **`RedisDistributedLock`**（`unmbt/ciallo-redis-plugin`）：零拷贝包装 `@redis_client.RedisLock` / `RedisLockLease`，复用既有 `SET NX PX` 与 Lua CAS 脚本并通过 `map_redis_to_runtime_err` 映射 `DataError` → `RuntimeError`；同步导出 `distributed_lock_key : @runtime.ContextKey[&@runtime.DistributedLock]` 并在 `bundle_client` 中与既有 `lock_key` 一并注入。

### 2.2 `KvStore` 增补原子能力声明 `supports_atomic_cas` 与默认 CAS 方法

为保持既有测试替身与外部实现的源码兼容，在 `KvStore` 新增默认方法：
- `supports_atomic_cas(Self) -> Bool = _`（默认返回 `false`，仅真正实现原子 CAS 的存储覆写返回 `true`）
- `compare_and_swap(key, expected, new_value, ttl_sec?) -> Bool raise RuntimeError`
- `expire_if_equals(key, expected, ttl_sec) -> Bool raise RuntimeError`

非正 `ttl_sec`（`<= 0`）沿用 `put` 语义：若当前值等于 `expected` 则立即删除键并返回 `true`，否则返回 `false`。
- `MemoryKv` 在 `@async.pause()` 之前同步完成比较与更新，保证单线程协作式协程下严格原子，覆写 `supports_atomic_cas() -> true`；
- `RedisKvStore` 通过预计算 SHA-1 的 `evalsha_cached` 执行 Lua 脚本（兼容 Redis 2.6.12+），`ttl_sec <= 0` 直接复用 `delete_if_equals`，覆写 `supports_atomic_cas() -> true`。

### 2.3 `CronRunner` 可选内置租约自动续期

- `CronLockGuard` 新增可选 `extend_fn? : async () -> Bool` 参数、`extend_ttl()` 方法及 `CronLockGuard::from_lease(&@runtime.DistributedLockLease, ttl_ms~)` 便捷桥接；
- `CronRunner` 新增可选 `lock_renew_interval_ms? : Int32`；当锁守卫提供 `extend_fn` 且 `lock_renew_interval_ms > 0` 时，在 `with_task_group` 内派生 `allow_failure=true` 的周期续期子协程，通过 `@async.Cond` + `with_timeout_opt` 等待间隔并在任务完成、失败或取消时立即唤醒并取消；若 `extend_fn` 返回 `false` 或抛错，续期协程静默退出而不中止任务组；
- `CronRunner::run_job_body` 的 `defer @async.protect_from_cancel` 锁释放同步加固为派生非屏蔽子协程并套 5 秒 `with_timeout_opt` 上界，杜绝底层锁后端卡死导致停机阻塞。

## 3. 后果与约束

- `unmbt/ciallo-redis` 继续保持零 `unmbt/ciallo` 依赖，可直接作为独立 Redis 客户端使用；
- `KvStore` 新增方法均为向后兼容的默认方法，不破坏现有实现；
- `KvDistributedLock` 的 TTL 精度受限于 `KvStore` 的秒级粒度，毫秒级精细锁场景应优先选用 `RedisDistributedLock` 或 `SqlLeaseLock`；
- `SqlLeaseLock` 依赖各节点与 DB 时钟基本同步（`expires_at_ms` 由调用方注入的 `Clock` 计算，测试可注入 `FixedClock` 精确推进时间）。
