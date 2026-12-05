///|
#derive(Debug, Eq, ToJson, FromJson)
struct UserOut {
  id : Int64
  name : String
}

///|
impl @schema.Schema for UserOut with fn schema_id(_proxy) -> String? {
  Some("test.UserOut")
}

///|
impl @schema.Schema for UserOut with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "id",
        @schema.schema_ref_of((None : Int64?)),
      ),
      @schema.ObjectField::ObjectField(
        "name",
        @schema.schema_ref_of((None : String?)),
      ),
    ],
    schema_id="test.UserOut",
  )
}

///|
impl @schema.Schema for UserOut with fn schema_ref(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::schema_ref(id="test.UserOut", build=() => {
    @schema.Schema::schema_node((None : UserOut?))
  })
}

///|
#derive(Debug, Eq, ToJson, FromJson)
struct Category {
  name : String
  children : Array[Category]
}

///|
impl @schema.Schema for Category with fn schema_id(_proxy) -> String? {
  Some("test.Category")
}

///|
impl @schema.Schema for Category with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "name",
        @schema.schema_ref_of((None : String?)),
      ),
      @schema.ObjectField::ObjectField(
        "children",
        @schema.schema_ref_of((None : Array[Category]?)),
      ),
    ],
    schema_id="test.Category",
  )
}

///|
impl @schema.Schema for Category with fn schema_ref(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::schema_ref(id="test.Category", build=() => {
    @schema.Schema::schema_node((None : Category?))
  })
}

///|
test "Int64String, Nullable[T], Base64Bytes, Record, and RFC 6901 JSON Pointer validation" {
  // Int64 encodes as JSON string and validates against Int64String
  let i64_json : Json = @json.to_json(42L)
  assert_eq(i64_json, Json::string("42"))
  assert_eq(
    @schema.validate_json(i64_json, @schema.schema_of((None : Int64?))),
    [],
  )
  let bad_i64 = @schema.validate_json(
    Json::number(42.0),
    @schema.schema_of((None : Int64?)),
  )
  assert_eq(bad_i64.length(), 1)

  // Nullable[T] round-trip as standard null | T (never [v])
  let n_null : @schema.Nullable[String] = @schema.Nullable::Null
  let n_val : @schema.Nullable[String] = @schema.Nullable::Value("hello")
  assert_eq(n_null.to_json(), Json::null())
  assert_eq(n_val.to_json(), Json::string("hello"))
  let dec_null : @schema.Nullable[String] = @json.from_json(Json::null())
  let dec_val : @schema.Nullable[String] = @json.from_json(
    Json::string("hello"),
  )
  assert_eq(dec_null, @schema.Nullable::Null)
  assert_eq(dec_val, @schema.Nullable::Value("hello"))
  let nullable_schema = @schema.schema_of((None : @schema.Nullable[String]?))
  assert_eq(@schema.validate_json(Json::null(), nullable_schema), [])
  assert_eq(@schema.validate_json(Json::string("ok"), nullable_schema), [])

  // Base64Bytes round-trip and invalid rejection
  let raw_bin = @schema.Base64Bytes(b"ciallo!")
  let bin_json = raw_bin.to_json()
  assert_eq(bin_json, Json::string("Y2lhbGxvIQ=="))
  let dec_bin : @schema.Base64Bytes = @json.from_json(bin_json)
  assert_eq(dec_bin, raw_bin)
  assert_eq(
    @schema.validate_json(
      bin_json,
      @schema.schema_of((None : @schema.Base64Bytes?)),
    ),
    [],
  )
  let bad_b64 = @schema.validate_json(
    Json::string("not-valid-base64!!!"),
    @schema.schema_of((None : @schema.Base64Bytes?)),
  )
  assert_eq(bad_b64.length(), 1)

  // RFC 6901 JSON Pointer on nested Object / Array / Record
  let nested = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "user",
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField(
          "tags",
          @schema.SchemaNode::array(@schema.SchemaNode::string(min_len=2)),
        ),
      ]),
    ),
    @schema.ObjectField::ObjectField(
      "meta",
      @schema.SchemaNode::record(@schema.SchemaNode::integer(min=0L)),
    ),
  ])
  let payload : Json = {
    "user": { "tags": ["ok", "x"] },
    "meta": { "a/b~c": -1 },
  }
  let issues = @schema.validate_json(payload, nested)
  assert_eq(issues.length(), 2)
  assert_eq(issues[0].path, "/user/tags/1")
  assert_eq(issues[1].path, "/meta/a~1b~0c")
}

