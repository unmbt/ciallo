///|
async test "live Postgres 17 E2E: CRUD RETURNING, 25P02 rejection, advisory lock, and PgBouncer anonymous mode" {
  let env_vars = @env.get_env_vars()
  let dsn = match env_vars.get("CIALLO_TEST_PG_URL") {
    Some(u) if !u.is_empty() => u
    _ => return
  }
  let drv = @pg.PgDriver::from_url(dsn)
  defer (@async.protect_from_cancel(() => drv.close()) catch { _ => () })

  // 1. Basic query + DDL + parameterized INSERT ... RETURNING
  let ping = @driver.SqlDriver::query_rows(drv, "SELECT 1 AS ok", [])
  assert_eq(ping.length(), 1)

  ignore(
    @driver.SqlDriver::execute(
      drv,
      "CREATE TABLE IF NOT EXISTS _ciallo_live_pg_test (id SERIAL PRIMARY KEY, label TEXT NOT NULL)",
      [],
    ),
  )
  ignore(
    @driver.SqlDriver::execute(drv, "TRUNCATE TABLE _ciallo_live_pg_test", []),
  )
  let inserted = @driver.SqlDriver::query_rows(
    drv,
    "INSERT INTO _ciallo_live_pg_test (label) VALUES ($1) RETURNING id, label /* traceparent='00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01' */",
    [@orm_schema.SqlValue::Text("pg17-live")],
  )
  assert_eq(inserted.length(), 1)
  let lbl : String = inserted[0].decode_by_name("label")
  assert_eq(lbl, "pg17-live")

  // 2. Verify 25P02 aborted transaction commit is rejected instead of silently succeeding
  let tx = @driver.SqlDriver::begin_tx(drv)
  let syntax_failed = try {
    ignore(tx.execute("SELECT * FROM _nonexistent_table_ciallo_pg_live", []))
    false
  } catch {
    _ => true
  }
  assert_true(syntax_failed)
  let commit_rejected = try {
    tx.commit()
    false
  } catch {
    _ => true
  }
  assert_true(commit_rejected)
  tx.rollback() catch {
    _ => ()
  }

  // 3. Advisory lock acquire & release on dedicated connection
  let unlock = @driver.SqlDriver::acquire_advisory_lock(drv, 987654321L)
  unlock()

  // 4. PgBouncer anonymous statement mode (?statement_cache_size=0)
  let sep = if dsn.contains("?") { "&" } else { "?" }
  let pgb_drv = @pg.PgDriver::from_url("\{dsn}\{sep}statement_cache_size=0")
  defer (@async.protect_from_cancel(() => pgb_drv.close()) catch { _ => () })
  let rows = @driver.SqlDriver::query_rows(
    pgb_drv,
    "SELECT label FROM _ciallo_live_pg_test WHERE label = $1",
    [@orm_schema.SqlValue::Text("pg17-live")],
  )
  assert_eq(rows.length(), 1)

  ignore(
    @driver.SqlDriver::execute(
      drv,
      "DROP TABLE IF EXISTS _ciallo_live_pg_test",
      [],
    ),
  )
}
