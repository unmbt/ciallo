///|
enum UserTag {}

///|
enum PostTag {}

///|
test "dialect compiles parameterized Postgres and Sqlite SELECT/INSERT/UPDATE/DELETE" {
  let u_id : @ast.Col[UserTag, Int64] = @ast.Col::Col(table="users", name="id")
  let u_email : @ast.Col[UserTag, String] = @ast.Col::Col(
    table="users",
    name="email",
  )
  let u_bio : @ast.Col[UserTag, String?] = @ast.Col::Col(
    table="users",
    name="bio",
    nullable=true,
  )
  let p_uid : @ast.Col[PostTag, Int64] = @ast.Col::Col(
    table="posts",
    name="user_id",
  )
  let cond = @ast.and_all([
    Some(u_email.contains("ciallo' OR 1=1--")),
    Some(u_bio.is_not_null()),
    Some(u_id.in_list([1L, 2L])),
  ])
  let sel = @ast.SelectAst::SelectAst(
    from_table="users",
    joins=[
      {
        kind: @ast.JoinKind::Left,
        table: "posts",
        alias_: None,
        on: u_id.eq_col(p_uid),
      },
    ],
    where_clause?=cond,
    order_by=[u_id.desc()],
    limit=10,
    offset=20,
  )
  let pg = @dialect.compile_select(@dialect.DialectKind::Postgres, sel)
  assert_true(pg.sql.contains("$1"))
  assert_true(pg.sql.contains("$2"))
  assert_true(pg.sql.contains("$3"))
  assert_true(pg.sql.contains("LIMIT $4 OFFSET $5"))
  assert_false(pg.sql.contains("OR 1=1"))
  assert_eq(pg.params.length(), 5)

  let sq = @dialect.compile_select(@dialect.DialectKind::Sqlite, sel)
  assert_false(sq.sql.contains("$1"))
  assert_true(sq.sql.contains("LIMIT ? OFFSET ?"))
  assert_eq(sq.params.length(), 5)

  let ins = @ast.InsertAst::InsertAst(
    table="users",
    columns=["email", "name"],
    values=[
      [@schema.SqlValue::Text("a@b.com"), @schema.SqlValue::Text("Alice")],
    ],
    on_conflict=@ast.OnConflict::OnConflict(
      target_columns=["email"],
      action=@ast.ConflictAction::DoUpdate(set_columns=["name"]),
    ),
    returning=["id"],
  )
  let pg_ins = @dialect.compile_insert(@dialect.DialectKind::Postgres, ins)
  assert_true(pg_ins.sql.contains("ON CONFLICT (\"email\") DO UPDATE SET"))
  assert_true(pg_ins.sql.contains("RETURNING \"id\""))
  assert_eq(pg_ins.params.length(), 2)
}

