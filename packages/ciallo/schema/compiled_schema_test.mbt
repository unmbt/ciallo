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

///|
test "CompiledSchema::normalize copy-on-write reuses clean Json nodes and strips dirty nodes" {
  let item_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
    @schema.ObjectField::ObjectField("name", @schema.SchemaNode::string()),
  ])
  let wrapper_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "items",
      @schema.SchemaNode::array(item_schema),
    ),
    @schema.ObjectField::ObjectField(
      "meta",
      @schema.SchemaNode::record(item_schema),
    ),
  ])
  let compiled = @schema.CompiledSchema::compile(wrapper_schema)

  // Clean input -> physical identity preserved (zero Map/Array allocations)
  let clean_item = Json::object(
    Map([("id", Json::number(1.0)), ("name", Json::string("ok"))]),
  )
  let clean_root = Json::object(
    Map([
      ("items", Json::array([clean_item])),
      ("meta", Json::object(Map([("primary", clean_item)]))),
    ]),
  )
  let normalized_clean = compiled.normalize(clean_root)
  assert_true(physical_equal(normalized_clean, clean_root))

  // Dirty nested element -> only dirty path copied, clean sibling preserved
  let dirty_item = Json::object(
    Map([
      ("id", Json::number(2.0)),
      ("name", Json::string("bob")),
      ("secret", Json::string("drop-me")),
    ]),
  )
  let mixed_root = Json::object(
    Map([
      ("items", Json::array([clean_item, dirty_item])),
      ("meta", Json::object(Map([("primary", clean_item)]))),
    ]),
  )
  let normalized_mixed = compiled.normalize(mixed_root)
  assert_false(physical_equal(normalized_mixed, mixed_root))
  assert_eq(
    normalized_mixed,
    Json::object(
      Map([
        (
          "items",
          Json::array([
            clean_item,
            Json::object(
              Map([("id", Json::number(2.0)), ("name", Json::string("bob"))]),
            ),
          ]),
        ),
        ("meta", Json::object(Map([("primary", clean_item)]))),
      ]),
    ),
  )
}

///|
test "CompiledSchema precompiled coercion and compile_cached validate params, query, and anchored patterns" {
  let slug_schema = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(pattern="^[a-z0-9-]+$"),
  )
  let params_schema = @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "id",
        @schema.SchemaNode::integer(min=1L),
      ),
      @schema.ObjectField::ObjectField("slug", slug_schema),
    ],
    schema_id="test.RouteParams",
  )
  let compiled_params = @schema.CompiledSchema::compile_cached(params_schema)
  let compiled_params2 = @schema.CompiledSchema::compile_cached(params_schema)
  assert_true(physical_equal(compiled_params, compiled_params2))

  let ok_params = compiled_params.coerce_string_map(
    Map([("id", "42"), ("slug", "hello-world-1")]),
  )
  assert_eq(
    ok_params,
    Json::object(
      Map([("id", Json::number(42.0)), ("slug", Json::string("hello-world-1"))]),
    ),
  )

  let bad_slug_rejected = try {
    ignore(
      compiled_params.coerce_string_map(
        Map([("id", "42"), ("slug", "BAD_SLUG!")]),
      ),
    )
    false
  } catch {
    @schema.ValidationError::InvalidInput(_) => true
  }
  assert_true(bad_slug_rejected)

  // Query coercion with typed array + boolean + int
  let query_schema = @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "page",
        @schema.SchemaNode::integer(min=1L),
        required=false,
      ),
      @schema.ObjectField::ObjectField(
        "active",
        @schema.SchemaNode::boolean(),
        required=false,
      ),
      @schema.ObjectField::ObjectField(
        "tags",
        @schema.SchemaNode::array(slug_schema),
        required=false,
      ),
    ],
    schema_id="test.ListQuery",
  )
  let compiled_q = @schema.CompiledSchema::compile_cached(query_schema)
  let coerced_q = compiled_q.coerce_query_params(
    Map([("page", ["3"]), ("active", ["true"]), ("tags", ["alpha", "beta-2"])]),
  )
  assert_eq(
    coerced_q,
    Json::object(
      Map([
        ("page", Json::number(3.0)),
        ("active", Json::boolean(true)),
        ("tags", Json::array([Json::string("alpha"), Json::string("beta-2")])),
      ]),
    ),
  )

  // SchemaRef with colliding IDs must NEVER poison CompiledSchema::compile_cached
  let ref_v1 = @schema.SchemaNode::Ref(
    @schema.SchemaRef::SchemaRef(id="SharedNode", build=() => {
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField("a", @schema.SchemaNode::string()),
      ])
    }),
  )
  let ref_v2 = @schema.SchemaNode::Ref(
    @schema.SchemaRef::SchemaRef(id="SharedNode", build=() => {
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField("b", @schema.SchemaNode::integer()),
      ])
    }),
  )
  let wrap_v1 = @schema.SchemaNode::object(
    [@schema.ObjectField::ObjectField("node", ref_v1)],
    schema_id="test.RefWrapper",
  )
  let wrap_v2 = @schema.SchemaNode::object(
    [@schema.ObjectField::ObjectField("node", ref_v2)],
    schema_id="test.RefWrapper",
  )
  let c1 = @schema.CompiledSchema::compile_cached(wrap_v1)
  let c2 = @schema.CompiledSchema::compile_cached(wrap_v2)
  assert_true(
    c1
    .validate(
      Json::object(
        Map([("node", Json::object(Map([("a", Json::string("ok"))])))]),
      ),
    )
    .is_empty(),
  )
  assert_true(
    c2
    .validate(
      Json::object(
        Map([("node", Json::object(Map([("b", Json::number(7.0))])))]),
      ),
    )
    .is_empty(),
  )
  assert_false(
    c2
    .validate(
      Json::object(
        Map([("node", Json::object(Map([("a", Json::string("ok"))])))]),
      ),
    )
    .is_empty(),
  )

  // Duplicate field names in Object schema must NOT allow undeclared sensitive properties to bypass CoW strip
  let dup_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
  ])
  let dup_compiled = @schema.CompiledSchema::compile(dup_schema)
  let dup_input = Json::object(
    Map([("id", Json::number(1.0)), ("secret", Json::string("leak"))]),
  )
  assert_eq(
    dup_compiled.normalize(dup_input),
    Json::object(Map([("id", Json::number(1.0))])),
  )
}

