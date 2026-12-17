///|
priv struct LockMockEntry {
  value : String
  expires_at_ms : Int64?
}

///|
priv struct LockMockRedisServer {
  kv : Map[String, LockMockEntry]
  scripts : Map[String, String]
  outbox : Array[@resp.RespValue]
  cond : @async.Cond
  mut time_offset_ms : Int64
  mut evalsha_calls : Int32
  mut eval_calls : Int32
  mut closed : Bool
}

///|
fn LockMockRedisServer::new() -> LockMockRedisServer {
  {
    kv: Map([]),
    scripts: Map([]),
    outbox: [],
    cond: @async.Cond::Cond(),
    time_offset_ms: 0L,
    evalsha_calls: 0,
    eval_calls: 0,
    closed: false,
  }
}

///|
fn LockMockRedisServer::now_ms(self : LockMockRedisServer) -> Int64 {
  @async.now() + self.time_offset_ms
}

///|
fn LockMockRedisServer::advance_ms(
  self : LockMockRedisServer,
  delta : Int64,
) -> Unit {
  self.time_offset_ms = self.time_offset_ms + delta
}

///|
fn LockMockRedisServer::get_live(
  self : LockMockRedisServer,
  key : String,
) -> LockMockEntry? {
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
fn LockMockRedisServer::exec_lua(
  self : LockMockRedisServer,
  src : String,
  parts : Array[String],
) -> @resp.RespValue {
  if parts.length() < 5 {
    return @resp.RespValue::SimpleError("ERR invalid lua args")
  }
  let key = parts[3]
  let expected_token = parts[4]
  if src.contains("PEXPIRE") {
    if parts.length() < 6 {
      return @resp.RespValue::SimpleError("ERR missing pexpire ttl")
    }
    let ttl_ms = @string.parse_int64(parts[5]) catch { _ => 0L }
    if ttl_ms <= 0L {
      return @resp.RespValue::SimpleError("ERR invalid expire time")
    }
    match self.get_live(key) {
      Some(entry) if entry.value == expected_token => {
        self.kv[key] = {
          value: entry.value,
          expires_at_ms: Some(self.now_ms() + ttl_ms),
        }
        @resp.RespValue::Integer(1L)
      }
      _ => @resp.RespValue::Integer(0L)
    }
  } else if src.contains("DEL") {
    match self.get_live(key) {
      Some(entry) if entry.value == expected_token => {
        self.kv.remove(key)
        @resp.RespValue::Integer(1L)
      }
      _ => @resp.RespValue::Integer(0L)
    }
  } else {
    @resp.RespValue::Integer(0L)
  }
}

///|
fn LockMockRedisServer::eval_cmd(
  self : LockMockRedisServer,
  parts : Array[String],
) -> @resp.RespValue {
  if parts.is_empty() {
    return @resp.RespValue::SimpleError("ERR empty")
  }
  let cmd = parts[0]
  if cmd == "SET" && parts.length() >= 3 {
    let key = parts[1]
    let val = parts[2]
    let mut nx = false
    let mut xx = false
    let mut ttl_ms : Int64? = None
    let mut i = 3
    while i < parts.length() {
      let opt = parts[i].to_upper()
      if opt == "NX" {
        nx = true
        i = i + 1
      } else if opt == "XX" {
        xx = true
        i = i + 1
      } else if opt == "PX" && i + 1 < parts.length() {
        let ms = @string.parse_int64(parts[i + 1]) catch { _ => 0L }
        if ms <= 0L {
          return @resp.RespValue::SimpleError(
            "ERR invalid expire time in 'set' command",
          )
        }
        ttl_ms = Some(ms)
        i = i + 2
      } else if opt == "EX" && i + 1 < parts.length() {
        let sec = @string.parse_int64(parts[i + 1]) catch { _ => 0L }
        if sec <= 0L {
          return @resp.RespValue::SimpleError(
            "ERR invalid expire time in 'set' command",
          )
        }
        ttl_ms = Some(sec * 1000L)
        i = i + 2
      } else {
        i = i + 1
      }
    }
    let exists = self.get_live(key) is Some(_)
    if nx && exists {
      return @resp.RespValue::Null
    }
    if xx && !exists {
      return @resp.RespValue::Null
    }
    let expires_at_ms = match ttl_ms {
      Some(ms) => Some(self.now_ms() + ms)
      None => None
    }
    self.kv[key] = { value: val, expires_at_ms, }
    @resp.RespValue::SimpleString("OK")
  } else if cmd == "GET" && parts.length() >= 2 {
    match self.get_live(parts[1]) {
      Some(entry) => @resp.RespValue::BulkString(@utf8.encode(entry.value))
      None => @resp.RespValue::Null
    }
  } else if cmd == "DEL" {
    let mut removed = 0L
    for i in 1..<parts.length() {
      if self.get_live(parts[i]) is Some(_) {
        self.kv.remove(parts[i])
        removed = removed + 1L
      }
    }
    @resp.RespValue::Integer(removed)
  } else if cmd == "EVALSHA" && parts.length() >= 3 {
    self.evalsha_calls = self.evalsha_calls + 1
    let sha = parts[1]
    match self.scripts.get(sha) {
      None => @resp.RespValue::SimpleError("NOSCRIPT No matching script")
      Some(src) => self.exec_lua(src, parts)
    }
  } else if cmd == "EVAL" && parts.length() >= 3 {
    self.eval_calls = self.eval_calls + 1
    let src = parts[1]
    self.scripts[@client.sha1_str_hex(src)] = src
    self.exec_lua(src, parts)
  } else {
    @resp.RespValue::SimpleString("OK")
  }
}

///|
impl @client.RedisTransport for LockMockRedisServer with fn send_raw(
  self,
  payload,
) -> Unit raise @codec.DataError {
  @async.pause()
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
impl @client.RedisTransport for LockMockRedisServer with fn recv_resp(self) -> @resp.RespValue raise @codec.DataError {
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
impl @client.RedisTransport for LockMockRedisServer with fn close(self) -> Unit {
  @async.pause()
  self.closed = true
  self.cond.broadcast()
}

///|
priv suberror LockTestBizError {
  Boom(String)
}

///|
async test "RedisLock try_acquire enforces mutual exclusion, unique owner tokens, and idempotent release" {
  let srv = LockMockRedisServer::new()
  let redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
  )
  let node_a = @client.RedisLock::RedisLock(redis, key_prefix="lock:")
  let node_b = @client.RedisLock::RedisLock(redis, key_prefix="lock:")

  // Non-positive ttl_ms is rejected immediately
  let mut bad_ttl_err = false
  ignore(node_a.try_acquire(key="job:1", ttl_ms=0L)) catch {
    @codec.DataError::ProtocolError(_) => bad_ttl_err = true
    _ => ()
  }
  assert_true(bad_ttl_err)

  // Node A acquires the lock
  guard node_a.try_acquire(key="job:1", ttl_ms=5000L) is Some(lease_a) else {
    fail("expected node_a to acquire lock")
  }
  assert_eq(lease_a.key(), "lock:job:1")
  assert_true(lease_a.owner_token().length() >= 40)
  assert_false(lease_a.is_released())
  assert_eq(redis.get("lock:job:1"), Some(lease_a.owner_token()))

  // Node B cannot acquire while Node A holds it
  assert_true(node_b.try_acquire(key="job:1", ttl_ms=5000L) is None)

  // Release succeeds once and is idempotent on repeat calls
  assert_true(lease_a.release())
  assert_true(lease_a.is_released())
  assert_false(lease_a.release())
  assert_eq(redis.get("lock:job:1"), None)

  // Node B now acquires with a strictly distinct high-entropy owner token
  guard node_b.try_acquire(key="job:1", ttl_ms=5000L) is Some(lease_b) else {
    fail("expected node_b to acquire lock after release")
  }
  assert_not_eq(lease_a.owner_token(), lease_b.owner_token())
  assert_true(lease_b.release())
}

///|
async test "RedisLock acquire waits until peer releases or returns None on wait timeout" {
  let srv = LockMockRedisServer::new()
  let redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
  )
  let lock = @client.RedisLock::RedisLock(redis)

  // Hold lock and verify acquire times out cleanly
  guard lock.try_acquire(key="res:timeout", ttl_ms=5000L) is Some(held) else {
    fail("expected initial lock")
  }
  assert_true(
    lock.acquire(
      key="res:timeout",
      ttl_ms=5000L,
      wait_timeout_ms=40,
      poll_interval_ms=10,
    )
    is None,
  )
  // wait_timeout_ms <= 0 returns None without sleeping
  assert_true(
    lock.acquire(key="res:timeout", ttl_ms=5000L, wait_timeout_ms=0) is None,
  )
  assert_true(held.release())

  // Concurrent wait succeeds as soon as holder releases
  guard lock.try_acquire(key="res:handoff", ttl_ms=5000L) is Some(first) else {
    fail("expected first lease")
  }
  let acquired_second = Ref(false)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      @async.sleep(25)
      assert_true(first.release())
    })
    group.spawn_bg(() => {
      match
        lock.acquire(
          key="res:handoff",
          ttl_ms=5000L,
          wait_timeout_ms=400,
          poll_interval_ms=10,
        ) {
        Some(second) => {
          acquired_second.val = true
          assert_true(second.release())
        }
        None => ()
      }
    })
  })
  assert_true(acquired_second.val)
  assert_eq(redis.get("res:handoff"), None)
}

