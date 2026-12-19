///|
/// Handle to a held distributed lock lease (ADR-027).
pub(open) trait DistributedLockLease {
  fn key(Self) -> String
  fn owner_token(Self) -> String
  fn is_released(Self) -> Bool
  /// Atomically extends the lease TTL to `ttl_ms` from now iff still owned.
  /// Returns `true` if extended; `false` if already released, expired, or re-acquired by another owner.
  async fn extend_ttl(Self, ttl_ms~ : Int64) -> Bool raise RuntimeError
  /// Atomically releases the lease iff still owned.
  /// Returns `true` if released by this call; `false` if already released, expired, or owned by another holder.
  async fn release(Self) -> Bool raise RuntimeError
}

///|
/// Unified distributed mutual-exclusion lock contract across Redis, SQL, and KV backends (ADR-027).
pub(open) trait DistributedLock {
  /// Non-blocking single-shot lock acquisition.
  /// Returns `Some(lease)` on success, or `None` if already held by another owner.
  /// Raises `RuntimeError::IoFailure` when `ttl_ms <= 0`.
  async fn try_acquire(Self, key~ : StringView, ttl_ms~ : Int64) -> &DistributedLockLease? raise RuntimeError
}

///|
fn ttl_ms_to_sec_ceil(ttl_ms : Int64) -> Int32 {
  let secs = (ttl_ms + 999L) / 1000L
  if secs < 1L {
    1
  } else if secs > 2_147_483_647L {
    2_147_483_647
  } else {
    secs.to_int()
  }
}

///|
/// Distributed lock implementation backed by any `&KvStore` using atomic `put_if_absent`,
/// `expire_if_equals`, and `delete_if_equals` (ADR-027).
///
/// Note: because `KvStore` operates at 1-second TTL resolution, `ttl_ms` is rounded up
/// via `ceil(ttl_ms / 1000)`. Use `RedisDistributedLock` or `SqlLeaseLock` when sub-second
/// TTL precision is required.
pub struct KvDistributedLock {
  priv kv : &KvStore
  priv key_prefix : String
  priv id_gen : @id.UuidV7Generator
  priv instance_id : String
  priv mut seq : Int64
}

///|
pub fn KvDistributedLock::KvDistributedLock(
  kv : &KvStore,
  key_prefix~ : String = "",
  clock~ : &Clock = SystemClock::SystemClock(),
  seed? : UInt64,
) -> KvDistributedLock {
  let id_gen = @id.UuidV7Generator::UuidV7Generator(
    now_ms=() => clock.now_ms(),
    seed?,
  )
  let instance_id = id_gen.next().to_string()
  { kv, key_prefix, id_gen, instance_id, seq: 0L, }
}

///|
fn KvDistributedLock::scoped_key(
  self : KvDistributedLock,
  key : StringView,
) -> String {
  if self.key_prefix.is_empty() {
    key.to_owned()
  } else {
    "\{self.key_prefix}\{key}"
  }
}

///|
fn KvDistributedLock::next_owner_token(self : KvDistributedLock) -> String {
  self.seq += 1L
  let nonce = self.id_gen.next().to_string()
  "\{self.instance_id}:\{self.seq}:\{nonce}"
}

///|
pub struct KvDistributedLockLease {
  priv kv : &KvStore
  priv key : String
  priv owner_token : String
  priv mut released : Bool
}

///|
pub impl DistributedLockLease for KvDistributedLockLease with fn key(self) -> String {
  self.key
}

///|
pub impl DistributedLockLease for KvDistributedLockLease with fn owner_token(
  self,
) -> String {
  self.owner_token
}

///|
pub impl DistributedLockLease for KvDistributedLockLease with fn is_released(
  self,
) -> Bool {
  self.released
}

///|
pub impl DistributedLockLease for KvDistributedLockLease with fn extend_ttl(
  self,
  ttl_ms~,
) -> Bool raise RuntimeError {
  if !self.kv.supports_atomic_cas() {
    raise RuntimeError::Unavailable(
      "KvDistributedLock requires a KvStore with atomic CAS support (supports_atomic_cas() == true)",
    )
  }
  if ttl_ms <= 0L {
    raise RuntimeError::IoFailure("DistributedLock ttl_ms must be positive")
  }
  if self.released {
    return false
  }
  let sec = ttl_ms_to_sec_ceil(ttl_ms)
  self.kv.expire_if_equals(self.key, self.owner_token, sec)
}

