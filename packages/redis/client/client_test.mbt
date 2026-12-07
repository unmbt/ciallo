///|
priv struct MockRedisServer {
  kv : Map[String, String]
  scripts : Map[String, String]
  outbox : Array[@resp.RespValue]
  cond : @async.Cond
  mut write_calls : Int32
  mut unsubscribed : Bool
  mut closed : Bool
  mut pubsub_mode : Bool
  mut in_multi : Bool
  multi_queue : Array[Array[String]]
}

///|
fn MockRedisServer::new() -> MockRedisServer {
  {
    kv: Map([]),
    scripts: Map([]),
    outbox: [],
    cond: @async.Cond::Cond(),
    write_calls: 0,
    unsubscribed: false,
    closed: false,
    pubsub_mode: false,
    in_multi: false,
    multi_queue: [],
  }
}

///|
fn MockRedisServer::eval_cmd(
  self : MockRedisServer,
  parts : Array[String],
) -> @resp.RespValue {
  if parts.is_empty() {
    return @resp.RespValue::SimpleError("ERR empty")
  }
  let cmd = parts[0]
  if cmd == "MULTI" {
    self.in_multi = true
    self.multi_queue.clear()
    return @resp.RespValue::SimpleString("OK")
  }
  if cmd == "EXEC" {
    self.in_multi = false
    let results : Array[@resp.RespValue] = []
    let queued = self.multi_queue.copy()
    self.multi_queue.clear()
    for q in queued {
      results.push(self.eval_cmd(q))
    }
    return @resp.RespValue::Array(results)
  }
  if self.in_multi {
    self.multi_queue.push(parts)
    return @resp.RespValue::SimpleString("QUEUED")
  }
  if cmd == "PING" {
    @resp.RespValue::SimpleString("PONG")
  } else if cmd == "SET" && parts.length() >= 3 {
    self.kv[parts[1]] = parts[2]
    @resp.RespValue::SimpleString("OK")
  } else if cmd == "GET" && parts.length() >= 2 {
    match self.kv.get(parts[1]) {
      Some(v) => @resp.RespValue::BulkString(@utf8.encode(v))
      None => @resp.RespValue::Null
    }
  } else if cmd == "INCR" && parts.length() >= 2 {
    let cur = match self.kv.get(parts[1]) {
      Some(s) => @string.parse_int64(s) catch { _ => 0L }
      None => 0L
    }
    let next = cur + 1L
    self.kv[parts[1]] = next.to_string()
    @resp.RespValue::Integer(next)
  } else if cmd == "DEL" {
    let mut removed = 0L
    for i in 1..<parts.length() {
      if self.kv.contains(parts[i]) {
        self.kv.remove(parts[i])
        removed = removed + 1L
      }
    }
    @resp.RespValue::Integer(removed)
  } else if cmd == "EVALSHA" && parts.length() >= 2 {
    let sha = parts[1]
    if self.scripts.contains(sha) {
      @resp.RespValue::Integer(777L)
    } else {
      @resp.RespValue::SimpleError("NOSCRIPT No matching script")
    }
  } else if cmd == "EVAL" && parts.length() >= 2 {
    let sha = @client.sha1_str_hex(parts[1])
    self.scripts[sha] = parts[1]
    @resp.RespValue::Integer(777L)
  } else if cmd == "SUBSCRIBE" {
    self.pubsub_mode = true
    @resp.RespValue::Array([
      @resp.RespValue::BulkString(b"subscribe"),
      @resp.RespValue::BulkString(@utf8.encode(parts[1])),
      @resp.RespValue::Integer(1L),
    ])
  } else if cmd == "UNSUBSCRIBE" {
    self.unsubscribed = true
    @resp.RespValue::Array([
      @resp.RespValue::BulkString(b"unsubscribe"),
      @resp.RespValue::BulkString(b"ch"),
      @resp.RespValue::Integer(0L),
    ])
  } else {
    @resp.RespValue::SimpleString("OK")
  }
}

///|
impl @client.RedisTransport for MockRedisServer with fn send_raw(self, payload) -> Unit raise @codec.DataError {
  @async.pause()
  self.write_calls = self.write_calls + 1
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
        let reply = self.eval_cmd(parts)
        self.outbox.push(reply)
      }
      Some(_) => ()
    }
  }
  self.cond.broadcast()
}

