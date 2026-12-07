///|
#derive(Debug, Eq)
struct DemoUser {
  id : Int64
  name : String
}

///|
impl @schema.FromRow for DemoUser with fn from_row(row) -> DemoUser raise @codec.DataError {
  { id: row.decode_by_name("id"), name: row.decode_by_name("name"), }
}

///|
async test "Db::transaction and nested SAVEPOINT rollback cleanly without breaking outer tx" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  mock.set_exec_handler((sql, params, tables) => {
    if sql.contains("INSERT INTO") {
      let cur = match tables.get("users") {
        Some(r) => r.copy()
        None => []
      }
      cur.push(@schema.SqlRow::SqlRow(columns=["id", "name"], values=params))
      tables["users"] = cur
    }
    @driver.ExecResult::ExecResult(rows_affected=1L)
  })
  let db = @query.Db::Db(mock)
  db.transaction(tx => {
    ignore(
      @query.raw_exec(tx, "INSERT INTO users VALUES (:id, :name)", params=[
        ("id", @schema.SqlValue::Int64(1L)),
        ("name", @schema.SqlValue::Text("outer")),
      ]),
    )
    let inner_failed = try {
      tx.transaction(sub => {
        ignore(
          @query.raw_exec(sub, "INSERT INTO users VALUES (:id, :name)", params=[
            ("id", @schema.SqlValue::Int64(2L)),
            ("name", @schema.SqlValue::Text("inner_rolled_back")),
          ]),
        )
        raise @codec.DataError::BackendError(code="FAIL", message="boom")
      })
      false
    } catch {
      _ => true
    }
    assert_true(inner_failed)
  })
  assert_eq(mock.tx_events(), [
    "BEGIN", "SAVEPOINT sp_1", "ROLLBACK TO SAVEPOINT sp_1", "COMMIT",
  ])
  assert_eq(mock.table_rows("users").length(), 1)
  assert_eq(mock.table_rows("users")[0].decode_at(1), "outer")
}

///|
async test "select2 tuple projection, raw_query named params, and SQLCommenter" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let spans : Array[@telemetry.QuerySpan] = []
  let tel = @telemetry.TelemetryConfig::TelemetryConfig(sql_commenter=true, observer=s => {
    spans.push(s)
  })
  let ctx = @query.QueryContext::QueryContext(
    traceparent="00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    route="/users",
  )
  let db = @query.Db::Db(mock, telemetry=tel, default_ctx=ctx)
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["id", "name"], values=[
      @schema.SqlValue::Int64(7L),
      @schema.SqlValue::Text("Ciallo"),
    ]),
  ])
  let users_table : @ast.TableRef[DemoUser] = @ast.TableRef::TableRef(
    name="users",
  )
  let col_id : @ast.Col[DemoUser, Int64] = @ast.Col::Col(
    table="users",
    name="id",
  )
  let col_name : @ast.Col[DemoUser, String] = @ast.Col::Col(
    table="users",
    name="name",
  )
  let pairs = @query.select2(@ast.col_proj(col_id), @ast.col_proj(col_name))
    .from(users_table)
    .where_(col_id.eq(7L))
    .all(db)
  assert_eq(pairs, [(7L, "Ciallo")])
  assert_eq(spans.length(), 1)
  assert_true(
    spans[0].statement.contains(
      "traceparent='00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01'",
    ),
  )

  // Test raw_query skips ':literal' inside quotes and Postgres '::int' casts
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["id", "name"], values=[
      @schema.SqlValue::Int64(9L),
      @schema.SqlValue::Text("Raw"),
    ]),
  ])
  let raw_users : Array[DemoUser] = @query.raw_query(
    db,
    "SELECT id::int, name FROM users WHERE name <> ':not_a_param' AND id = :uid",
    params=[("uid", @schema.SqlValue::Int64(9L))],
  )
  assert_eq(raw_users.length(), 1)
  assert_eq(raw_users[0].name, "Raw")
  let last_sql = mock.recorded_queries()[1].sql
  assert_true(last_sql.contains("id::int"))
  assert_true(last_sql.contains("':not_a_param'"))
  assert_true(last_sql.contains("id = $1"))
}

