///|
test "FieldMask intersects strictly with response_schema and blocks undeclared fields" {
  let profile_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("avatar", @schema.SchemaNode::string()),
    @schema.ObjectField::ObjectField("bio", @schema.SchemaNode::string()),
  ])
  let user_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
    @schema.ObjectField::ObjectField("name", @schema.SchemaNode::string()),
    @schema.ObjectField::ObjectField("profile", profile_schema),
  ])
  let raw_json = @json.parse(
    "{\"id\":1,\"name\":\"Alice\",\"passwordHash\":\"SECRET\",\"profile\":{\"avatar\":\"a.png\",\"bio\":\"hi\",\"internal\":true}}",
  )
  let mask = @schema.FieldMask::parse(
    "id,passwordHash,profile.avatar,profile.internal",
  )
  let projected = @schema.project_json(raw_json, user_schema, mask)
  let s = projected.stringify()
  assert_true(s.contains("\"id\":1"))
  assert_true(s.contains("\"avatar\":\"a.png\""))
  assert_false(s.contains("passwordHash"))
  assert_false(s.contains("SECRET"))
  assert_false(s.contains("internal"))
  assert_false(s.contains("bio"))
  assert_false(s.contains("name"))
}

///|
test "FieldMask projects Page[T] and CursorPage[T] envelopes transparently and supports parenthesized syntax" {
  let page_schema = @schema.schema_of((None : @schema.Page[UserOut]?))
  let page_json = @json.parse(
    "{\"items\":[{\"id\":\"1\",\"name\":\"Alice\",\"passwordHash\":\"LEAK\"}],\"total\":\"1\",\"page\":1,\"page_size\":20,\"debug\":\"DROP\"}",
  )
  // Auto pushdown into items while preserving pagination metadata
  let m1 = @schema.FieldMask::parse("name,passwordHash")
  let p1 = m1.project_envelope_aware(page_json, page_schema)
  assert_eq(p1, {
    "items": [{ "name": "Alice" }],
    "total": "1",
    "page": 1,
    "page_size": 20,
  })

  // Explicit parenthesized syntax ?fields=total,items(id)
  let m2 = @schema.FieldMask::parse("total,items(id)")
  let p2 = @schema.project_json(page_json, page_schema, m2)
  assert_eq(p2, { "items": [{ "id": "1" }], "total": "1" })

  // Envelope-only selection ?fields=total,page
  let m3 = @schema.FieldMask::parse("total,page")
  let p3 = @schema.project_json(page_json, page_schema, m3)
  assert_eq(p3, { "total": "1", "page": 1 })

  // CursorPage[T] auto pushdown
  let cursor_schema = @schema.schema_of((None : @schema.CursorPage[UserOut]?))
  let cursor_json = @json.parse(
    "{\"items\":[{\"id\":\"2\",\"name\":\"Bob\",\"secret\":\"NO\"}],\"next_cursor\":\"abc\",\"has_more\":true}",
  )
  let m4 = @schema.FieldMask::parse("id")
  let p4 = @schema.project_json(cursor_json, cursor_schema, m4)
  assert_eq(p4, {
    "items": [{ "id": "2" }],
    "next_cursor": "abc",
    "has_more": true,
  })
}

///|
test "FieldMask sorted lookup handles large field sets, order-independent equality, and depth caps" {
  let m1 = @schema.FieldMask::parse(
    "z,a,m,b,y,c,x,d,w,e,v,f,profile.avatar,profile.bio",
  )
  let m2 = @schema.FieldMask::parse(
    "profile.bio,f,v,e,w,d,x,c,y,b,m,a,z,profile.avatar",
  )
  assert_eq(m1, m2)
  assert_true(m1.contains("a"))
  assert_true(m1.contains("m"))
  assert_true(m1.contains("z"))
  assert_false(m1.contains("missing"))
  match m1.sub_mask("profile") {
    Some(sub) => {
      assert_true(sub.contains("avatar"))
      assert_true(sub.contains("bio"))
      assert_false(sub.contains("secret"))
    }
    None => fail("expected profile sub_mask")
  }

  // Deep dot path is bounded without stack overflow
  let segs : Array[String] = []
  for i in 0..<80 {
    segs.push("f\{i}")
  }
  let deep_mask = @schema.FieldMask::parse(segs.join("."))
  assert_true(deep_mask.contains("f0"))
}