///|
impl @client.RedisTransport for MockRedisServer with fn recv_resp(self) -> @resp.RespValue raise @codec.DataError {
  while self.outbox.is_empty() && !self.closed {
    self.cond.wait()
  }
  if self.outbox.is_empty() {
    raise @codec.DataError::ConnectionFailed("mock server closed")
  }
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
impl @client.RedisTransport for MockRedisServer with fn close(self) -> Unit {
  @async.pause()
  self.closed = true
  self.cond.broadcast()
}

///|
test "pure MoonBit SHA-1 matches FIPS 180-4 test vector" {
  assert_eq(
    @client.sha1_str_hex("abc"),
    "a9993e364706816aba3e25717850c26c9cd0d89d",
  )
}

///|
async test "RedisClient Auto-Pipelining coalesces 50 concurrent coroutines into <50 writes" {
  let srv = MockRedisServer::new()
  let redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
  )
  let ok_count : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for i in 0..<50 {
      group.spawn_bg(() => {
        let res = redis.set("k:\{i}", "v:\{i}", ex=60)
        assert_eq(res, Some("OK"))
        ok_count.val = ok_count.val + 1
      })
    }
  })
  assert_eq(ok_count.val, 50)
  // Auto-pipelining MUST coalesce concurrent coroutines into dramatically fewer transport writes
  assert_true(srv.write_calls < 10)
}

///|
async test "RedisClient pipe2/pipe3 MULTI/EXEC, LuaScript EVALSHA->NOSCRIPT->EVAL, and cancel-safe subscribe" {
  let srv = MockRedisServer::new()
  let redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
  )

  // Atomic MULTI/EXEC pipe3
  let (set_ok, cnt, fetched) = redis.pipe3(
    @client.cmd_set("greeting", "ciallo", ex=30),
    @client.cmd_incr("hits"),
    @client.cmd_get("greeting"),
    transactional=true,
  )
  assert_true(set_ok)
  assert_eq(cnt, 1L)
  assert_eq(fetched, Some("ciallo"))

  // LuaScript first call hits NOSCRIPT -> transparently falls back to EVAL; second call hits EVALSHA directly
  let script = @client.LuaScript::LuaScript("return 777", v => {
    match v {
      @resp.RespValue::Integer(n) => n
      _ => raise @codec.DataError::DecodeFailed(field="lua", message="not int")
    }
  })
  assert_eq(script.eval(redis), 777L)
  assert_eq(script.eval(redis), 777L)

  // Pub/Sub cancel-safety: cancelling subscriber MUST send UNSUBSCRIBE via defer + protect_from_cancel
  let received : Array[String] = []
  @async.with_task_group(group => {
    let sub_task = group.spawn(allow_failure=true, () => {
      redis.subscribe(["news"], (ch, body) => {
        let text = @utf8.decode(body) catch { _ => "" }
        received.push("\{ch}:\{text}")
      })
    })
    @async.sleep(10)
    srv.outbox.push(
      @resp.RespValue::Array([
        @resp.RespValue::BulkString(b"message"),
        @resp.RespValue::BulkString(b"news"),
        @resp.RespValue::BulkString(b"hello"),
      ]),
    )
    srv.cond.broadcast()
    @async.sleep(15)
    sub_task.cancel()
  })
  assert_eq(received, ["news:hello"])
  assert_true(srv.pubsub_mode)
  assert_true(srv.unsubscribed)
}

///|
async test "RedisClient Auto-Pipeline strips interleaved RESP3 Push frames without shifting replies" {
  let srv = MockRedisServer::new()
  // Seed initial values
  srv.kv["k0"] = "val-0"
  srv.kv["k1"] = "val-1"
  srv.kv["k2"] = "val-2"
  srv.kv["k3"] = "val-3"
  // Pre-inject an out-of-band RESP3 Push frame before command replies arrive
  srv.outbox.push(
    @resp.RespValue::Push([
      @resp.RespValue::BulkString(b"invalidate"),
      @resp.RespValue::Array([@resp.RespValue::BulkString(b"stale-key")]),
    ]),
  )
  let pushes : Array[Array[@resp.RespValue]] = []
  let redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
    on_push=items => pushes.push(items),
  )
  // Also inject a Push frame mid-pipeline via a custom interleaving wrapper
  let results : Array[String?] = Array::make(4, None)
  @async.with_task_group(group => {
    for i in 0..<4 {
      let idx = i
      group.spawn_bg(() => results[idx] = redis.get("k\{idx}"))
    }
  })
  assert_eq(results[0], Some("val-0"))
  assert_eq(results[1], Some("val-1"))
  assert_eq(results[2], Some("val-2"))
  assert_eq(results[3], Some("val-3"))
  assert_eq(pushes.length(), 1)
  assert_eq(pushes[0][0], @resp.RespValue::BulkString(b"invalidate"))

  // Verify Push frame interleaving inside multi-reply pipe2 does not shift tuple replies
  srv.outbox.push(
    @resp.RespValue::Push([@resp.RespValue::SimpleString("topology-change")]),
  )
  let (a, b) = redis.pipe2(@client.cmd_get("k1"), @client.cmd_get("k2"))
  assert_eq(a, Some("val-1"))
  assert_eq(b, Some("val-2"))
  assert_eq(pushes.length(), 2)
}

