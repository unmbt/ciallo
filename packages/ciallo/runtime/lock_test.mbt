///|
fn init {
  let seq : Ref[Int32] = { val: 1, }
  @id.set_wasm_entropy_source(() => {
    let s = seq.val
    seq.val = s + 1
    Bytes::makei(44, i => ((i * 29 + s * 13 + 5) & 0xFF).to_byte())
  })
}

///|
priv suberror LockTestBoom {
  Boom
}

///|
async fn assert_distributed_lock_contract(
  make : () -> (&@runtime.DistributedLock, (Int64) -> Unit),
) -> Unit {
  let (lock, advance_ms) = make()

  // 1. Non-positive TTL rejected
  let bad_ttl = try lock.try_acquire(key="job:bad", ttl_ms=0L) catch {
    @runtime.RuntimeError::IoFailure(_) => true
    _ => false
  } noraise {
    _ => false
  }
  assert_true(bad_ttl)

  // 2. Acquire & mutual exclusion
  let lease1 = match lock.try_acquire(key="job:1", ttl_ms=2_000L) {
    Some(l) => l
    None => fail("expected first acquire to succeed")
  }
  assert_eq(lease1.is_released(), false)
  assert_true(!lease1.owner_token().is_empty())
  assert_true(lock.try_acquire(key="job:1", ttl_ms=2_000L) is None)

  // 3. Extend TTL while owned succeeds and keeps lock past original expiry
  advance_ms(1_500L)
  assert_true(lease1.extend_ttl(ttl_ms=5_000L))
  advance_ms(1_500L)
  assert_true(lock.try_acquire(key="job:1", ttl_ms=2_000L) is None)

  // 4. After expiry, another owner acquires; stale lease cannot extend or release it
  advance_ms(6_000L)
  let lease2 = match lock.try_acquire(key="job:1", ttl_ms=5_000L) {
    Some(l) => l
    None => fail("expected second acquire after expiry to succeed")
  }
  assert_true(lease1.owner_token() != lease2.owner_token())
  assert_eq(lease1.extend_ttl(ttl_ms=5_000L), false)
  assert_eq(lease1.release(), false)
  assert_eq(lease1.is_released(), true)
  // lease2 still holds the lock
  assert_true(lock.try_acquire(key="job:1", ttl_ms=2_000L) is None)

  // 5. Owner release succeeds once; double release & post-release extend return false
  assert_eq(lease2.release(), true)
  assert_eq(lease2.is_released(), true)
  assert_eq(lease2.release(), false)
  assert_eq(lease2.extend_ttl(ttl_ms=5_000L), false)

  // 6. Expired lease (even uncontested) fails extend & release
  let lease3 = lock.try_acquire(key="job:exp", ttl_ms=1_000L).unwrap()
  advance_ms(2_000L)
  assert_eq(lease3.extend_ttl(ttl_ms=2_000L), false)
  assert_eq(lease3.release(), false)

  // 7. with_distributed_lock: normal, error, and sticky cancellation all release
  let res = @runtime.with_distributed_lock(
    lock,
    key="job:with",
    ttl_ms=5_000L,
    _ => {
      assert_true(lock.try_acquire(key="job:with", ttl_ms=2_000L) is None)
      42
    },
  )
  assert_eq(res, Some(42))
  let after_ok = lock.try_acquire(key="job:with", ttl_ms=2_000L).unwrap()
  assert_true(after_ok.release())

  let threw = try {
    let _ : Unit? = @runtime.with_distributed_lock(
      lock,
      key="job:err",
      ttl_ms=5_000L,
      _ => raise LockTestBoom::Boom,
    )
    false
  } catch {
    LockTestBoom::Boom => true
    _ => false
  }
  assert_true(threw)
  let after_err = lock.try_acquire(key="job:err", ttl_ms=2_000L).unwrap()
  assert_true(after_err.release())

  let entered = @async.Cond::Cond()
  let inside : Ref[Bool] = { val: false, }
  @async.with_task_group(tg => {
    let holder = tg.spawn(allow_failure=true, () => {
      ignore(
        @runtime.with_distributed_lock(lock, key="job:cancel", ttl_ms=5_000L, _ => {
          inside.val = true
          entered.broadcast()
          @async.sleep(10_000)
        }),
      )
    })
    while !inside.val {
      entered.wait()
    }
    assert_true(lock.try_acquire(key="job:cancel", ttl_ms=2_000L) is None)
    holder.cancel()
    holder.wait() catch {
      _ => ()
    }
  })
  let after_cancel = lock.try_acquire(key="job:cancel", ttl_ms=2_000L).unwrap()
  assert_true(after_cancel.release())
}

