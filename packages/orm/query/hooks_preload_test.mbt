///|
#derive(Debug, Eq)
struct Author {
  id : Int64
  name : String
}

///|
impl @schema.FromRow for Author with fn from_row(row) -> Author raise @codec.DataError {
  { id: row.decode_by_name("id"), name: row.decode_by_name("name"), }
}

///|
#derive(Debug, Eq)
struct Post {
  id : Int64
  author_id : Int64
  title : String
}

///|
impl @schema.FromRow for Post with fn from_row(row) -> Post raise @codec.DataError {
  {
    id: row.decode_by_name("id"),
    author_id: row.decode_by_name("author_id"),
    title: row.decode_by_name("title"),
  }
}

///|
async test "SoftDeleteHook, TenantHook, and AuditHook optimistic lock conflict" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let db = @query.Db::Db(mock, hooks=[
    @query.TenantHook::TenantHook() as &@query.QueryHook,
    @query.SoftDeleteHook::SoftDeleteHook() as &@query.QueryHook,
    @query.AuditHook::AuditHook(updated_at_col="updated_at")
    as &@query.QueryHook,
  ])

  // Missing tenant_id fails closed
  let sel = @ast.SelectAst::SelectAst(
    from_table="docs",
    soft_delete_col="deleted_at",
    tenant_col="tenant_id",
  )
  let failed_no_tenant = try {
    ignore((db.find_all(sel) : Array[@schema.SqlRow]))
    false
  } catch {
    @codec.DataError::AuthFailed(_) => true
    _ => false
  }
  assert_true(failed_no_tenant)

  // With tenant_id -> SELECT gets both tenant_id = $1 AND deleted_at IS NULL
  let ctx = @query.QueryContext::QueryContext(
    tenant_id="t-1",
    now_micros=999000L,
  )
  mock.push_query_result([])
  ignore((db.find_all(sel, ctx~) : Array[@schema.SqlRow]))
  let sel_sql = mock.recorded_queries()[0].sql
  assert_true(sel_sql.contains("\"tenant_id\" = $1"))
  assert_true(sel_sql.contains("\"deleted_at\" IS NULL"))

  // DELETE rewrites to soft-delete UPDATE with tenant_id filter
  let del = @ast.DeleteAst::DeleteAst(
    table="docs",
    soft_delete_col="deleted_at",
    tenant_col="tenant_id",
    where_clause=@ast.Expr::Binary(
      left=@ast.Expr::Column(table="docs", name="id"),
      op=@ast.BinaryOp::Eq,
      right=@ast.Expr::Param(@schema.SqlValue::Int64(5L)),
    ),
  )
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  ignore(db.delete(del, ctx~))
  let del_sql = mock.recorded_queries()[1].sql
  assert_true(
    del_sql.has_prefix(
      "UPDATE \"docs\" SET \"deleted_at\" = $1, \"updated_at\" = $2",
    ),
  )
  assert_true(del_sql.contains("\"deleted_at\" IS NULL"))
  assert_true(del_sql.contains("\"tenant_id\" = $4"))

  // Optimistic lock conflict when rows_affected == 0
  let upd = @ast.UpdateAst::UpdateAst(
    table="docs",
    tenant_col="tenant_id",
    version_col="version",
    expected_version=3L,
    assignments=[("title", @ast.Expr::Param(@schema.SqlValue::Text("v4")))],
  )
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=0L))
  let caught_conflict = try {
    ignore(db.update(upd, ctx~))
    false
  } catch {
    @codec.DataError::OptimisticLockConflict(entity="docs", expected_version=3L) =>
      true
    _ => false
  }
  assert_true(caught_conflict)
}