///|
test "AllOf + Record strips sensitive nested DTO fields on both compiled and uncompiled paths and preserves CoW" {
  let child_dto = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "public_name",
      @schema.SchemaNode::string(),
    ),
  ])
  let base_obj = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
  ])
  let composed = @schema.SchemaNode::all_of([
    base_obj,
    @schema.SchemaNode::record(child_dto),
  ])
  let compiled = @schema.CompiledSchema::compile(composed)

  // Dirty input: dynamic record entry contains undeclared sensitive field
  let dirty = Json::object(
    Map([
      ("id", Json::number(1.0)),
      (
        "extra_user",
        Json::object(
          Map([
            ("public_name", Json::string("alice")),
            ("password_hash", Json::string("secret$hash")),
          ]),
        ),
      ),
    ]),
  )
  let expected = Json::object(
    Map([
      ("id", Json::number(1.0)),
      (
        "extra_user",
        Json::object(Map([("public_name", Json::string("alice"))])),
      ),
    ]),
  )
  assert_eq(compiled.normalize(dirty), expected)
  assert_eq(@schema.normalize_json(dirty, composed), expected)

  // Clean input -> AllOf CoW fast path preserves physical identity (zero Map allocations)
  let clean_child = Json::object(Map([("public_name", Json::string("bob"))]))
  let clean = Json::object(
    Map([("id", Json::number(2.0)), ("extra_user", clean_child)]),
  )
  let norm_clean = compiled.normalize(clean)
  assert_true(physical_equal(norm_clean, clean))

  // Pure AllOf([Object, Object]) clean object also preserves CoW physical identity
  let merged_objs = @schema.SchemaNode::all_of([
    @schema.SchemaNode::object([
      @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
    ]),
    @schema.SchemaNode::object([
      @schema.ObjectField::ObjectField("name", @schema.SchemaNode::string()),
    ]),
  ])
  let compiled_merged = @schema.CompiledSchema::compile(merged_objs)
  let clean_merged = Json::object(
    Map([("id", Json::number(9.0)), ("name", Json::string("ok"))]),
  )
  assert_true(
    physical_equal(compiled_merged.normalize(clean_merged), clean_merged),
  )
  let dirty_merged = Json::object(
    Map([
      ("id", Json::number(9.0)),
      ("name", Json::string("ok")),
      ("secret", Json::string("drop")),
    ]),
  )
  assert_eq(compiled_merged.normalize(dirty_merged), clean_merged)
  assert_eq(@schema.normalize_json(dirty_merged, merged_objs), clean_merged)
}
