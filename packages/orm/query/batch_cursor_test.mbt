///|
#derive(Debug, Eq)
struct EventItem {
  id : Int64
  score : Int32
  name : String
}

///|
impl @schema.FromRow for EventItem with fn from_row(row) -> EventItem raise @codec.DataError {
  {
    id: row.decode_by_name("id"),
    score: row.decode_by_name("score"),
    name: row.decode_by_name("name"),
  }
}

///|
test "dialect_max_params and effective_insert_batch_size cap rows by dialect limits" {
  assert_eq(@query.dialect_max_params(@dialect.DialectKind::Sqlite), 32766)
  assert_eq(@query.dialect_max_params(@dialect.DialectKind::Postgres), 65535)
  // 100 columns on SQLite -> max 327 rows per batch even when requested=500
  assert_eq(
    @query.effective_insert_batch_size(
      @dialect.DialectKind::Sqlite,
      100,
      requested=500,
    ),
    327,
  )
  // 100 columns on Postgres -> 500 fits under 655
  assert_eq(
    @query.effective_insert_batch_size(
      @dialect.DialectKind::Postgres,
      100,
      requested=500,
    ),
    500,
  )
}

///|
test "TASK-06: chunk_by_bind_limit and sql_placeholders handle edge cases across dialects" {
  let empty : Array[Int32] = []
  assert_eq(@query.chunk_by_bind_limit(empty, max_bind_params=100).length(), 0)

  let ids : Array[Int32] = [1, 2, 3, 4, 5, 6, 7]
  let chunks = @query.chunk_by_bind_limit(ids, max_bind_params=5, reserve=2)
  assert_eq(chunks.length(), 3)
  assert_eq(chunks[0], [1, 2, 3])
  assert_eq(chunks[1], [4, 5, 6])
  assert_eq(chunks[2], [7])

  // reserve >= max_bind_params clamps chunk size to 1
  let clamped = @query.chunk_by_bind_limit(
    [10, 20, 30],
    max_bind_params=5,
    reserve=10,
  )
  assert_eq(clamped.length(), 3)
  assert_eq(clamped[0], [10])
  assert_eq(clamped[1], [20])
  assert_eq(clamped[2], [30])

  // Negative reserve treated as 0
  let neg_res = @query.chunk_by_bind_limit(
    [1, 2, 3],
    max_bind_params=2,
    reserve=-5,
  )
  assert_eq(neg_res.length(), 2)
  assert_eq(neg_res[0], [1, 2])
  assert_eq(neg_res[1], [3])

  // sql_placeholders across SQLite, MySQL, Postgres (with start_index and zero/negative count)
  assert_eq(@query.sql_placeholders(0), "")
  assert_eq(@query.sql_placeholders(-3), "")
  assert_eq(@query.sql_placeholders(1), "?")
  assert_eq(@query.sql_placeholders(4), "?, ?, ?, ?")
  assert_eq(
    @query.sql_placeholders(3, dialect=@dialect.DialectKind::MySql),
    "?, ?, ?",
  )
  assert_eq(
    @query.sql_placeholders(3, dialect=@dialect.DialectKind::Postgres),
    "$1, $2, $3",
  )
  assert_eq(
    @query.sql_placeholders(
      3,
      dialect=@dialect.DialectKind::Postgres,
      start_index=4,
    ),
    "$4, $5, $6",
  )
  assert_eq(
    @query.sql_placeholders(
      2,
      dialect=@dialect.DialectKind::Postgres,
      start_index=0,
    ),
    "$1, $2",
  )

  // Int32 overflow/underflow safety
  let underflow = @query.chunk_by_bind_limit(
    [1, 2, 3],
    max_bind_params=-2,
    reserve=2147483647,
  )
  assert_eq(underflow.length(), 3)
  assert_eq(underflow[0], [1])
  let huge_cap = @query.chunk_by_bind_limit(
    [1, 2, 3],
    max_bind_params=2147483647,
  )
  assert_eq(huge_cap.length(), 1)
  assert_eq(huge_cap[0], [1, 2, 3])
  assert_eq(
    @query.sql_placeholders(
      2,
      dialect=@dialect.DialectKind::Postgres,
      start_index=2147483647,
    ),
    "$2147483647, $2147483648",
  )
}

