///|
priv struct PluginMockEntry {
  value : String
  expires_at_ms : Int64?
}

///|
priv struct PluginMockTransport {
  kv : Map[String, PluginMockEntry]
  scripts : Map[String, String]
  outbox : Array[@resp.RespValue]
  mut time_offset_ms : Int64
  mut evalsha_calls : Int32
  mut eval_calls : Int32
  mut fail_next : @codec.DataError?
  mut closed : Bool
}

///|
fn PluginMockTransport::new() -> PluginMockTransport {
  {
    kv: Map([]),
    scripts: Map([]),
    outbox: [],
    time_offset_ms: 0L,
    evalsha_calls: 0,
    eval_calls: 0,
    fail_next: None,
    closed: false,
  }
}

///|
fn PluginMockTransport::now_ms(self : PluginMockTransport) -> Int64 {
  @async.now() + self.time_offset_ms
}

///|
fn PluginMockTransport::advance_ms(
  self : PluginMockTransport,
  delta : Int64,
) -> Unit {
  self.time_offset_ms = self.time_offset_ms + delta
}

///|
fn PluginMockTransport::get_live(
  self : PluginMockTransport,
  key : String,
) -> PluginMockEntry? {
  match self.kv.get(key) {
    None => None
    Some(entry) =>
      match entry.expires_at_ms {
        Some(exp) if self.now_ms() >= exp => {
          self.kv.remove(key)
          None
        }
        _ => Some(entry)
      }
  }
}

///|
fn PluginMockTransport::exec_lua(
  self : PluginMockTransport,
  src : String,
  parts : Array[String],
) -> @resp.RespValue {
  if src.contains("PEXPIRE") && parts.length() >= 6 {
    let key = parts[3]
    let expected = parts[4]
    let ttl_ms = @string.parse_int64(parts[5]) catch { _ => 0L }
    if ttl_ms <= 0L {
      return @resp.RespValue::SimpleError("ERR invalid expire time")
    }
    match self.get_live(key) {
      Some(entry) if entry.value == expected => {
        self.kv[key] = {
          value: entry.value,
          expires_at_ms: Some(self.now_ms() + ttl_ms),
        }
        @resp.RespValue::Integer(1L)
      }
      _ => @resp.RespValue::Integer(0L)
    }
  } else if src.contains("'EX'") && parts.length() >= 7 {
    let key = parts[3]
    let expected = parts[4]
    let new_val = parts[5]
    let ttl_sec = @string.parse_int64(parts[6]) catch { _ => 0L }
    if ttl_sec <= 0L {
      return @resp.RespValue::SimpleError("ERR invalid expire time")
    }
    match self.get_live(key) {
      Some(entry) if entry.value == expected => {
        self.kv[key] = {
          value: new_val,
          expires_at_ms: Some(self.now_ms() + ttl_sec * 1000L),
        }
        @resp.RespValue::Integer(1L)
      }
      _ => @resp.RespValue::Integer(0L)
    }
  } else if src.contains("'SET'") && parts.length() >= 6 {
    let key = parts[3]
    let expected = parts[4]
    let new_val = parts[5]
    match self.get_live(key) {
      Some(entry) if entry.value == expected => {
        self.kv[key] = { value: new_val, expires_at_ms: None, }
        @resp.RespValue::Integer(1L)
      }
      _ => @resp.RespValue::Integer(0L)
    }
  } else if src.contains("'EXPIRE'") && parts.length() >= 6 {
    let key = parts[3]
    let expected = parts[4]
    let ttl_sec = @string.parse_int64(parts[5]) catch { _ => 0L }
    if ttl_sec <= 0L {
      return @resp.RespValue::SimpleError("ERR invalid expire time")
    }
    match self.get_live(key) {
      Some(entry) if entry.value == expected => {
        self.kv[key] = {
          value: entry.value,
          expires_at_ms: Some(self.now_ms() + ttl_sec * 1000L),
        }
        @resp.RespValue::Integer(1L)
      }
      _ => @resp.RespValue::Integer(0L)
    }
  } else if src.contains("DEL") && parts.length() >= 5 {
    let key = parts[3]
    let expected = parts[4]
    match self.get_live(key) {
      Some(entry) if entry.value == expected => {
        self.kv.remove(key)
        @resp.RespValue::Integer(1L)
      }
      _ => @resp.RespValue::Integer(0L)
    }
  } else {
    @resp.RespValue::Array([
      @resp.RespValue::Integer(1L),
      @resp.RespValue::Integer(9L),
      @resp.RespValue::Integer(20000L),
      @resp.RespValue::Integer(0L),
    ])
  }
}