///|
priv struct SlowHangingTransport {
  mut closed : Bool
  gate : @async.Cond
  released : Bool
}

///|
impl @client.RedisTransport for SlowHangingTransport with fn send_raw(
  self,
  _payload,
) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("closed")
  }
}

///|
impl @client.RedisTransport for SlowHangingTransport with fn recv_resp(self) -> @resp.RespValue raise @codec.DataError {
  while !self.released && !self.closed {
    self.gate.wait()
  }
  if self.closed {
    raise @codec.DataError::ConnectionFailed("closed")
  }
  @resp.RespValue::SimpleString("STALE")
}

///|
impl @client.RedisTransport for SlowHangingTransport with fn close(self) -> Unit {
  self.closed = true
  self.gate.broadcast()
}

///|
async test "DATA-01: Leader cancellation wakes followers, poisons & closes transport, and blocks stateful commands" {
  let srv = MockRedisServer::new()
  let safe_redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
  )
  // Stateful / blocking commands must be rejected on multiplexed RedisClient
  try ignore(safe_redis.send_command([b"MULTI"])) catch {
    @codec.DataError::ProtocolError(_) => ()
    other => fail("expected ProtocolError for MULTI, got \{Repr(other)}")
  } noraise {
    _ => fail("expected ProtocolError for MULTI")
  }
  try ignore(safe_redis.send_command([b"BLPOP", b"q", b"0"])) catch {
    @codec.DataError::ProtocolError(_) => ()
    other => fail("expected ProtocolError for BLPOP, got \{Repr(other)}")
  } noraise {
    _ => fail("expected ProtocolError for BLPOP")
  }

  // Leader cancels mid-flight: follower MUST wake with error (no deadlock) and transport MUST close (no data bleed)
  let slow : SlowHangingTransport = {
    closed: false,
    gate: @async.Cond::Cond(),
    released: false,
  }
  let redis = @client.RedisClient::from_transport(
    slow as &@client.RedisTransport,
  )
  let follower_failed = Ref(false)
  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => {
      ignore(redis.get("k1")) catch {
        _ => ()
      }
    })
    let follower = group.spawn(allow_failure=true, () => {
      try ignore(redis.get("k2")) catch {
        @codec.DataError::ConnectionFailed(_) => follower_failed.val = true
        _ => ()
      } noraise {
        _ => ()
      }
    })
    @async.sleep(20)
    leader.cancel()
    let waited = @async.with_timeout_opt(500, () => {
      ignore(follower.wait()) catch {
        _ => ()
      }
    })
    assert_true(waited is Some(_))
  })
  assert_true(slow.closed)
  assert_true(follower_failed.val)

  // Subsequent request on poisoned non-reconnectable transport must fail fast instead of reading stale frames
  try ignore(redis.get("k3")) catch {
    @codec.DataError::ConnectionFailed(_) => ()
    other =>
      fail("expected ConnectionFailed on poisoned client, got \{Repr(other)}")
  } noraise {
    _ => fail("expected ConnectionFailed on poisoned client")
  }
}

///|
priv struct DelayedReplyTransport {
  kv : Map[String, String]
  outbox : Array[@resp.RespValue]
  cond : @async.Cond
  delay_ms : Int32
  mut write_calls : Int32
  mut close_calls : Int32
  mut closed : Bool
}

///|
impl @client.RedisTransport for DelayedReplyTransport with fn send_raw(
  self,
  payload,
) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("closed")
  }
  self.write_calls += 1
  let dec = @resp.RespDecoder::RespDecoder()
  dec.feed(payload[:])
  let pending_replies : Array[@resp.RespValue] = []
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
        if !parts.is_empty() && parts[0] == "GET" && parts.length() >= 2 {
          match self.kv.get(parts[1]) {
            Some(v) =>
              pending_replies.push(@resp.RespValue::BulkString(@utf8.encode(v)))
            None => pending_replies.push(@resp.RespValue::Null)
          }
        } else {
          pending_replies.push(@resp.RespValue::SimpleString("OK"))
        }
      }
      Some(_) => ()
    }
  }
  // Simulate server RTT before replies become readable
  @async.sleep(self.delay_ms)
  if self.closed {
    raise @codec.DataError::ConnectionFailed("closed during send")
  }
  for r in pending_replies {
    self.outbox.push(r)
  }
  self.cond.broadcast()
}