///|
async test "Db::insert_many splits batches and Db::upsert emits ON CONFLICT DO UPDATE / DO NOTHING" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let db = @query.Db::Db(mock)

  let rows : Array[Array[@schema.SqlValue]] = []
  for i in 1..<=5 {
    rows.push([
      @schema.SqlValue::Text("slug-\{i}"),
      @schema.SqlValue::Text("title-\{i}"),
    ])
  }
  let res = db.insert_many(
    table="todos",
    columns=["slug", "title"],
    rows~,
    batch_size=2,
  )
  assert_eq(res.rows_affected, 3L) // MemoryMockDriver returns 1 per execute -> 3 batches (2 + 2 + 1)
  let recorded = mock.recorded_queries()
  assert_eq(recorded.length(), 3)
  assert_eq(
    recorded[0].sql,
    "INSERT INTO \"todos\" (\"slug\", \"title\") VALUES ($1, $2), ($3, $4)",
  )
  assert_eq(
    recorded[2].sql,
    "INSERT INTO \"todos\" (\"slug\", \"title\") VALUES ($1, $2)",
  )

  // Upsert with DO UPDATE
  ignore(
    db.upsert(
      table="todos",
      columns=["slug", "title"],
      rows=[[@schema.SqlValue::Text("a"), @schema.SqlValue::Text("updated")]],
      conflict_cols=["slug"],
      update_cols=["title"],
    ),
  )
  let q_upsert = mock.recorded_queries()[3]
  assert_eq(
    q_upsert.sql,
    "INSERT INTO \"todos\" (\"slug\", \"title\") VALUES ($1, $2) ON CONFLICT (\"slug\") DO UPDATE SET \"title\" = EXCLUDED.\"title\"",
  )

  // Upsert with DO NOTHING
  ignore(
    db.upsert(
      table="todos",
      columns=["slug", "title"],
      rows=[[@schema.SqlValue::Text("b"), @schema.SqlValue::Text("skip")]],
      conflict_cols=["slug"],
    ),
  )
  let q_nothing = mock.recorded_queries()[4]
  assert_eq(
    q_nothing.sql,
    "INSERT INTO \"todos\" (\"slug\", \"title\") VALUES ($1, $2) ON CONFLICT (\"slug\") DO NOTHING",
  )
}

///|
async test "Composite key cursor encode/decode, mixed ASC/DESC keyset SQL, and find_composite_cursor_page" {
  let cursor_vals : Array[@schema.SqlValue] = [
    @schema.SqlValue::Int32(95),
    @schema.SqlValue::Int64(10042L),
    @schema.SqlValue::Text("alpha"),
  ]
  let tok = @query.encode_composite_cursor(cursor_vals)
  assert_eq(@query.decode_composite_cursor(tok[:]), cursor_vals)

  let keys : Array[@query.CursorKeySpec] = [
    @query.CursorKeySpec::CursorKeySpec(column="score", dir=@ast.SortDir::Desc),
    @query.CursorKeySpec::CursorKeySpec(column="id", dir=@ast.SortDir::Asc),
  ]
  let keyset = @query.composite_keyset_where(table="events", keys~, cursor_values=[
    @schema.SqlValue::Int32(100),
    @schema.SqlValue::Int64(50L),
  ]).unwrap()
  let compiled = @dialect.compile_select(
    @dialect.DialectKind::Postgres,
    @ast.SelectAst::SelectAst(from_table="events", where_clause=keyset),
  )
  assert_eq(
    compiled.sql,
    "SELECT * FROM \"events\" WHERE ((\"events\".\"score\" < $1) OR ((\"events\".\"score\" = $2) AND (\"events\".\"id\" > $3)))",
  )

  // End-to-end find_composite_cursor_page
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  mock.push_query_result([
    @schema.SqlRow::SqlRow(columns=["id", "score", "name"], values=[
      @schema.SqlValue::Int64(10L),
      @schema.SqlValue::Int32(90),
      @schema.SqlValue::Text("a"),
    ]),
    @schema.SqlRow::SqlRow(columns=["id", "score", "name"], values=[
      @schema.SqlValue::Int64(11L),
      @schema.SqlValue::Int32(90),
      @schema.SqlValue::Text("b"),
    ]),
    @schema.SqlRow::SqlRow(columns=["id", "score", "name"], values=[
      @schema.SqlValue::Int64(12L),
      @schema.SqlValue::Int32(80),
      @schema.SqlValue::Text("c"),
    ]),
  ])
  let db = @query.Db::Db(mock)
  let page1 : @ciallo_schema.CursorPage[EventItem] = db.find_composite_cursor_page(
    @ast.SelectAst::SelectAst(from_table="events"),
    keys~,
    limit=2,
    extract_cursor_values=ev => {
      [@schema.SqlValue::Int32(ev.score), @schema.SqlValue::Int64(ev.id)]
    },
  )
  assert_eq(page1.items.length(), 2)
  assert_true(page1.has_more)
  let next_tok = page1.next_cursor.unwrap()
  assert_eq(@query.decode_composite_cursor(next_tok[:]), [
    @schema.SqlValue::Int32(90),
    @schema.SqlValue::Int64(11L),
  ])

  // Pass next_cursor into page 2 -> generates keyset WHERE + ORDER BY score DESC, id ASC
  mock.push_query_result([])
  let page2 : @ciallo_schema.CursorPage[EventItem] = db.find_composite_cursor_page(
    @ast.SelectAst::SelectAst(from_table="events"),
    keys~,
    after_cursor=next_tok,
    limit=2,
    extract_cursor_values=ev => {
      [@schema.SqlValue::Int32(ev.score), @schema.SqlValue::Int64(ev.id)]
    },
  )
  assert_false(page2.has_more)
  let rec2 = mock.recorded_queries()[1]
  assert_true(
    rec2.sql.contains(
      "WHERE ((\"events\".\"score\" < ?) OR ((\"events\".\"score\" = ?) AND (\"events\".\"id\" > ?)))",
    ),
  )
  assert_true(
    rec2.sql.contains(
      "ORDER BY \"events\".\"score\" DESC, \"events\".\"id\" ASC",
    ),
  )
}

