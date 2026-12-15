///|
using @queue {type QueueError}

///|
/// DDL for the `_ciallo_outbox` transactional outbox table (PostgreSQL, MySQL 5.7+/8.0+, or SQLite/D1),
/// including composite polling index `(status, available_at_ms, created_at_ms)`.
pub fn outbox_table_ddl(dialect : @dialect.DialectKind) -> String {
  match dialect {
    Postgres =>
      "CREATE TABLE IF NOT EXISTS _ciallo_outbox (id TEXT PRIMARY KEY, queue TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'PENDING', available_at_ms BIGINT NOT NULL DEFAULT 0, locked_at_ms BIGINT, created_at_ms BIGINT NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL DEFAULT 5, last_error TEXT);\nCREATE INDEX IF NOT EXISTS idx_ciallo_outbox_poll ON _ciallo_outbox (status, available_at_ms, created_at_ms);"
    MySql =>
      "CREATE TABLE IF NOT EXISTS `_ciallo_outbox` (`id` VARCHAR(64) PRIMARY KEY, `queue` VARCHAR(191) NOT NULL, `payload` LONGTEXT NOT NULL, `status` VARCHAR(32) NOT NULL DEFAULT 'PENDING', `available_at_ms` BIGINT NOT NULL DEFAULT 0, `locked_at_ms` BIGINT NULL, `created_at_ms` BIGINT NOT NULL, `attempts` INT NOT NULL DEFAULT 0, `max_attempts` INT NOT NULL DEFAULT 5, `last_error` TEXT NULL, INDEX `idx_ciallo_outbox_poll` (`status`, `available_at_ms`, `created_at_ms`)) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;"
    _ =>
      "CREATE TABLE IF NOT EXISTS _ciallo_outbox (id TEXT PRIMARY KEY, queue TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL DEFAULT 'PENDING', available_at_ms INTEGER NOT NULL DEFAULT 0, locked_at_ms INTEGER, created_at_ms INTEGER NOT NULL, attempts INTEGER NOT NULL DEFAULT 0, max_attempts INTEGER NOT NULL DEFAULT 5, last_error TEXT);\nCREATE INDEX IF NOT EXISTS idx_ciallo_outbox_poll ON _ciallo_outbox (status, available_at_ms, created_at_ms);"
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
  max_attempts : Int32
  base_backoff_ms : Int64
}

///|
pub fn OutboxQueue::OutboxQueue(
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  lease_timeout_ms~ : Int64 = 300_000L,
  max_attempts~ : Int32 = 5,
  base_backoff_ms~ : Int64 = 1_000L,
) -> OutboxQueue {
  {
    clock,
    id_gen: @id.UuidV7Generator::UuidV7Generator(now_ms=() => clock.now_ms()),
    lease_timeout_ms: if lease_timeout_ms > 0L {
      lease_timeout_ms
    } else {
      300_000L
    },
    max_attempts: if max_attempts > 0 {
      max_attempts
    } else {
      5
    },
    base_backoff_ms: if base_backoff_ms > 0L {
      base_backoff_ms
    } else {
      1_000L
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
  max_attempts? : Int32,
  loc~ : SourceLoc,
) -> String raise QueueError {
  let now = self.clock.now_ms()
  let id = self.id_gen.next().to_string()
  let avail = if delay_ms > 0L { now + delay_ms } else { now }
  let eff_max = match max_attempts {
    Some(m) if m > 0 => m
    _ => self.max_attempts
  }
  let sql = match exec.dialect() {
    Postgres =>
      "INSERT INTO _ciallo_outbox (id, queue, payload, status, available_at_ms, created_at_ms, attempts, max_attempts) VALUES ($1, $2, $3, 'PENDING', $4, $5, 0, $6)"
    _ =>
      "INSERT INTO _ciallo_outbox (id, queue, payload, status, available_at_ms, created_at_ms, attempts, max_attempts) VALUES (?, ?, ?, 'PENDING', ?, ?, 0, ?)"
  }
  let _ = exec.exec_mutate(
    sql,
    [
      @orm_schema.SqlValue::Text(id),
      @orm_schema.SqlValue::Text(queue),
      @orm_schema.SqlValue::Text(payload.stringify()),
      @orm_schema.SqlValue::Int64(avail),
      @orm_schema.SqlValue::Int64(now),
      @orm_schema.SqlValue::Int32(eff_max),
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
  let rows : Array[@orm_schema.SqlRow] = match db.dialect() {
    MySql => {
      // MySQL 5.7+ / 8.0+ compatible transactional claim (no UPDATE ... RETURNING, no self-referencing subquery)
      let claimed_rows : Ref[Array[@orm_schema.SqlRow]] = { val: [], }
      db.transaction(tx => {
        let selected = tx.exec_query_rows(
          "SELECT `id`, `queue`, `payload`, `status`, `created_at_ms`, `attempts`, `max_attempts` FROM `_ciallo_outbox` WHERE (`status` = 'PENDING' AND `available_at_ms` <= ?) OR (`status` = 'PROCESSING' AND `locked_at_ms` <= ?) ORDER BY `created_at_ms` ASC LIMIT ? FOR UPDATE",
          [
            @orm_schema.SqlValue::Int64(now),
            @orm_schema.SqlValue::Int64(stale_before),
            @orm_schema.SqlValue::Int32(safe_limit),
          ],
          loc,
        )
        if !selected.is_empty() {
          let placeholders : Array[String] = []
          let upd_params : Array[@orm_schema.SqlValue] = [
            @orm_schema.SqlValue::Int64(now),
          ]
          let updated_rows : Array[@orm_schema.SqlRow] = []
          for r in selected {
            let rid : String = r.decode_by_name("id")
            let rqueue : String = r.decode_by_name("queue")
            let rpayload : String = r.decode_by_name("payload")
            let rcreated : Int64 = r.decode_by_name("created_at_ms")
            let ratt : Int32 = r.decode_by_name("attempts") catch { _ => 0 }
            let rmax : Int32 = r.decode_by_name("max_attempts") catch {
              _ => self.max_attempts
            }
            placeholders.push("?")
            upd_params.push(@orm_schema.SqlValue::Text(rid))
            updated_rows.push(
              @orm_schema.SqlRow::SqlRow(
                columns=[
                  "id", "queue", "payload", "status", "created_at_ms", "attempts",
                  "max_attempts",
                ],
                values=[
                  @orm_schema.SqlValue::Text(rid),
                  @orm_schema.SqlValue::Text(rqueue),
                  @orm_schema.SqlValue::Text(rpayload),
                  @orm_schema.SqlValue::Text("PROCESSING"),
                  @orm_schema.SqlValue::Int64(rcreated),
                  @orm_schema.SqlValue::Int32(ratt + 1),
                  @orm_schema.SqlValue::Int32(rmax),
                ],
              ),
            )
          }
          let ph = placeholders.join(", ")
          ignore(
            tx.exec_mutate(
              "UPDATE `_ciallo_outbox` SET `status` = 'PROCESSING', `locked_at_ms` = ?, `attempts` = `attempts` + 1 WHERE `id` IN (\{ph})",
              upd_params,
              loc,
            ),
          )
          claimed_rows.val = updated_rows
        }
      }) catch {
        err => raise QueueError::BackendFailure("\{Repr(err)}")
      }
      claimed_rows.val
    }
    Postgres =>
      db.exec_query_rows(
        "UPDATE _ciallo_outbox SET status = 'PROCESSING', locked_at_ms = $1, attempts = attempts + 1 WHERE id IN (SELECT id FROM _ciallo_outbox WHERE (status = 'PENDING' AND available_at_ms <= $1) OR (status = 'PROCESSING' AND locked_at_ms <= $2) ORDER BY created_at_ms ASC LIMIT $3 FOR UPDATE SKIP LOCKED) RETURNING id, queue, payload, status, created_at_ms, attempts, max_attempts",
        [
          @orm_schema.SqlValue::Int64(now),
          @orm_schema.SqlValue::Int64(stale_before),
          @orm_schema.SqlValue::Int32(safe_limit),
        ],
        loc,
      ) catch {
        err => raise QueueError::BackendFailure("\{Repr(err)}")
      }
    _ =>
      db.exec_query_rows(
        "UPDATE _ciallo_outbox SET status = 'PROCESSING', locked_at_ms = ?, attempts = attempts + 1 WHERE id IN (SELECT id FROM _ciallo_outbox WHERE (status = 'PENDING' AND available_at_ms <= ?) OR (status = 'PROCESSING' AND locked_at_ms <= ?) ORDER BY created_at_ms ASC LIMIT ?) RETURNING id, queue, payload, status, created_at_ms, attempts, max_attempts",
        [
          @orm_schema.SqlValue::Int64(now),
          @orm_schema.SqlValue::Int64(now),
          @orm_schema.SqlValue::Int64(stale_before),
          @orm_schema.SqlValue::Int32(safe_limit),
        ],
        loc,
      ) catch {
        err => raise QueueError::BackendFailure("\{Repr(err)}")
      }
  }
  let done_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'DISPATCHED', locked_at_ms = NULL WHERE id = $1 AND status = 'PROCESSING' AND locked_at_ms = $2"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'DISPATCHED', locked_at_ms = NULL WHERE id = ? AND status = 'PROCESSING' AND locked_at_ms = ?"
  }
  let release_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL WHERE id = $1 AND status = 'PROCESSING' AND locked_at_ms = $2"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL WHERE id = ? AND status = 'PROCESSING' AND locked_at_ms = ?"
  }
  let release_untouched_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL, attempts = CASE WHEN attempts > 0 THEN attempts - 1 ELSE 0 END WHERE id = $1 AND status = 'PROCESSING' AND locked_at_ms = $2"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL, attempts = CASE WHEN attempts > 0 THEN attempts - 1 ELSE 0 END WHERE id = ? AND status = 'PROCESSING' AND locked_at_ms = ?"
  }
  let retry_backoff_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL, available_at_ms = $2, last_error = $3 WHERE id = $1 AND status = 'PROCESSING' AND locked_at_ms = $4"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'PENDING', locked_at_ms = NULL, available_at_ms = ?, last_error = ? WHERE id = ? AND status = 'PROCESSING' AND locked_at_ms = ?"
  }
  let dlq_sql = match db.dialect() {
    Postgres =>
      "UPDATE _ciallo_outbox SET status = 'DEAD_LETTERED', locked_at_ms = NULL, last_error = $2 WHERE id = $1 AND status = 'PROCESSING' AND locked_at_ms = $3"
    _ =>
      "UPDATE _ciallo_outbox SET status = 'DEAD_LETTERED', locked_at_ms = NULL, last_error = ? WHERE id = ? AND status = 'PROCESSING' AND locked_at_ms = ?"
  }
  // Collect all claimed IDs up front so any error/decode failure/cancellation releases EVERY undispatched row
  let claimed_ids : Array[String?] = []
  for row in rows {
    let cid : String? = Some(row.decode_by_name("id")) catch { _ => None }
    claimed_ids.push(cid)
  }
  let mut completed_idx = 0
  let mut dispatch_started_idx = -1
  defer (if completed_idx < claimed_ids.length() {
    @async.protect_from_cancel(() => {
      for j in completed_idx..<claimed_ids.length() {
        match claimed_ids[j] {
          Some(rem_id) => {
            let sql_to_run = if j > dispatch_started_idx {
              release_untouched_sql
            } else {
              release_sql
            }
            ignore(
              db.exec_mutate(
                sql_to_run,
                [
                  @orm_schema.SqlValue::Text(rem_id),
                  @orm_schema.SqlValue::Int64(now),
                ],
                loc,
              ) catch {
                _ => @driver.ExecResult::ExecResult()
              },
            )
          }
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
    let attempts : Int32 = row.decode_by_name("attempts") catch { _ => 1 }
    let row_max_attempts : Int32 = row.decode_by_name("max_attempts") catch {
      _ => self.max_attempts
    }
    // KIT-03: Dead-letter crashing poison rows BEFORE invoking dispatch() when reclaimed past max_attempts
    if attempts > row_max_attempts {
      let crash_msg = "exceeded max_attempts (\{row_max_attempts}) after repeated worker crash or lease expiry"
      let dlq_params : Array[@orm_schema.SqlValue] = match db.dialect() {
        Postgres =>
          [
            @orm_schema.SqlValue::Text(id),
            @orm_schema.SqlValue::Text(crash_msg),
            @orm_schema.SqlValue::Int64(now),
          ]
        _ =>
          [
            @orm_schema.SqlValue::Text(crash_msg),
            @orm_schema.SqlValue::Text(id),
            @orm_schema.SqlValue::Int64(now),
          ]
      }
      ignore(db.exec_mutate(dlq_sql, dlq_params, loc)) catch {
        err => raise QueueError::BackendFailure("\{Repr(err)}")
      }
      completed_idx = i + 1
      continue
    }
    let payload_res : Result[Json, String] = Ok(@json.parse(raw_payload)) catch {
      err => Err(err.to_string())
    }
    dispatch_started_idx = i
    let dispatch_err : String? = match payload_res {
      Err(parse_err) => Some("invalid payload JSON: \{parse_err}")
      Ok(payload) => {
        let rec : OutboxRecord = { id, queue, payload, status, created_at_ms, }
        let res : Result[Unit, String] = Ok(dispatch(rec)) catch {
          err => Err(err.to_string())
        }
        match res {
          Ok(_) => None
          Err(e) => Some(e)
        }
      }
    }
    match dispatch_err {
      None => {
        let _ = db.exec_mutate(
          done_sql,
          [@orm_schema.SqlValue::Text(id), @orm_schema.SqlValue::Int64(now)],
          loc,
        ) catch {
          err => raise QueueError::BackendFailure("\{Repr(err)}")
        }
        dispatched = dispatched + 1
      }
      Some(err_msg) =>
        // KIT-03: Isolate poison row with exponential backoff or DEAD_LETTERED instead of hot-looping
        if attempts >= row_max_attempts {
          let dlq_params : Array[@orm_schema.SqlValue] = match db.dialect() {
            Postgres =>
              [
                @orm_schema.SqlValue::Text(id),
                @orm_schema.SqlValue::Text(err_msg),
                @orm_schema.SqlValue::Int64(now),
              ]
            _ =>
              [
                @orm_schema.SqlValue::Text(err_msg),
                @orm_schema.SqlValue::Text(id),
                @orm_schema.SqlValue::Int64(now),
              ]
          }
          ignore(db.exec_mutate(dlq_sql, dlq_params, loc)) catch {
            err => raise QueueError::BackendFailure("\{Repr(err)}")
          }
        } else {
          let exp = if attempts <= 1 {
            0
          } else if attempts - 1 > 10 {
            10
          } else {
            attempts - 1
          }
          let backoff_ms = self.base_backoff_ms << exp
          let next_avail = self.clock.now_ms() + backoff_ms
          let retry_params : Array[@orm_schema.SqlValue] = match db.dialect() {
            Postgres =>
              [
                @orm_schema.SqlValue::Text(id),
                @orm_schema.SqlValue::Int64(next_avail),
                @orm_schema.SqlValue::Text(err_msg),
                @orm_schema.SqlValue::Int64(now),
              ]
            _ =>
              [
                @orm_schema.SqlValue::Int64(next_avail),
                @orm_schema.SqlValue::Text(err_msg),
                @orm_schema.SqlValue::Text(id),
                @orm_schema.SqlValue::Int64(now),
              ]
          }
          ignore(db.exec_mutate(retry_backoff_sql, retry_params, loc)) catch {
            err => raise QueueError::BackendFailure("\{Repr(err)}")
          }
        }
    }
    completed_idx = i + 1
  }
  dispatched
}
