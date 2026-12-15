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
  let outbox = @queue_outbox.OutboxQueue::OutboxQueue()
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
  let n2 = outbox.poll_and_dispatch(db, rec => delivered.push(rec.id))
  assert_eq(n2, 0)
}

///|
async test "OutboxQueue DDL includes composite index and Postgres poll uses FOR UPDATE SKIP LOCKED" {
  let pg_ddl = @queue_outbox.outbox_table_ddl(@dialect.DialectKind::Postgres)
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
  let outbox = @queue_outbox.OutboxQueue::OutboxQueue()
  assert_eq(outbox.poll_and_dispatch(db, _rec => ()), 0)
  assert_eq(seen_sql.length(), 1)
  assert_true(seen_sql[0].contains("FOR UPDATE SKIP LOCKED"))
  assert_true(seen_sql[0].contains("status = 'PROCESSING'"))
  assert_true(seen_sql[0].contains("RETURNING"))
}

///|
async test "TASK-05: OutboxQueue MySQL DDL and transactional SELECT ... FOR UPDATE claim" {
  let ddl = @queue_outbox.outbox_table_ddl(@dialect.DialectKind::MySql)
  assert_true(ddl.contains("`_ciallo_outbox`"))
  assert_true(ddl.contains("VARCHAR(64) PRIMARY KEY"))
  assert_true(ddl.contains("ENGINE=InnoDB DEFAULT CHARSET=utf8mb4"))
  assert_false(ddl.contains("CREATE INDEX IF NOT EXISTS"))

  let drv = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::MySql,
  )
  drv.set_query_handler((sql, _params, _tables) => {
    if sql.contains("FOR UPDATE") {
      [
        @orm_schema.SqlRow::SqlRow(
          columns=[
            "id", "queue", "payload", "status", "created_at_ms", "attempts", "max_attempts",
          ],
          values=[
            @orm_schema.SqlValue::Text("ob-1"),
            @orm_schema.SqlValue::Text("events"),
            @orm_schema.SqlValue::Text("\"ok\""),
            @orm_schema.SqlValue::Text("PENDING"),
            @orm_schema.SqlValue::Int64(1000L),
            @orm_schema.SqlValue::Int32(0),
            @orm_schema.SqlValue::Int32(5),
          ],
        ),
      ]
    } else {
      []
    }
  })
  let db = @query.Db::Db(drv)
  let outbox = @queue_outbox.OutboxQueue::OutboxQueue()
  let got : Array[String] = []
  let n = outbox.poll_and_dispatch(db, rec => got.push(rec.id))
  assert_eq(n, 1)
  assert_eq(got, ["ob-1"])
  let qs = drv.recorded_queries()
  assert_true(qs[0].sql.contains("SELECT `id`"))
  assert_true(qs[0].sql.contains("FOR UPDATE"))
  assert_false(qs[0].sql.contains("RETURNING"))
  assert_true(
    qs[1].sql.contains("UPDATE `_ciallo_outbox` SET `status` = 'PROCESSING'"),
  )
}