///|
async test "preload_has_many executes strictly 2 SQL queries total (zero N+1)" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let db = @query.Db::Db(mock)
  // Query 1: fetch 3 authors
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["id", "name"], values=[
      @schema.SqlValue::Int64(1L),
      @schema.SqlValue::Text("A"),
    ]),
    @schema.SqlRow::SqlRow(columns=["id", "name"], values=[
      @schema.SqlValue::Int64(2L),
      @schema.SqlValue::Text("B"),
    ]),
    @schema.SqlRow::SqlRow(columns=["id", "name"], values=[
      @schema.SqlValue::Int64(3L),
      @schema.SqlValue::Text("C"),
    ]),
  ])
  // Query 2: single batch WHERE author_id IN ($1, $2, $3)
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["id", "author_id", "title"], values=[
      @schema.SqlValue::Int64(10L),
      @schema.SqlValue::Int64(1L),
      @schema.SqlValue::Text("P1"),
    ]),
    @schema.SqlRow::SqlRow(columns=["id", "author_id", "title"], values=[
      @schema.SqlValue::Int64(11L),
      @schema.SqlValue::Int64(1L),
      @schema.SqlValue::Text("P2"),
    ]),
    @schema.SqlRow::SqlRow(columns=["id", "author_id", "title"], values=[
      @schema.SqlValue::Int64(12L),
      @schema.SqlValue::Int64(3L),
      @schema.SqlValue::Text("P3"),
    ]),
  ])

  let authors : Array[Author] = db.find_all(
    @ast.SelectAst::SelectAst(from_table="authors"),
  )
  let loaded : Array[(Author, Array[Post])] = @query.preload_has_many(
    db,
    authors,
    parent_key=a => a.id,
    child_table="posts",
    fk_col="author_id",
    child_fk=p => p.author_id,
  )
  // Strict anti-N+1 assertion: exactly 2 queries total regardless of parent count!
  assert_eq(mock.recorded_queries().length(), 2)
  assert_true(mock.recorded_queries()[1].sql.contains("IN ($1, $2, $3)"))
  assert_eq(loaded[0].1.length(), 2)
  assert_eq(loaded[1].1.length(), 0)
  assert_eq(loaded[2].1.length(), 1)
}

///|
enum TenantDocTag {}

///|
enum TenantTagTag {}

