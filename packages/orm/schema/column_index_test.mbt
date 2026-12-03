///|
test "SqlRow::with_index shares ColumnIndex across rows and matches SqlRow::SqlRow equality" {
  let cols = ["id", "name", "email", "role", "tenant_id", "created_at"]
  let idx = @schema.ColumnIndex::ColumnIndex(cols)
  let r1 = @schema.SqlRow::with_index(idx, [
    @schema.SqlValue::Int64(1L),
    @schema.SqlValue::Text("Alice"),
    @schema.SqlValue::Text("alice@example.com"),
    @schema.SqlValue::Text("admin"),
    @schema.SqlValue::Text("t1"),
    @schema.SqlValue::Int64(1000L),
  ])
  let r2 = @schema.SqlRow::with_index(idx, [
    @schema.SqlValue::Int64(2L),
    @schema.SqlValue::Text("Bob"),
    @schema.SqlValue::Text("bob@example.com"),
    @schema.SqlValue::Text("member"),
    @schema.SqlValue::Text("t1"),
    @schema.SqlValue::Int64(2000L),
  ])
  let standalone = @schema.SqlRow::SqlRow(columns=cols, values=[
    @schema.SqlValue::Int64(1L),
    @schema.SqlValue::Text("Alice"),
    @schema.SqlValue::Text("alice@example.com"),
    @schema.SqlValue::Text("admin"),
    @schema.SqlValue::Text("t1"),
    @schema.SqlValue::Int64(1000L),
  ])

  assert_eq(r1, standalone)
  assert_true(r1.matches_columns(cols))
  assert_false(r1.matches_columns(["id", "name"]))
  assert_eq(r1.decode_at(0), 1L)
  assert_eq(r1.decode_by_name("created_at"), 1000L)
  assert_eq(r2.decode_by_name("email"), "bob@example.com")
  assert_eq(standalone.decode_by_name("role"), "admin")
}
