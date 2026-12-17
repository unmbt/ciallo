///|
extern "js" fn js_start_mock_resp_tcp_server() -> @js_async.Promise[
  (Int32, () -> Unit),
] =
  #| async () => {
  #|   const netMod = await import("node:net");
  #|   const net = netMod.default || netMod;
  #|   const server = net.createServer((sock) => {
  #|     let buf = "";
  #|     sock.on("data", (chunk) => {
  #|       buf += chunk.toString("utf8");
  #|       while (buf.includes("\r\n")) {
  #|         if (buf.includes("HELLO")) {
  #|           buf = "";
  #|           sock.write("%1\r\n$6\r\nserver\r\n$5\r\nredis\r\n");
  #|         } else if (buf.includes("PING")) {
  #|           buf = "";
  #|           sock.write("+PONG\r\n");
  #|         } else if (buf.includes("GET")) {
  #|           buf = "";
  #|           sock.write("$5\r\nhello\r\n");
  #|         } else {
  #|           break;
  #|         }
  #|       }
  #|     });
  #|   });
  #|   await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  #|   const port = server.address().port;
  #|   return { _0: port | 0, _1: () => { try { server.close(); } catch (_) {} } };
  #| }

///|
async test "JS TCP Redis transport connects over node:net and executes PING/GET" {
  let (port, stop_server) = js_start_mock_resp_tcp_server().wait()
  defer stop_server()
  let redis = @client.RedisClient::connect(
    config=@client.RedisConfig::RedisConfig(
      host="127.0.0.1",
      port~,
      protocol_version=3,
    ),
  )
  defer @async.protect_from_cancel(() => redis.close())
  inspect(redis.ping(), content="PONG")
  debug_inspect(redis.get("greeting"), content="Some(\"hello\")")
}

///|
extern "js" fn js_get_env_str(name : String) -> String =
  #| (name) => {
  #|   if (typeof globalThis.process !== "undefined" && globalThis.process && globalThis.process.env) {
  #|     const v = globalThis.process.env[name];
  #|     return typeof v === "string" ? v : "";
  #|   }
  #|   return "";
  #| }

///|
async test "JS TCP live Redis E2E: RedisClient + RedisLock against Redis 3.0+ when CIALLO_TEST_REDIS_HOST is set" {
  let host = js_get_env_str("CIALLO_TEST_REDIS_HOST")
  if host.is_empty() {
    return
  }
  let port_str = js_get_env_str("CIALLO_TEST_REDIS_PORT")
  let port = if port_str.is_empty() {
    6379
  } else {
    @string.parse_int(port_str) catch {
      _ => 6379
    }
  }
  let redis = @client.RedisClient::connect(
    config=@client.RedisConfig::RedisConfig(host~, port~),
  )
  defer (@async.protect_from_cancel(() => redis.close()) catch { _ => () })

  assert_eq(redis.ping(), "PONG")
  let key = "ciallo:live:js:lock:smoke"
  defer (@async.protect_from_cancel(() => ignore(redis.del([key]))) catch {
    _ => ()
  })
  let lock = @client.RedisLock::RedisLock(redis)
  guard lock.try_acquire(key~, ttl_ms=5000L) is Some(lease) else {
    fail("expected JS lock acquire")
  }
  assert_true(lock.try_acquire(key~, ttl_ms=5000L) is None)
  assert_true(lease.extend_ttl(ttl_ms=6000L))
  assert_true(lease.release())
  assert_eq(redis.get(key), None)
}