///|
async test "QueryHook closes JOIN, preload, DbTx, find_page subquery, and LIKE escaping gaps" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let db = @query.Db::Db(
    mock,
    hooks=[
      @query.TenantHook::TenantHook() as &@query.QueryHook,
      @query.SoftDeleteHook::SoftDeleteHook() as &@query.QueryHook,
    ],
    default_ctx=@query.QueryContext::QueryContext(tenant_id="acme"),
  )

  // 1. SelectBuilder2 JOIN runs TenantHook & SoftDeleteHook on BOTH tables
  let docs_tbl : @ast.TableRef[TenantDocTag] = @ast.TableRef::TableRef(
    name="docs",
    soft_delete_col="deleted_at",
    tenant_col="tenant_id",
  )
  let tags_tbl : @ast.TableRef[TenantTagTag] = @ast.TableRef::TableRef(
    name="tags",
    soft_delete_col="deleted_at",
    tenant_col="tenant_id",
  )
  let d_id : @ast.Col[TenantDocTag, Int64] = @ast.Col::Col(
    table="docs",
    name="id",
  )
  let d_title : @ast.Col[TenantDocTag, String] = @ast.Col::Col(
    table="docs",
    name="title",
  )
  let t_doc_id : @ast.Col[TenantTagTag, Int64] = @ast.Col::Col(
    table="tags",
    name="doc_id",
  )
  let t_name : @ast.Col[TenantTagTag, String] = @ast.Col::Col(
    table="tags",
    name="name",
  )
  mock.push_query_result([])
  let _joined : Array[(Int64, String)] = @query.select2(
      @ast.col_proj(d_id),
      @ast.col_proj(t_name),
    )
    .from(docs_tbl)
    .join(kind=@ast.JoinKind::Left, tags_tbl, on=d_id.eq_col(t_doc_id))
    .where_(d_title.contains("100%_raw\\x"))
    .all(db)
  let join_q = mock.recorded_queries()[0]
  assert_true(join_q.sql.contains("\"docs\".\"tenant_id\" = "))
  assert_true(join_q.sql.contains("\"docs\".\"deleted_at\" IS NULL"))
  assert_true(join_q.sql.contains("\"tags\".\"tenant_id\" = "))
  assert_true(join_q.sql.contains("\"tags\".\"deleted_at\" IS NULL"))
  assert_true(join_q.sql.contains("ESCAPE '\\'"))
  assert_eq(join_q.params[0], @schema.SqlValue::Text("acme"))
  assert_eq(join_q.params[1], @schema.SqlValue::Text("%100\\%\\_raw\\\\x%"))
  assert_eq(join_q.params[2], @schema.SqlValue::Text("acme"))

  // 2. preload_has_many enforces TenantHook & SoftDeleteHook when cols declared
  mock.clear_recorded()
  mock.push_query_result([])
  let _preloaded : Array[(Author, Array[Post])] = @query.preload_has_many(
    db,
    [{ id: 1L, name: "A", }],
    parent_key=a => a.id,
    child_table="posts",
    fk_col="author_id",
    child_fk=p => p.author_id,
    soft_delete_col="deleted_at",
    tenant_col="tenant_id",
  )
  let pl_sql = mock.recorded_queries()[0].sql
  assert_true(pl_sql.contains("\"posts\".\"tenant_id\" = "))
  assert_true(pl_sql.contains("\"posts\".\"deleted_at\" IS NULL"))

  // 3. DbTx supports symmetric insert/update/delete/find_one/find_page
  mock.clear_recorded()
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["count"], values=[
      @schema.SqlValue::Int64(5L),
    ]),
  ])
  mock.push_query_result([])
  db.transaction(tx => {
    ignore(
      tx.insert(
        @ast.InsertAst::InsertAst(
          table="docs",
          tenant_col="tenant_id",
          columns=["title"],
          values=[[@schema.SqlValue::Text("hello")]],
        ),
      ),
    )
    let page : @ciallo_schema.Page[@schema.SqlRow] = tx.find_page(
      @ast.SelectAst::SelectAst(
        from_table="docs",
        distinct=true,
        tenant_col="tenant_id",
      ),
      page=1,
      page_size=10,
    )
    assert_eq(page.total, 5L)
  })
  let tx_qs = mock.recorded_queries()
  assert_true(tx_qs[0].sql.contains("\"tenant_id\""))
  assert_true(tx_qs[1].sql.has_prefix("SELECT COUNT(*) FROM (SELECT DISTINCT"))
  assert_true(tx_qs[1].sql.contains("AS _ciallo_cnt"))

  // Reversed hook order [SoftDeleteHook, TenantHook] MUST STILL enforce tenant_id on soft-delete UPDATE
  let rev_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let rev_db = @query.Db::Db(
    rev_mock,
    hooks=[
      @query.SoftDeleteHook::SoftDeleteHook() as &@query.QueryHook,
      @query.TenantHook::TenantHook() as &@query.QueryHook,
    ],
    default_ctx=@query.QueryContext::QueryContext(tenant_id="tenant-a"),
  )
  rev_mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  ignore(
    rev_db.delete(
      @ast.DeleteAst::DeleteAst(
        table="docs",
        soft_delete_col="deleted_at",
        tenant_col="tenant_id",
        where_clause=@ast.Expr::Binary(
          left=@ast.Expr::Column(table="docs", name="id"),
          op=@ast.BinaryOp::Eq,
          right=@ast.Expr::Param(@schema.SqlValue::Int64(1L)),
        ),
      ),
    ),
  )
  let rev_del_sql = rev_mock.recorded_queries()[0].sql
  assert_true(rev_del_sql.has_prefix("UPDATE \"docs\" SET \"deleted_at\" = $1"))
  assert_true(rev_del_sql.contains("\"tenant_id\" = $3"))

  // TenantHook::on_before_insert MUST reject spoofed cross-tenant INSERT values
  let mut spoof_blocked = false
  ignore(
    rev_db.insert(
      @ast.InsertAst::InsertAst(
        table="docs",
        tenant_col="tenant_id",
        columns=["title", "tenant_id"],
        values=[
          [@schema.SqlValue::Text("stolen"), @schema.SqlValue::Text("tenant-b")],
        ],
      ),
    ),
  ) catch {
    @codec.DataError::AuthFailed(_) => spoof_blocked = true
    _ => ()
  }
  assert_true(spoof_blocked)

  // TenantHook::on_before_update MUST reject cross-tenant row reassignment via SET tenant_col = 'other' (case-insensitive)
  let mut reassign_blocked = false
  ignore(
    rev_db.update(
      @ast.UpdateAst::UpdateAst(
        table="docs",
        tenant_col="tenant_id",
        assignments=[
          ("TENANT_ID", @ast.Expr::Param(@schema.SqlValue::Text("tenant-b"))),
        ],
        where_clause=@ast.Expr::Binary(
          left=@ast.Expr::Column(table="docs", name="id"),
          op=@ast.BinaryOp::Eq,
          right=@ast.Expr::Param(@schema.SqlValue::Int64(1L)),
        ),
      ),
    ),
  ) catch {
    @codec.DataError::AuthFailed(_) => reassign_blocked = true
    _ => ()
  }
  assert_true(reassign_blocked)

  // TenantHook::on_before_insert MUST reject cross-tenant UPSERT (`DoUpdate` without tenant_col in target_columns)
  let mut upsert_blocked = false
  ignore(
    rev_db.insert(
      @ast.InsertAst::InsertAst(
        table="docs",
        tenant_col="tenant_id",
        columns=["id", "title"],
        values=[[@schema.SqlValue::Int64(1L), @schema.SqlValue::Text("hijack")]],
        on_conflict=@ast.OnConflict::OnConflict(
          target_columns=["id"],
          action=@ast.ConflictAction::DoUpdate(set_columns=["title"]),
        ),
      ),
    ),
  ) catch {
    @codec.DataError::AuthFailed(_) => upsert_blocked = true
    _ => ()
  }
  assert_true(upsert_blocked)
}

