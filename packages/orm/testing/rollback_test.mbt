///|
async test "with_rollback_tx isolates 20 concurrent write tests with zero table pollution" {
  let mock = @orm_driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@orm_dialect.DialectKind::Postgres,
  )
  mock.set_exec_handler((sql, params, tables) => {
    if sql.contains("INSERT INTO items") {
      let cur = tables.get("items").unwrap_or([]).copy()
      cur.push(@orm_schema.SqlRow::SqlRow(columns=["id"], values=params))
      tables["items"] = cur
    }
    @orm_driver.ExecResult::ExecResult(rows_affected=1L)
  })
  mock.set_query_handler((_sql, _params, tables) => {
    tables.get("items").unwrap_or([])
  })
  let db = @orm_query.Db::Db(mock)
  let verified : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for i in 0..<20 {
      group.spawn_bg(() => {
        let count_inside = @orm_testing.with_rollback_tx(db, tx => {
          ignore(
            @orm_query.raw_exec(tx, "INSERT INTO items (id) VALUES (:id)", params=[
              ("id", @orm_schema.SqlValue::Int32(i)),
            ]),
          )
          let rows : Array[@orm_schema.SqlRow] = @orm_query.raw_query(
            tx, "SELECT id FROM items",
          )
          rows.length()
        })
        assert_eq(count_inside, 1)
        verified.val = verified.val + 1
      })
    }
  })
  assert_eq(verified.val, 20)
  // After all 20 concurrent write tests finish, shared table MUST have 0 leaked rows!
  assert_eq(mock.table_rows("items").length(), 0)
}

///|
async test "with_rollback_db maps nested Db::transaction to SAVEPOINT and rolls back outer fixture" {
  let mock = @orm_driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@orm_dialect.DialectKind::Postgres,
  )
  mock.set_exec_handler((sql, params, tables) => {
    if sql.contains("INSERT INTO items") {
      let cur = tables.get("items").unwrap_or([]).copy()
      cur.push(@orm_schema.SqlRow::SqlRow(columns=["id"], values=params))
      tables["items"] = cur
    }
    @orm_driver.ExecResult::ExecResult(rows_affected=1L)
  })
  mock.set_query_handler((_sql, _params, tables) => {
    tables.get("items").unwrap_or([])
  })
  let db = @orm_query.Db::Db(mock)

  @orm_testing.with_rollback_db(db, scoped_db => {
    // 1. Seed fixture directly on scoped_db
    ignore(
      @orm_query.raw_exec(scoped_db, "INSERT INTO items (id) VALUES (:id)", params=[
        ("id", @orm_schema.SqlValue::Int32(1)),
      ]),
    )
    // 2. Simulated HTTP handler runs scoped_db.transaction (commits via RELEASE SAVEPOINT)
    scoped_db.transaction(tx => {
      ignore(
        @orm_query.raw_exec(tx, "INSERT INTO items (id) VALUES (:id)", params=[
          ("id", @orm_schema.SqlValue::Int32(2)),
        ]),
      )
    })
    // 3. Simulated failing handler rolls back only its own SAVEPOINT
    let failed = try {
      scoped_db.transaction(tx => {
        ignore(
          @orm_query.raw_exec(tx, "INSERT INTO items (id) VALUES (:id)", params=[
            ("id", @orm_schema.SqlValue::Int32(999)),
          ]),
        )
        fail("handler error")
      })
      false
    } catch {
      _ => true
    }
    assert_true(failed)

    // Both fixture (1) and committed handler write (2) are visible; rolled-back (999) is gone!
    let visible : Array[@orm_schema.SqlRow] = @orm_query.raw_query(
      scoped_db, "SELECT id FROM items",
    )
    assert_eq(visible.length(), 2)
  })

  // After with_rollback_db exits, outer transaction is rolled back -> 0 rows persisted!
  assert_eq(mock.table_rows("items").length(), 0)
}

///|
async test "Closed DbTx::insert_returning raises TxAlreadyClosed before TenantHook" {
  let mock = @orm_driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@orm_dialect.DialectKind::Postgres,
  )
  let db = @orm_query.Db::Db(mock, hooks=[@orm_query.TenantHook::TenantHook()])
  let escaped : Ref[@orm_query.DbTx?] = { val: None, }
  db.transaction(tx => escaped.val = Some(tx))
  guard escaped.val is Some(closed_tx) else { fail("expected closed tx") }
  let got_closed = try {
    let _ : Array[@orm_schema.SqlRow] = closed_tx.insert_returning(
      @orm_ast.InsertAst::InsertAst(
        table="items",
        tenant_col="tenant_id",
        columns=["name"],
        values=[[@orm_schema.SqlValue::Text("x")]],
      ),
    )
    false
  } catch {
    @codec.DataError::TxAlreadyClosed => true
    _ => false
  }
  assert_true(got_closed)
}
