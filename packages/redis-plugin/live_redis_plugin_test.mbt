///|
async test "live Redis E2E: RedisKvStore full @runtime.KvStore contract against real Redis (3.0+)" {
  let env_vars = @env.get_env_vars()
  let host = match env_vars.get("CIALLO_TEST_REDIS_HOST") {
    Some(h) if !h.is_empty() => h
    _ => return
  }
  let port = match env_vars.get("CIALLO_TEST_REDIS_PORT") {
    Some(p) => @string.parse_int(p) catch { _ => 6379 }
    None => 6379
  }
  let client = @redis_client.RedisClient::connect(
    config=@redis_client.RedisConfig::RedisConfig(host~, port~),
  )
  defer (@async.protect_from_cancel(() => client.close()) catch { _ => () })

  let prefix = "ciallo:live:kv:"
  let kv : &@runtime.KvStore = @redis_plugin.RedisKvStore::RedisKvStore(
    client,
    namespace_prefix=prefix,
  )
  defer (@async.protect_from_cancel(() => {
    ignore(
      client.del(["\{prefix}k1", "\{prefix}ttl", "\{prefix}nx", "\{prefix}zero"]),
    )
  }) catch {
    _ => ()
  })
  ignore(
    client.del(["\{prefix}k1", "\{prefix}ttl", "\{prefix}nx", "\{prefix}zero"]),
  )

  // get / put / overwrite / delete
  assert_eq(kv.get("k1"), None)
  kv.put("k1", "v1", ttl_sec=60)
  assert_eq(kv.get("k1"), Some("v1"))
  kv.put("k1", "v2")
  assert_eq(kv.get("k1"), Some("v2"))
  // Non-positive TTL deletes key cleanly without Redis EX 0 error
  kv.put("k1", "v3", ttl_sec=0)
  assert_eq(kv.get("k1"), None)

  // Real TTL expiration (1s)
  kv.put("ttl", "short", ttl_sec=1)
  assert_eq(kv.get("ttl"), Some("short"))
  @async.sleep(1150)
  assert_eq(kv.get("ttl"), None)

  // put_if_absent (SET NX EX)
  assert_true(kv.put_if_absent("nx", "owner-1", ttl_sec=30))
  assert_false(kv.put_if_absent("nx", "owner-2", ttl_sec=30))
  assert_eq(kv.get("nx"), Some("owner-1"))
  assert_false(kv.put_if_absent("nx", "owner-3", ttl_sec=0))
  assert_true(kv.put_if_absent("zero", "ephemeral", ttl_sec=0))
  assert_eq(kv.get("zero"), None)

  // delete_if_equals (atomic Lua EVALSHA/EVAL CAS delete)
  assert_false(kv.delete_if_equals("nx", "wrong-owner"))
  assert_eq(kv.get("nx"), Some("owner-1"))
  assert_true(kv.delete_if_equals("nx", "owner-1"))
  assert_eq(kv.get("nx"), None)
  assert_false(kv.delete_if_equals("nx", "owner-1"))

  // delete idempotency
  kv.put("k1", "bye")
  kv.delete("k1")
  assert_eq(kv.get("k1"), None)
  kv.delete("k1")
}
