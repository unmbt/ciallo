///|
test "OpenAPI 3.1 emits multi-auth securitySchemes, multi-media requestBody, and allOf/oneOf/anyOf" {
  let base_fields = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.schema_of((None : Int32?))),
  ])
  let extra_fields = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "title",
      @schema.schema_of((None : String?)),
    ),
  ])
  let combined = @schema.SchemaNode::all_of([base_fields, extra_fields])
  let exclusive = @schema.SchemaNode::one_of([
    @schema.schema_of((None : String?)),
    @schema.schema_of((None : Int32?)),
  ])
  // Validate and normalize AllOf + OneOf
  let valid_obj = Json::object(
    Map([
      ("id", Json::number(1.0)),
      ("title", Json::string("hi")),
      ("secret", Json::string("strip-me")),
    ]),
  )
  let compiled_all = @schema.CompiledSchema::compile(combined)
  assert_eq(compiled_all.validate(valid_obj).length(), 1)
  let norm_obj = compiled_all.normalize(valid_obj).stringify()
  assert_true(norm_obj.contains("\"id\":1"))
  assert_true(norm_obj.contains("\"title\":\"hi\""))
  assert_false(norm_obj.contains("secret"))

  let compiled_one = @schema.CompiledSchema::compile(exclusive)
  assert_eq(compiled_one.validate(Json::string("ok")).length(), 0)
  assert_eq(compiled_one.validate(Json::number(42.0)).length(), 0)
  assert_eq(compiled_one.validate(Json::boolean(true)).length(), 1)

  let op = @openapi.OperationSpec::OperationSpec(
    meth=@http.Method::Post,
    path="/uploads/:org_id",
    operation_id="upload_doc",
    request_body=@openapi.RequestBodySpec::Multipart(
      schema=combined,
      required=true,
    ),
    responses=[
      @openapi.ResponseSpec::ResponseSpec(
        status=200,
        description="OK",
        kind=@openapi.ResponseKind::Json(exclusive),
      ),
    ],
    security=[
      @openapi.SecurityRequirement::SecurityRequirement(
        scheme_name="cookieSession",
        scheme=@openapi.SecurityScheme::ApiKey(
          name="__Host-session",
          location=@openapi.ApiKeyLocation::Cookie,
        ),
      ),
      @openapi.SecurityRequirement::SecurityRequirement(
        scheme_name="oauth2Auth",
        scheme=@openapi.SecurityScheme::OAuth2(
          flows=Map([("clientCredentials", Json::empty_object())]),
        ),
        scopes=["files:write"],
      ),
      @openapi.SecurityRequirement::SecurityRequirement(
        scheme_name="oidcAuth",
        scheme=@openapi.SecurityScheme::OpenIdConnect(
          open_id_connect_url="https://auth.example.com/.well-known/openid-configuration",
        ),
      ),
    ],
  )
  let doc = @openapi.build_document(
    @openapi.OpenApiInfo::OpenApiInfo(title="Multi Auth API", version="1.0.0"),
    [op],
  )
  let rendered = doc.to_json().stringify()
  assert_true(rendered.contains("\"multipart/form-data\""))
  assert_true(rendered.contains("\"allOf\""))
  assert_true(rendered.contains("\"oneOf\""))
  assert_true(rendered.contains("\"cookieSession\""))
  assert_true(rendered.contains("\"in\":\"cookie\""))
  assert_true(rendered.contains("\"type\":\"oauth2\""))
  assert_true(rendered.contains("\"files:write\""))
  assert_true(rendered.contains("\"type\":\"openIdConnect\""))
}

///|
test "AllOf preserves strict nested additionalProperties, supports nested AllOf, and respects ref cache safety" {
  let profile = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "name",
      @schema.schema_of((None : String?)),
    ),
  ])
  let part_a = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.schema_of((None : Int32?))),
    @schema.ObjectField::ObjectField("profile", profile),
  ])
  let part_b = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "role",
      @schema.schema_of((None : String?)),
    ),
  ])
  let part_c = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("org", @schema.schema_of((None : String?))),
  ])
  let nested_all_of = @schema.SchemaNode::all_of([
    @schema.SchemaNode::all_of([part_a, part_b]),
    part_c,
  ])

  let bad_nested : Json = {
    "id": 1,
    "profile": { "name": "alice", "injected": true },
    "role": "admin",
    "org": "acme",
  }
  // Both validate_json and CompiledSchema::validate must reject extra nested property
  assert_eq(@schema.validate_json(bad_nested, nested_all_of).length(), 1)
  let compiled = @schema.CompiledSchema::compile(nested_all_of)
  assert_eq(compiled.validate(bad_nested).length(), 1)

  let valid_nested : Json = {
    "id": 1,
    "profile": { "name": "alice" },
    "role": "admin",
    "org": "acme",
  }
  assert_eq(@schema.validate_json(valid_nested, nested_all_of).length(), 0)
  assert_eq(compiled.validate(valid_nested).length(), 0)

  // Normalize & FieldMask preserve fields from inner AllOf and strip extra keys
  let dirty : Json = {
    "id": 1,
    "profile": { "name": "alice", "secret": "x" },
    "role": "admin",
    "org": "acme",
    "extra": 99,
  }
  let norm_str = compiled.normalize(dirty).stringify()
  assert_true(norm_str.contains("\"org\":\"acme\""))
  assert_true(norm_str.contains("\"role\":\"admin\""))
  assert_false(norm_str.contains("secret"))
  assert_false(norm_str.contains("extra"))

  let mask = @schema.FieldMask::parse("id,org")
  let proj_str = @schema.project_json(dirty, nested_all_of, mask).stringify()
  assert_true(proj_str.contains("\"id\":1"))
  assert_true(proj_str.contains("\"org\":\"acme\""))
  assert_false(proj_str.contains("role"))
}
