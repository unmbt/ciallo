///|
async test "Pool reuses healthy connections and discards tainted connections" {
  let next_id : Ref[Int32] = { val: 0, }
  let closed_ids : Array[Int32] = []
  let pool : @pool.Pool[Int32] = @pool.Pool::Pool(
    config=@pool.PoolConfig::PoolConfig(
      max_connections=2,
      acquire_timeout_ms=200,
    ),
    connect=() => {
      next_id.val = next_id.val + 1
      next_id.val
    },
    close=id => closed_ids.push(id),
  )
  let c1 = pool.with_conn(lease => lease.conn())
  let c2 = pool.with_conn(lease => lease.conn())
  assert_eq(c1, 1)
  assert_eq(c2, 1)
  assert_eq(pool.stats().idle, 1)

  // Taint connection 1 -> must be destroyed instead of returned to pool
  let c3 = pool.with_conn(lease => {
    lease.mark_tainted()
    lease.conn()
  })
  assert_eq(c3, 1)
  assert_eq(closed_ids, [1])
  assert_eq(pool.stats().total, 0)

  let c4 = pool.with_conn(lease => lease.conn())
  assert_eq(c4, 2)
  pool.close()
  assert_eq(closed_ids, [1, 2])
  assert_eq(pool.stats().total, 0)
}

///|
async test "Pool blocks waiters and raises PoolExhausted on timeout" {
  let next_id : Ref[Int32] = { val: 0, }
  let pool : @pool.Pool[Int32] = @pool.Pool::Pool(
    config=@pool.PoolConfig::PoolConfig(
      max_connections=1,
      acquire_timeout_ms=60,
    ),
    connect=() => {
      next_id.val = next_id.val + 1
      next_id.val
    },
    close=_ => (),
  )
  let timed_out : Ref[Bool] = { val: false, }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      ignore(
        pool.with_conn(_lease => {
          @async.sleep(220)
          ()
        }),
      )
    })
    group.spawn_bg(() => {
      @async.sleep(15)
      ignore(pool.with_conn(lease => lease.conn())) catch {
        @codec.DataError::PoolExhausted(timeout_ms=60) => timed_out.val = true
        other => abort("unexpected error: \{Repr(other)}")
      }
    })
  })
  assert_true(timed_out.val)
  assert_eq(pool.stats().idle, 1)
  pool.close()
}

///|
async test "Pool cancels waiting task cleanly without leaking slots" {
  let next_id : Ref[Int32] = { val: 0, }
  let closed : Ref[Int32] = { val: 0, }
  let pool : @pool.Pool[Int32] = @pool.Pool::Pool(
    config=@pool.PoolConfig::PoolConfig(
      max_connections=1,
      acquire_timeout_ms=500,
    ),
    connect=() => {
      next_id.val = next_id.val + 1
      next_id.val
    },
    close=_ => closed.val = closed.val + 1,
  )
  @async.with_task_group(group => {
    let holder = group.spawn(() => {
      pool.with_conn(_lease => {
        @async.sleep(80)
        "done"
      })
    })
    let waiter = group.spawn(allow_failure=true, () => {
      @async.sleep(5)
      pool.with_conn(lease => lease.conn())
    })
    @async.sleep(20)
    waiter.cancel()
    assert_eq(holder.wait(), "done")
  })
  // Slot must still be usable after waiter cancellation
  let reused = pool.with_conn(lease => lease.conn())
  assert_eq(reused, 1)
  pool.close()
  assert_eq(closed.val, 1)
}

