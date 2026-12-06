///|
test "SchemaRef resolves its builder lazily once and caches across repeated array validations" {
  let build_count : Ref[Int32] = { val: 0, }
  let item_ref = @schema.SchemaNode::schema_ref(id="memo.Item", build=() => {
    build_count.val = build_count.val + 1
    @schema.SchemaNode::object(
      [
        @schema.ObjectField::ObjectField(
          "id",
          @schema.SchemaNode::integer(min=1L),
        ),
        @schema.ObjectField::ObjectField(
          "title",
          @schema.SchemaNode::string(min_len=1),
        ),
      ],
      schema_id="memo.Item",
    )
  })
  let list_schema = @schema.SchemaNode::array(item_ref)
  assert_eq(build_count.val, 0)

  let items : Array[Json] = []
  for i in 1..<=200 {
    items.push(
      Json::object(
        Map([
          ("id", Json::number(i.to_double())),
          ("title", Json::string("item-\{i}")),
        ]),
      ),
    )
  }
  let payload = Json::array(items)
  assert_eq(@schema.validate_json(payload, list_schema), [])
  assert_eq(build_count.val, 1)

  // CompiledSchema reuses cached resolution and produces zero issues
  let compiled = @schema.CompiledSchema::compile(list_schema)
  assert_eq(build_count.val, 1)
  assert_eq(compiled.validate(payload), [])
}

///|
test "CompiledSchema handles recursive self-referencing schemas without stack overflow" {
  fn build_tree() -> @schema.SchemaNode {
    @schema.SchemaNode::object(
      [
        @schema.ObjectField::ObjectField(
          "label",
          @schema.SchemaNode::string(min_len=1),
        ),
        @schema.ObjectField::ObjectField(
          "children",
          @schema.SchemaNode::array(
            @schema.SchemaNode::schema_ref(id="rec.Tree", build=build_tree),
          ),
          required=false,
        ),
      ],
      schema_id="rec.Tree",
    )
  }

  let root_schema = @schema.SchemaNode::schema_ref(
    id="rec.Tree",
    build=build_tree,
  )
  let compiled = @schema.CompiledSchema::compile(root_schema)

  let valid_tree = Json::object(
    Map([
      ("label", Json::string("root")),
      (
        "children",
        Json::array([
          Json::object(
            Map([("label", Json::string("leaf")), ("children", Json::array([]))]),
          ),
        ]),
      ),
    ]),
  )
  assert_eq(compiled.validate(valid_tree), [])

  let bad_tree = Json::object(
    Map([
      ("label", Json::string("root")),
      (
        "children",
        Json::array([
          Json::object(
            Map([
              ("label", Json::string("")),
              ("secret", Json::string("leaked")),
            ]),
          ),
        ]),
      ),
    ]),
  )
  let compiled_issues = compiled.validate(bad_tree)
  let direct_issues = @schema.validate_json(bad_tree, root_schema)
  assert_eq(compiled_issues, direct_issues)
  assert_eq(compiled_issues.length(), 2)

  let normalized = compiled.normalize(bad_tree)
  assert_eq(normalized, @schema.normalize_json(bad_tree, root_schema))
  assert_true(!normalized.stringify().contains("secret"))
}

///|
test "CompiledSchema normalize respects additional_properties and enum lookup" {
  let schema = @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "role",
        @schema.SchemaNode::str_enum(["admin", "editor", "viewer"]),
      ),
    ],
    additional_properties=true,
  )
  let compiled = @schema.CompiledSchema::compile(schema)
  let ok_val = Json::object(
    Map([("role", Json::string("editor")), ("extra", Json::number(42.0))]),
  )
  assert_eq(compiled.validate(ok_val), [])
  assert_eq(compiled.normalize(ok_val), ok_val)

  let bad_val = Json::object(Map([("role", Json::string("guest"))]))
  let issues = compiled.validate(bad_val)
  assert_eq(issues.length(), 1)
  assert_eq(issues[0].path, "/role")
}

