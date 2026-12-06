///|
test "is_read_only_sql handles WITH updated_at/deleted_at, multi-statement, and mutating PRAGMAs" {
  assert_true(
    @sqlite.is_read_only_sql(
      "WITH recent AS (SELECT id, updated_at, deleted_at FROM items WHERE deleted_at IS NULL) SELECT * FROM recent",
    ),
  )
  assert_true(@sqlite.is_read_only_sql("VALUES (1, 2), (3, 4)"))
  assert_true(@sqlite.is_read_only_sql("PRAGMA foreign_keys"))
  assert_false(@sqlite.is_read_only_sql("PRAGMA foreign_keys = OFF"))
  assert_false(@sqlite.is_read_only_sql("PRAGMA wal_checkpoint(TRUNCATE)"))
  assert_false(@sqlite.is_read_only_sql("PRAGMA optimize"))
  assert_false(@sqlite.is_read_only_sql("SELECT 1; DELETE FROM items"))
  assert_false(
    @sqlite.is_read_only_sql("WITH x AS (SELECT 1) DELETE FROM items"),
  )
}

///|
async test "SqliteDriver preserves duplicate JOIN column names positionally and enforces acquire_tx_lock timeout" {
  let drv = @sqlite.SqliteDriver::open(
    @sqlite.SqliteConfig::SqliteConfig(
      path=":memory:",
      wal_mode=false,
      reader_pool_size=1,
      acquire_timeout_ms=60,
    ),
  )
  defer @async.protect_from_cancel(() => drv.close())
  let sql_drv : &@driver.SqlDriver = drv
  // Duplicate column names in SELECT / JOIN must keep both positional values intact (Native & JS)
  let rows = sql_drv.query_rows("SELECT 10 AS id, 20 AS id", [])
  assert_eq(rows.length(), 1)
  let first : Int64 = rows[0].decode_at(0)
  let second : Int64 = rows[0].decode_at(1)
  assert_eq(first, 10L)
  assert_eq(second, 20L)

  // Holding an open transaction must cause a concurrent begin_tx to time out at acquire_timeout_ms
  let tx1 = sql_drv.begin_tx()
  let timed_out = try {
    let tx2 = sql_drv.begin_tx()
    tx2.rollback()
    false
  } catch {
    @codec.DataError::Timeout(op="sqlite_tx_lock", ..) => true
    _ => false
  }
  tx1.rollback()
  assert_true(timed_out)
}
