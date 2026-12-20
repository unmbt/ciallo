///|
priv struct TransferReq {
  target_user_id : String
}

///|
impl FromJson for TransferReq with fn from_json(json, path) -> TransferReq raise {
  match json {
    Object(m) =>
      match m.get("target_user_id") {
        Some(String(s)) => { target_user_id: s, }
        _ => raise path.add_key("target_user_id").error("expected string")
      }
    _ => raise path.error("expected object")
  }
}

///|
impl @schema.Schema for TransferReq with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "target_user_id",
      @schema.SchemaNode::string(min_len=2),
    ),
  ])
}

///|
priv struct DeleteAck {
  transferred_to : String
}

///|
impl ToJson for DeleteAck with fn to_json(self) -> Json {
  Json::object(Map([("transferred_to", Json::string(self.transferred_to))]))
}

///|
impl @schema.Schema for DeleteAck with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "transferred_to",
      @schema.SchemaNode::string(),
    ),
  ])
}

///|
async test "R5 TASK-12: Context::json_opt, delete_typed_opt_body, delete_no_content_opt_body, and OpenAPI required=false" {
  let seen_nc : Ref[String] = { val: "", }
  let before_hits : Ref[Int32] = { val: 0, }
  let stage3_guard : @core.EarlyHook = _ctx => {
    before_hits.val = before_hits.val + 1
    None
  }
  let app = @core.App::App()
    .delete_typed_opt_body(
      "/members/:id",
      options=@core.RouteOptions::RouteOptions(operation_id="removeMember", before_handle=[
        stage3_guard,
      ]),
      (_ctx, body : TransferReq?) => {
        match body {
          Some(b) => { transferred_to: b.target_user_id, }
          None => { transferred_to: "none", }
        }
      },
    )
    .delete_no_content_opt_body(
      "/items/:id",
      options=@core.RouteOptions::RouteOptions(operation_id="deleteItem", before_handle=[
        stage3_guard,
      ]),
      (_ctx, body : TransferReq?) => {
        seen_nc.val = match body {
          Some(b) => b.target_user_id
          None => "empty"
        }
      },
    )

  // 1. Bodyless DELETE without Content-Type succeeds -> body is None
  let r_empty = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Delete,
      url="http://localhost/members/1",
    ),
  )
  assert_eq(r_empty.status, 200)
  assert_eq(r_empty.body.read_all_text(), "{\"transferred_to\":\"none\"}")

  // 2. DELETE with valid JSON body succeeds -> body is Some(...)
  let h_json = @http.Headers::Headers()
  h_json.set("content-type", "application/json")
  let r_with_body = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Delete,
      url="http://localhost/members/1",
      headers=h_json,
      body=@http.Body::Text("{\"target_user_id\":\"u42\"}"),
    ),
  )
  assert_eq(r_with_body.status, 200)
  assert_eq(r_with_body.body.read_all_text(), "{\"transferred_to\":\"u42\"}")

  // 3. DELETE with schema-invalid JSON body returns 422 BEFORE before_handle runs (Stage 3)
  let hits_before_invalid = before_hits.val
  let r_422 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Delete,
      url="http://localhost/members/1",
      headers=h_json,
      body=@http.Body::Text("{\"target_user_id\":\"x\"}"),
    ),
  )
  assert_eq(r_422.status, 422)
  assert_eq(before_hits.val, hits_before_invalid)
  assert_true(r_422.body.read_all_text().contains("target_user_id"))

  // 4. DELETE with malformed JSON returns 400 before before_handle
  let r_400 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Delete,
      url="http://localhost/members/1",
      headers=h_json,
      body=@http.Body::Text("{bad"),
    ),
  )
  assert_eq(r_400.status, 400)
  assert_eq(before_hits.val, hits_before_invalid)

  // 5. delete_no_content_opt_body works with empty & non-empty bodies
  let r_nc1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Delete,
      url="http://localhost/items/9",
    ),
  )
  assert_eq(r_nc1.status, 204)
  assert_eq(seen_nc.val, "empty")

  let r_nc2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Delete,
      url="http://localhost/items/9",
      headers=h_json,
      body=@http.Body::Text("{\"target_user_id\":\"u99\"}"),
    ),
  )
  assert_eq(r_nc2.status, 204)
  assert_eq(seen_nc.val, "u99")

  // 6. OpenAPI exports requestBody with required == false; the optional body keeps
  // the non-nullable TransferReq object schema (no Nullable/anyOf wrapper)
  let doc = app.openapi_document(
    @openapi.OpenApiInfo::OpenApiInfo(title="DelOpt", version="1.0.0"),
  )
  let spec_json = doc.to_json().stringify()
  assert_true(spec_json.contains("\"removeMember\""))
  assert_true(spec_json.contains("\"required\":false"))
  assert_true(spec_json.contains("\"minLength\":2"))
  assert_false(spec_json.contains("\"anyOf\""))
  assert_false(spec_json.contains("\"nullable\":true"))
}