///|
async test "RedisLockLease extend succeeds while owned, fails after expiry, and non-owner release returns false without deleting active owner" {
  let srv = LockMockRedisServer::new()
  let redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
  )
  let lock = @client.RedisLock::RedisLock(redis)

  guard lock.try_acquire(key="cron:billing", ttl_ms=100L) is Some(lease_a) else {
    fail("expected lease_a")
  }

  // Non-positive extend_ttl ttl_ms raises ProtocolError
  let mut bad_extend = false
  ignore(lease_a.extend_ttl(ttl_ms=0L)) catch {
    @codec.DataError::ProtocolError(_) => bad_extend = true
    _ => ()
  }
  assert_true(bad_extend)

  // Advance 60ms (still within 100ms) -> extend_ttl to 500ms succeeds (EVALSHA -> NOSCRIPT -> EVAL)
  srv.advance_ms(60L)
  assert_true(lease_a.extend_ttl(ttl_ms=500L))
  assert_eq(srv.evalsha_calls, 1)
  assert_eq(srv.eval_calls, 1)

  // Advance another 120ms (past original 100ms, within extended 500ms) -> still owned; second extend_ttl hits EVALSHA cache
  srv.advance_ms(120L)
  assert_true(lock.try_acquire(key="cron:billing", ttl_ms=500L) is None)
  assert_true(lease_a.extend_ttl(ttl_ms=200L))
  assert_eq(srv.evalsha_calls, 2)
  assert_eq(srv.eval_calls, 1)

  // Advance 500ms -> lease_a is now expired in Redis
  srv.advance_ms(500L)
  assert_false(lease_a.extend_ttl(ttl_ms=500L))

  // Another owner acquires the expired key
  guard lock.try_acquire(key="cron:billing", ttl_ms=5000L) is Some(lease_b) else {
    fail("expected lease_b to acquire expired lock")
  }
  assert_not_eq(lease_a.owner_token(), lease_b.owner_token())

  // Stale owner A cannot extend or release owner B's lock!
  assert_false(lease_a.extend_ttl(ttl_ms=5000L))
  assert_false(lease_a.release())
  assert_eq(redis.get("cron:billing"), Some(lease_b.owner_token()))

  // Active owner B releases cleanly
  assert_true(lease_b.release())
  assert_eq(redis.get("cron:billing"), None)
  // extend_ttl after release returns false without calling Redis
  let sha_before = srv.evalsha_calls
  assert_false(lease_b.extend_ttl(ttl_ms=5000L))
  assert_eq(srv.evalsha_calls, sha_before)
}

