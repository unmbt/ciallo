///|
/// 强类型统一分布式锁依赖注入键（适配 `@runtime.DistributedLock`）
pub let distributed_lock_key : @runtime.ContextKey[&@runtime.DistributedLock] = @runtime.ContextKey::ContextKey(
  "ciallo.redis.distributed_lock",
  missing_status=500,
)

///|
/// Adapter bridging `@redis_client.RedisLock` to the unified `@runtime.DistributedLock`
/// contract (ADR-027) while keeping `unmbt/ciallo-redis` free of `unmbt/ciallo` dependencies.
pub struct RedisDistributedLock {
  priv inner : @redis_client.RedisLock
}

///|
pub fn RedisDistributedLock::RedisDistributedLock(
  client : @redis_client.RedisClient,
  key_prefix~ : String = "",
) -> RedisDistributedLock {
  { inner: @redis_client.RedisLock::RedisLock(client, key_prefix~), }
}

///|
pub fn RedisDistributedLock::from_lock(
  lock : @redis_client.RedisLock,
) -> RedisDistributedLock {
  { inner: lock, }
}

///|
/// Adapter bridging `@redis_client.RedisLockLease` to `@runtime.DistributedLockLease`.
pub struct RedisDistributedLockLease {
  priv inner : @redis_client.RedisLockLease
}

///|
pub impl @runtime.DistributedLockLease for RedisDistributedLockLease with fn key(
  self,
) -> String {
  self.inner.key()
}

///|
pub impl @runtime.DistributedLockLease for RedisDistributedLockLease with fn owner_token(
  self,
) -> String {
  self.inner.owner_token()
}

///|
pub impl @runtime.DistributedLockLease for RedisDistributedLockLease with fn is_released(
  self,
) -> Bool {
  self.inner.is_released()
}

///|
pub impl @runtime.DistributedLockLease for RedisDistributedLockLease with fn extend_ttl(
  self,
  ttl_ms~,
) -> Bool raise @runtime.RuntimeError {
  self.inner.extend_ttl(ttl_ms~) catch {
    err => raise map_redis_to_runtime_err(err)
  }
}

///|
pub impl @runtime.DistributedLockLease for RedisDistributedLockLease with fn release(
  self,
) -> Bool raise @runtime.RuntimeError {
  self.inner.release() catch {
    err => raise map_redis_to_runtime_err(err)
  }
}

///|
pub impl @runtime.DistributedLock for RedisDistributedLock with fn try_acquire(
  self,
  key~,
  ttl_ms~,
) -> &@runtime.DistributedLockLease? raise @runtime.RuntimeError {
  let lease = self.inner.try_acquire(key~, ttl_ms~) catch {
    err => raise map_redis_to_runtime_err(err)
  }
  match lease {
    Some(inner) =>
      Some(
        ({ inner, } : RedisDistributedLockLease)
        as &@runtime.DistributedLockLease,
      )
    None => None
  }
}

///|
pub extend RedisDistributedLock with @runtime.DistributedLock::{try_acquire}

///|
pub extend RedisDistributedLockLease with @runtime.DistributedLockLease::{
  key,
  owner_token,
  is_released,
  extend_ttl,
  release,
}