///|
async test "TASK-06: AuditHook actor_id/Millis, BlockAttackHook full-table guard, and SoftDeleteHook ZeroOrId" {
  // 1. AuditHook with created_by/updated_by + TimestampUnit::Millis
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::MySql,
  )
  let db = @query.Db::Db(
    mock,
    hooks=[
      @query.AuditHook::AuditHook(
        created_at_col="created_at",
        updated_at_col="updated_at",
        created_by_col="created_by",
        updated_by_col="updated_by",
        timestamp_unit=@query.TimestampUnit::Millis,
      )
      as &@query.QueryHook,
      @query.BlockAttackHook::BlockAttackHook() as &@query.QueryHook,
      @query.SoftDeleteHook::SoftDeleteHook(
        strategy=@query.SoftDeleteStrategy::ZeroOrId(id_col="id"),
      )
      as &@query.QueryHook,
    ],
    default_ctx=@query.QueryContext::QueryContext(
      actor_id="admin-1",
      now_micros=1_700_000_123_456L,
    ),
  )

  // INSERT injects millis timestamps + created_by + updated_by
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  ignore(
    db.insert(
      @ast.InsertAst::InsertAst(table="sys_user", columns=["username"], values=[
        [@schema.SqlValue::Text("alice")],
      ]),
    ),
  )
  let ins_q = mock.recorded_queries()[0]
  assert_true(
    ins_q.sql.contains("`created_at`, `updated_at`, `created_by`, `updated_by`"),
  )
  assert_eq(ins_q.params[1], @schema.SqlValue::Int64(1_700_000_123L))
  assert_eq(ins_q.params[3], @schema.SqlValue::Text("admin-1"))
  assert_eq(ins_q.params[4], @schema.SqlValue::Text("admin-1"))

  // Anonymous INSERT (actor_id = None) does NOT forge created_by/updated_by
  mock.clear_recorded()
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  let anon_db = db.with_context(
    @query.QueryContext::QueryContext(now_micros=1_700_000_999_000L),
  )
  ignore(
    anon_db.insert(
      @ast.InsertAst::InsertAst(table="sys_user", columns=["username"], values=[
        [@schema.SqlValue::Text("guest")],
      ]),
    ),
  )
  let anon_q = mock.recorded_queries()[0]
  assert_false(anon_q.sql.contains("created_by"))
  assert_false(anon_q.sql.contains("updated_by"))

  // UPDATE injects updated_at + updated_by without touching created_by
  mock.clear_recorded()
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  ignore(
    db.update(
      @ast.UpdateAst::UpdateAst(
        table="sys_user",
        assignments=[
          ("nickname", @ast.Expr::Param(@schema.SqlValue::Text("Ali"))),
        ],
        where_clause=@ast.Expr::Binary(
          left=@ast.Expr::Column(table="sys_user", name="id"),
          op=@ast.BinaryOp::Eq,
          right=@ast.Expr::Param(@schema.SqlValue::Int64(10L)),
        ),
      ),
    ),
  )
  let upd_q = mock.recorded_queries()[0]
  assert_true(upd_q.sql.contains("`updated_at` = ?"))
  assert_true(upd_q.sql.contains("`updated_by` = ?"))
  assert_false(upd_q.sql.contains("created_by"))

  // 2. BlockAttackHook rejects UPDATE/DELETE with no WHERE or tautological WHERE
  let mut blocked_no_where_upd = false
  ignore(
    db.update(
      @ast.UpdateAst::UpdateAst(table="sys_user", assignments=[
        ("status", @ast.Expr::Param(@schema.SqlValue::Int32(0))),
      ]),
    ),
  ) catch {
    @codec.DataError::QueryRejected(_) => blocked_no_where_upd = true
    _ => ()
  }
  assert_true(blocked_no_where_upd)

  let mut blocked_tautology_del = false
  ignore(
    db.delete(
      @ast.DeleteAst::DeleteAst(
        table="sys_user",
        where_clause=@ast.Expr::Raw(sql="(1 = 1)", params=[]),
      ),
    ),
  ) catch {
    @codec.DataError::QueryRejected(_) => blocked_tautology_del = true
    _ => ()
  }
  assert_true(blocked_tautology_del)

  // Parameterized Expr::Raw tautology (`id = ? OR 1 = 1`) must also be rejected
  let mut blocked_param_raw = false
  ignore(
    db.delete(
      @ast.DeleteAst::DeleteAst(
        table="sys_user",
        where_clause=@ast.Expr::Raw(
          sql="id = ? OR 1 = 1 # trailing mysql comment",
          params=[@schema.SqlValue::Int64(1L)],
        ),
      ),
    ),
  ) catch {
    @codec.DataError::QueryRejected(_) => blocked_param_raw = true
    _ => ()
  }
  assert_true(blocked_param_raw)

  // Valid non-tautological multi-clause Expr::Raw with string literals MUST NOT be falsely blocked
  mock.clear_recorded()
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  ignore(
    db.update(
      @ast.UpdateAst::UpdateAst(
        table="sys_user",
        assignments=[("status", @ast.Expr::Param(@schema.SqlValue::Int32(2)))],
        where_clause=@ast.Expr::Raw(sql="'active' = status AND 'x' <> 'y'", params=[]),
      ),
    ),
  )
  assert_eq(mock.recorded_queries().length(), 1)

  // Fifth-pass regressions for BlockAttackHook:
  // (a) Param(Bool(true)) and NOT(Param(Bool(false))) must be rejected
  let mut blocked_bool_true = false
  ignore(
    db.delete(
      @ast.DeleteAst::DeleteAst(
        table="sys_user",
        where_clause=@ast.Expr::Param(@schema.SqlValue::Bool(true)),
      ),
    ),
  ) catch {
    @codec.DataError::QueryRejected(_) => blocked_bool_true = true
    _ => ()
  }
  assert_true(blocked_bool_true)

  // (b) Cross-type Int32(1) = Double(1.0) must be rejected as tautology
  let mut blocked_cross_num = false
  ignore(
    db.delete(
      @ast.DeleteAst::DeleteAst(
        table="sys_user",
        where_clause=@ast.Expr::Binary(
          left=@ast.Expr::Param(@schema.SqlValue::Int32(1)),
          op=@ast.BinaryOp::Eq,
          right=@ast.Expr::Param(@schema.SqlValue::Double(1.0)),
        ),
      ),
    ),
  ) catch {
    @codec.DataError::QueryRejected(_) => blocked_cross_num = true
    _ => ()
  }
  assert_true(blocked_cross_num)

  // (c) Quote-aware raw SQL: `(')' = ')')` must be rejected; `'a b' = 'ab'` and `` `a or true` = ? `` must pass
  let mut blocked_paren_quote = false
  ignore(
    db.delete(
      @ast.DeleteAst::DeleteAst(
        table="sys_user",
        where_clause=@ast.Expr::Raw(sql="(')' = ')')", params=[]),
      ),
    ),
  ) catch {
    @codec.DataError::QueryRejected(_) => blocked_paren_quote = true
    _ => ()
  }
  assert_true(blocked_paren_quote)

  // Sixth & seventh-pass regressions: OR adjacent to quotes, MySQL backslash/executable comments,
  // PG nested block comments, parenthesized literals, unparenthesized/nested NOT, and MySQL `<=>`
  for
    bypass_sql in [
      "name = 'x'OR 1=1", "id = 1 OR'a'='a'", "name = 'a\\'' OR 1=1", "`x'y` = 1 OR/*c*/1=1",
      "01 = 1", "-0 = 0", "1 < 2", "/*!1=1*/", "id = 1 /*!50000 OR 1=1 */", "/* /* */ x */ 1 = 1",
      "(1) = (1)", "NOT ((1 = 0))", "NOT 1 = 0", "1 <=> 1", "'\\n' = '\n'",
    ] {
    let mut blocked = false
    ignore(
      db.delete(
        @ast.DeleteAst::DeleteAst(
          table="sys_user",
          where_clause=@ast.Expr::Raw(sql=bypass_sql, params=[]),
        ),
      ),
    ) catch {
      @codec.DataError::QueryRejected(_) => blocked = true
      _ => ()
    }
    assert_true(blocked)
  }

  // Legitimate queries (including PG `#` bitwise XOR in parens and `'\n' = 'n'`) MUST NOT be falsely blocked
  for
    safe_sql in [
      "`a or true` = ? AND 'a b' = 'ab' AND 01 <> 1 AND '1' <> 1", "1 = (1 # mask) AND id = ?",
      "'\\n' = 'n' AND id = ?",
    ] {
    mock.clear_recorded()
    mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
    ignore(
      db.update(
        @ast.UpdateAst::UpdateAst(
          table="sys_user",
          assignments=[("status", @ast.Expr::Param(@schema.SqlValue::Int32(2)))],
          where_clause=@ast.Expr::Raw(sql=safe_sql, params=[
            @schema.SqlValue::Int32(1),
          ]),
        ),
      ),
    )
    assert_eq(mock.recorded_queries().length(), 1)
  }

  // (d) FULL JOIN followed by RIGHT JOIN must inject null-safe predicate into downstream RIGHT JOIN ON
  let full_chain_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let full_chain_db = @query.Db::Db(
    full_chain_mock,
    hooks=[@query.TenantHook::TenantHook() as &@query.QueryHook],
    default_ctx=@query.QueryContext::QueryContext(tenant_id="tenant-a"),
  )
  full_chain_mock.push_query_result([])
  let _ : Array[@schema.SqlRow] = full_chain_db.find_all(
    @ast.SelectAst::SelectAst(
      from_table="a_tbl",
      tenant_col="tenant_id",
      joins=[
        @ast.JoinClause::{
          kind: @ast.JoinKind::Full,
          table: "b_tbl",
          alias_: None,
          on: @ast.Expr::Binary(
            left=@ast.Expr::Column(table="a_tbl", name="id"),
            op=@ast.BinaryOp::Eq,
            right=@ast.Expr::Column(table="b_tbl", name="a_id"),
          ),
        },
        @ast.JoinClause::{
          kind: @ast.JoinKind::Right,
          table: "c_tbl",
          alias_: None,
          on: @ast.Expr::Binary(
            left=@ast.Expr::Column(table="a_tbl", name="id"),
            op=@ast.BinaryOp::Eq,
            right=@ast.Expr::Column(table="c_tbl", name="a_id"),
          ),
        },
      ],
      join_metas=[
        @ast.JoinTableMeta::{
          join_index: 0,
          soft_delete_col: None,
          tenant_col: Some("tenant_id"),
        },
      ],
    ),
  )
  let chain_sql = full_chain_mock.recorded_queries()[0].sql
  let rj_pos = chain_sql.find("RIGHT JOIN").unwrap()
  let where_pos = chain_sql.find("WHERE").unwrap()
  let rj_on_slice = chain_sql[rj_pos:where_pos].to_owned()
  assert_true(rj_on_slice.contains("\"a_tbl\".\"tenant_id\" IS NULL"))
  assert_true(rj_on_slice.contains("\"b_tbl\".\"tenant_id\" IS NULL"))

  // RIGHT JOIN / FULL JOIN under TenantHook & SoftDeleteHook MUST filter via WHERE (preventing cross-tenant/deleted leak)
  let join_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let join_db = @query.Db::Db(
    join_mock,
    hooks=[
      @query.TenantHook::TenantHook() as &@query.QueryHook,
      @query.SoftDeleteHook::SoftDeleteHook(
        strategy=@query.SoftDeleteStrategy::ZeroOrId(id_col="id"),
      )
      as &@query.QueryHook,
    ],
    default_ctx=@query.QueryContext::QueryContext(tenant_id="tenant-a"),
  )
  join_mock.push_query_result([])
  let _ : Array[@schema.SqlRow] = join_db.find_all(
    @ast.SelectAst::SelectAst(
      from_table="shared_items",
      joins=[
        @ast.JoinClause::{
          kind: @ast.JoinKind::Right,
          table: "orders",
          alias_: None,
          on: @ast.Expr::Binary(
            left=@ast.Expr::Column(table="shared_items", name="id"),
            op=@ast.BinaryOp::Eq,
            right=@ast.Expr::Column(table="orders", name="item_id"),
          ),
        },
      ],
      join_metas=[
        @ast.JoinTableMeta::{
          join_index: 0,
          soft_delete_col: Some("deleted"),
          tenant_col: Some("tenant_id"),
        },
      ],
    ),
  )
  let rj_sql = join_mock.recorded_queries()[0].sql
  assert_true(rj_sql.contains("WHERE"))
  assert_true(rj_sql.contains("\"orders\".\"tenant_id\" = $1"))
  assert_true(rj_sql.contains("\"orders\".\"deleted\" = $2"))

  // 3. SoftDeleteHook ZeroOrId: SELECT filters `deleted = 0`, DELETE rewrites to `SET deleted = id`
  mock.clear_recorded()
  mock.push_query_result([])
  let _ : Array[@schema.SqlRow] = db.find_all(
    @ast.SelectAst::SelectAst(from_table="sys_user", soft_delete_col="deleted"),
  )
  let sel_q = mock.recorded_queries()[0]
  assert_true(sel_q.sql.contains("`sys_user`.`deleted` = ?"))
  assert_eq(sel_q.params[0], @schema.SqlValue::Int64(0L))

  mock.clear_recorded()
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  ignore(
    db.delete(
      @ast.DeleteAst::DeleteAst(
        table="sys_user",
        soft_delete_col="deleted",
        where_clause=@ast.Expr::Binary(
          left=@ast.Expr::Column(table="sys_user", name="id"),
          op=@ast.BinaryOp::Eq,
          right=@ast.Expr::Param(@schema.SqlValue::Int64(42L)),
        ),
      ),
    ),
  )
  let del_q = mock.recorded_queries()[0]
  assert_true(
    del_q.sql.has_prefix("UPDATE `sys_user` SET `deleted` = `sys_user`.`id`"),
  )

  // skip_soft_delete=true performs physical DELETE
  mock.clear_recorded()
  mock.push_exec_result(@driver.ExecResult::ExecResult(rows_affected=1L))
  let hard_db = db.with_context(
    @query.QueryContext::QueryContext(skip_soft_delete=true),
  )
  ignore(
    hard_db.delete(
      @ast.DeleteAst::DeleteAst(
        table="sys_user",
        soft_delete_col="deleted",
        where_clause=@ast.Expr::Binary(
          left=@ast.Expr::Column(table="sys_user", name="id"),
          op=@ast.BinaryOp::Eq,
          right=@ast.Expr::Param(@schema.SqlValue::Int64(42L)),
        ),
      ),
    ),
  )
  assert_true(
    mock.recorded_queries()[0].sql.has_prefix("DELETE FROM `sys_user`"),
  )
}
