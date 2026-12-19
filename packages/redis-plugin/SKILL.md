---
name: ciallo-redis-plugin
description: Use when mounting unmbt/ciallo-redis into a ciallo App via RedisKvStore or CapabilityBundle.
---

# unmbt/ciallo-redis-plugin

## Rules
- Use `app.use_bundle(@redis_plugin.bundle_client(client))` to mount `redis_key`, `kv_key`, `lock_key`, `distributed_lock_key`, `/readyz` `PING` check, and `Lifecycle::on_stop`.
- `RedisKvStore` implements atomic `put_if_absent` / `delete_if_equals` / `compare_and_swap` / `expire_if_equals` via `SET NX` + Lua CAS and overrides `supports_atomic_cas() -> true` for safe use with `KvDistributedLock`.
- Keeps `unmbt/ciallo-redis` 100% decoupled from `unmbt/ciallo`.
