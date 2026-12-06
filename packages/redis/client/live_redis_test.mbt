///|
async test "live Redis 7 E2E: PING, SET/GET/DEL, concurrent pipelining, and Lua EVAL" {
  let env_vars = @env.get_env_vars()
  let host = match env_vars.get("CIALLO_TEST_REDIS_HOST") {
    Some(h) if !h.is_empty() => h
    _ => return
  }
  let port = match env_vars.get("CIALLO_TEST_REDIS_PORT") {
    Some(p) => @string.parse_int(p) catch { _ => 6379 }
    None => 6379
  }
  let cfg = @client.RedisConfig::RedisConfig(host~, port~)
  let redis = @client.RedisClient::connect(config=cfg)
  defer (@async.protect_from_cancel(() => redis.close()) catch { _ => () })

  assert_eq(redis.ping(), "PONG")
  let key = "ciallo:live:redis7:smoke"
  ignore(redis.set(key, "ok-redis7", ex=60))
  assert_eq(redis.get(key), Some("ok-redis7"))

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
  assert_eq(eval_res, @resp.RespValue::BulkString(b"ok-redis7"))
  ignore(redis.del([key]))
}