///|
pub impl DistributedLockLease for KvDistributedLockLease with fn release(self) -> Bool raise RuntimeError {
  if !self.kv.supports_atomic_cas() {
    raise RuntimeError::Unavailable(
      "KvDistributedLock requires a KvStore with atomic CAS support (supports_atomic_cas() == true)",
    )
  }
  if self.released {
    return false
  }
  let deleted = self.kv.delete_if_equals(self.key, self.owner_token)
  self.released = true
  deleted
}

///|
pub impl DistributedLock for KvDistributedLock with fn try_acquire(
  self,
  key~,
  ttl_ms~,
) -> &DistributedLockLease? raise RuntimeError {
  if !self.kv.supports_atomic_cas() {
    raise RuntimeError::Unavailable(
      "KvDistributedLock requires a KvStore with atomic CAS support (supports_atomic_cas() == true)",
    )
  }
  if ttl_ms <= 0L {
    raise RuntimeError::IoFailure("DistributedLock ttl_ms must be positive")
  }
  let full_key = self.scoped_key(key)
  let token = self.next_owner_token()
  let sec = ttl_ms_to_sec_ceil(ttl_ms)
  if self.kv.put_if_absent(full_key, token, ttl_sec=sec) {
    let lease : KvDistributedLockLease = {
      kv: self.kv,
      key: full_key,
      owner_token: token,
      released: false,
    }
    Some(lease as &DistributedLockLease)
  } else {
    None
  }
}

///|
pub extend KvDistributedLock with DistributedLock::{try_acquire}

///|
pub extend KvDistributedLockLease with DistributedLockLease::{
  key,
  owner_token,
  is_released,
  extend_ttl,
  release,
}

///|
/// Blocking lock acquisition with bounded `wait_timeout_ms` and cooperative `poll_interval_ms`
/// backoff (default 50ms). Returns `None` if the lock cannot be acquired within the budget.
pub async fn acquire_distributed_lock(
  lock : &DistributedLock,
  key~ : StringView,
  ttl_ms~ : Int64,
  wait_timeout_ms~ : Int32,
  poll_interval_ms? : Int32,
) -> &DistributedLockLease? raise RuntimeError {
  match lock.try_acquire(key~, ttl_ms~) {
    Some(lease) => return Some(lease)
    None => ()
  }
  if wait_timeout_ms <= 0 {
    return None
  }
  let interval_ms = match poll_interval_ms {
    Some(ms) if ms > 0 => ms
    _ => 50
  }
  let deadline = @async.now() + wait_timeout_ms.to_int64()
  for ;; {
    let remaining = deadline - @async.now()
    if remaining <= 0L {
      return None
    }
    let sleep_ms = if remaining < interval_ms.to_int64() {
      remaining.to_int()
    } else {
      interval_ms
    }
    if sleep_ms > 0 {
      @async.sleep(sleep_ms)
    }
    match lock.try_acquire(key~, ttl_ms~) {
      Some(lease) => return Some(lease)
      None => ()
    }
  }
}

///|
/// Acquires the lock via `try_acquire`, executes `f`, and guarantees cancel-safe bounded release
/// via `defer @async.protect_from_cancel` with a non-shielded child task timeout (ADR-012 / ADR-027).
/// Returns `None` if the lock could not be acquired; `Some(result)` if `f` completed.
pub async fn[T] with_distributed_lock(
  lock : &DistributedLock,
  key~ : StringView,
  ttl_ms~ : Int64,
  release_timeout_ms~ : Int32 = 5_000,
  f : async (&DistributedLockLease) -> T,
) -> T? {
  let timeout_ms = if release_timeout_ms > 0 {
    release_timeout_ms
  } else {
    5_000
  }
  match lock.try_acquire(key~, ttl_ms~) {
    None => None
    Some(held) => {
      defer @async.protect_from_cancel(() => {
        // ADR-012: run bounded release in a NON-SHIELDED child task so timeouts remain enforceable.
        @async.with_task_group(cleanup_group => {
          let t = cleanup_group.spawn(allow_failure=true, () => {
            ignore(
              @async.with_timeout_opt(timeout_ms, () => {
                ignore(held.release()) catch {
                  _ => ()
                }
              }),
            ) catch {
              _ => ()
            }
          })
          ignore(t.wait())
        }) catch {
          _ => ()
        }
      })
      Some(f(held))
    }
  }
}