///|
test "dialect compiles CTEs, subqueries, window functions, row locks, partial ON CONFLICT, and quote-safe Raw" {
  let u_id : @ast.Col[UserTag, Int64] = @ast.Col::Col(table="users", name="id")
  let u_dept : @ast.Col[UserTag, String] = @ast.Col::Col(
    table="users",
    name="dept",
  )
  let p_uid : @ast.Col[PostTag, Int64] = @ast.Col::Col(
    table="posts",
    name="user_id",
  )
  let p_score : @ast.Col[PostTag, Int32] = @ast.Col::Col(
    table="posts",
    name="score",
  )

  let active_cte = @ast.CteClause::CteClause(
    name="active_posts",
    query=@ast.SelectAst::SelectAst(
      from_table="posts",
      where_clause=p_score.gt(10),
    ),
  )
  let sub_exists = @ast.SelectAst::SelectAst(
    from_table="posts",
    where_clause=p_uid.eq_col(u_id),
  )
  let win = @ast.window_expr(
    func=@ast.WindowFunc::RowNumber,
    partition_by=[u_dept.to_expr()],
    order_by=[u_id.desc()],
  )
  let raw_jsonb = @ast.Expr::Raw(sql="meta ?? 'key?' AND label = ?", params=[
    @schema.SqlValue::Text("pro"),
  ])
  let sel = @ast.SelectAst::SelectAst(
    ctes=[active_cte],
    columns=[
      { expr: u_id.to_expr(), alias_: None, },
      { expr: win, alias_: Some("rn"), },
    ],
    from_table="users",
    where_clause=@ast.Expr::And([@ast.exists(sub_exists), raw_jsonb]),
    lock_mode=@ast.LockMode::ForUpdateSkipLocked,
  )
  let pg = @dialect.compile_select(@dialect.DialectKind::Postgres, sel)
  assert_true(
    pg.sql.has_prefix(
      "WITH \"active_posts\" AS (SELECT * FROM \"posts\" WHERE (\"posts\".\"score\" > $1))",
    ),
  )
  assert_true(
    pg.sql.contains(
      "ROW_NUMBER() OVER (PARTITION BY \"users\".\"dept\" ORDER BY \"users\".\"id\" DESC) AS \"rn\"",
    ),
  )
  assert_true(
    pg.sql.contains(
      "EXISTS (SELECT * FROM \"posts\" WHERE (\"posts\".\"user_id\" = \"users\".\"id\"))",
    ),
  )
  assert_true(pg.sql.contains("meta ? 'key?' AND label = $2"))
  assert_true(pg.sql.has_suffix("FOR UPDATE SKIP LOCKED"))
  assert_eq(pg.params.length(), 2)

  // SQLite omits row lock clause cleanly
  let sq = @dialect.compile_select(@dialect.DialectKind::Sqlite, sel)
  assert_false(sq.sql.contains("FOR UPDATE"))

  // Partial unique index ON CONFLICT (...) WHERE ...
  let u_del : @ast.Col[UserTag, Int64?] = @ast.Col::Col(
    table="",
    name="deleted_at",
    nullable=true,
  )
  let partial_ins = @ast.InsertAst::InsertAst(
    table="users",
    columns=["email"],
    values=[[@schema.SqlValue::Text("a@b.com")]],
    on_conflict=@ast.OnConflict::OnConflict(
      target_columns=["email"],
      target_where=u_del.is_null(),
      action=@ast.ConflictAction::DoNothing,
    ),
    returning=["*"],
  )
  let pg_partial = @dialect.compile_insert(
    @dialect.DialectKind::Postgres,
    partial_ins,
  )
  assert_true(
    pg_partial.sql.contains(
      "ON CONFLICT (\"email\") WHERE (\"deleted_at\" IS NULL) DO NOTHING RETURNING *",
    ),
  )

  // Expr::Raw handles UTF-16 surrogate pairs inside quotes, double-quoted identifiers, and SQL comments
  let raw_sel = @ast.SelectAst::SelectAst(
    from_table="docs",
    where_clause=@ast.Expr::Raw(
      sql="\"user's?\" = '🚀?' AND /* why? don't */ col = ? -- comment's?\n AND meta ?? ?",
      params=[@schema.SqlValue::Text("ok"), @schema.SqlValue::Text("k")],
    ),
  )
  let raw_pg = @dialect.compile_select(@dialect.DialectKind::Postgres, raw_sel)
  assert_true(raw_pg.sql.contains("\"user's?\" = '🚀?'"))
  assert_true(raw_pg.sql.contains("/* why? don't */ col = $1"))
  assert_true(raw_pg.sql.contains("AND meta ? $2"))
  assert_eq(raw_pg.params.length(), 2)
}