///|
impl @client.RedisTransport for DelayedReplyTransport with fn recv_resp(self) -> @resp.RespValue raise @codec.DataError {
  while self.outbox.is_empty() && !self.closed {
    self.cond.wait()
  }
  if self.outbox.is_empty() {
    raise @codec.DataError::ConnectionFailed("closed")
  }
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
impl @client.RedisTransport for DelayedReplyTransport with fn close(self) -> Unit {
  self.closed = true
  self.close_calls += 1
  self.cond.broadcast()
}

///|
async test "PERF-01: background flusher isolates cancelled first caller from 9 healthy pipelined peers" {
  let kv : Map[String, String] = Map([])
  for i in 0..<10 {
    kv["k\{i}"] = "val-\{i}"
  }
  let transport : DelayedReplyTransport = {
    kv,
    outbox: [],
    cond: @async.Cond::Cond(),
    delay_ms: 45,
    write_calls: 0,
    close_calls: 0,
    closed: false,
  }
  let redis = @client.RedisClient::from_transport(
    transport as &@client.RedisTransport,
  )
  let results : Array[String?] = Array::make(10, None)
  let first_timed_out = Ref(false)
  @async.with_task_group(group => {
    redis.attach_flusher(group)
    assert_true(redis.is_background_flusher_active())
    // Spawn 10 concurrent commands in the same tick; caller #0 times out mid-flight
    group.spawn_bg(() => {
      let r = @async.with_timeout_opt(10, () => redis.get("k0"))
      if r is None {
        first_timed_out.val = true
      }
    })
    for i in 1..<10 {
      let idx = i
      group.spawn_bg(() => results[idx] = redis.get("k\{idx}"))
    }
  })
  assert_true(first_timed_out.val)
  for i in 1..<10 {
    assert_eq(results[i], Some("val-\{i}"))
  }
  // Socket MUST remain healthy, unclosed, and un-reconnected!
  assert_false(transport.closed)
  assert_eq(transport.close_calls, 0)
  assert_true(transport.write_calls >= 1 && transport.write_calls <= 2)
  // Follow-up command on the same socket works seamlessly
  let followup_ok = Ref(false)
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => redis.run_flusher())
    @async.pause()
    assert_true(redis.is_background_flusher_active())
    assert_eq(redis.get("k0"), Some("val-0"))
    followup_ok.val = true
    redis.close()
  })
  assert_true(followup_ok.val)
  assert_true(transport.closed)
  assert_eq(transport.close_calls, 1)
}

///|
priv struct NoscriptEdgeTransport {
  mut evalsha_calls : Int32
  mut eval_calls : Int32
  reply_msg : String
}

///|
impl @client.RedisTransport for NoscriptEdgeTransport with fn send_raw(
  self,
  payload,
) -> Unit raise @codec.DataError {
  let s = @utf8.decode(payload[:]) catch { _ => "" }
  if s.contains("EVALSHA") {
    self.evalsha_calls += 1
  } else if s.contains("\r\nEVAL\r\n") {
    self.eval_calls += 1
  }
}

///|
impl @client.RedisTransport for NoscriptEdgeTransport with fn recv_resp(self) -> @resp.RespValue raise @codec.DataError {
  @resp.RespValue::SimpleError(self.reply_msg)
}

///|
impl @client.RedisTransport for NoscriptEdgeTransport with fn close(_self) -> Unit {

}

///|
async test "PERF-02: evalsha_cached only falls back on NOSCRIPT prefix, never on user ERR containing NOSCRIPT" {
  let t : NoscriptEdgeTransport = {
    evalsha_calls: 0,
    eval_calls: 0,
    reply_msg: "ERR user script failed: NOSCRIPT in payload",
  }
  let client = @client.RedisClient::from_transport(t as &@client.RedisTransport)
  let sha = @client.sha1_str_hex("return 1")
  let mut got_err = false
  ignore(client.evalsha_cached("return 1", sha)) catch {
    @codec.DataError::BackendError(message~, ..) =>
      got_err = message.contains("user script failed")
    _ => ()
  }
  assert_true(got_err)
  assert_eq(t.evalsha_calls, 1)
  assert_eq(t.eval_calls, 0)
}
