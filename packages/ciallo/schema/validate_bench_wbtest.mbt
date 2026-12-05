///|
fn bench_user_schema() -> SchemaNode {
  SchemaNode::Object(
    schema_id=None,
    fields=[
      ObjectField::ObjectField(
        "id",
        SchemaNode::Int64String(
          min=Some(1L),
          max=None,
          meta=SchemaMeta::SchemaMeta(),
        ),
      ),
      ObjectField::ObjectField(
        "email",
        SchemaNode::String(
          min_len=Some(3),
          max_len=Some(120),
          meta=SchemaMeta::SchemaMeta(format="email"),
        ),
      ),
      ObjectField::ObjectField(
        "name",
        SchemaNode::String(
          min_len=Some(1),
          max_len=Some(80),
          meta=SchemaMeta::SchemaMeta(),
        ),
      ),
      ObjectField::ObjectField(
        "role",
        SchemaNode::Enum(
          values=["admin", "member", "guest"],
          meta=SchemaMeta::SchemaMeta(),
        ),
      ),
    ],
    additional_properties=false,
    meta=SchemaMeta::SchemaMeta(),
  )
}

///|
fn bench_user_page_payload(count : Int32) -> Json {
  let items : Array[Json] = []
  for i in 0..<count {
    items.push(
      Json::object(
        Map([
          ("id", Json::string("\{i + 1}")),
          ("email", Json::string("user\{i}@ciallo.dev")),
          ("name", Json::string("User \{i}")),
          ("role", Json::string("member")),
          ("password_hash", Json::string("secret-should-strip")),
        ]),
      ),
    )
  }
  Json::object(
    Map([
      ("items", Json::array(items)),
      ("total", Json::string("\{count}")),
      ("page", Json::number(1.0)),
      ("page_size", Json::number(count.to_double())),
    ]),
  )
}

///|
test "bench CompiledSchema validate and normalize on batch array" (b : @bench.T) {
  let item_schema = bench_user_schema()
  let list_schema = SchemaNode::Array(
    items=item_schema,
    min_items=None,
    max_items=None,
    meta=SchemaMeta::SchemaMeta(),
  )
  let compiled = CompiledSchema::compile(list_schema)
  let clean_items : Array[Json] = []
  for i in 0..<32 {
    clean_items.push(
      Json::object(
        Map([
          ("id", Json::string("\{i + 1}")),
          ("email", Json::string("user\{i}@ciallo.dev")),
          ("name", Json::string("User \{i}")),
          ("role", Json::string("member")),
        ]),
      ),
    )
  }
  let valid_payload = Json::array(clean_items)
  let dirty_payload = bench_user_page_payload(32)
  let page_schema = SchemaNode::Object(
    schema_id=None,
    fields=[
      ObjectField::ObjectField("items", list_schema),
      ObjectField::ObjectField(
        "total",
        SchemaNode::Int64String(
          min=None,
          max=None,
          meta=SchemaMeta::SchemaMeta(),
        ),
      ),
      ObjectField::ObjectField(
        "page",
        SchemaNode::Integer(
          min=Some(1L),
          max=None,
          meta=SchemaMeta::SchemaMeta(),
        ),
      ),
      ObjectField::ObjectField(
        "page_size",
        SchemaNode::Integer(
          min=Some(1L),
          max=None,
          meta=SchemaMeta::SchemaMeta(),
        ),
      ),
    ],
    additional_properties=false,
    meta=SchemaMeta::SchemaMeta(format="ciallo-page"),
  )
  let compiled_page = CompiledSchema::compile(page_schema)
  let mask = FieldMask::parse("id,name")

  b.bench(name="schema::CompiledSchema::validate/32", () => {
    b.keep(compiled.validate(valid_payload))
  })
  b.bench(name="schema::CompiledSchema::normalize/page32", () => {
    b.keep(compiled_page.normalize(dirty_payload))
  })
  b.bench(name="schema::FieldMask::project_envelope_aware/page32", () => {
    b.keep(mask.project_envelope_aware(dirty_payload, page_schema))
  })

  let pat_schema = SchemaNode::Object(
    schema_id=None,
    fields=[
      ObjectField::ObjectField(
        "slug",
        SchemaNode::String(
          min_len=None,
          max_len=None,
          meta=SchemaMeta::SchemaMeta(pattern="^[a-z0-9]+(?:-[a-z0-9]+)*$"),
        ),
      ),
      ObjectField::ObjectField(
        "code",
        SchemaNode::String(
          min_len=None,
          max_len=None,
          meta=SchemaMeta::SchemaMeta(pattern="^[A-Z]{2,4}-[0-9]{3,5}$"),
        ),
      ),
    ],
    additional_properties=false,
    meta=SchemaMeta::SchemaMeta(),
  )
  let compiled_pat = CompiledSchema::compile(pat_schema)
  let pat_payload = Json::object(
    Map([
      ("slug", Json::string("ciallo-edge-router-v3")),
      ("code", Json::string("HTTP-2026")),
    ]),
  )
  b.bench(name="schema::CompiledSchema::validate/precompiled_nfa", () => {
    b.keep(compiled_pat.validate(pat_payload))
  })
  b.bench(name="schema::validate_json/reparse_nfa", () => {
    b.keep(validate_json(pat_payload, pat_schema))
  })
}