///|
async test "TASK-13: MemoryKv compare_and_swap and expire_if_equals atomicity" {
  let clock = @runtime.FixedClock::FixedClock(start_micros=1_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)

  // Missing key fails
  assert_eq(@runtime.KvStore::compare_and_swap(kv, "k", "a", "b"), false)
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k", "a", 10), false)

  // Put and CAS match/mismatch
  @runtime.KvStore::put(kv, "k", "v1", ttl_sec=5)
  assert_eq(@runtime.KvStore::compare_and_swap(kv, "k", "wrong", "v2"), false)
  assert_eq(
    @runtime.KvStore::compare_and_swap(kv, "k", "v1", "v2", ttl_sec=10),
    true,
  )
  assert_eq(@runtime.KvStore::get(kv, "k"), Some("v2"))

  // Expire if equals extends TTL past original expiry
  clock.advance(8_000_000L)
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k", "wrong", 20), false)
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k", "v2", 20), true)
  clock.advance(10_000_000L)
  assert_eq(@runtime.KvStore::get(kv, "k"), Some("v2"))

  // Expired key fails CAS & expire_if_equals
  clock.advance(25_000_000L)
  assert_eq(@runtime.KvStore::compare_and_swap(kv, "k", "v2", "v3"), false)
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k", "v2", 10), false)

  // Non-positive ttl_sec deletes when expected matches
  @runtime.KvStore::put(kv, "k2", "x")
  assert_eq(
    @runtime.KvStore::compare_and_swap(kv, "k2", "no", "y", ttl_sec=0),
    false,
  )
  assert_eq(
    @runtime.KvStore::compare_and_swap(kv, "k2", "x", "y", ttl_sec=0),
    true,
  )
  assert_eq(@runtime.KvStore::get(kv, "k2"), None)

  @runtime.KvStore::put(kv, "k3", "x")
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k3", "x", 0), true)
  assert_eq(@runtime.KvStore::get(kv, "k3"), None)

  // Concurrent CAS race: exactly one winner
  @runtime.KvStore::put(kv, "race", "init")
  let winners : Ref[Int32] = { val: 0, }
  @async.with_task_group(tg => {
    for i in 0..<8 {
      let val = "w\{i}"
      tg.spawn_bg(() => {
        if @runtime.KvStore::compare_and_swap(kv, "race", "init", val) {
          winners.val += 1
        }
      })
    }
  })
  assert_eq(winners.val, 1)
}

///|
async test "TASK-13: KvDistributedLock satisfies DistributedLock contract" {
  assert_distributed_lock_contract(() => {
    let clock = @runtime.FixedClock::FixedClock(start_micros=10_000_000_000L)
    let kv = @runtime.MemoryKv::MemoryKv(clock~)
    let lock = @runtime.KvDistributedLock::KvDistributedLock(
      kv as &@runtime.KvStore,
      key_prefix="lock:",
      clock~,
    )
    (lock as &@runtime.DistributedLock, ms => clock.advance(ms * 1000L))
  })
}

///|
async test "TASK-13: acquire_distributed_lock waits until released or times out" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let lock = @runtime.KvDistributedLock::KvDistributedLock(
    kv as &@runtime.KvStore,
  )
  let first = lock.try_acquire(key="wait:1", ttl_ms=5_000L).unwrap()
  assert_true(
    @runtime.acquire_distributed_lock(
      lock as &@runtime.DistributedLock,
      key="wait:1",
      ttl_ms=5_000L,
      wait_timeout_ms=25,
      poll_interval_ms=10,
    )
    is None,
  )
  @async.with_task_group(tg => {
    tg.spawn_bg(() => {
      @async.sleep(20)
      ignore(first.release())
    })
    let second = @runtime.acquire_distributed_lock(
      lock as &@runtime.DistributedLock,
      key="wait:1",
      ttl_ms=5_000L,
      wait_timeout_ms=500,
      poll_interval_ms=10,
    )
    assert_true(second is Some(_))
    ignore(second.unwrap().release())
  })
}

///|
priv struct NonAtomicTestKv {
  data : Map[String, String]
}

///|
impl @runtime.KvStore for NonAtomicTestKv with fn get(self, key) -> String? raise @runtime.RuntimeError {
  self.data.get(key.to_owned())
}

///|
impl @runtime.KvStore for NonAtomicTestKv with fn put(
  self,
  key,
  value,
  ttl_sec?,
) -> Unit raise @runtime.RuntimeError {
  ignore(ttl_sec)
  self.data[key.to_owned()] = value.to_owned()
}

///|
impl @runtime.KvStore for NonAtomicTestKv with fn delete(self, key) -> Unit raise @runtime.RuntimeError {
  self.data.remove(key.to_owned())
}

///|
async test "R5 TASK-03: KvDistributedLock fails closed on KvStore without atomic CAS" {
  let kv : NonAtomicTestKv = { data: Map([]), }
  assert_false((kv as &@runtime.KvStore).supports_atomic_cas())
  let lock = @runtime.KvDistributedLock::KvDistributedLock(
    kv as &@runtime.KvStore,
  )
  let rejected = try {
    ignore(lock.try_acquire(key="job:1", ttl_ms=5_000L))
    false
  } catch {
    @runtime.RuntimeError::Unavailable(_) => true
    _ => false
  }
  assert_true(rejected)
}
