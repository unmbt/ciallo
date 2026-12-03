///|
async test "generated ORM queries and compile-time wire container execute end-to-end" {
  @async.pause()
  let wired = @persistence.wire_container()
  assert_eq(wired.todo_config.table_prefix, "ciallo_")
  assert_eq(wired.todo_service.repo.config.table_prefix, "ciallo_")

  let mock = @driver.MemoryMockDriver::MemoryMockDriver()
  let rows : Array[@orm_schema.SqlRow] = [
    @orm_schema.SqlRow::SqlRow(columns=["id", "slug", "title", "done"], values=[
      @orm_schema.SqlValue::Int64(1L),
      @orm_schema.SqlValue::Text("ship-ciallo"),
      @orm_schema.SqlValue::Text("Ship CI verification"),
      @orm_schema.SqlValue::Bool(false),
    ]),
  ]
  mock.set_query_handler((sql, _params, _tables) => {
    if sql.contains("COUNT(*)") {
      [
        @orm_schema.SqlRow::SqlRow(columns=["count"], values=[
          @orm_schema.SqlValue::Int64(1L),
        ]),
      ]
    } else {
      rows
    }
  })

  let db = @query.Db::Db(mock)
  let queries = @persistence.TodoRowQueries::of(db)
  let found = queries.find_todo_row_by_id(1L)
  assert_true(found is Some(_))
  let page = queries.list_todo_row_page(page=1, page_size=10)
  assert_eq(page.total, 1L)
  assert_eq(page.items.length(), 1)
  assert_eq(page.items[0].slug, "ship-ciallo")

  let raw_items = @persistence.list_todos_by_done(db, done=false)
  assert_eq(raw_items.length(), 1)
}
