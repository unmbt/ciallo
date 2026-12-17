///|
fn bytes_to_lower_hex(data : Bytes) -> String {
  let sb = StringBuilder()
  for i in 0..<data.length() {
    let b = data[i].to_uint()
    sb.write_char(sha1_hex_nibble((b >> 4) & 0xFU))
    sb.write_char(sha1_hex_nibble(b & 0xFU))
  }
  sb.to_string()
}

///|
let redis_lock_release_lua : String =
  #|if redis.call('GET', KEYS[1]) == ARGV[1] then
  #|  return redis.call('DEL', KEYS[1])
  #|else
  #|  return 0
  #|end

///|
let redis_lock_release_sha1 : String = sha1_str_hex(redis_lock_release_lua)

///|
let redis_lock_extend_lua : String =
  #|if redis.call('GET', KEYS[1]) == ARGV[1] then
  #|  return redis.call('PEXPIRE', KEYS[1], ARGV[2])
  #|else
  #|  return 0
  #|end

///|
let redis_lock_extend_sha1 : String = sha1_str_hex(redis_lock_extend_lua)

///|
/// Distributed mutual-exclusion lock manager backed by Redis `SET NX PX` and
/// atomic Lua CAS `PEXPIRE`/`DEL` scripts (ADR-024).
pub struct RedisLock {
  priv client : RedisClient
  priv key_prefix : String
  priv instance_id : String
  priv mut token_seq : Int64
}

///|
pub fn RedisLock::RedisLock(
  client : RedisClient,
  key_prefix~ : String = "",
) -> RedisLock {
  {
    client,
    key_prefix,
    instance_id: generate_lock_random_hex(),
    token_seq: 0L,
  }
}

///|
fn RedisLock::scoped_key(self : RedisLock, key : StringView) -> String {
  if self.key_prefix.is_empty() {
    key.to_owned()
  } else {
    "\{self.key_prefix}\{key}"
  }
}

///|
fn RedisLock::next_owner_token(self : RedisLock) -> String {
  self.token_seq = self.token_seq + 1L
  let nonce = generate_lock_random_hex()
  "\{self.instance_id}:\{self.token_seq}:\{nonce}"
}

///|
/// Held distributed lock lease bound to a unique high-entropy `owner_token`.
/// `extend` and `release` atomically verify ownership in Redis via Lua before mutating the key.
pub struct RedisLockLease {
  priv client : RedisClient
  priv key : String
  priv owner_token : String
  priv mut released : Bool
}

///|
pub fn RedisLockLease::key(self : RedisLockLease) -> String {
  self.key
}

///|
pub fn RedisLockLease::owner_token(self : RedisLockLease) -> String {
  self.owner_token
}

///|
pub fn RedisLockLease::is_released(self : RedisLockLease) -> Bool {
  self.released
}

///|
/// Non-blocking single-shot lock acquisition via `SET key owner_token NX PX ttl_ms`.
/// Returns `Some(lease)` on success, or `None` if already held by another owner.
pub async fn RedisLock::try_acquire(
  self : RedisLock,
  key~ : StringView,
  ttl_ms~ : Int64,
) -> RedisLockLease? raise @codec.DataError {
  if ttl_ms <= 0L {
    raise @codec.DataError::ProtocolError("RedisLock ttl_ms must be positive")
  }
  let full_key = self.scoped_key(key)
  let token = self.next_owner_token()
  let res = self.client.set(full_key, token, px=ttl_ms, nx=true)
  match res {
    Some(_) =>
      Some({
        client: self.client,
        key: full_key,
        owner_token: token,
        released: false,
      })
    None => None
  }
}

///|
/// Blocking lock acquisition with bounded `wait_timeout_ms` and cooperative `poll_interval_ms`
/// backoff (default 50ms). Returns `None` if the lock cannot be acquired within the budget.
pub async fn RedisLock::acquire(
  self : RedisLock,
  key~ : StringView,
  ttl_ms~ : Int64,
  wait_timeout_ms~ : Int32,
  poll_interval_ms? : Int32,
) -> RedisLockLease? raise @codec.DataError {
  match self.try_acquire(key~, ttl_ms~) {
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
    match self.try_acquire(key~, ttl_ms~) {
      Some(lease) => return Some(lease)
      None => ()
    }
  }
}

///|
/// Atomically extends the lease TTL via Lua (`GET == owner_token -> PEXPIRE`).
/// Returns `true` if the lease was still owned and extended; `false` if already released,
/// expired, or re-acquired by another owner.
/// Note: named `extend_ttl` because `extend` is a reserved keyword in MoonBit v1.0.0-rc1+.
pub async fn RedisLockLease::extend_ttl(
  self : RedisLockLease,
  ttl_ms~ : Int64,
) -> Bool raise @codec.DataError {
  if ttl_ms <= 0L {
    raise @codec.DataError::ProtocolError("RedisLock ttl_ms must be positive")
  }
  if self.released {
    return false
  }
  let resp = self.client.evalsha_cached(
    redis_lock_extend_lua,
    redis_lock_extend_sha1,
    keys=[self.key],
    args=[self.owner_token, ttl_ms.to_string()],
  )
  match resp {
    @resp.RespValue::Integer(n) => n > 0L
    _ => false
  }
}

///|
/// Atomically releases the lease via Lua (`GET == owner_token -> DEL`).
/// Returns `true` iff this lease owned the key and deleted it; `false` if already released,
/// expired, or currently owned by a different holder.
pub async fn RedisLockLease::release(
  self : RedisLockLease,
) -> Bool raise @codec.DataError {
  if self.released {
    return false
  }
  let resp = self.client.evalsha_cached(
    redis_lock_release_lua,
    redis_lock_release_sha1,
    keys=[self.key],
    args=[self.owner_token],
  )
  self.released = true
  match resp {
    @resp.RespValue::Integer(n) => n > 0L
    _ => false
  }
}

///|
/// Acquires the lock (single-shot by default, or waiting up to `wait_timeout_ms` if provided),
/// executes `f`, and guarantees cancel-safe bounded release via `defer @async.protect_from_cancel`
/// with a non-shielded child task timeout (ADR-012 / ADR-024).
/// Returns `None` if the lock could not be acquired; `Some(result)` if `f` completed.
pub async fn[T] RedisLock::with_lock(
  self : RedisLock,
  key~ : StringView,
  ttl_ms~ : Int64,
  wait_timeout_ms? : Int32,
  poll_interval_ms? : Int32,
  f : async () -> T,
) -> T? {
  let lease = match wait_timeout_ms {
    Some(timeout) =>
      self.acquire(key~, ttl_ms~, wait_timeout_ms=timeout, poll_interval_ms?)
    None => self.try_acquire(key~, ttl_ms~)
  }
  match lease {
    None => None
    Some(held) => {
      defer (@async.protect_from_cancel(() => {
        // ADR-012: run bounded release in a NON-SHIELDED child task so timeouts never hang.
        @async.with_task_group(cleanup_group => {
          let t = cleanup_group.spawn(allow_failure=true, () => {
            ignore(
              @async.with_timeout_opt(5000, () => {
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
      }) catch {
        _ => ()
      })
      Some(f())
    }
  }
}