///|
impl @redis_client.RedisTransport for PluginMockTransport with fn send_raw(
  self,
  payload,
) -> Unit raise @codec.DataError {
  @async.pause()
  match self.fail_next {
    Some(err) => {
      self.fail_next = None
      raise err
    }
    None => ()
  }
  let dec = @resp.RespDecoder::RespDecoder()
  dec.feed(payload[:])
  while true {
    match dec.next_frame() {
      None => break
      Some(@resp.RespValue::Array(items)) => {
        let parts : Array[String] = []
        for it in items {
          match it {
            @resp.RespValue::BulkString(b) =>
              parts.push(@utf8.decode(b) catch { _ => "" })
            @resp.RespValue::SimpleString(s) => parts.push(s)
            _ => ()
          }
        }
        if !parts.is_empty() && parts[0] == "PING" {
          self.outbox.push(@resp.RespValue::SimpleString("PONG"))
        } else if !parts.is_empty() && parts[0] == "SET" && parts.length() >= 3 {
          let key = parts[1]
          let val = parts[2]
          let mut nx = false
          let mut ttl_ms : Int64? = None
          let mut invalid_ttl = false
          let mut i = 3
          while i < parts.length() {
            let opt = parts[i].to_upper()
            if opt == "NX" {
              nx = true
              i = i + 1
            } else if opt == "EX" && i + 1 < parts.length() {
              let sec = @string.parse_int64(parts[i + 1]) catch { _ => 0L }
              if sec <= 0L {
                invalid_ttl = true
              } else {
                ttl_ms = Some(sec * 1000L)
              }
              i = i + 2
            } else if opt == "PX" && i + 1 < parts.length() {
              let ms = @string.parse_int64(parts[i + 1]) catch { _ => 0L }
              if ms <= 0L {
                invalid_ttl = true
              } else {
                ttl_ms = Some(ms)
              }
              i = i + 2
            } else {
              i = i + 1
            }
          }
          if invalid_ttl {
            self.outbox.push(
              @resp.RespValue::SimpleError(
                "ERR invalid expire time in 'set' command",
              ),
            )
          } else if nx && self.get_live(key) is Some(_) {
            self.outbox.push(@resp.RespValue::Null)
          } else {
            let expires_at_ms = match ttl_ms {
              Some(ms) => Some(self.now_ms() + ms)
              None => None
            }
            self.kv[key] = { value: val, expires_at_ms, }
            self.outbox.push(@resp.RespValue::SimpleString("OK"))
          }
        } else if !parts.is_empty() && parts[0] == "GET" && parts.length() >= 2 {
          match self.get_live(parts[1]) {
            Some(entry) =>
              self.outbox.push(
                @resp.RespValue::BulkString(@utf8.encode(entry.value)),
              )
            None => self.outbox.push(@resp.RespValue::Null)
          }
        } else if !parts.is_empty() && parts[0] == "DEL" && parts.length() >= 2 {
          let mut removed = 0L
          for i in 1..<parts.length() {
            if self.get_live(parts[i]) is Some(_) {
              self.kv.remove(parts[i])
              removed = removed + 1L
            }
          }
          self.outbox.push(@resp.RespValue::Integer(removed))
        } else if !parts.is_empty() &&
          parts[0] == "EVALSHA" &&
          parts.length() >= 3 {
          self.evalsha_calls += 1
          let sha = parts[1]
          match self.scripts.get(sha) {
            None =>
              self.outbox.push(
                @resp.RespValue::SimpleError("NOSCRIPT No matching script"),
              )
            Some(src) => self.outbox.push(self.exec_lua(src, parts))
          }
        } else if !parts.is_empty() && parts[0] == "EVAL" && parts.length() >= 3 {
          self.eval_calls += 1
          let src = parts[1]
          self.scripts[@redis_client.sha1_str_hex(src)] = src
          self.outbox.push(self.exec_lua(src, parts))
        } else {
          self.outbox.push(@resp.RespValue::SimpleString("OK"))
        }
      }
      Some(_) => ()
    }
  }
}

///|
impl @redis_client.RedisTransport for PluginMockTransport with fn recv_resp(
  self,
) -> @resp.RespValue raise @codec.DataError {
  @async.pause()
  let first = self.outbox[0]
  let rest : Array[@resp.RespValue] = []
  for i in 1..<self.outbox.length() {
    rest.push(self.outbox[i])
  }
  self.outbox.clear()
  for x in rest {
    self.outbox.push(x)
  }
  first
}

///|
impl @redis_client.RedisTransport for PluginMockTransport with fn close(self) -> Unit {
  @async.pause()
  self.closed = true
}

