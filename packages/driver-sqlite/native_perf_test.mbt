///|
async test "SqliteDriver file-backed write transactions reuse writer_pool without reopening DB" {
  let dir = @fs.tmpdir(prefix="ciallo-sqlite-pool-")
  defer @fs.remove(dir, recursive=true, allow_missing=true)
  let db_path = "\{dir}/pool.db"
  let driver = @sqlite.SqliteDriver::open(
    @sqlite.SqliteConfig::SqliteConfig(path=db_path, wal_mode=true),
  )
  defer @async.protect_from_cancel(() => driver.close())

  ignore(
    @driver.SqlDriver::execute(
      driver,
      "CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, tag TEXT NOT NULL)",
      [],
    ),
  )
  for i in 0..<50 {
    let tx = @driver.SqlDriver::begin_tx(driver)
    ignore(
      tx.execute("INSERT INTO events (tag) VALUES (?)", [
        @orm_schema.SqlValue::Text("ev-\{i}"),
      ]),
    )
    tx.commit()
  }
  let stats = driver.writer_stats()
  assert_eq(stats.total, 1)
  assert_eq(stats.idle, 1)
  assert_eq(stats.in_use, 0)

  // Failed transaction rolls back cleanly and keeps writer pool healthy
  let db = @query.Db::Db(driver)
  let rb_res : Result[Unit, Error] = Ok(
    db.transaction(tx => {
      ignore(@query.raw_exec(tx, "INSERT INTO events (tag) VALUES ('aborted')"))
      fail("force rollback")
    }),
  ) catch {
    err => Err(err)
  }
  assert_true(rb_res is Err(_))
  let after_rb = driver.writer_stats()
  assert_eq(after_rb.total, 1)
  assert_eq(after_rb.idle, 1)
  assert_eq(after_rb.in_use, 0)

  let rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT COUNT(*) FROM events",
    [],
  )
  assert_eq(rows.length(), 1)
  debug_inspect(rows[0].get_at(0), content="Int64(50)")

  // Cached SELECT * on WAL reader connection must pick up new columns after ALTER TABLE
  let before_alter = @driver.SqlDriver::query_rows(
    driver,
    "SELECT * FROM events WHERE id = ?",
    [@orm_schema.SqlValue::Int64(1L)],
  )
  assert_eq(before_alter.length(), 1)
  assert_eq(before_alter[0].values.length(), 2)

  ignore(
    @driver.SqlDriver::execute(
      driver,
      "ALTER TABLE events ADD COLUMN extra TEXT DEFAULT 'new-col'",
      [],
    ),
  )
  let after_alter = @driver.SqlDriver::query_rows(
    driver,
    "SELECT * FROM events WHERE id = ?",
    [@orm_schema.SqlValue::Int64(1L)],
  )
  assert_eq(after_alter.length(), 1)
  assert_eq(after_alter[0].values.length(), 3)
  debug_inspect(
    after_alter[0].get_by_name("extra"),
    content="Text(\"new-col\")",
  )
}

///|
async test "SqliteDriver cooperative async busy backoff never blocks concurrent coroutines" {
  let dir = @fs.tmpdir(prefix="ciallo-sqlite-busy-")
  defer @fs.remove(dir, recursive=true, allow_missing=true)
  let db_path = "\{dir}/busy.db"

  let d1 = @sqlite.SqliteDriver::open(
    @sqlite.SqliteConfig::SqliteConfig(
      path=db_path,
      wal_mode=true,
      busy_timeout_ms=2000,
    ),
  )
  defer @async.protect_from_cancel(() => d1.close())
  ignore(
    @driver.SqlDriver::execute(
      d1,
      "CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT NOT NULL)",
      [],
    ),
  )

  let d2 = @sqlite.SqliteDriver::open(
    @sqlite.SqliteConfig::SqliteConfig(
      path=db_path,
      wal_mode=true,
      busy_timeout_ms=2000,
    ),
  )
  defer @async.protect_from_cancel(() => d2.close())

  // d1 acquires exclusive WAL write lock
  let tx1 = @driver.SqlDriver::begin_tx(d1)
  ignore(
    tx1.execute("INSERT INTO kv (k, v) VALUES (?, ?)", [
      @orm_schema.SqlValue::Text("from_d1"),
      @orm_schema.SqlValue::Text("1"),
    ]),
  )

  let ping_ticks = Ref(0)
  let d2_done = Ref(false)

  @async.with_task_group(group => {
    // Coroutine A: d2 tries to write while d1 holds the file lock -> hits SQLITE_BUSY and yields cooperatively
    let writer2 = group.spawn(() => {
      ignore(
        @driver.SqlDriver::execute(d2, "INSERT INTO kv (k, v) VALUES (?, ?)", [
          @orm_schema.SqlValue::Text("from_d2"),
          @orm_schema.SqlValue::Text("2"),
        ]),
      )
      d2_done.val = true
    })

    // Coroutine B: concurrent ping loop MUST keep ticking smoothly while d2 is waiting on SQLITE_BUSY
    let pinger = group.spawn(() => {
      for _i in 0..<5 {
        @async.sleep(10)
        ping_ticks.val = ping_ticks.val + 1
      }
    })

    // Wait for concurrent pinger to finish all 5 ticks while d1 STILL holds the lock!
    pinger.wait()
    assert_eq(ping_ticks.val, 5)
    assert_false(d2_done.val)

    // Release d1 lock -> d2's cooperative retry acquires lock and succeeds
    tx1.commit()
    writer2.wait()
  })

  assert_true(d2_done.val)
  let rows = @driver.SqlDriver::query_rows(d1, "SELECT k FROM kv ORDER BY k", [])
  assert_eq(rows.length(), 2)
  debug_inspect(rows[0].get_at(0), content="Text(\"from_d1\")")
  debug_inspect(rows[1].get_at(0), content="Text(\"from_d2\")")

  // Timeout check when lock is held past busy_timeout_ms
  let d3 = @sqlite.SqliteDriver::open(
    @sqlite.SqliteConfig::SqliteConfig(
      path=db_path,
      wal_mode=true,
      busy_timeout_ms=40,
    ),
  )
  defer @async.protect_from_cancel(() => d3.close())
  let tx_hold = @driver.SqlDriver::begin_tx(d1)
  defer (@async.protect_from_cancel(() => tx_hold.rollback()) catch { _ => () })
  try
    ignore(
      @driver.SqlDriver::execute(d3, "INSERT INTO kv (k, v) VALUES (?, ?)", [
        @orm_schema.SqlValue::Text("from_d3"),
        @orm_schema.SqlValue::Text("3"),
      ]),
    )
  catch {
    @codec.DataError::Timeout(op~, ..) => assert_eq(op, "sqlite_busy")
    other => fail("expected Timeout(sqlite_busy), got \{Repr(other)}")
  } noraise {
    _ => fail("expected sqlite_busy timeout")
  }
}
