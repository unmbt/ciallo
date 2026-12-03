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
  assert_true(del_sql.has_prefix("UPDATE \"docs\" SET \"deleted_at\" = $1"))
  assert_true(del_sql.contains("\"tenant_id\" = $3"))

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
}