///|
test "Recursive SchemaRef avoids stack overflow on schema_ref, Eq, validate_json, and normalize_json" {
  let ref1 = @schema.schema_ref_of((None : Category?))
  let ref2 = @schema.schema_ref_of((None : Category?))
  assert_eq(ref1, ref2)
  let tree : Json = {
    "name": "root",
    "secret": "drop-me",
    "children": [{ "name": "leaf", "passwordHash": "leak", "children": [] }],
  }
  let normalized = @schema.normalize_json(tree, ref1)
  assert_eq(normalized, {
    "name": "root",
    "children": [{ "name": "leaf", "children": [] }],
  })
  assert_eq(@schema.validate_json(normalized, ref1), [])
}

///|
test "coerce_string_map and coerce_query_params coerce types and raise ValidationError on invalid input" {
  let q_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "page",
      @schema.SchemaNode::integer(min=1L),
    ),
    @schema.ObjectField::ObjectField("active", @schema.SchemaNode::boolean()),
    @schema.ObjectField::ObjectField(
      "tags",
      @schema.SchemaNode::array(@schema.SchemaNode::string()),
      required=false,
    ),
  ])
  let q_json = @schema.coerce_query_params(
    Map([("page", ["2"]), ("active", ["true"]), ("tags", ["a", "b"])]),
    q_schema,
  )
  assert_eq(q_json, { "page": 2, "active": true, "tags": ["a", "b"] })

  let p_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer(min=1L)),
  ])
  assert_eq(@schema.coerce_string_map(Map([("id", "99")]), p_schema), {
    "id": 99,
  })
  try @schema.coerce_string_map(Map([("id", "0")]), p_schema) catch {
    @schema.ValidationError::InvalidInput(issues~) => {
      assert_eq(issues.length(), 1)
      assert_eq(issues[0].path, "/id")
    }
  } noraise {
    _ => fail("expected ValidationError for id=0 < min=1")
  }
}

///|
test "contains_dynamic_or_sensitive propagation and recursive normalize_json stripping passwordHash" {
  assert_false(
    @schema.Schema::contains_dynamic_or_sensitive(
      (None : @schema.Page[UserOut]?),
    ),
  )
  assert_true(
    @schema.Schema::contains_dynamic_or_sensitive((None : @schema.Page[Json]?)),
  )
  assert_eq(
    @schema.Schema::schema_id((None : @schema.Page[UserOut]?)),
    Some("ciallo.Page<test.UserOut>"),
  )
  let dirty : Json = {
    "items": [{ "id": "1", "name": "Alice", "passwordHash": "bcrypt$secret" }],
    "total": "1",
    "page": 1,
    "page_size": 20,
    "internalDebug": true,
  }
  let clean = @schema.normalize_json(
    dirty,
    @schema.schema_of((None : @schema.Page[UserOut]?)),
  )
  assert_eq(clean, {
    "items": [{ "id": "1", "name": "Alice" }],
    "total": "1",
    "page": 1,
    "page_size": 20,
  })
}