///|
async test "RedisKvStore and CapabilityBundle integrate cleanly with ciallo App" {
  let mock = PluginMockTransport::new()
  let client = @redis_client.RedisClient::from_transport(
    mock as &@redis_client.RedisTransport,
  )
  let app = @core.App::App()
    .use_bundle(@redis_plugin.bundle_client(client, namespace_prefix="app:"))
    .get("/kv", ctx => {
      let kv = ctx.state(@redis_plugin.kv_key)
      let lock = ctx.state(@redis_plugin.lock_key)
      kv.put("hello", "world", ttl_sec=60)
      let v = kv.get("hello").unwrap_or("missing")
      let wrong_del = kv.delete_if_equals("hello", "other")
      let right_del = kv.delete_if_equals("hello", "world")
      let after = kv.get("hello").unwrap_or("deleted")
      let locked_val = lock
        .with_lock(key="req:1", ttl_ms=5000L, () => "locked")
        .unwrap_or("none")
      @http.Response::text(
        "\{v}|\{wrong_del}|\{right_del}|\{after}|\{locked_val}",
      )
    })

  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/kv",
    headers=@http.Headers::Headers(),
    body=@http.Body::Empty,
  )
  let resp = app.fetch(req)
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "world|false|true|deleted|locked")
  // First delete_if_equals fell back to EVAL once after NOSCRIPT; second & lock release reused cached EVALSHA
  assert_eq(mock.evalsha_calls, 3)
  assert_eq(mock.eval_calls, 1)

  // PERF-02: redis_eval_lua bridges RedisClient -> EVALSHA-cached evaluator
  let eval_fn = @redis_plugin.redis_eval_lua(client)
  let r1 = eval_fn("return {1, 9, 20000, 0}", ["rl:k"], ["10", "60000"])
  let r2 = eval_fn("return {1, 9, 20000, 0}", ["rl:k"], ["10", "60000"])
  assert_eq(r1, [1L, 9L, 20000L, 0L])
  assert_eq(r2, [1L, 9L, 20000L, 0L])
  assert_eq(mock.evalsha_calls, 5)
  assert_eq(mock.eval_calls, 2)

  let checks = app.health_checks()
  assert_eq(checks.length(), 1)
  let hs = checks[0].check()
  assert_true(hs.ok)
  assert_eq(hs.detail, Some("PONG"))

  // PERF-01: RedisLifecycle::run_background activates dedicated background flusher
  @async.with_task_group(group => {
    app.start_lifecycles(group~)
    @async.pause()
    assert_true(client.is_background_flusher_active())
    assert_eq(client.ping(), "PONG")
    app.stop_lifecycles()
  })
  assert_true(mock.closed)
}

///|
async test "RedisKvStore full @runtime.KvStore contract: get/put/delete/put_if_absent/delete_if_equals/TTL/namespace" {
  let mock = PluginMockTransport::new()
  let client = @redis_client.RedisClient::from_transport(
    mock as &@redis_client.RedisTransport,
  )
  let kv_a : &@runtime.KvStore = @redis_plugin.RedisKvStore::RedisKvStore(
    client,
    namespace_prefix="ns_a:",
  )
  let kv_b : &@runtime.KvStore = @redis_plugin.RedisKvStore::RedisKvStore(
    client,
    namespace_prefix="ns_b:",
  )

  // Missing key returns None
  assert_eq(kv_a.get("k1"), None)

  // put / get / overwrite / namespace isolation
  kv_a.put("k1", "v1")
  kv_b.put("k1", "other")
  assert_eq(kv_a.get("k1"), Some("v1"))
  assert_eq(kv_b.get("k1"), Some("other"))
  kv_a.put("k1", "v2")
  assert_eq(kv_a.get("k1"), Some("v2"))

  // Non-positive ttl_sec removes existing key cleanly (matching MemoryKv, never sending EX 0)
  kv_a.put("k1", "v3", ttl_sec=0)
  assert_eq(kv_a.get("k1"), None)
  kv_a.put("k1", "v4", ttl_sec=-5)
  assert_eq(kv_a.get("k1"), None)

  // Positive ttl_sec expires accurately
  kv_a.put("ephemeral", "temp", ttl_sec=2)
  assert_eq(kv_a.get("ephemeral"), Some("temp"))
  mock.advance_ms(1500L)
  assert_eq(kv_a.get("ephemeral"), Some("temp"))
  mock.advance_ms(1000L)
  assert_eq(kv_a.get("ephemeral"), None)

  // put_if_absent via atomic SET NX EX
  assert_true(kv_a.put_if_absent("lock", "owner-1", ttl_sec=5))
  assert_false(kv_a.put_if_absent("lock", "owner-2", ttl_sec=5))
  assert_eq(kv_a.get("lock"), Some("owner-1"))
  // Non-positive ttl_sec on put_if_absent matches MemoryKv (false when exists, true without persisting when absent)
  assert_false(kv_a.put_if_absent("lock", "owner-3", ttl_sec=0))
  assert_true(kv_a.put_if_absent("never-stored", "val", ttl_sec=0))
  assert_eq(kv_a.get("never-stored"), None)

  // Once TTL expires, put_if_absent succeeds again
  mock.advance_ms(6000L)
  assert_true(kv_a.put_if_absent("lock", "owner-2", ttl_sec=10))
  assert_eq(kv_a.get("lock"), Some("owner-2"))

  // delete_if_equals CAS delete
  assert_false(kv_a.delete_if_equals("missing", "x"))
  assert_false(kv_a.delete_if_equals("lock", "owner-1"))
  assert_eq(kv_a.get("lock"), Some("owner-2"))
  assert_true(kv_a.delete_if_equals("lock", "owner-2"))
  assert_eq(kv_a.get("lock"), None)

  // delete removes key and is idempotent on missing keys
  kv_b.delete("k1")
  assert_eq(kv_b.get("k1"), None)
  kv_b.delete("k1")
}

