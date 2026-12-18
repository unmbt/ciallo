---
"unmbt/ciallo": minor
"unmbt/ciallo-orm": minor
"unmbt/ciallo-redis-plugin": minor
"unmbt/ciallo-queue": minor
---

v0.5 Round 4 Wave 4 (ORM query DSL, unified `DistributedLock` contract & atomic `KvStore` CAS, and `CronRunner` lease renewal — ADR-027):
- `unmbt/ciallo-orm` (`orm/ast`, `orm/query`, `orm/plugin`, and root facade):
  - Add lightweight zero-reflection `Expr` DSL builders (`col`, `val`, `Expr::{eq, ne, gt, ge, lt, le, like, ilike, in_, not_in, is_null, is_not_null, eq_expr, asc, desc}`, `and_opt`, `or_opt`) plus `escape_like_literal` and `like_contains` aligned with the dialect compiler's `ESCAPE` clauses (re-exported from `unmbt/ciallo-orm`).
  - Add optional `now_ms? : Int64` to `QueryContext::QueryContext` (`now_micros` takes precedence when both are supplied), and document clearly on `raw_query` / `raw_exec` that they bypass `QueryHook`s (`SoftDeleteHook`, `TenantHook`, `AuditHook`, `BlockAttackHook`).
  - Add `SqlLeaseLock` and `SqlLeaseLockLease` in `unmbt/ciallo-orm/plugin` implementing `@runtime.DistributedLock` across PostgreSQL, MySQL (5.7/8.0), and SQLite lease tables (with `create_table_sql` / `ensure_table`, optional `seed?`, and `raw_exec` hook bypass).
- `unmbt/ciallo` (`ciallo/runtime` and root facade):
  - Add backwards-compatible default methods `KvStore::compare_and_swap` and `KvStore::expire_if_equals` (implemented atomically before `@async.pause()` in `MemoryKv`, with non-positive `ttl_sec` deleting on match).
  - Define and re-export `DistributedLock`, `DistributedLockLease`, `KvDistributedLock`, `KvDistributedLockLease`, `acquire_distributed_lock`, and cancel-safe `with_distributed_lock` (releasing via a bounded non-shielded child task inside `defer @async.protect_from_cancel`).
- `unmbt/ciallo-redis-plugin`:
  - Implement atomic `RedisKvStore::compare_and_swap` and `expire_if_equals` using cached `EVALSHA` Lua scripts (Redis 2.6.12+ compatible; `ttl_sec <= 0` delegates to `delete_if_equals`).
  - Add `RedisDistributedLock`, `RedisDistributedLockLease`, and `distributed_lock_key` (registered alongside `lock_key` in `bundle_client`), keeping `unmbt/ciallo-redis` free of `unmbt/ciallo` dependencies.
- `unmbt/ciallo-queue`:
  - Expose `CronExpr::parse_auto` dispatching 5-field and 6-field expressions by whitespace-delimited field count.
  - Add optional `extend_fn?`, `CronLockGuard::extend_ttl`, and `CronLockGuard::from_lease(&@runtime.DistributedLockLease, ttl_ms~)`.
  - Add optional `lock_renew_interval_ms?` to `CronRunner` for periodic background lease renewal that stops cleanly on completion, error, cancellation, or `extend_fn` returning `false`, and harden lock release inside `defer @async.protect_from_cancel` with a bounded non-shielded child task.