///|
test "Schema rejects IEEE-754 2^63 saturation, NaN/Inf, enforces uint64 bounds, formats, and regex pattern" {
  // 2^63 saturation bug & unsafe integer > 2^53-1
  let int_schema = @schema.SchemaNode::integer()
  assert_eq(
    @schema.validate_json(Json::number(9223372036854775808.0), int_schema).length(),
    1,
  )
  assert_eq(
    @schema.validate_json(Json::number(9007199254740992.0), int_schema).length(),
    1,
  )
  assert_eq(
    @schema.validate_json(Json::number(9007199254740991.0), int_schema).length(),
    0,
  )
  let nan = 0.0 / 0.0
  let inf = 1.0 / 0.0
  let neg_inf = -1.0 / 0.0
  assert_eq(@schema.validate_json(Json::number(nan), int_schema).length(), 1)
  assert_eq(@schema.validate_json(Json::number(inf), int_schema).length(), 1)

  // Number rejects NaN / Infinity even with min/max
  let num_schema = @schema.SchemaNode::number(min=0.0, max=100.0)
  assert_eq(@schema.validate_json(Json::number(nan), num_schema).length(), 1)
  assert_eq(@schema.validate_json(Json::number(inf), num_schema).length(), 1)
  assert_eq(
    @schema.validate_json(Json::number(neg_inf), num_schema).length(),
    1,
  )
  assert_eq(@schema.validate_json(Json::number(42.5), num_schema).length(), 0)

  // uint64 Int64String min/max enforcement
  let u64_schema = @schema.SchemaNode::int64_string(
    min=10L,
    max=100L,
    meta=@schema.SchemaMeta::SchemaMeta(format="uint64"),
  )
  assert_eq(@schema.validate_json(Json::string("5"), u64_schema).length(), 1)
  assert_eq(@schema.validate_json(Json::string("101"), u64_schema).length(), 1)
  assert_eq(@schema.validate_json(Json::string("50"), u64_schema).length(), 0)

  // Format validators: email, uuid, date, date-time, ipv4, ipv6, uri
  let email_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(format="email"),
  )
  assert_eq(
    @schema.validate_json(Json::string("alice+1@example.com"), email_s),
    [],
  )
  assert_eq(
    @schema.validate_json(Json::string("bad@@example"), email_s).length(),
    1,
  )

  let uuid_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(format="uuid"),
  )
  assert_eq(
    @schema.validate_json(
      Json::string("550e8400-e29b-41d4-a716-446655440000"),
      uuid_s,
    ),
    [],
  )
  assert_eq(
    @schema.validate_json(
      Json::string("550e8400-e29b-41d4-a716-zzzzzzzzzzzz"),
      uuid_s,
    ).length(),
    1,
  )

  let dt_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(format="date-time"),
  )
  assert_eq(
    @schema.validate_json(Json::string("2026-02-28T23:59:59.123Z"), dt_s),
    [],
  )
  assert_eq(
    @schema.validate_json(Json::string("2026-02-29T12:00:00Z"), dt_s).length(),
    1,
  )
  assert_eq(
    @schema.validate_json(Json::string("2024-02-29T12:00:00+08:00"), dt_s),
    [],
  )

  let ipv4_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(format="ipv4"),
  )
  assert_eq(@schema.validate_json(Json::string("192.168.0.1"), ipv4_s), [])
  assert_eq(
    @schema.validate_json(Json::string("192.168.01.1"), ipv4_s).length(),
    1,
  )
  assert_eq(
    @schema.validate_json(Json::string("256.0.0.1"), ipv4_s).length(),
    1,
  )

  let ipv6_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(format="ipv6"),
  )
  assert_eq(@schema.validate_json(Json::string("::1"), ipv6_s), [])
  assert_eq(
    @schema.validate_json(Json::string("2001:db8::8a2e:370:7334"), ipv6_s),
    [],
  )
  assert_eq(@schema.validate_json(Json::string("2001:::1"), ipv6_s).length(), 1)

  let uri_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(format="uri"),
  )
  assert_eq(
    @schema.validate_json(Json::string("https://example.com/a?b=1"), uri_s),
    [],
  )
  assert_eq(@schema.validate_json(Json::string("not a uri"), uri_s).length(), 1)

  // Pattern validator (linear-time NFA)
  let pat_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(pattern="^[a-z]{2,4}-[0-9]+$"),
  )
  assert_eq(@schema.validate_json(Json::string("ab-123"), pat_s), [])
  assert_eq(@schema.validate_json(Json::string("A-123"), pat_s).length(), 1)
  assert_eq(@schema.validate_json(Json::string("abcde-1"), pat_s).length(), 1)

  // Grouped alternation/optional brace quantifiers (regression for clone_frag entry PC)
  let grp_alt = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(pattern="^(a|b){2}$"),
  )
  assert_eq(@schema.validate_json(Json::string("aa"), grp_alt), [])
  assert_eq(@schema.validate_json(Json::string("ab"), grp_alt), [])
  assert_eq(@schema.validate_json(Json::string("bb"), grp_alt), [])
  assert_eq(@schema.validate_json(Json::string("a"), grp_alt).length(), 1)
  assert_eq(@schema.validate_json(Json::string("aba"), grp_alt).length(), 1)

  let grp_opt = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(pattern="^(a?){2}$"),
  )
  assert_eq(@schema.validate_json(Json::string(""), grp_opt), [])
  assert_eq(@schema.validate_json(Json::string("a"), grp_opt), [])
  assert_eq(@schema.validate_json(Json::string("aa"), grp_opt), [])
  assert_eq(@schema.validate_json(Json::string("aaa"), grp_opt).length(), 1)

  // Unsupported ECMA-262 escapes bail out gracefully without false rejection
  let esc_s = @schema.SchemaNode::string(
    meta=@schema.SchemaMeta::SchemaMeta(pattern="\\bhello\\b"),
  )
  assert_eq(@schema.validate_json(Json::string("hello"), esc_s), [])

  // Strict URI rejects empty authority host and disallowed chars
  assert_eq(@schema.validate_json(Json::string("http://"), uri_s).length(), 1)
  assert_eq(
    @schema.validate_json(Json::string("http://a<script>b"), uri_s).length(),
    1,
  )
}