///|
async test "ORM review regressions: dialect empty conflict/set_columns, row length mismatch, NULL/invalid i32 cursor, and forced ORDER BY alignment" {
  // 1. PG/SQLite empty target_columns + DoNothing -> ON CONFLICT DO NOTHING (no empty parens)
  let ast_pg_nothing = @ast.InsertAst::InsertAst(
    table="todos",
    columns=["slug"],
    values=[[@schema.SqlValue::Text("a")]],
    on_conflict=@ast.OnConflict::OnConflict(
      target_columns=[],
      action=@ast.ConflictAction::DoNothing,
    ),
  )
  assert_eq(
    @dialect.compile_insert(@dialect.DialectKind::Postgres, ast_pg_nothing).sql,
    "INSERT INTO \"todos\" (\"slug\") VALUES ($1) ON CONFLICT DO NOTHING",
  )
  // MySQL empty target_columns + DoNothing -> INSERT IGNORE INTO
  assert_eq(
    @dialect.compile_insert(@dialect.DialectKind::MySql, ast_pg_nothing).sql,
    "INSERT IGNORE INTO `todos` (`slug`) VALUES (?)",
  )
  // Empty set_columns in DoUpdate falls back safely on both PG and MySQL
  let ast_empty_set = @ast.InsertAst::InsertAst(
    table="todos",
    columns=["slug"],
    values=[[@schema.SqlValue::Text("a")]],
    on_conflict=@ast.OnConflict::OnConflict(
      target_columns=["slug"],
      action=@ast.ConflictAction::DoUpdate(set_columns=[]),
    ),
  )
  assert_eq(
    @dialect.compile_insert(@dialect.DialectKind::Postgres, ast_empty_set).sql,
    "INSERT INTO \"todos\" (\"slug\") VALUES ($1) ON CONFLICT (\"slug\") DO NOTHING",
  )
  assert_eq(
    @dialect.compile_insert(@dialect.DialectKind::MySql, ast_empty_set).sql,
    "INSERT IGNORE INTO `todos` (`slug`) VALUES (?)",
  )

  // 2. insert_many rejects mismatched row length
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let db = @query.Db::Db(mock)
  let bad_row_res = Some(
    db.insert_many(table="todos", columns=["slug", "title"], rows=[
      [@schema.SqlValue::Text("only-one")],
    ]),
  ) catch {
    _ => None
  }
  assert_true(bad_row_res is None)

  // 3. composite_keyset_where rejects SqlValue::Null
  let keys : Array[@query.CursorKeySpec] = [
    @query.CursorKeySpec::CursorKeySpec(column="score", dir=@ast.SortDir::Desc),
  ]
  let null_where = Some(
    @query.composite_keyset_where(table="events", keys~, cursor_values=[
      @schema.SqlValue::Null,
    ]),
  ) catch {
    _ => None
  }
  assert_true(null_where is None)

  // 4. decode_composite_cursor rejects fractional / out-of-range i32
  let bad_frac_tok = @crypto.base64url_encode(
    @utf8.encode("[[\"i32\", 1.5]]")[:],
  )
  let frac_res = Some(@query.decode_composite_cursor(bad_frac_tok[:])) catch {
    _ => None
  }
  assert_true(frac_res is None)

  let bad_range_tok = @crypto.base64url_encode(
    @utf8.encode("[[\"i32\", 9999999999]]")[:],
  )
  let range_res = Some(@query.decode_composite_cursor(bad_range_tok[:])) catch {
    _ => None
  }
  assert_true(range_res is None)

  // 5. find_composite_cursor_page always overrides mismatched ast.order_by with keys
  mock.push_query_result([])
  let _page : @ciallo_schema.CursorPage[EventItem] = db.find_composite_cursor_page(
    @ast.SelectAst::SelectAst(from_table="events", order_by=[
      {
        expr: @ast.Expr::Column(table="events", name="name"),
        dir: @ast.SortDir::Asc,
      },
    ]),
    keys~,
    limit=5,
    extract_cursor_values=ev => [@schema.SqlValue::Int32(ev.score)],
  )
  let last_sql = mock.recorded_queries()[0].sql
  assert_true(last_sql.contains("ORDER BY \"events\".\"score\" DESC"))
  assert_false(last_sql.contains("\"name\" ASC"))
}
