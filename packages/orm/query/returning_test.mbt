///|
#derive(Debug, Eq)
struct ItemRow {
  id : Int64
  name : String
}

///|
impl @schema.FromRow for ItemRow with fn from_row(row) -> ItemRow raise @codec.DataError {
  { id: row.decode_by_name("id"), name: row.decode_by_name("name"), }
}

///|
async test "Db and DbTx insert_returning, update_returning, delete_returning decode rows and enforce hooks" {
  let seen_sql : Array[String] = []
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  mock.set_query_handler((sql, _params, _tables) => {
    seen_sql.push(sql)
    if sql.contains("\"version\" = $") {
      []
    } else {
      [
        @schema.SqlRow::SqlRow(columns=["id", "name"], values=[
          @schema.SqlValue::Int64(7L),
          @schema.SqlValue::Text("alpha"),
        ]),
      ]
    }
  })

  let db = @query.Db::Db(mock, hooks=[
    @query.SoftDeleteHook::SoftDeleteHook(),
    @query.AuditHook::AuditHook(),
  ])
  let inserted : Array[ItemRow] = db.insert_returning(
    @ast.InsertAst::InsertAst(
      table="items",
      columns=["name"],
      values=[[@schema.SqlValue::Text("alpha")]],
      returning=["id", "name"],
    ),
  )
  assert_eq(inserted, [{ id: 7L, name: "alpha", }])
  assert_true(seen_sql[0].contains("INSERT INTO \"items\""))
  assert_true(seen_sql[0].contains("RETURNING \"id\", \"name\""))

  let updated : Array[ItemRow] = db.update_returning(
    @ast.UpdateAst::UpdateAst(
      table="items",
      assignments=[("name", @ast.Expr::Param(@schema.SqlValue::Text("beta")))],
      returning=["id", "name"],
    ),
  )
  assert_eq(updated.length(), 1)
  assert_true(seen_sql[1].contains("UPDATE \"items\""))
  assert_true(seen_sql[1].contains("RETURNING \"id\", \"name\""))

  // OptimisticLockConflict on Db::update_returning and DbTx::update_returning
  let conflict_db = try {
    let _ : Array[ItemRow] = db.update_returning(
      @ast.UpdateAst::UpdateAst(
        table="items",
        version_col="version",
        expected_version=3L,
        assignments=[
          ("name", @ast.Expr::Param(@schema.SqlValue::Text("stale"))),
        ],
        returning=["id", "name"],
      ),
    )
    false
  } catch {
    @codec.DataError::OptimisticLockConflict(
      entity="items",
      expected_version=3L,
    ) => true
    _ => false
  }
  assert_true(conflict_db)

  // Soft-delete rewrite preserves RETURNING clause
  let deleted : Array[ItemRow] = db.delete_returning(
    @ast.DeleteAst::DeleteAst(table="items", soft_delete_col="deleted_at", returning=[
      "id", "name",
    ]),
  )
  assert_eq(deleted.length(), 1)
  assert_true(seen_sql[3].contains("UPDATE \"items\" SET \"deleted_at\""))
  assert_true(seen_sql[3].contains("RETURNING \"id\", \"name\""))

  // DbTx::insert_returning + OptimisticLockConflict inside transaction
  let tx_rows : Array[ItemRow] = db.transaction(tx => {
    let conflict_tx = try {
      let _ : Array[ItemRow] = tx.update_returning(
        @ast.UpdateAst::UpdateAst(
          table="items",
          version_col="version",
          expected_version=5L,
          assignments=[
            ("name", @ast.Expr::Param(@schema.SqlValue::Text("stale"))),
          ],
          returning=["id", "name"],
        ),
      )
      false
    } catch {
      @codec.DataError::OptimisticLockConflict(
        entity="items",
        expected_version=5L,
      ) => true
      _ => false
    }
    assert_true(conflict_tx)
    tx.insert_returning(
      @ast.InsertAst::InsertAst(table="items", columns=["name"], values=[
        [@schema.SqlValue::Text("tx-item")],
      ]),
    )
  })
  assert_eq(tx_rows.length(), 1)
  assert_true(seen_sql[seen_sql.length() - 1].contains("RETURNING *"))
}

///|
async test "TenantHook and SoftDeleteHook recurse into CTEs and subqueries, and find_page strips FOR UPDATE" {
  let captured : Array[String] = []
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  mock.set_query_handler((sql, _params, _tables) => {
    captured.push(sql)
    if sql.contains("COUNT(*)") {
      [
        @schema.SqlRow::SqlRow(columns=["count"], values=[
          @schema.SqlValue::Int64(0L),
        ]),
      ]
    } else {
      []
    }
  })
  let db = @query.Db::Db(mock, hooks=[
    @query.TenantHook::TenantHook(),
    @query.SoftDeleteHook::SoftDeleteHook(),
  ])
  let cte_q = @ast.SelectAst::SelectAst(
    from_table="secret_docs",
    tenant_col="tenant_id",
    soft_delete_col="deleted_at",
  )
  let sub_q = @ast.SelectAst::SelectAst(
    from_table="audit_logs",
    tenant_col="tenant_id",
    soft_delete_col="deleted_at",
  )
  let outer_q = @ast.SelectAst::SelectAst(
    ctes=[@ast.CteClause::CteClause(name="recent_docs", query=cte_q)],
    from_table="recent_docs",
    where_clause=@ast.exists(sub_q),
    lock_mode=@ast.LockMode::ForUpdate,
  )

  // Missing tenant_id must fail-closed even when tenant_col is only inside CTE/subquery!
  let fail_closed = try {
    let _ : Array[ItemRow] = db.find_all(outer_q)
    false
  } catch {
    @codec.DataError::AuthFailed(_) => true
    _ => false
  }
  assert_true(fail_closed)

  // With tenant_id, both CTE and EXISTS subquery receive tenant_id and deleted_at IS NULL,
  // and find_page strips FOR UPDATE from the COUNT(*) query.
  let tctx = @query.QueryContext::QueryContext(tenant_id="acme")
  let page_res = db.find_page(outer_q, page=1, page_size=10, ctx=tctx)
  let _ : Array[ItemRow] = page_res.items
  assert_true(captured.length() >= 2)
  let count_sql = captured[0]
  let page_sql = captured[1]
  assert_true(count_sql.contains("COUNT(*)"))
  assert_false(count_sql.contains("FOR UPDATE"))
  assert_true(count_sql.contains("\"secret_docs\".\"tenant_id\" = $"))
  assert_true(count_sql.contains("\"secret_docs\".\"deleted_at\" IS NULL"))
  assert_true(count_sql.contains("\"audit_logs\".\"tenant_id\" = $"))
  assert_true(count_sql.contains("\"audit_logs\".\"deleted_at\" IS NULL"))
  assert_true(page_sql.contains("FOR UPDATE"))
}
