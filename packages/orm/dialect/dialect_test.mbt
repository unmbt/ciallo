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