///|
async test "RedisKvStore maps DataError variants to @runtime.RuntimeError" {
  // Timeout -> RuntimeError::Timeout
  let mock1 = PluginMockTransport::new()
  mock1.fail_next = Some(@codec.DataError::Timeout(op="GET", elapsed_ms=100L))
  let kv1 : &@runtime.KvStore = @redis_plugin.RedisKvStore::RedisKvStore(
    @redis_client.RedisClient::from_transport(
      mock1 as &@redis_client.RedisTransport,
    ),
  )
  let mut got_timeout = false
  try ignore(kv1.get("k")) catch {
    @runtime.RuntimeError::Timeout(_) => got_timeout = true
    _ => ()
  } noraise {
    _ => fail("expected Timeout")
  }
  assert_true(got_timeout)

  // ConnectionFailed -> RuntimeError::Unavailable
  let mock2 = PluginMockTransport::new()
  mock2.fail_next = Some(@codec.DataError::ConnectionFailed("down"))
  let kv2 : &@runtime.KvStore = @redis_plugin.RedisKvStore::RedisKvStore(
    @redis_client.RedisClient::from_transport(
      mock2 as &@redis_client.RedisTransport,
    ),
  )
  let mut got_unavail = false
  try kv2.put("k", "v") catch {
    @runtime.RuntimeError::Unavailable(_) => got_unavail = true
    _ => ()
  } noraise {
    _ => fail("expected Unavailable")
  }
  assert_true(got_unavail)

  // BackendError -> RuntimeError::IoFailure
  let mock3 = PluginMockTransport::new()
  mock3.fail_next = Some(
    @codec.DataError::BackendError(code="ERR", message="OOM"),
  )
  let kv3 : &@runtime.KvStore = @redis_plugin.RedisKvStore::RedisKvStore(
    @redis_client.RedisClient::from_transport(
      mock3 as &@redis_client.RedisTransport,
    ),
  )
  let mut got_io = false
  try ignore(kv3.delete_if_equals("k", "v")) catch {
    @runtime.RuntimeError::IoFailure(_) => got_io = true
    _ => ()
  } noraise {
    _ => fail("expected IoFailure")
  }
  assert_true(got_io)
}

///|
async test "TASK-02: RedisHealthCheck reports PING success and connection failure" {
  let ok_mock = PluginMockTransport::new()
  let ok_client = @redis_client.RedisClient::from_transport(
    ok_mock as &@redis_client.RedisTransport,
  )
  let ok_probe : &@runtime.HealthCheck = @redis_plugin.RedisHealthCheck::RedisHealthCheck(
    ok_client,
    name="cache",
  )
  assert_eq(ok_probe.check_name(), "cache")
  let ok_status = ok_probe.check()
  assert_true(ok_status.ok)
  assert_eq(ok_status.detail, Some("PONG"))
  assert_true(ok_status.elapsed_micros >= 0L)

  let err_mock = PluginMockTransport::new()
  err_mock.fail_next = Some(@codec.DataError::ConnectionFailed("refused"))
  let err_client = @redis_client.RedisClient::from_transport(
    err_mock as &@redis_client.RedisTransport,
  )
  let err_probe : &@runtime.HealthCheck = @redis_plugin.RedisHealthCheck::RedisHealthCheck(
    err_client,
  )
  assert_eq(err_probe.check_name(), "ciallo-redis")
  let err_status = err_probe.check()
  assert_false(err_status.ok)
  assert_true(err_status.detail.unwrap_or("").contains("refused"))
}