///|
test "TASK-05: MySQL dialect ILike lowering, OFFSET-without-LIMIT, backticks, ON DUPLICATE KEY UPDATE, and FOR UPDATE" {
  let sel = @ast.SelectAst::SelectAst(
    from_table="sys_user",
    where_clause=@ast.Expr::Binary(
      left=@ast.Expr::Column(table="sys_user", name="email"),
      op=@ast.BinaryOp::ILike,
      right=@ast.Expr::Param(@schema.SqlValue::Text("%@example.com")),
    ),
    offset=20,
    lock_mode=@ast.LockMode::ForUpdate,
  )
  let c_sel = @dialect.compile_select(@dialect.DialectKind::MySql, sel)
  assert_true(
    c_sel.sql.contains("LOWER(`sys_user`.`email`) LIKE LOWER(?) ESCAPE '\\\\'"),
  )
  assert_false(c_sel.sql.contains("ILIKE"))
  assert_true(c_sel.sql.contains("LIMIT 18446744073709551615 OFFSET ?"))
  assert_true(c_sel.sql.has_suffix("FOR UPDATE"))

  let ins = @ast.InsertAst::InsertAst(
    table="sys_dict",
    columns=["code", "label"],
    values=[
      [@schema.SqlValue::Text("A"), @schema.SqlValue::Text("Alpha")],
      [@schema.SqlValue::Text("B"), @schema.SqlValue::Text("Beta")],
    ],
    on_conflict=@ast.OnConflict::OnConflict(
      target_columns=["code"],
      action=@ast.ConflictAction::DoUpdate(set_columns=["label"]),
    ),
  )
  let c_ins = @dialect.compile_insert(@dialect.DialectKind::MySql, ins)
  assert_true(
    c_ins.sql.has_prefix(
      "INSERT INTO `sys_dict` (`code`, `label`) VALUES (?, ?), (?, ?)",
    ),
  )
  assert_true(
    c_ins.sql.contains("ON DUPLICATE KEY UPDATE `label` = VALUES(`label`)"),
  )

  // Tenant-scoped MySQL UPSERT guards every updated column with IF(tcol = VALUES(tcol), ...)
  let tenant_ins = @ast.InsertAst::InsertAst(
    table="orders",
    tenant_col="tenant_id",
    columns=["id", "sku", "amount", "tenant_id"],
    values=[
      [
        @schema.SqlValue::Int64(1L),
        @schema.SqlValue::Text("SKU-2"),
        @schema.SqlValue::Int32(999),
        @schema.SqlValue::Text("tenant_b"),
      ],
    ],
    on_conflict=@ast.OnConflict::OnConflict(
      target_columns=["tenant_id", "sku"],
      action=@ast.ConflictAction::DoUpdate(set_columns=["amount"]),
    ),
  )
  let c_tins = @dialect.compile_insert(@dialect.DialectKind::MySql, tenant_ins)
  assert_true(
    c_tins.sql.contains(
      "ON DUPLICATE KEY UPDATE `amount` = IF(`tenant_id` = VALUES(`tenant_id`), VALUES(`amount`), `amount`)",
    ),
  )

  // MySQL Expr::Raw double-quoted string handles backslash-escaped quote `\"` and `/*!...*/` executable comments
  let raw_sel = @ast.SelectAst::SelectAst(
    from_table="docs",
    where_clause=@ast.Expr::Raw(sql="a = \"x\\\"--\" /*!50000 AND b = ? */", params=[
      @schema.SqlValue::Int32(42),
    ]),
  )
  let c_raw = @dialect.compile_select(@dialect.DialectKind::MySql, raw_sel)
  assert_true(c_raw.sql.contains("AND b = ?"))
  assert_eq(c_raw.params, [@schema.SqlValue::Int32(42)])

  // PostgreSQL Expr::Raw handles $$...$$ dollar-quoting, E'...' escape strings, and nested /* /* ... */ */ comments
  let pg_raw_sel = @ast.SelectAst::SelectAst(
    from_table="docs",
    where_clause=@ast.Expr::Raw(
      sql="body = $$what? it's$$ AND note = E'don\\'t?' /* /* ? */ ? */ AND id = ?",
      params=[@schema.SqlValue::Int32(99)],
    ),
  )
  let c_pg_raw = @dialect.compile_select(
    @dialect.DialectKind::Postgres,
    pg_raw_sel,
  )
  assert_true(c_pg_raw.sql.contains("$$what? it's$$"))
  assert_true(c_pg_raw.sql.contains("E'don\\'t?'"))
  assert_true(c_pg_raw.sql.has_suffix("AND id = $1"))
  assert_eq(c_pg_raw.params, [@schema.SqlValue::Int32(99)])
}