///|
test "Discriminated Union reports exact variant field errors in both validate_json and CompiledSchema" {
  let event_schema = @schema.SchemaNode::union(
    [
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField(
          "type",
          @schema.SchemaNode::str_enum(["created"]),
        ),
        @schema.ObjectField::ObjectField(
          "amount",
          @schema.SchemaNode::integer(min=1L),
        ),
      ]),
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField(
          "type",
          @schema.SchemaNode::str_enum(["deleted"]),
        ),
        @schema.ObjectField::ObjectField("id", @schema.SchemaNode::string()),
      ]),
    ],
    discriminator="type",
  )
  let compiled = @schema.CompiledSchema::compile(event_schema)

  // Invalid field inside matched variant reports `/amount` directly instead of generic union error
  let bad_amount = @json.parse("{\"type\":\"created\",\"amount\":0}")
  let issues_raw = @schema.validate_json(bad_amount, event_schema)
  let issues_cmp = compiled.validate(bad_amount)
  assert_eq(issues_raw.length(), 1)
  assert_eq(issues_raw[0].path, "/amount")
  assert_eq(issues_cmp.length(), 1)
  assert_eq(issues_cmp[0].path, "/amount")

  // Unknown discriminator reports `/type`
  let bad_tag = @json.parse("{\"type\":\"unknown\"}")
  assert_eq(@schema.validate_json(bad_tag, event_schema)[0].path, "/type")
  assert_eq(compiled.validate(bad_tag)[0].path, "/type")

  // Normalization strips undeclared fields from matched variant
  let extra = @json.parse(
    "{\"type\":\"created\",\"amount\":5,\"secret\":\"leak\"}",
  )
  let norm_raw = @schema.normalize_json(extra, event_schema)
  let norm_cmp = compiled.normalize(extra)
  assert_eq(norm_raw, @json.parse("{\"type\":\"created\",\"amount\":5}"))
  assert_eq(norm_cmp, @json.parse("{\"type\":\"created\",\"amount\":5}"))

  // Partially-tagged union (with an untagged catch-all variant) still validates untagged inputs
  let partial_union = @schema.SchemaNode::union(
    [
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField(
          "type",
          @schema.SchemaNode::str_enum(["known"]),
        ),
      ]),
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField("raw", @schema.SchemaNode::string()),
      ]),
    ],
    discriminator="type",
  )
  let partial_compiled = @schema.CompiledSchema::compile(partial_union)
  let untagged_val = @json.parse("{\"raw\":\"fallback\"}")
  assert_eq(@schema.validate_json(untagged_val, partial_union), [])
  assert_eq(partial_compiled.validate(untagged_val), [])
}
