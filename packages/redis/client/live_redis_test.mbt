///|
async test "live Redis E2E: PING, SET/GET/DEL, concurrent pipelining, Lua EVAL, and RESP3->RESP2 fallback" {
  let env_vars = @env.get_env_vars()
  let host = match env_vars.get("CIALLO_TEST_REDIS_HOST") {
    Some(h) if !h.is_empty() => h
    _ => return
  }
  let port = match env_vars.get("CIALLO_TEST_REDIS_PORT") {
    Some(p) => @string.parse_int(p) catch { _ => 6379 }
    None => 6379
  }
  // Default config uses RESP2 (compatible with Redis 3.0..8.0 out of the box)
  let cfg = @client.RedisConfig::RedisConfig(host~, port~)
  let redis = @client.RedisClient::connect(config=cfg)
  defer (@async.protect_from_cancel(() => redis.close()) catch { _ => () })

  assert_eq(redis.ping(), "PONG")
  let key = "ciallo:live:redis:smoke"
  defer (@async.protect_from_cancel(() => ignore(redis.del([key]))) catch {
    _ => ()
  })
  ignore(redis.set(key, "ok-redis", ex=60))
  assert_eq(redis.get(key), Some("ok-redis"))

  // Concurrent pipelining across 8 fibers
  let results : Array[String] = []
  @async.with_task_group(group => {
    for i in 0..<8 {
      let idx = i
      group.spawn_bg(() => {
        let k = "ciallo:live:pipe:\{idx}"
        let v = "val-\{idx}"
        ignore(redis.set(k, v, ex=60))
        match redis.get(k) {
          Some(got) => {
            assert_eq(got, v)
            results.push(got)
          }
          None => fail("missing pipelined key \{k}")
        }
        ignore(redis.del([k]))
      })
    }
  })
  assert_eq(results.length(), 8)

  // Atomic Lua EVAL check
  let eval_res = redis.send_command([
    b"EVAL",
    b"return redis.call('GET', KEYS[1])",
    b"1",
    @utf8.encode(key),
  ])
  assert_eq(eval_res, @resp.RespValue::BulkString(b"ok-redis"))

  // Explicit protocol_version=3 also connects cleanly (gracefully falling back to RESP2 on Redis 3.0)
  let c3 = @client.RedisClient::connect(
    config=@client.RedisConfig::RedisConfig(host~, port~, protocol_version=3),
  )
  defer (@async.protect_from_cancel(() => c3.close()) catch { _ => () })
  assert_eq(c3.ping(), "PONG")
}

///|
async test "live Redis E2E: RedisLock mutual exclusion, wait/timeout, extend_ttl, expiry, non-owner release, and cancel-safe with_lock" {
  let env_vars = @env.get_env_vars()
  let host = match env_vars.get("CIALLO_TEST_REDIS_HOST") {
    Some(h) if !h.is_empty() => h
    _ => return
  }
  let port = match env_vars.get("CIALLO_TEST_REDIS_PORT") {
    Some(p) => @string.parse_int(p) catch { _ => 6379 }
    None => 6379
  }
  let redis = @client.RedisClient::connect(
    config=@client.RedisConfig::RedisConfig(host~, port~),
  )
  defer (@async.protect_from_cancel(() => redis.close()) catch { _ => () })

  let prefix = "ciallo:live:lock:"
  let k_mutex = "mutex"
  let k_wait = "wait"
  let k_exp = "expire"
  let k_cancel = "cancel"
  defer (@async.protect_from_cancel(() => {
    ignore(
      redis.del([
        "\{prefix}\{k_mutex}",
        "\{prefix}\{k_wait}",
        "\{prefix}\{k_exp}",
        "\{prefix}\{k_cancel}",
      ]),
    )
  }) catch {
    _ => ()
  })
  ignore(
    redis.del([
      "\{prefix}\{k_mutex}",
      "\{prefix}\{k_wait}",
      "\{prefix}\{k_exp}",
      "\{prefix}\{k_cancel}",
    ]),
  )

  let lock_a = @client.RedisLock::RedisLock(redis, key_prefix=prefix)
  let lock_b = @client.RedisLock::RedisLock(redis, key_prefix=prefix)

  // 1. Mutual exclusion & idempotent release
  guard lock_a.try_acquire(key=k_mutex, ttl_ms=5000L) is Some(la) else {
    fail("expected lock_a to acquire")
  }
  assert_true(lock_b.try_acquire(key=k_mutex, ttl_ms=5000L) is None)
  assert_true(la.release())
  assert_false(la.release())

  // 2. Wait timeout & concurrent handoff
  guard lock_a.try_acquire(key=k_wait, ttl_ms=5000L) is Some(lw1) else {
    fail("expected lw1")
  }
  assert_true(
    lock_b.acquire(
      key=k_wait,
      ttl_ms=5000L,
      wait_timeout_ms=60,
      poll_interval_ms=15,
    )
    is None,
  )
  let handoff_ok = Ref(false)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      @async.sleep(40)
      assert_true(lw1.release())
    })
    group.spawn_bg(() => {
      match
        lock_b.acquire(
          key=k_wait,
          ttl_ms=5000L,
          wait_timeout_ms=500,
          poll_interval_ms=15,
        ) {
        Some(lw2) => {
          handoff_ok.val = true
          assert_true(lw2.release())
        }
        None => ()
      }
    })
  })
  assert_true(handoff_ok.val)

  // 3. extend_ttl success, real Redis PX expiry, and non-owner release protection
  guard lock_a.try_acquire(key=k_exp, ttl_ms=150L) is Some(le1) else {
    fail("expected le1")
  }
  @async.sleep(60)
  assert_true(le1.extend_ttl(ttl_ms=250L))
  @async.sleep(120)
  // Still owned past original 150ms because extend_ttl refreshed PX to 250ms
  assert_true(lock_b.try_acquire(key=k_exp, ttl_ms=5000L) is None)
  // Wait for extended TTL to expire in real Redis
  @async.sleep(220)
  assert_false(le1.extend_ttl(ttl_ms=5000L))
  guard lock_b.try_acquire(key=k_exp, ttl_ms=5000L) is Some(le2) else {
    fail("expected le2 after real Redis expiry")
  }
  // Stale le1 MUST return false and MUST NOT delete le2's key!
  assert_false(le1.release())
  assert_eq(redis.get("\{prefix}\{k_exp}"), Some(le2.owner_token()))
  assert_true(le2.release())

  // 4. with_lock cancellation safety against real Redis
  let started = Ref(false)
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      ignore(
        lock_a.with_lock(key=k_cancel, ttl_ms=5000L, () => {
          started.val = true
          @async.sleep(5000)
          "never"
        }),
      )
    })
    while !started.val {
      @async.sleep(5)
    }
    assert_true(redis.get("\{prefix}\{k_cancel}") is Some(_))
    t.cancel()
  })
  assert_eq(redis.get("\{prefix}\{k_cancel}"), None)
}
