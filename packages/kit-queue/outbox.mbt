///|
/// DDL for the `_ciallo_outbox` transactional outbox table (PostgreSQL or SQLite/D1),
/// including composite polling index `(status, available_at_ms, created_at_ms)`.
pub fn outbox_table_ddl(dialect : @dialect.DialectKind) -> String {
  match dialect {
    Postgres =>
      "CREATE TABLE IF NOT EXISTS _ciallo_outbox (id TEXT PRIMARY KEY, queue TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'PENDING', available_at_ms BIGINT NOT NULL DEFAULT 0, locked_at_ms BIGINT, created_at_ms BIGINT NOT NULL);\nCREATE INDEX IF NOT EXISTS idx_ciallo_outbox_poll ON _ciallo_outbox (status, available_at_ms, created_at_ms);"
    _ =>
      "CREATE TABLE IF NOT EXISTS _ciallo_outbox (id TEXT PRIMARY KEY, queue TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'PENDING', available_at_ms INTEGER NOT NULL DEFAULT 0, locked_at_ms INTEGER, created_at_ms INTEGER NOT NULL);\nCREATE INDEX IF NOT EXISTS idx_ciallo_outbox_poll ON _ciallo_outbox (status, available_at_ms, created_at_ms);"
  }
}

///|
#derive(Debug, Eq)
pub(all) struct OutboxRecord {
  id : String
  queue : String
  payload : Json
  status : String
  created_at_ms : Int64
}

///|
/// Transactional Outbox writer & relay over `@orm_driver.SqlExecutor` (`Db` / `DbTx`).
/// Enqueuing inside a `Db::transaction` guarantees:
/// - If the business transaction rolls back, the message is NEVER dispatched.
/// - Once committed, `poll_and_dispatch` atomically claims due `PENDING` (or stale-locked
///   `PROCESSING`) rows (`FOR UPDATE SKIP LOCKED` on PostgreSQL, atomic `UPDATE ... RETURNING`
///   on SQLite/D1) and releases any undispatched claimed rows back to `PENDING` on error/cancel.
pub struct OutboxQueue {
  clock : &@runtime.Clock
  id_gen : @id.UuidV7Generator
  lease_timeout_ms : Int64
}

///|
pub fn OutboxQueue::OutboxQueue(
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  lease_timeout_ms~ : Int64 = 300_000L,
) -> OutboxQueue {
  {
    clock,
    id_gen: @id.UuidV7Generator::UuidV7Generator(now_ms=() => clock.now_ms()),
    lease_timeout_ms: if lease_timeout_ms > 0L {
      lease_timeout_ms
    } else {
      300_000L
    },
  }
}

///|
#callsite(autofill(loc))
pub async fn[E : @driver.SqlExecutor] OutboxQueue::enqueue_in_tx(
  self : OutboxQueue,
  exec : E,
  queue~ : String,
  payload~ : Json,
  delay_ms~ : Int64 = 0L,
  loc~ : SourceLoc,
) -> String raise QueueError {
  let now = self.clock.now_ms()
  let id = self.id_gen.next().to_string()
  let avail = if delay_ms > 0L { now + delay_ms } else { now }
  let sql = match exec.dialect() {
    Postgres =>
      "INSERT INTO _ciallo_outbox (id, queue, payload, status, available_at_ms, created_at_ms) VALUES ($1, $2, $3, 'PENDING', $4, $5)"
    _ =>
      "INSERT INTO _ciallo_outbox (id, queue, payload, status, available_at_ms, created_at_ms) VALUES (?, ?, ?, 'PENDING', ?, ?)"
  }
  let _ = exec.exec_mutate(
    sql,
    [
      @orm_schema.SqlValue::Text(id),
      @orm_schema.SqlValue::Text(queue),
      @orm_schema.SqlValue::Text(payload.stringify()),
      @orm_schema.SqlValue::Int64(avail),
      @orm_schema.SqlValue::Int64(now),
    ],
    loc,
  ) catch {
    err => raise QueueError::BackendFailure("\{Repr(err)}")
  }
  id
}