///|
async test "RedisLock with_lock releases on normal return, error, and task cancellation" {
  let srv = LockMockRedisServer::new()
  let redis = @client.RedisClient::from_transport(
    srv as &@client.RedisTransport,
  )
  let lock = @client.RedisLock::RedisLock(redis)

  // 1. Normal return releases lock
  let res = lock.with_lock(key="wl:ok", ttl_ms=5000L, () => {
    assert_true(redis.get("wl:ok") is Some(_))
    42
  })
  assert_eq(res, Some(42))
  assert_eq(redis.get("wl:ok"), None)

  // 2. Contended lock returns None without invoking callback
  guard lock.try_acquire(key="wl:busy", ttl_ms=5000L) is Some(blocker) else {
    fail("expected blocker")
  }
  let called = Ref(false)
  let busy_res = lock.with_lock(key="wl:busy", ttl_ms=5000L, () => {
    called.val = true
    1
  })
  assert_eq(busy_res, None)
  assert_false(called.val)
  assert_true(blocker.release())

  // 3. Business error propagates AND releases lock
  let mut caught = false
  try {
    let _ : Int32? = lock.with_lock(key="wl:err", ttl_ms=5000L, () => {
      raise LockTestBizError::Boom("failed")
    })
  } catch {
    LockTestBizError::Boom(msg) => caught = msg == "failed"
    _ => ()
  } noraise {
    _ => fail("expected Boom error")
  }
  assert_true(caught)
  assert_eq(redis.get("wl:err"), None)

  // 4. Cancellation during callback releases lock via defer + protect_from_cancel
  let entered = Ref(false)
  @async.with_task_group(group => {
    let worker = group.spawn(allow_failure=true, () => {
      ignore(
        lock.with_lock(key="wl:cancel", ttl_ms=5000L, () => {
          entered.val = true
          @async.sleep(5000)
          "never"
        }),
      )
    })
    while !entered.val {
      @async.sleep(5)
    }
    assert_true(redis.get("wl:cancel") is Some(_))
    worker.cancel()
  })
  assert_true(entered.val)
  assert_eq(redis.get("wl:cancel"), None)
  guard lock.try_acquire(key="wl:cancel", ttl_ms=5000L) is Some(reacquired) else {
    fail("expected lock to be released after task cancellation")
  }
  assert_true(reacquired.release())
}
