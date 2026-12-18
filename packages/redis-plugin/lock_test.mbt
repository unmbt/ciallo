///|
priv suberror RedisLockTestBoom {
  Boom
}

///|
async fn run_redis_lock_contract(
  lock : &@runtime.DistributedLock,
  advance_ms : (Int64) -> Unit,
) -> Unit {
  let bad = try lock.try_acquire(key="r", ttl_ms=0L) catch {
    @runtime.RuntimeError::IoFailure(_) => true
    _ => false
  } noraise {
    _ => false
  }
  assert_true(bad)

  let l1 = lock.try_acquire(key="r", ttl_ms=2_000L).unwrap()
  assert_true(lock.try_acquire(key="r", ttl_ms=2_000L) is None)

  advance_ms(1_500L)
  assert_true(l1.extend_ttl(ttl_ms=5_000L))
  advance_ms(1_500L)
  assert_true(lock.try_acquire(key="r", ttl_ms=2_000L) is None)

  advance_ms(6_000L)
  let l2 = lock.try_acquire(key="r", ttl_ms=5_000L).unwrap()
  assert_eq(l1.extend_ttl(ttl_ms=5_000L), false)
  assert_eq(l1.release(), false)
  assert_true(lock.try_acquire(key="r", ttl_ms=2_000L) is None)
  assert_eq(l2.release(), true)
  assert_eq(l2.release(), false)

  let l3 = lock.try_acquire(key="exp", ttl_ms=1_000L).unwrap()
  advance_ms(2_000L)
  assert_eq(l3.extend_ttl(ttl_ms=2_000L), false)
  assert_eq(l3.release(), false)

  let threw = try {
    let _ : Unit? = @runtime.with_distributed_lock(
      lock,
      key="err",
      ttl_ms=5_000L,
      _ => raise RedisLockTestBoom::Boom,
    )
    false
  } catch {
    RedisLockTestBoom::Boom => true
    _ => false
  }
  assert_true(threw)
  assert_true(lock.try_acquire(key="err", ttl_ms=1_000L).unwrap().release())

  let entered = @async.Cond::Cond()
  let inside : Ref[Bool] = { val: false, }
  @async.with_task_group(tg => {
    let h = tg.spawn(allow_failure=true, () => {
      ignore(
        @runtime.with_distributed_lock(lock, key="cancel", ttl_ms=5_000L, _ => {
          inside.val = true
          entered.broadcast()
          @async.sleep(10_000)
        }),
      )
    })
    while !inside.val {
      entered.wait()
    }
    h.cancel()
    h.wait() catch {
      _ => ()
    }
  })
  assert_true(lock.try_acquire(key="cancel", ttl_ms=1_000L).unwrap().release())
}

///|
async test "TASK-13: RedisKvStore atomic compare_and_swap and expire_if_equals via Lua" {
  let mock = PluginMockTransport::new()
  let client = @redis_client.RedisClient::from_transport(
    mock as &@redis_client.RedisTransport,
  )
  let kv = @redis_plugin.RedisKvStore::RedisKvStore(
    client,
    namespace_prefix="ns:",
  )
  assert_eq(@runtime.KvStore::compare_and_swap(kv, "k", "a", "b"), false)
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k", "a", 5), false)

  @runtime.KvStore::put(kv, "k", "v1", ttl_sec=5)
  assert_eq(@runtime.KvStore::compare_and_swap(kv, "k", "no", "v2"), false)
  assert_eq(
    @runtime.KvStore::compare_and_swap(kv, "k", "v1", "v2", ttl_sec=10),
    true,
  )
  assert_eq(@runtime.KvStore::get(kv, "k"), Some("v2"))

  // Extend via EXPIRE Lua
  mock.advance_ms(8_000L)
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k", "no", 20), false)
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k", "v2", 20), true)
  mock.advance_ms(10_000L)
  assert_eq(@runtime.KvStore::get(kv, "k"), Some("v2"))

  // Swap without TTL removes expiry
  assert_eq(@runtime.KvStore::compare_and_swap(kv, "k", "v2", "v3"), true)
  mock.advance_ms(100_000L)
  assert_eq(@runtime.KvStore::get(kv, "k"), Some("v3"))

  // Non-positive TTL deletes when expected matches
  assert_eq(
    @runtime.KvStore::compare_and_swap(kv, "k", "no", "v4", ttl_sec=0),
    false,
  )
  assert_eq(
    @runtime.KvStore::compare_and_swap(kv, "k", "v3", "v4", ttl_sec=0),
    true,
  )
  assert_eq(@runtime.KvStore::get(kv, "k"), None)

  @runtime.KvStore::put(kv, "k2", "x")
  assert_eq(@runtime.KvStore::expire_if_equals(kv, "k2", "x", -1), true)
  assert_eq(@runtime.KvStore::get(kv, "k2"), None)
  assert_true(mock.evalsha_calls > 0)
  client.close()
}

///|
async test "TASK-13: RedisDistributedLock and KvDistributedLock(RedisKvStore) satisfy contract + bundle_client injects distributed_lock_key" {
  let mock = PluginMockTransport::new()
  let client = @redis_client.RedisClient::from_transport(
    mock as &@redis_client.RedisTransport,
  )
  let seen_key : Ref[String?] = { val: None, }
  let app = @core.App::App()
    .use_bundle(@redis_plugin.bundle_client(client, namespace_prefix="app:"))
    .get("/lock", ctx => {
      let dlock = ctx.state(@redis_plugin.distributed_lock_key)
      let lease = dlock.try_acquire(key="req", ttl_ms=3_000L).unwrap()
      seen_key.val = Some(lease.key())
      ignore(lease.release())
      @http.Response::text("ok")
    })
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/lock"),
  )
  assert_eq(resp.status, 200)
  assert_eq(seen_key.val, Some("app:req"))

  let rlock = @redis_plugin.RedisDistributedLock::RedisDistributedLock(
    client,
    key_prefix="rl:",
  )
  run_redis_lock_contract(rlock as &@runtime.DistributedLock, ms => {
    mock.advance_ms(ms)
  })

  let rkv = @redis_plugin.RedisKvStore::RedisKvStore(
    client,
    namespace_prefix="kv:",
  )
  let kv_lock = @runtime.KvDistributedLock::KvDistributedLock(
    rkv as &@runtime.KvStore,
    key_prefix="kl:",
    seed=42UL,
  )
  run_redis_lock_contract(kv_lock as &@runtime.DistributedLock, ms => {
    mock.advance_ms(ms)
  })
  app.stop_lifecycles()
}
