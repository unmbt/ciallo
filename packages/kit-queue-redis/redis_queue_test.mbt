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
priv struct RecordingRedisTransport {
  sent : Array[String]
  replies : Array[@resp.RespValue]
  mut idx : Int32
}

///|
impl @redis_client.RedisTransport for RecordingRedisTransport with fn send_raw(
  self,
  payload,
) -> Unit raise @codec.DataError {
  self.sent.push(@utf8.decode(payload[:]) catch { _ => "" })
}

///|
impl @redis_client.RedisTransport for RecordingRedisTransport with fn recv_resp(
  self,
) -> @resp.RespValue raise @codec.DataError {
  if self.idx < self.replies.length() {
    let v = self.replies[self.idx]
    self.idx = self.idx + 1
    v
  } else {
    @resp.RespValue::Null
  }
}

///|
impl @redis_client.RedisTransport for RecordingRedisTransport with fn close(
  _self,
) -> Unit {

}

///|
async test "RedisJobQueue uses UUIDv7, SET NX dedup, delayed ZSET, LMOVE processing, ack LREM, and nack DLQ" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=100_000_000L,
    step_micros=0L,
  )
  let mock_job_json = "{\"id\":\"job-fixed-1\",\"queue\":\"mail\",\"payload\":\"hi\",\"attempts\":0,\"max_attempts\":1,\"available_at_ms\":100000,\"idempotency_key\":null}"
  let transport : RecordingRedisTransport = {
    sent: [],
    replies: [
      @resp.RespValue::SimpleString("OK"),
      @resp.RespValue::Integer(1L),
      @resp.RespValue::Null,
      @resp.RespValue::BulkString(@utf8.encode("existing-uuidv7")),
      // Cold poll: EVALSHA -> NOSCRIPT -> EVAL fallback
      @resp.RespValue::SimpleError("NOSCRIPT No matching script"),
      @resp.RespValue::BulkString(@utf8.encode(mock_job_json)),
      // Cold nack: EVALSHA -> NOSCRIPT -> EVAL fallback
      @resp.RespValue::SimpleError("NOSCRIPT No matching script"),
      @resp.RespValue::Integer(1L),
      // Cold requeue_processing: EVALSHA -> NOSCRIPT -> EVAL fallback
      @resp.RespValue::SimpleError("NOSCRIPT No matching script"),
      @resp.RespValue::Integer(1L),
      // Hot second poll + ack + requeue_processing: direct EVALSHA (no NOSCRIPT, no EVAL)
      @resp.RespValue::BulkString(@utf8.encode(mock_job_json)),
      @resp.RespValue::Integer(1L),
      @resp.RespValue::Integer(0L),
    ],
    idx: 0,
  }
  let client = @redis_client.RedisClient::from_transport(transport)
  let rq = @queue_redis.RedisJobQueue::RedisJobQueue(client~, clock~)

  let id1 = rq.enqueue(
    queue="mail",
    payload=Json::string("hi"),
    options=@queue.EnqueueOptions::EnqueueOptions(
      delay_ms=5000L,
      max_attempts=1,
      idempotency_key="k1",
    ),
  )
  assert_eq(id1.length(), 36)

  let id_dup = rq.enqueue(
    queue="mail",
    payload=Json::string("hi"),
    options=@queue.EnqueueOptions::EnqueueOptions(idempotency_key="k1"),
  )
  assert_eq(id_dup, "existing-uuidv7")

  guard rq.poll(queue="mail") is Some(leased) else {
    fail("expected leased job from atomic Lua poll")
  }
  assert_eq(leased.id, "job-fixed-1")
  assert_eq(leased.attempts, 1)

  rq.nack(job_id=leased.id)
  assert_eq(rq.requeue_processing(queue="mail"), 1)

  let cold_cmd_count = transport.sent.length()
  // Hot-path calls must emit ONLY EVALSHA (zero EVAL traffic)
  guard rq.poll(queue="mail") is Some(leased2) else {
    fail("expected hot EVALSHA poll to return job")
  }
  rq.ack(job_id=leased2.id)
  assert_eq(rq.requeue_processing(queue="mail"), 0)
  for i in cold_cmd_count..<transport.sent.length() {
    assert_true(transport.sent[i].contains("EVALSHA"))
    assert_false(transport.sent[i].contains("\r\nEVAL\r\n"))
  }

  let all_cmds = transport.sent.join("\n")
  assert_true(all_cmds.contains("SET"))
  assert_true(all_cmds.contains("NX"))
  assert_true(all_cmds.contains("ZADD"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:delayed"))
  assert_true(all_cmds.contains("EVALSHA"))
  assert_true(all_cmds.contains("EVAL"))
  assert_true(all_cmds.contains("LPOP"))
  assert_true(all_cmds.contains("\"attempts\":"))
  assert_true(all_cmds.contains("_lease"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:processing"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:leases"))
  assert_true(all_cmds.contains("LREM"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:dlq"))
}
