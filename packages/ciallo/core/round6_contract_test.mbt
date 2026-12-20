///|
#derive(FromJson)
priv struct R6Body {
  name : String
}

///|
impl @schema.Schema for R6Body with fn schema_id(_proxy) -> String? {
  Some("core_round6_test.R6Body")
}

///|
impl @schema.Schema for R6Body with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "name",
        @schema.SchemaNode::string(min_len=2),
      ),
    ],
    schema_id="core_round6_test.R6Body",
  )
}

///|
#derive(FromJson)
priv struct R6Query {
  page : Int64
}

///|
impl @schema.Schema for R6Query with fn schema_id(_proxy) -> String? {
  Some("core_round6_test.R6Query")
}

///|
impl @schema.Schema for R6Query with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "page",
        @schema.schema_ref_of((None : Int64?)),
      ),
    ],
    schema_id="core_round6_test.R6Query",
  )
}

///|
async test "round6: ctx.get/require resolve app.provide providers and preserve ContextKey missing metadata" {
  let db_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "round6.db",
    missing_status=503,
    missing_detail="database provider offline",
  )
  let missing_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "round6.missing",
    missing_status=429,
    missing_detail="rate limit bucket required",
  )
  let app = @core.App::App()
    .provide(db_key, "postgres://primary")
    .get("/require", ctx => {
      let dsn = ctx.require(db_key)
      ctx.text_response("dsn:\{dsn}")
    })
    .get("/get", ctx => {
      let dsn = ctx.get(db_key).unwrap_or("none")
      let state = ctx.state(db_key)
      let local_val = ctx.get_local(db_key).unwrap_or("none")
      ctx.text_response("\{dsn}|\{state}|\{local_val}")
    })
    .get("/missing", ctx => {
      let v = ctx.require(missing_key)
      ctx.text_response(v)
    })

  let r_req = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/require",
    ),
  )
  assert_eq(r_req.status, 200)
  assert_eq(r_req.body.read_all_text(), "dsn:postgres://primary")

  let r_get = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/get"),
  )
  assert_eq(r_get.status, 200)
  assert_eq(
    r_get.body.read_all_text(),
    "postgres://primary|postgres://primary|none",
  )

  let r_missing = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/missing",
    ),
  )
  assert_eq(r_missing.status, 429)
  let body = r_missing.body.read_all_text()
  assert_true(body.contains("rate limit bucket required"))
  assert_true(body.contains("\"/missing\""))
}

///|
async test "round6: param_as/query_as/json_as surface HttpError ProblemDetails contracts" {
  let app = @core.App::App()
    .get("/items/:id", ctx => {
      let id : Int64 = ctx.param_as("id")
      ctx.text_response("id:\{id}")
    })
    .get(
      "/search",
      options=@core.RouteOptions::RouteOptions(
        query_schema=@schema.schema_of((None : R6Query?)),
      ),
      ctx => {
        let q : R6Query = ctx.query_as()
        ctx.text_response("page:\{q.page}")
      },
    )
    .post("/body", ctx => {
      let body : R6Body = ctx.json_as()
      ctx.text_response(body.name)
    })

  let r_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/items/42",
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_eq(r_ok.body.read_all_text(), "id:42")

  let r_param = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/items/not-a-number",
    ),
  )
  assert_eq(r_param.status, 422)
  assert_true(
    r_param.headers
    .get("content-type")
    .unwrap_or("")
    .contains("application/problem+json"),
  )
  assert_true(r_param.body.read_all_text().contains("/id"))

  let r_query_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/search?page=7",
    ),
  )
  assert_eq(r_query_ok.status, 200)
  assert_eq(r_query_ok.body.read_all_text(), "page:7")

  let r_query = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/search?page=oops",
    ),
  )
  assert_eq(r_query.status, 422)
  assert_true(r_query.body.read_all_text().contains("/page"))

  let r_query_missing = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/search",
    ),
  )
  assert_eq(r_query_missing.status, 422)

  let json_headers = @http.Headers::Headers(entries=[
    ("content-type", "application/json"),
  ])
  let r_json_bad = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/body",
      headers=json_headers,
      body=@http.Body::Text("{\"name\":\"a\"}"),
    ),
  )
  assert_eq(r_json_bad.status, 422)

  let r_json_malformed = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/body",
      headers=json_headers,
      body=@http.Body::Text("{oops"),
    ),
  )
  assert_eq(r_json_malformed.status, 400)

  let r_json_ct = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/body",
      body=@http.Body::Text("{\"name\":\"alice\"}"),
    ),
  )
  assert_eq(r_json_ct.status, 415)
}

///|
async test "round6: param_as on missing path param raises 422 ProblemDetails" {
  let app = @core.App::App().get("/owner/:id", ctx => {
    let owner : Int64 = ctx.param_as("owner_id")
    ctx.text_response("owner:\{owner}")
  })
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/owner/1",
    ),
  )
  assert_eq(resp.status, 422)
  assert_true(
    resp.headers
    .get("content-type")
    .unwrap_or("")
    .contains("application/problem+json"),
  )
  let body = resp.body.read_all_text()
  assert_true(body.contains("/owner_id"))
  assert_true(body.contains("missing required path parameter"))
}

///|
async test "round6: guard_group inherits security requirements and bearer_security emits OpenAPI security" {
  let app = @core.App::App().guard_group(
    prefix="/api",
    security=[@openapi.bearer_security()],
    api => {
      ignore(
        api.get(
          "/me",
          options=@core.RouteOptions::RouteOptions(operation_id="getMe"),
          ctx => ctx.text_response("ok"),
        ),
      )
    },
  )
  let doc = app.openapi_document(
    @openapi.OpenApiInfo::OpenApiInfo(title="Sec", version="1.0.0"),
  )
  let spec = doc.to_json().stringify()
  assert_true(spec.contains("\"bearerAuth\""))
  assert_true(spec.contains("\"scheme\":\"bearer\""))
  assert_true(spec.contains("\"security\":[{\"bearerAuth\":[]}]"))
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/me",
    ),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "ok")
}

///|
async test "round6: consuming request body stream twice surfaces 400 BadRequest" {
  let app = @core.App::App().post("/upload", ctx => {
    let _reader = ctx.multipart_reader()
    let _ = ctx.bytes()
    ctx.text_response("unreachable")
  })
  let headers = @http.Headers::Headers(entries=[
    ("content-type", "multipart/form-data; boundary=abc"),
  ])
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers~,
      body=@http.Body::Text("--abc--\r\n"),
    ),
  )
  assert_eq(resp.status, 400)
  assert_true(resp.body.read_all_text().contains("already consumed"))
}