///|
test "expand_named_sql preserves UTF-16 surrogates, quoted identifiers, dollar-quotes, and PG array slices" {
  let sql = "SELECT \"col:a\", `col:b`, arr[1:end_idx], arr[:tail_idx], $$body :skip1$$, $tag$nested :skip2$tag$, '🚀🔥𠀀' /* comment 🚀 :skip3 */ FROM t WHERE id = :id AND tag = :tag"
  let compiled = @query.expand_named_sql(@dialect.DialectKind::Postgres, sql, [
    ("id", @schema.SqlValue::Int32(42)),
    ("tag", @schema.SqlValue::Text("ok")),
  ])
  assert_true(compiled.sql.contains("\"col:a\""))
  assert_true(compiled.sql.contains("`col:b`"))
  assert_true(compiled.sql.contains("arr[1:end_idx]"))
  assert_true(compiled.sql.contains("arr[:tail_idx]"))
  assert_true(compiled.sql.contains("$$body :skip1$$"))
  assert_true(compiled.sql.contains("$tag$nested :skip2$tag$"))
  assert_true(compiled.sql.contains("'🚀🔥𠀀'"))
  assert_true(compiled.sql.contains("/* comment 🚀 :skip3 */"))
  assert_true(compiled.sql.contains("WHERE id = $1 AND tag = $2"))
  assert_eq(compiled.params.length(), 2)

  // PG max_bind_params conservative Int16 cap is 32767 across SqlDriver, SqlTx, and SqlExecutor
  let pg_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_eq((pg_mock as &@driver.SqlDriver).max_bind_params(), 32767)

  // Expressions, subqueries, and keywords inside [...] must still expand named params
  let expr_in_bracket = @query.expand_named_sql(
    @dialect.DialectKind::Postgres,
    "SELECT ARRAY[CASE WHEN x > 0 THEN :a ELSE :b END], arr[(SELECT id FROM t WHERE name LIKE :pat)], ARRAY[NOT :flag]",
    [
      ("a", @schema.SqlValue::Int32(1)),
      ("b", @schema.SqlValue::Int32(2)),
      ("pat", @schema.SqlValue::Text("a%")),
      ("flag", @schema.SqlValue::Bool(true)),
    ],
  )
  assert_eq(
    expr_in_bracket.sql,
    "SELECT ARRAY[CASE WHEN x > 0 THEN $1 ELSE $2 END], arr[(SELECT id FROM t WHERE name LIKE $3)], ARRAY[NOT $4]",
  )
  assert_eq(expr_in_bracket.params.length(), 4)

  // Identifiers containing `$` (e.g. foo$bar$baz) must NOT open a PG dollar-quoted string
  let dollar_ident = @query.expand_named_sql(
    @dialect.DialectKind::Postgres,
    "SELECT foo$bar$baz FROM t WHERE id = :id",
    [("id", @schema.SqlValue::Int32(7))],
  )
  assert_eq(dollar_ident.sql, "SELECT foo$bar$baz FROM t WHERE id = $1")
  assert_eq(dollar_ident.params.length(), 1)

  // SQLite/MySQL block comments do NOT nest: first `*/` closes `/* outer /* inner */`
  let sqlite_comment = @query.expand_named_sql(
    @dialect.DialectKind::Sqlite,
    "SELECT 1 /* outer /* inner */ WHERE id = :id",
    [("id", @schema.SqlValue::Int32(9))],
  )
  assert_eq(sqlite_comment.sql, "SELECT 1 /* outer /* inner */ WHERE id = ?")
  assert_eq(sqlite_comment.params.length(), 1)
}

