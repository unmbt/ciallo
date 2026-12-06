///|
async test "SqliteConn strips dynamic SQLCommenter traceparent so prepared statement cache hits 100%" {
  let conn = open_sqlite_conn(SqliteConfig::in_memory(), false)
  defer conn.close()
  ignore(
    conn.execute("CREATE TABLE items (id INTEGER PRIMARY KEY, v TEXT)", []),
  )
  ignore(
    conn.execute(
      "INSERT INTO items (id, v) VALUES (?, ?) /* route='%2Fitems',traceparent='00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-1111111111111111-01' */",
      [@orm_schema.SqlValue::Int64(1L), @orm_schema.SqlValue::Text("a")],
    ),
  )
  ignore(
    conn.execute(
      "INSERT INTO items (id, v) VALUES (?, ?) /* route='%2Fitems',traceparent='00-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-2222222222222222-01' */",
      [@orm_schema.SqlValue::Int64(2L), @orm_schema.SqlValue::Text("b")],
    ),
  )
  // Both inserts with different traceparent values share ONE cached sqlite3_stmt
  assert_eq(conn.stmt_cache.entries.length(), 1)

  let r1 = conn.query_rows(
    "SELECT v FROM items WHERE id = ? /* route='%2Fitems',traceparent='00-cccccccccccccccccccccccccccccccc-3333333333333333-01' */",
    [@orm_schema.SqlValue::Int64(1L)],
  )
  let r2 = conn.query_rows(
    "SELECT v FROM items WHERE id = ? /* route='%2Fitems',traceparent='00-dddddddddddddddddddddddddddddddd-4444444444444444-01' */",
    [@orm_schema.SqlValue::Int64(2L)],
  )
  assert_eq(r1.length(), 1)
  assert_eq(r2.length(), 1)
  // 1 cached INSERT + 1 cached SELECT = 2 total (NOT 4!)
  assert_eq(conn.stmt_cache.entries.length(), 2)
}