///|
test "CompiledSchema precompiles Thompson NFA patterns and matches consistently across repeated calls" {
  let schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "slug",
      @schema.SchemaNode::String(
        min_len=None,
        max_len=None,
        meta=@schema.SchemaMeta::SchemaMeta(
          pattern="^[a-z0-9]+(?:-[a-z0-9]+)*$",
        ),
      ),
    ),
    @schema.ObjectField::ObjectField(
      "code",
      @schema.SchemaNode::String(
        min_len=None,
        max_len=None,
        meta=@schema.SchemaMeta::SchemaMeta(pattern="^[A-Z]{2,4}-[0-9]{3}$"),
      ),
    ),
    @schema.ObjectField::ObjectField(
      "fallback",
      @schema.SchemaNode::String(
        min_len=None,
        max_len=None,
        meta=@schema.SchemaMeta::SchemaMeta(pattern="\\bword\\b"),
      ),
      required=false,
    ),
  ])
  let compiled = @schema.CompiledSchema::compile(schema)
  for i in 0..<20 {
    let ok_payload = Json::object(
      Map([
        ("slug", Json::string("ciallo-v\{i}")),
        ("code", Json::string("AB-123")),
        ("fallback", Json::string("anything")),
      ]),
    )
    assert_eq(compiled.validate(ok_payload), [])
    assert_eq(@schema.validate_json(ok_payload, schema), [])
  }
  let bad_payload = Json::object(
    Map([("slug", Json::string("Bad_Slug!")), ("code", Json::string("A-12"))]),
  )
  let c_issues = compiled.validate(bad_payload)
  let d_issues = @schema.validate_json(bad_payload, schema)
  assert_eq(c_issues, d_issues)
  assert_eq(c_issues.length(), 2)
  assert_eq(c_issues[0].path, "/slug")
  assert_eq(c_issues[1].path, "/code")
}

///|
test "CORE-02: Track 2 Union normalization strips extra sensitive fields without leaking raw JSON" {
  let user_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
    @schema.ObjectField::ObjectField("name", @schema.SchemaNode::string()),
  ])
  let bot_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("bot_id", @schema.SchemaNode::string()),
    @schema.ObjectField::ObjectField("scope", @schema.SchemaNode::string()),
  ])
  let union_schema = @schema.SchemaNode::union([user_schema, bot_schema])
  let compiled = @schema.CompiledSchema::compile(union_schema)

  // Object with extra undeclared sensitive field must still match user_schema and strip password_hash
  let leaky_user = Json::object(
    Map([
      ("id", Json::number(7.0)),
      ("name", Json::string("alice")),
      ("password_hash", Json::string("argon2$supersecret")),
    ]),
  )
  let norm_compiled = compiled.normalize(leaky_user)
  let norm_direct = @schema.normalize_json(leaky_user, union_schema)
  let expected = Json::object(
    Map([("id", Json::number(7.0)), ("name", Json::string("alice"))]),
  )
  assert_eq(norm_compiled, expected)
  assert_eq(norm_direct, expected)

  // FieldMask projection on union with extra sensitive field also strips secrets
  let mask = @schema.FieldMask::parse("name")
  let projected = @schema.project_json(leaky_user, union_schema, mask)
  assert_eq(projected, Json::object(Map([("name", Json::string("alice"))])))

  // Unmatched arbitrary object or array of objects must NOT leak sensitive fields verbatim
  let unmatched = Json::object(Map([("password_hash", Json::string("secret"))]))
  assert_eq(compiled.normalize(unmatched), Json::object(Map([])))
  assert_eq(
    @schema.normalize_json(unmatched, union_schema),
    Json::object(Map([])),
  )
  let unmatched_arr = Json::array([unmatched])
  assert_eq(compiled.normalize(unmatched_arr), Json::array([]))
  assert_eq(
    @schema.normalize_json(unmatched_arr, union_schema),
    Json::array([]),
  )

  // Nested Union scoring: strict nested union beats permissive additional_properties=true branch
  let permissive_schema = @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "meta",
        @schema.SchemaNode::string(),
        required=false,
      ),
    ],
    additional_properties=true,
  )
  let nested_union = @schema.SchemaNode::union([union_schema, permissive_schema])
  let nested_compiled = @schema.CompiledSchema::compile(nested_union)
  let leaky_with_meta = Json::object(
    Map([
      ("id", Json::number(7.0)),
      ("name", Json::string("alice")),
      ("meta", Json::string("ok")),
      ("password_hash", Json::string("argon2$supersecret")),
    ]),
  )
  assert_eq(nested_compiled.normalize(leaky_with_meta), expected)
  assert_eq(@schema.normalize_json(leaky_with_meta, nested_union), expected)
}
