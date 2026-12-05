///|
async test "SqliteStmtCache reuses prepared statements and enforces 64-entry LRU cap" {
  let conn = open_sqlite_conn(SqliteConfig::in_memory(), false)
  defer conn.close()

  ignore(conn.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, val TEXT)", []))
  // DDL is intentionally not cached
  assert_eq(conn.stmt_cache.entries.length(), 0)

  let ins = "INSERT INTO t (id, val) VALUES (?, ?)"
  for i in 1..<=10 {
    ignore(
      conn.execute(ins, [
        @orm_schema.SqlValue::Int64(i.to_int64()),
        @orm_schema.SqlValue::Text("v-\{i}"),
      ]),
    )
  }
  assert_eq(conn.stmt_cache.entries.length(), 1)
  assert_true(conn.stmt_cache.entries.contains(ins))

  // Fill past capacity (64) with distinct queries -> LRU eviction keeps size capped at 64
  for i in 0..<80 {
    let q = "SELECT \{i} AS n"
    let rows = conn.query_rows(q, [])
    assert_eq(rows.length(), 1)
  }
  assert_eq(conn.stmt_cache.entries.length(), STMT_CACHE_CAPACITY)
  // Oldest statement (`ins`) was evicted while newest statements remain
  assert_false(conn.stmt_cache.entries.contains(ins))
  assert_true(conn.stmt_cache.entries.contains("SELECT 79 AS n"))

  conn.close()
  assert_eq(conn.stmt_cache.entries.length(), 0)
}

///|
fn bench_exec_raw(db : RawSqliteDb, sql : String) -> Unit {
  let rc = c_sqlite_exec_simple(db, @utf8.encode(sql))
  if rc != SQLITE_OK {
    abort("bench sqlite exec failed: \{rc}")
  }
}

///|
test "bench driver-sqlite pooled cached write tx vs reopen per tx" (
  b : @bench.T,
) {
  let flags = SQLITE_OPEN_READWRITE |
    SQLITE_OPEN_CREATE |
    SQLITE_OPEN_URI |
    SQLITE_OPEN_FULLMUTEX
  let rc_ref = Ref(0)
  // Private temporary on-disk database ("" is auto-deleted by SQLite on close)
  let pooled_db = c_sqlite_open(b"", flags, rc_ref)
  if rc_ref.val != SQLITE_OK {
    abort("bench open failed")
  }
  defer c_sqlite_close(pooled_db)
  bench_exec_raw(pooled_db, "PRAGMA busy_timeout = 0;")
  bench_exec_raw(pooled_db, "PRAGMA foreign_keys = ON;")
  bench_exec_raw(pooled_db, "PRAGMA synchronous = NORMAL;")
  bench_exec_raw(
    pooled_db, "CREATE TABLE bench_tx (id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)",
  )

  let cache = SqliteStmtCache::new()
  defer cache.clear_and_finalize()

  let run_cached = (sql : String, val : String?) => {
    let stmt = match cache.take(sql) {
      Some(s) => s
      None => {
        let rc = Ref(0)
        let s = c_sqlite_prepare(pooled_db, @utf8.encode(sql), rc)
        if rc.val != SQLITE_OK {
          abort("bench prepare failed")
        }
        s
      }
    }
    match val {
      Some(v) => ignore(c_sqlite_bind_text(stmt, 1, @utf8.encode(v)))
      None => ()
    }
    while c_sqlite_step(stmt) == SQLITE_ROW {
      ()
    }
    cache.put(sql, stmt)
  }

  let begin_sql = "BEGIN IMMEDIATE"
  let insert_sql = "INSERT INTO bench_tx (v) VALUES (?)"
  let commit_sql = "COMMIT"

  b.bench(name="driver-sqlite::tx_pooled_cached_stmt", () => {
    run_cached(begin_sql, None)
    run_cached(insert_sql, Some("hello"))
    run_cached(commit_sql, None)
  })

  b.bench(name="driver-sqlite::tx_reopen_per_tx", () => {
    let rc = Ref(0)
    let tmp = c_sqlite_open(b"", flags, rc)
    if rc.val != SQLITE_OK {
      abort("bench reopen failed")
    }
    bench_exec_raw(tmp, "PRAGMA busy_timeout = 5000;")
    bench_exec_raw(tmp, "PRAGMA foreign_keys = ON;")
    bench_exec_raw(tmp, "PRAGMA synchronous = NORMAL;")
    bench_exec_raw(
      tmp, "CREATE TABLE IF NOT EXISTS bench_tx (id INTEGER PRIMARY KEY AUTOINCREMENT, v TEXT)",
    )
    bench_exec_raw(tmp, begin_sql)
    let prc = Ref(0)
    let st = c_sqlite_prepare(tmp, @utf8.encode(insert_sql), prc)
    ignore(c_sqlite_bind_text(st, 1, @utf8.encode("hello")))
    while c_sqlite_step(st) == SQLITE_ROW {
      ()
    }
    c_sqlite_finalize(st)
    bench_exec_raw(tmp, commit_sql)
    c_sqlite_close(tmp)
  })
}
