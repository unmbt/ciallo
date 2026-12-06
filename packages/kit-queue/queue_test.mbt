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
async test "MemoryJobQueue supports delayed delivery, retries, idempotency, and DLQ" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1000000L,
    step_micros=0L,
  )
  let q = @ciallo_queue.MemoryJobQueue::MemoryJobQueue(clock~)
  let id1 = q.enqueue(
    queue="emails",
    payload=Json::string("welcome"),
    options=@ciallo_queue.EnqueueOptions::EnqueueOptions(
      delay_ms=500L,
      max_attempts=2,
      idempotency_key="u-1",
    ),
  )
  // Duplicate idempotency_key returns same job id
  let id_dup = q.enqueue(
    queue="emails",
    payload=Json::string("welcome"),
    options=@ciallo_queue.EnqueueOptions::EnqueueOptions(idempotency_key="u-1"),
  )
  assert_eq(id1, id_dup)
  // Not ready yet before delay_ms
  assert_eq(q.poll(queue="emails"), None)
  clock.advance(600000L)
  match q.poll(queue="emails") {
    Some(j1) => {
      assert_eq(j1.attempts, 1)
      q.nack(job_id=j1.id)
    }
    None => fail("expected job on first poll")
  }
  // Second attempt fails -> moves to DLQ
  match q.poll(queue="emails") {
    Some(j2) => {
      assert_eq(j2.attempts, 2)
      q.nack(job_id=j2.id)
    }
    None => fail("expected job on retry")
  }
  assert_eq(q.poll(queue="emails"), None)
  assert_eq(q.dead_letters().length(), 1)
}

///|
async test "OutboxQueue never dispatches on transaction rollback and delivers on commit" {
  let drv = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  drv.set_exec_handler((sql, params, tables) => {
    if sql.has_prefix("INSERT INTO _ciallo_outbox") {
      let rows = match tables.get("_ciallo_outbox") {
        Some(r) => r
        None => []
      }
      rows.push(
        @orm_schema.SqlRow::SqlRow(
          columns=["id", "queue", "payload", "status", "created_at_ms"],
          values=[
            params[0],
            params[1],
            params[2],
            @orm_schema.SqlValue::Text("PENDING"),
            params[3],
          ],
        ),
      )
      tables["_ciallo_outbox"] = rows
      @driver.ExecResult::ExecResult(rows_affected=1L)
    } else if sql.has_prefix("UPDATE _ciallo_outbox") {
      let target_id = params[0]
      let rows = match tables.get("_ciallo_outbox") {
        Some(r) => r
        None => []
      }
      let next : Array[@orm_schema.SqlRow] = []
      for row in rows {
        if row.values[0] == target_id {
          next.push(
            @orm_schema.SqlRow::SqlRow(columns=row.columns, values=[
              row.values[0],
              row.values[1],
              row.values[2],
              @orm_schema.SqlValue::Text("DISPATCHED"),
              row.values[4],
            ]),
          )
        } else {
          next.push(row)
        }
      }
      tables["_ciallo_outbox"] = next
      @driver.ExecResult::ExecResult(rows_affected=1L)
    } else {
      @driver.ExecResult::ExecResult(rows_affected=0L)
    }
  })
  drv.set_query_handler((_sql, _params, tables) => {
    let out : Array[@orm_schema.SqlRow] = []
    match tables.get("_ciallo_outbox") {
      Some(rows) =>
        for r in rows {
          if r.values[3] == @orm_schema.SqlValue::Text("PENDING") {
            out.push(r)
          }
        }
      None => ()
    }
    out
  })
  let db = @query.Db::Db(drv)
  let outbox = @ciallo_queue.OutboxQueue::OutboxQueue()
  let delivered : Array[String] = []

  // 1. Rolled-back transaction -> outbox row disappears -> 0 messages dispatched
  let mut rolled_back = false
  db.transaction(tx => {
    ignore(
      outbox.enqueue_in_tx(
        tx,
        queue="billing",
        payload=Json::string("charge-rollback"),
      ),
    )
    raise @codec.DataError::BackendError(code="SIM", message="abort tx")
  }) catch {
    _ => rolled_back = true
  }
  assert_true(rolled_back)
  let n0 = outbox.poll_and_dispatch(db, rec => delivered.push(rec.id))
  assert_eq(n0, 0)
  assert_eq(delivered.length(), 0)

  // 2. Committed transaction -> message dispatched exactly once
  db.transaction(tx => {
    ignore(
      outbox.enqueue_in_tx(
        tx,
        queue="billing",
        payload=Json::string("charge-commit"),
      ),
    )
  })
  let n1 = outbox.poll_and_dispatch(db, rec => delivered.push(rec.id))
  assert_eq(n1, 1)
  assert_eq(delivered.length(), 1)
  // Subsequent poll dispatches 0 (already marked DISPATCHED)
  let n2 = outbox.poll_and_dispatch(db, rec => delivered.push(rec.id))
  assert_eq(n2, 0)
}