///|
priv struct StrictPgMockTx {
  mut aborted : Bool
  mut active_ops : Int32
  mut max_concurrent_ops : Int32
  savepoints : Array[String]
  mut fail_once : Bool
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Postgres
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn query_rows(self, _sql, _params) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  self.active_ops += 1
  if self.active_ops > self.max_concurrent_ops {
    self.max_concurrent_ops = self.active_ops
  }
  defer {
    self.active_ops -= 1
  }
  @async.pause()
  if self.aborted {
    raise @codec.DataError::BackendError(
      code="25P02",
      message="current transaction is aborted",
    )
  }
  if self.fail_once {
    self.fail_once = false
    self.aborted = true
    raise @codec.DataError::UniqueViolation(
      constraint="uq_test",
      detail="duplicate",
    )
  }
  [
    @schema.SqlRow::SqlRow(columns=["id", "name"], values=[
      @schema.SqlValue::Int64(1L),
      @schema.SqlValue::Text("ok"),
    ]),
  ]
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn execute(self, _sql, _params) -> @driver.ExecResult raise @codec.DataError {
  self.active_ops += 1
  if self.active_ops > self.max_concurrent_ops {
    self.max_concurrent_ops = self.active_ops
  }
  defer {
    self.active_ops -= 1
  }
  @async.pause()
  if self.aborted {
    raise @codec.DataError::BackendError(
      code="25P02",
      message="current transaction is aborted",
    )
  }
  @driver.ExecResult::ExecResult(rows_affected=1L)
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  if self.aborted {
    raise @codec.DataError::BackendError(
      code="25P02",
      message="current transaction is aborted",
    )
  }
  self.savepoints.push(name)
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.aborted {
    raise @codec.DataError::BackendError(
      code="25P02",
      message="current transaction is aborted",
    )
  }
  let mut idx = self.savepoints.length() - 1
  while idx >= 0 {
    if self.savepoints[idx] == name {
      ignore(self.savepoints.remove(idx))
      break
    }
    idx -= 1
  }
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.savepoints.contains(name) {
    self.aborted = false
  }
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn commit(_self) -> Unit raise @codec.DataError {
  ()
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn rollback(self) -> Unit raise @codec.DataError {
  self.aborted = false
}

///|
impl @driver.SqlTx for StrictPgMockTx with fn is_buffered_batch(_self) -> Bool {
  false
}

///|
priv struct StrictPgMockDriver {
  tx : StrictPgMockTx
}

///|
impl @driver.SqlDriver for StrictPgMockDriver with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Postgres
}

///|
impl @driver.SqlDriver for StrictPgMockDriver with fn query_rows(
  _self,
  _sql,
  _params,
) -> Array[@schema.SqlRow] raise @codec.DataError {
  []
}

///|
impl @driver.SqlDriver for StrictPgMockDriver with fn execute(
  _self,
  _sql,
  _params,
) -> @driver.ExecResult raise @codec.DataError {
  @driver.ExecResult::ExecResult()
}

///|
impl @driver.SqlDriver for StrictPgMockDriver with fn begin_tx(self) -> &@driver.SqlTx raise @codec.DataError {
  self.tx as &@driver.SqlTx
}

///|
async test "with_rollback_db serializes concurrent queries and recovers PG from 25P02 via implicit SAVEPOINT" {
  let tx : StrictPgMockTx = {
    aborted: false,
    active_ops: 0,
    max_concurrent_ops: 0,
    savepoints: [],
    fail_once: true,
  }
  let drv : StrictPgMockDriver = { tx, }
  let db = @query.Db::Db(drv as &@driver.SqlDriver)
  assert_eq((tx as &@driver.SqlTx).max_bind_params(), 32767)
  assert_eq((db as &@driver.SqlExecutor).max_bind_params(), 32767)
  db.with_rollback_db(scoped_db => {
    assert_eq((scoped_db as &@driver.SqlExecutor).max_bind_params(), 32767)
    // 1. First query fails with 23505 (aborting PG tx unless implicit savepoint rolls back)
    let failed = try {
      let _ : Array[DemoUser] = @query.raw_query(scoped_db, "SELECT 1")
      false
    } catch {
      @codec.DataError::UniqueViolation(..) => true
      _ => false
    }
    assert_true(failed)
    // 2. Subsequent query must succeed (outer tx recovered from 25P02!)
    let ok_rows : Array[DemoUser] = @query.raw_query(scoped_db, "SELECT 1")
    assert_eq(ok_rows.length(), 1)
    assert_eq(ok_rows[0].name, "ok")

    // 3. Concurrent queries on scoped_db are strictly serialized (max_concurrent_ops == 1)
    @async.with_task_group(group => {
      let t1 = group.spawn(() => {
        let r : Array[DemoUser] = @query.raw_query(scoped_db, "SELECT 1")
        r.length()
      })
      let t2 = group.spawn(() => {
        let r : Array[DemoUser] = @query.raw_query(scoped_db, "SELECT 1")
        r.length()
      })
      assert_eq(t1.wait(), 1)
      assert_eq(t2.wait(), 1)
    })
  })
  assert_eq(tx.max_concurrent_ops, 1)
}
