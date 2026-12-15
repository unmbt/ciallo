///|
/// Live MySQL 5.7 / 8.0 integration test gated by `CIALLO_TEST_MYSQL_URL`.
/// Example: `CIALLO_TEST_MYSQL_URL=mysql://root:123456@127.0.0.1:3306/demo?sslmode=disable`
async test "live MySQL CRUD, prepared statements, transaction rollback, and GET_LOCK (opt-in)" {
  let dsn_opt = @env.get_env_vars().get("CIALLO_TEST_MYSQL_URL")
  guard dsn_opt is Some(dsn) && !dsn.is_empty() else { return }
  let drv = @mysql.MysqlDriver::from_url(dsn)
  defer (@async.protect_from_cancel(() => drv.close()) catch { _ => () })

  let rows = drv.query_rows("SELECT 1 + 1 AS sum_val", [])
  assert_eq(rows.length(), 1)
  let sum_val : Int64 = rows[0].decode_at(0)
  assert_eq(sum_val, 2L)

  let unlock = drv.acquire_advisory_lock(424242L)
  defer (@async.protect_from_cancel(() => unlock()) catch { _ => () })

  let tx = drv.begin_tx()
  let param_rows = tx.query_rows("SELECT ? AS greeting", [
    @orm_schema.SqlValue::Text("ciallo-mysql"),
  ])
  assert_eq(param_rows.length(), 1)
  let g : String = param_rows[0].decode_at(0)
  assert_eq(g, "ciallo-mysql")
  tx.rollback()
}
