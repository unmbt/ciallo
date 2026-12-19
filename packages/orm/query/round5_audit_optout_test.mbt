///|
test "R5 TASK-11: AuditHook supports exclude_tables and skip_audit while preserving optimistic locking" {
  let hook = @query.AuditHook::AuditHook(
    created_at_col="created_at",
    updated_at_col="updated_at",
    created_by_col="created_by",
    updated_by_col="updated_by",
    exclude_tables=["sys_user_role", "sys_role_menu"],
  )
  let ctx = @query.QueryContext::QueryContext(actor_id="admin", now_ms=1000L)

  // 1. Non-excluded table gets audit columns injected on insert
  let normal_ins = @ast.InsertAst::InsertAst(table="sys_user", columns=["id"], values=[
    [@schema.SqlValue::Int64(1L)],
  ])
  let normal_res = @query.QueryHook::on_before_insert(hook, normal_ins, ctx)
  assert_true(normal_res.columns.contains("created_at"))
  assert_true(normal_res.columns.contains("created_by"))

  // 2. Excluded join table (case-insensitive) skips audit columns
  let join_ins = @ast.InsertAst::InsertAst(
    table="SYS_USER_ROLE",
    columns=["user_id", "role_id"],
    values=[[@schema.SqlValue::Int64(1L), @schema.SqlValue::Int64(2L)]],
  )
  let join_res = @query.QueryHook::on_before_insert(hook, join_ins, ctx)
  assert_eq(join_res.columns, ["user_id", "role_id"])

  // 3. Operation-level skip_audit skips updated_at/updated_by but preserves optimistic lock version check
  let skip_ctx = @query.QueryContext::QueryContext(
    actor_id="admin",
    now_ms=2000L,
    skip_audit=true,
  )
  let upd = @ast.UpdateAst::UpdateAst(
    table="sys_user",
    assignments=[
      ("last_login_at", @ast.Expr::Param(@schema.SqlValue::Int64(2000L))),
    ],
    version_col="version",
    expected_version=3L,
  )
  let upd_res = @query.QueryHook::on_before_update(hook, upd, skip_ctx)
  assert_false(upd_res.assignments.iter().any(p => p.0 == "updated_at"))
  assert_false(upd_res.assignments.iter().any(p => p.0 == "updated_by"))
  assert_true(upd_res.assignments.iter().any(p => p.0 == "version"))
  assert_true(upd_res.where_clause is Some(_))
}