///|
async test "Pool enforces unified acquire_timeout_ms on slow connect and maintains min_idle via warm_up and eviction" {
  // 1. Slow connect exceeding acquire_timeout_ms must fail promptly with PoolExhausted
  let slow_pool : @pool.Pool[Int32] = @pool.Pool::Pool(
    config=@pool.PoolConfig::PoolConfig(
      max_connections=2,
      acquire_timeout_ms=40,
    ),
    connect=() => {
      @async.sleep(300)
      1
    },
    close=_ => (),
  )
  let t0 = @async.now()
  let caught_timeout = try {
    ignore(slow_pool.with_conn(l => l.conn()))
    false
  } catch {
    @codec.DataError::PoolExhausted(timeout_ms=40) => true
    _ => false
  }
  assert_true(caught_timeout)
  assert_true(@async.now() - t0 < 200L)
  assert_eq(slow_pool.stats().total, 0)
  slow_pool.close()

  // 2. warm_up & taint eviction replenish idle asynchronously via background maintenance
  // without blocking the business request coroutine even when connect() is slow
  let seq : Ref[Int32] = { val: 0, }
  let slow_connect = Ref(false)
  let warm_pool : @pool.Pool[Int32] = @pool.Pool::Pool(
    config=@pool.PoolConfig::PoolConfig(
      max_connections=4,
      min_idle=2,
      acquire_timeout_ms=500,
    ),
    connect=() => {
      if slow_connect.val {
        @async.sleep(250)
      }
      seq.val += 1
      seq.val
    },
    close=_ => (),
  )
  @async.with_task_group(group => {
    warm_pool.warm_up()
    assert_eq(warm_pool.stats().idle, 2)
    warm_pool.start_background(group, sweep_interval_ms=50)
    slow_connect.val = true
    let release_start = @async.now()
    ignore(
      warm_pool.with_conn(lease => {
        lease.mark_tainted()
        lease.conn()
      }),
    )
    // Business request coroutine returns immediately instead of blocking 250ms on connect()
    assert_true(@async.now() - release_start < 150L)
    // Background maintenance finishes replenishment up to min_idle=2
    for _ in 0..<25 {
      if warm_pool.stats().idle == 2 {
        break
      }
      @async.sleep(30)
    }
    assert_eq(warm_pool.stats().idle, 2)
    warm_pool.close()
  })
}

///|
async test "Pool sweeps expired bottom-of-stack idle connections and preserves healthy conn on pre-health-check timeout" {
  let seq : Ref[Int32] = { val: 0, }
  let closed : Array[Int32] = []
  let pool : @pool.Pool[Int32] = @pool.Pool::Pool(
    config=@pool.PoolConfig::PoolConfig(
      max_connections=3,
      idle_timeout_ms=30L,
      acquire_timeout_ms=200,
    ),
    connect=() => {
      seq.val += 1
      seq.val
    },
    close=id => closed.push(id),
  )
  let l1 = pool.acquire()
  let l2 = pool.acquire()
  pool.release(l1)
  pool.release(l2)
  assert_eq(pool.stats().idle, 2)
  @async.sleep(60)
  let swept = pool.sweep_expired()
  assert_eq(swept, 2)
  assert_eq(pool.stats().idle, 0)
  assert_eq(closed.length(), 2)
  pool.close()

  // Pre-health-check deadline expiration must return untouched healthy conn to idle (NOT destroy it)
  let hc_seq : Ref[Int32] = { val: 0, }
  let hc_closed : Array[Int32] = []
  let hc_calls : Ref[Int32] = { val: 0, }
  let hc_pool : @pool.Pool[Int32] = @pool.Pool::Pool(
    config=@pool.PoolConfig::PoolConfig(
      max_connections=1,
      acquire_timeout_ms=120,
    ),
    connect=() => {
      hc_seq.val += 1
      hc_seq.val
    },
    health_check=_c => {
      hc_calls.val += 1
      @async.sleep(10)
      true
    },
    close=id => hc_closed.push(id),
  )
  // Seed one healthy connection in idle, then hold it longer than waiter's 120ms budget
  let first_lease = hc_pool.acquire()
  let mut waiter_timed_out = false
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      @async.sleep(260)
      hc_pool.release(first_lease)
    })
    ignore(hc_pool.acquire()) catch {
      @codec.DataError::PoolExhausted(_) => waiter_timed_out = true
      other => abort("unexpected error: \{Repr(other)}")
    }
  })
  assert_true(waiter_timed_out)
  assert_eq(hc_closed.length(), 0)
  assert_eq(hc_pool.stats().idle, 1)
  // Subsequent acquire reuses the same healthy connection (id == 1)
  let reused_id = hc_pool.with_conn(l => l.conn())
  assert_eq(reused_id, 1)
  assert_true(hc_calls.val >= 1)
  hc_pool.close()
}
