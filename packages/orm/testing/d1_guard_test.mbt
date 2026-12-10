///|
fn make_params(count : Int32) -> Array[@orm_schema.SqlValue] {
  let out : Array[@orm_schema.SqlValue] = Array(capacity=count)
  for i in 0..<count {
    out.push(@orm_schema.SqlValue::Int32(i))
  }
  out
}

///|
async test "TASK-02: D1GuardDriver enforces 100 bind param cap, rejects tx RETURNING/write queries & write-then-read, supports savepoint rollback & atomic batch commit" {
  let mock = @orm_driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@orm_dialect.DialectKind::Sqlite,
  )
  let guard_drv = @orm_testing.D1GuardDriver::D1GuardDriver(mock)
  let drv : &@orm_driver.SqlDriver = guard_drv

  assert_eq(drv.max_bind_params(), 100)
  assert_eq(drv.dialect(), @orm_dialect.DialectKind::Sqlite)

  // 1a. 100 bind params allowed; 101 bind params rejected on query_rows and execute
  ignore(drv.query_rows("SELECT 1", make_params(100)))
  ignore(drv.execute("INSERT INTO t VALUES (?)", make_params(100)))

  let mut rejected_query_101 = false
  try ignore(drv.query_rows("SELECT 1", make_params(101))) catch {
    @codec.DataError::BackendError(code="D1_MAX_BIND_PARAMS_EXCEEDED", ..) =>
      rejected_query_101 = true
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected D1_MAX_BIND_PARAMS_EXCEEDED")
  }
  assert_true(rejected_query_101)

  let mut rejected_exec_101 = false
  try ignore(drv.execute("INSERT INTO t VALUES (?)", make_params(101))) catch {
    @codec.DataError::BackendError(code="D1_MAX_BIND_PARAMS_EXCEEDED", ..) =>
      rejected_exec_101 = true
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected D1_MAX_BIND_PARAMS_EXCEEDED")
  }
  assert_true(rejected_exec_101)

  // 2. Inside transaction: INSERT ... RETURNING and CTE write queries are rejected
  let tx_ret = drv.begin_tx()
  assert_true(tx_ret.is_buffered_batch())
  assert_eq(tx_ret.max_bind_params(), 100)

  let mut rejected_returning = false
  try
    ignore(
      tx_ret.query_rows("INSERT INTO users (name) VALUES (?) RETURNING id", [
        @orm_schema.SqlValue::Text("ada"),
      ]),
    )
  catch {
    @codec.DataError::BackendError(code="D1_WRITE_QUERY_IN_TX_UNSUPPORTED", ..) =>
      rejected_returning = true
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected D1_WRITE_QUERY_IN_TX_UNSUPPORTED")
  }
  assert_true(rejected_returning)

  let mut rejected_cte_write = false
  try
    ignore(
      tx_ret.query_rows(
        "/* lead */ WITH x AS (DELETE FROM users WHERE id = 1 RETURNING id) SELECT * FROM x",
        [],
      ),
    )
  catch {
    @codec.DataError::BackendError(code="D1_WRITE_QUERY_IN_TX_UNSUPPORTED", ..) =>
      rejected_cte_write = true
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected D1_WRITE_QUERY_IN_TX_UNSUPPORTED for CTE write")
  }
  assert_true(rejected_cte_write)

  // Leading-comment read-only SELECT before any staged write is permitted
  ignore(
    tx_ret.query_rows(
      "-- check read\n/* block */ SELECT id, updated_at FROM users WHERE id = ?",
      [@orm_schema.SqlValue::Int32(1)],
    ),
  )

  // 101 params inside tx.execute is also rejected
  let mut rejected_tx_exec_101 = false
  try
    ignore(tx_ret.execute("INSERT INTO t VALUES (?)", make_params(101)))
  catch {
    @codec.DataError::BackendError(code="D1_MAX_BIND_PARAMS_EXCEEDED", ..) =>
      rejected_tx_exec_101 = true
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected D1_MAX_BIND_PARAMS_EXCEEDED in tx.execute")
  }
  assert_true(rejected_tx_exec_101)
  tx_ret.rollback()

  // 3. Write-then-read inside transaction is rejected (D1_INTERACTIVE_TX_UNSUPPORTED)
  let tx_wtr = drv.begin_tx()
  let staged_res = tx_wtr.execute("INSERT INTO boards (id) VALUES (?)", [
    @orm_schema.SqlValue::Int32(1),
  ])
  assert_eq(staged_res.rows_affected, 0L)
  let mut rejected_wtr = false
  try ignore(tx_wtr.query_rows("SELECT id FROM boards", [])) catch {
    @codec.DataError::BackendError(code="D1_INTERACTIVE_TX_UNSUPPORTED", ..) =>
      rejected_wtr = true
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected D1_INTERACTIVE_TX_UNSUPPORTED")
  }
  assert_true(rejected_wtr)
  tx_wtr.rollback()

  // 4 & 5. Savepoint watermark rollback discards intermediate writes; remaining multi-table writes commit atomically
  mock.clear_recorded()
  let tx_sp = drv.begin_tx()
  ignore(tx_sp.execute("INSERT INTO boards (id) VALUES (1)", []))
  tx_sp.savepoint("sp1")
  ignore(tx_sp.execute("INSERT INTO cards (id) VALUES (99)", []))
  ignore(tx_sp.execute("INSERT INTO cards (id) VALUES (100)", []))
  tx_sp.rollback_to_savepoint("sp1")
  // Savepoint sp1 remains active per SQL standard; release it cleanly
  tx_sp.release_savepoint("sp1")
  ignore(tx_sp.execute("INSERT INTO columns (id) VALUES (2)", []))
  // Nothing executed on inner driver until commit()
  assert_eq(mock.recorded_queries().length(), 0)
  tx_sp.commit()

  let replayed = mock.recorded_queries()
  assert_eq(replayed.length(), 2)
  assert_eq(replayed[0].sql, "INSERT INTO boards (id) VALUES (1)")
  assert_eq(replayed[1].sql, "INSERT INTO columns (id) VALUES (2)")
  let events = mock.tx_events()
  assert_true(events.length() >= 2)
  assert_eq(events[events.length() - 2], "BEGIN")
  assert_eq(events[events.length() - 1], "COMMIT")

  // 6. Failure mid-replay triggers atomic ROLLBACK on inner driver
  let fail_mock = @orm_driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@orm_dialect.DialectKind::Sqlite,
  )
  let step : Ref[Int32] = { val: 0, }
  fail_mock.set_exec_handler((_sql, _params, _tables) => {
    step.val = step.val + 1
    if step.val == 2 {
      raise @codec.DataError::UniqueViolation(
        constraint="uq_card",
        detail="duplicate",
      )
    }
    @orm_driver.ExecResult::ExecResult(rows_affected=1L)
  })
  let fail_db = @orm_query.Db::Db(
    @orm_testing.D1GuardDriver::D1GuardDriver(fail_mock),
  )
  let mut caught_uq = false
  try
    fail_db.transaction(tx => {
      ignore(@orm_query.raw_exec(tx, "INSERT INTO boards (id) VALUES (1)"))
      ignore(@orm_query.raw_exec(tx, "INSERT INTO boards (id) VALUES (1)"))
    })
  catch {
    @codec.DataError::UniqueViolation(constraint="uq_card", ..) =>
      caught_uq = true
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected UniqueViolation")
  }
  assert_true(caught_uq)
  let fail_events = fail_mock.tx_events()
  assert_eq(fail_events[fail_events.length() - 2], "BEGIN")
  assert_eq(fail_events[fail_events.length() - 1], "ROLLBACK")

  // 7. begin_tx_sqlite_no_fk defers PRAGMA foreign_keys = OFF until commit (zero leak on rollback)
  let nofk_mock = @orm_driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@orm_dialect.DialectKind::Sqlite,
  )
  let nofk_drv : &@orm_driver.SqlDriver = @orm_testing.D1GuardDriver::D1GuardDriver(
    nofk_mock,
  )
  let tx_nofk_rb = nofk_drv.begin_tx_sqlite_no_fk()
  ignore(tx_nofk_rb.execute("ALTER TABLE t RENAME TO t_old", []))
  tx_nofk_rb.rollback()
  assert_eq(nofk_mock.recorded_queries().length(), 0)

  let tx_nofk_ok = nofk_drv.begin_tx_sqlite_no_fk()
  ignore(tx_nofk_ok.execute("ALTER TABLE t RENAME TO t_old", []))
  tx_nofk_ok.commit()
  let nofk_qs = nofk_mock.recorded_queries()
  assert_true(nofk_qs.length() >= 3)
  assert_eq(nofk_qs[0].sql, "PRAGMA foreign_keys = OFF;")
  assert_eq(nofk_qs[1].sql, "ALTER TABLE t RENAME TO t_old")
  assert_eq(nofk_qs[2].sql, "PRAGMA foreign_keys = ON;")
}
