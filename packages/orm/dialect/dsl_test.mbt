///|
test "TASK-12: escape_like_literal and like_contains" {
  assert_eq(@ast.escape_like_literal("plain"), "plain")
  assert_eq(@ast.escape_like_literal("100%_a\\b"), "100\\%\\_a\\\\b")
  assert_eq(@ast.escape_like_pattern("100%_a\\b"), "100\\%\\_a\\\\b")
  assert_eq(@ast.escape_like_literal(""), "")
  assert_eq(@ast.like_contains(None), None)
  assert_eq(@ast.like_contains(Some("")), None)
  assert_eq(@ast.like_contains(Some("   \t\n  ")), None)
  assert_eq(@ast.like_contains(Some("  admin_1%  ")), Some("%admin\\_1\\%%"))
}

///|
test "TASK-12: and_opt and or_opt combinations" {
  let a = @ast.col("a").eq(1)
  let b = @ast.col("b").eq(2)
  assert_eq(@ast.and_opt(None, None), None)
  assert_eq(@ast.and_opt(Some(a), None), Some(a))
  assert_eq(@ast.and_opt(None, Some(b)), Some(b))
  assert_eq(@ast.and_opt(Some(a), Some(b)), Some(a.and_(b)))
  assert_eq(@ast.or_opt(None, None), None)
  assert_eq(@ast.or_opt(Some(a), None), Some(a))
  assert_eq(@ast.or_opt(None, Some(b)), Some(b))
  assert_eq(@ast.or_opt(Some(a), Some(b)), Some(a.or_(b)))
}

///|
test "TASK-12: lightweight Expr DSL renders across Postgres, MySQL, and SQLite" {
  let pat = @ast.like_contains(Some("a_b%")).unwrap()
  let where_expr = @ast.and_all([
    Some(@ast.col("status").eq(1)),
    Some(@ast.col("role", table="u").ne("guest")),
    Some(@ast.col("age").gt(18)),
    Some(@ast.col("score").ge(60)),
    Some(@ast.col("retries").lt(5)),
    Some(@ast.col("priority").le(10)),
    Some(@ast.col("name").like(pat)),
    Some(@ast.col("email").ilike("%@example.com")),
    Some(@ast.col("dept_id").in_([1, 2, 3])),
    Some(@ast.col("tag").not_in(["x"])),
    Some(@ast.col("deleted_at").is_null()),
    Some(@ast.col("verified_at").is_not_null()),
    Some(@ast.col("id", table="u").eq_expr(@ast.col("owner_id", table="u"))),
    None,
  ])
  let ast = @ast.SelectAst::SelectAst(
    from_table="users",
    from_alias="u",
    columns=[
      { expr: @ast.col("id", table="u"), alias_: None, },
      { expr: @ast.val("ok"), alias_: Some("tag"), },
    ],
    where_clause?=where_expr,
    order_by=[@ast.col("created_at", table="u").desc(), @ast.col("id").asc()],
    limit=20,
    offset=0,
  )

  let pg = @dialect.compile_select(@dialect.DialectKind::Postgres, ast)
  assert_true(pg.sql.contains("\"status\" = $2"))
  assert_true(pg.sql.contains("\"u\".\"role\" <> $3"))
  assert_true(pg.sql.contains("\"age\" > $4"))
  assert_true(pg.sql.contains("\"score\" >= $5"))
  assert_true(pg.sql.contains("\"retries\" < $6"))
  assert_true(pg.sql.contains("\"priority\" <= $7"))
  assert_true(pg.sql.contains("\"name\" LIKE $8 ESCAPE '\\'"))
  assert_true(pg.sql.contains("\"email\" ILIKE $9 ESCAPE '\\'"))
  assert_true(pg.sql.contains("\"dept_id\" IN ($10, $11, $12)"))
  assert_true(pg.sql.contains("\"tag\" NOT IN ($13)"))
  assert_true(pg.sql.contains("\"deleted_at\" IS NULL"))
  assert_true(pg.sql.contains("\"verified_at\" IS NOT NULL"))
  assert_true(pg.sql.contains("\"u\".\"id\" = \"u\".\"owner_id\""))
  assert_true(pg.sql.contains("ORDER BY \"u\".\"created_at\" DESC, \"id\" ASC"))
  assert_eq(pg.params[7], @schema.SqlValue::Text("%a\\_b\\%%"))

  let mysql = @dialect.compile_select(@dialect.DialectKind::MySql, ast)
  assert_true(mysql.sql.contains("`status` = ?"))
  assert_true(mysql.sql.contains("`u`.`role` <> ?"))
  assert_true(mysql.sql.contains("`name` LIKE ? ESCAPE '\\\\'"))
  assert_true(mysql.sql.contains("LOWER(`email`) LIKE LOWER(?) ESCAPE '\\\\'"))
  assert_true(mysql.sql.contains("ORDER BY `u`.`created_at` DESC, `id` ASC"))

  let sqlite = @dialect.compile_select(@dialect.DialectKind::Sqlite, ast)
  assert_true(sqlite.sql.contains("\"status\" = ?"))
  assert_true(sqlite.sql.contains("\"name\" LIKE ? ESCAPE '\\'"))
  assert_true(sqlite.sql.contains("LOWER(\"email\") LIKE LOWER(?) ESCAPE '\\'"))
  assert_true(
    sqlite.sql.contains("ORDER BY \"u\".\"created_at\" DESC, \"id\" ASC"),
  )

  // Empty IN list compiles safely to false/true without syntax error
  let empty_in = @dialect.compile_select(
    @dialect.DialectKind::Postgres,
    @ast.SelectAst::SelectAst(
      from_table="users",
      where_clause=@ast.col("id").in_(([] : Array[Int32])),
    ),
  )
  assert_true(empty_in.sql.contains("1 = 0"))
}
