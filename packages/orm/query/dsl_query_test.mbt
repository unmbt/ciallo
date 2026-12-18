///|
test "TASK-12: QueryContext now_ms and now_micros precedence" {
  let c_none = @query.QueryContext::QueryContext()
  assert_eq(c_none.now_micros, None)

  let c_ms = @query.QueryContext::QueryContext(now_ms=1_700_000_123L)
  assert_eq(c_ms.now_micros, Some(1_700_000_123_000L))

  let c_us = @query.QueryContext::QueryContext(now_micros=1_700_000_123_456L)
  assert_eq(c_us.now_micros, Some(1_700_000_123_456L))

  // When both are passed, now_micros wins (higher precision)
  let c_both = @query.QueryContext::QueryContext(
    now_micros=1_700_000_999_777L,
    now_ms=1_700_000_123L,
  )
  assert_eq(c_both.now_micros, Some(1_700_000_999_777L))
}

///|
async test "TASK-12: dynamic paginated query with DSL, SoftDeleteHook, AuditHook, and now_ms" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::MySql,
  )
  let db = @query.Db::Db(
    mock,
    hooks=[
      @query.SoftDeleteHook::SoftDeleteHook() as &@query.QueryHook,
      @query.AuditHook::AuditHook(
        created_at_col="created_at",
        updated_at_col="updated_at",
        timestamp_unit=@query.TimestampUnit::Millis,
      )
      as &@query.QueryHook,
    ],
    default_ctx=@query.QueryContext::QueryContext(now_ms=1_700_000_500L),
  )

  // 1. Insert verifies AuditHook picks up now_ms with TimestampUnit::Millis
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  let _ = db.insert(
    @ast.InsertAst::InsertAst(table="sys_user", columns=["username"], values=[
      [@schema.SqlValue::Text("alice")],
    ]),
  )
  let ins_q = mock.recorded_queries()[0]
  assert_true(ins_q.params.contains(@schema.SqlValue::Int64(1_700_000_500L)))

  // 2. SoftDeleteHook picks up now_ms * 1000L when overridden per-call
  mock.clear_recorded()
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  let _ = db.delete(
    @ast.DeleteAst::DeleteAst(
      table="sys_user",
      soft_delete_col="deleted_at",
      where_clause=@ast.col("id").eq(42L),
    ),
    ctx=@query.QueryContext::QueryContext(now_ms=1_700_000_900L),
  )
  let del_q = mock.recorded_queries()[0]
  assert_true(del_q.sql.contains("UPDATE"))
  assert_true(
    del_q.params.contains(@schema.SqlValue::Int64(1_700_000_900_000L)),
  )

  // 3. Dynamic paginated query using lightweight DSL
  mock.clear_recorded()
  let keyword : String? = Some("  al_ce% ")
  let status_filter : Int32? = Some(1)
  let min_age : Int32? = None
  let where_clause = @ast.and_opt(
    status_filter.map(s => @ast.col("status").eq(s)),
    @ast.and_all([
      @ast.like_contains(keyword).map(p => @ast.col("username").ilike(p)),
      min_age.map(a => @ast.col("age").ge(a)),
    ]),
  )
  let list_ast = @ast.SelectAst::SelectAst(
    from_table="sys_user",
    soft_delete_col="deleted_at",
    columns=[
      { expr: @ast.col("id"), alias_: None, },
      { expr: @ast.col("username"), alias_: None, },
    ],
    where_clause?,
    order_by=[@ast.col("id").desc()],
  )
  // find_page executes count query then data query
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["count"], values=[
      @schema.SqlValue::Int64(1L),
    ]),
  ])
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["id", "username"], values=[
      @schema.SqlValue::Int64(1L),
      @schema.SqlValue::Text("al_ce%"),
    ]),
  ])
  let page : @ciallo_schema.Page[@schema.SqlRow] = db.find_page(
    list_ast,
    page=1,
    page_size=10,
  )
  assert_eq(page.total, 1L)
  assert_eq(page.items.length(), 1)
  let qs = mock.recorded_queries()
  assert_eq(qs.length(), 2)
  assert_true(qs[1].sql.contains("`deleted_at` IS NULL"))
  assert_true(qs[1].sql.contains("`status` = ?"))
  assert_true(
    qs[1].sql.contains("LOWER(`username`) LIKE LOWER(?) ESCAPE '\\\\'"),
  )
  assert_true(qs[1].params.contains(@schema.SqlValue::Text("%al\\_ce\\%%")))
}