///|
async test "Scheduler, CronExpr, and Cloudflare Queue/Cron bridges" {
  let runs : Array[String] = []
  let sched = @ciallo_queue.Scheduler::Scheduler()
    .schedule(name="cleanup", cron="*/15 * * * *", () => runs.push("cleanup"))
    .schedule(name="daily", cron="0 3 * * *", () => runs.push("daily"))
  let matched = sched.tick({
    minute: 30,
    hour: 12,
    day_of_month: 1,
    month: 1,
    day_of_week: 3,
  })
  assert_eq(matched, ["cleanup"])

  // Cloudflare Cron Trigger bridge
  let cf_ran = @ciallo_queue.dispatch_cf_cron(sched, {
    cron: "0 3 * * *",
    scheduled_time_ms: 1700000000000L,
  })
  assert_eq(cf_ran, ["daily"])

  // Cloudflare Queue Batch bridge
  let outcome = @ciallo_queue.dispatch_cf_queue_batch(
    {
      queue: "events",
      messages: [
        { id: "m1", timestamp_ms: 1L, body: Json::string("ok"), attempts: 1, },
        { id: "m2", timestamp_ms: 2L, body: Json::string("bad"), attempts: 1, },
      ],
    },
    msg => {
      if msg.body == Json::string("bad") {
        raise @ciallo_queue.QueueError::BackendFailure("transient")
      }
    },
  )
  assert_eq(outcome.acked, ["m1"])
  assert_eq(outcome.retried, ["m2"])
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
      // 1. enqueue with idempotency_key + delay_ms: SET NX -> OK, ZADD -> 1
      @resp.RespValue::SimpleString("OK"),
      @resp.RespValue::Integer(1L),
      // 2. duplicate enqueue with same idempotency_key: SET NX -> Null, GET -> existing-id
      @resp.RespValue::Null,
      @resp.RespValue::BulkString(@utf8.encode("existing-uuidv7")),
      // 3. poll: single atomic EVAL (promote + LMOVE + ZADD lease) -> BulkString(job)
      @resp.RespValue::BulkString(@utf8.encode(mock_job_json)),
      // 4. nack (attempts=1 >= max_attempts=1): single atomic EVAL (LREM + ZREM + RPUSH dlq) -> 1
      @resp.RespValue::Integer(1L),
      // 5. requeue_processing: lease-aware EVAL -> 1
      @resp.RespValue::Integer(1L),
    ],
    idx: 0,
  }
  let client = @redis_client.RedisClient::from_transport(transport)
  let rq = @ciallo_queue.RedisJobQueue::RedisJobQueue(client~, clock~)

  let id1 = rq.enqueue(
    queue="mail",
    payload=Json::string("hi"),
    options=@ciallo_queue.EnqueueOptions::EnqueueOptions(
      delay_ms=5000L,
      max_attempts=1,
      idempotency_key="k1",
    ),
  )
  // UUIDv7 format: 36 chars with 4 dashes
  assert_eq(id1.length(), 36)

  let id_dup = rq.enqueue(
    queue="mail",
    payload=Json::string("hi"),
    options=@ciallo_queue.EnqueueOptions::EnqueueOptions(idempotency_key="k1"),
  )
  assert_eq(id_dup, "existing-uuidv7")

  guard rq.poll(queue="mail") is Some(leased) else {
    fail("expected leased job from atomic Lua poll")
  }
  assert_eq(leased.id, "job-fixed-1")
  assert_eq(leased.attempts, 1)

  rq.nack(job_id=leased.id)
  assert_eq(rq.requeue_processing(queue="mail"), 1)
  let all_cmds = transport.sent.join("\n")
  assert_true(all_cmds.contains("SET"))
  assert_true(all_cmds.contains("NX"))
  assert_true(all_cmds.contains("ZADD"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:delayed"))
  assert_true(all_cmds.contains("EVAL"))
  assert_true(all_cmds.contains("LPOP"))
  assert_true(all_cmds.contains("\"attempts\":"))
  assert_true(all_cmds.contains("_lease"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:processing"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:leases"))
  assert_true(all_cmds.contains("LREM"))
  assert_true(all_cmds.contains("ciallo:q:{mail}:dlq"))
}

///|
async test "OutboxQueue DDL includes composite index and Postgres poll uses FOR UPDATE SKIP LOCKED" {
  let pg_ddl = @ciallo_queue.outbox_table_ddl(@dialect.DialectKind::Postgres)
  assert_true(pg_ddl.contains("available_at_ms"))
  assert_true(pg_ddl.contains("locked_at_ms"))
  assert_true(pg_ddl.contains("idx_ciallo_outbox_poll"))

  let seen_sql : Array[String] = []
  let drv = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  drv.set_query_handler((sql, _params, _tables) => {
    seen_sql.push(sql)
    []
  })
  let db = @query.Db::Db(drv)
  let outbox = @ciallo_queue.OutboxQueue::OutboxQueue()
  assert_eq(outbox.poll_and_dispatch(db, _rec => ()), 0)
  assert_eq(seen_sql.length(), 1)
  assert_true(seen_sql[0].contains("FOR UPDATE SKIP LOCKED"))
  assert_true(seen_sql[0].contains("status = 'PROCESSING'"))
  assert_true(seen_sql[0].contains("RETURNING"))
}