///|
/// Atomically claims due `PENDING` (or stale-locked `PROCESSING`) rows into `PROCESSING`,
/// invokes `dispatch`, marks delivered rows `DISPATCHED`, and via `defer protect_from_cancel`
/// releases ALL remaining undispatched claimed rows back to `PENDING` on any failure or cancel.
#callsite(autofill(loc))
pub async fn OutboxQueue::poll_and_dispatch(
  self : OutboxQueue,
  db : @query.Db,
  dispatch : async (OutboxRecord) -> Unit,
  limit~ : Int32 = 50,
  loc~ : SourceLoc,
) -> Int32 raise QueueError {
  let now = self.clock.now_ms()
  let stale_before = now - self.lease_timeout_ms
  let safe_limit = if limit > 0 { limit } else { 1 }
  let claim_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'PROCESSING', locked_at_ms = $1 WHERE id IN (SELECT id FROM _ciallo_outbox WHERE (status = 'PENDING' AND available_at_ms <= $1) OR (status = 'PROCESSING' AND locked_at_ms <= $2) ORDER BY created_at_ms ASC LIMIT $3 FOR UPDATE SKIP LOCKED) RETURNING id, queue, payload, status, created_at_ms"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'PROCESSING', locked_at_ms = ? WHERE id IN (SELECT id FROM _ciallo_outbox WHERE (status = 'PENDING' AND available_at_ms <= ?) OR (status = 'PROCESSING' AND locked_at_ms <= ?) ORDER BY created_at_ms ASC LIMIT ?) RETURNING id, queue, payload, status, created_at_ms"
  }
  let claim_params : Array[@orm_schema.SqlValue] = match db.dialect() {
    Postgres =>
      [
        @orm_schema.SqlValue::Int64(now),
        @orm_schema.SqlValue::Int64(stale_before),
        @orm_schema.SqlValue::Int32(safe_limit),
      ]
    _ =>
      [
        @orm_schema.SqlValue::Int64(now),
        @orm_schema.SqlValue::Int64(now),
        @orm_schema.SqlValue::Int64(stale_before),
        @orm_schema.SqlValue::Int32(safe_limit),
      ]
  }
  let rows = db.exec_query_rows(claim_sql, claim_params, loc) catch {
    err => raise QueueError::BackendFailure("\{Repr(err)}")
  }
  let done_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'DISPATCHED', locked_at_ms = NULL WHERE id = $1"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'DISPATCHED', locked_at_ms = NULL WHERE id = ?"
  }
  let release_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL WHERE id = $1"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL WHERE id = ?"
  }
  // Collect all claimed IDs up front so any error/decode failure/cancellation releases EVERY undispatched row
  let claimed_ids : Array[String?] = []
  for row in rows {
    let cid : String? = Some(row.decode_by_name("id")) catch { _ => None }
    claimed_ids.push(cid)
  }
  let mut completed_idx = 0
  defer (if completed_idx < claimed_ids.length() {
    @async.protect_from_cancel(() => {
      for j in completed_idx..<claimed_ids.length() {
        match claimed_ids[j] {
          Some(rem_id) =>
            ignore(
              db.exec_mutate(
                release_sql,
                [@orm_schema.SqlValue::Text(rem_id)],
                loc,
              ) catch {
                _ => @driver.ExecResult::ExecResult()
              },
            )
          None => ()
        }
      }
    }) catch {
      _ => ()
    }
  })
  let mut dispatched = 0
  for i in 0..<rows.length() {
    let row = rows[i]
    let id : String = row.decode_by_name("id") catch {
      err => raise QueueError::BackendFailure("\{Repr(err)}")
    }
    let queue : String = row.decode_by_name("queue") catch {
      err => raise QueueError::BackendFailure("\{Repr(err)}")
    }
    let raw_payload : String = row.decode_by_name("payload") catch {
      err => raise QueueError::BackendFailure("\{Repr(err)}")
    }
    let status : String = row.decode_by_name("status") catch {
      err => raise QueueError::BackendFailure("\{Repr(err)}")
    }
    let created_at_ms : Int64 = row.decode_by_name("created_at_ms") catch {
      err => raise QueueError::BackendFailure("\{Repr(err)}")
    }
    let payload = @json.parse(raw_payload) catch {
      err => raise QueueError::BackendFailure(err.to_string())
    }
    let rec : OutboxRecord = { id, queue, payload, status, created_at_ms, }
    dispatch(rec) catch {
      err => raise QueueError::BackendFailure(err.to_string())
    }
    let _ = db.exec_mutate(done_sql, [@orm_schema.SqlValue::Text(id)], loc) catch {
      err => raise QueueError::BackendFailure("\{Repr(err)}")
    }
    dispatched = dispatched + 1
    completed_idx = i + 1
  }
  dispatched
}
