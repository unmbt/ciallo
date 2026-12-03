///|
struct CountingClock {
  mut now_micros_calls : Int32
  fixed_micros : Int64
}

///|
impl @runtime.Clock for CountingClock with fn now_micros(self) -> Int64 {
  self.now_micros_calls = self.now_micros_calls + 1
  self.fixed_micros
}

///|
#derive(Debug, Eq, ToJson, FromJson)
struct SecretProfile {
  id : Int32
  name : String
  password_hash : String
}

///|
impl @schema.Schema for SecretProfile with fn schema_id(_proxy) -> String? {
  Some("route_plan_test.SecretProfile")
}

///|
impl @schema.Schema for SecretProfile with fn contains_dynamic_or_sensitive(
  _proxy,
) -> Bool {
  true
}

///|
impl @schema.Schema for SecretProfile with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "id",
        @schema.schema_ref_of((None : Int32?)),
      ),
      @schema.ObjectField::ObjectField(
        "name",
        @schema.schema_ref_of((None : String?)),
      ),
    ],
    schema_id="route_plan_test.SecretProfile",
  )
}

///|
async test "Zero-observation short-circuit avoids clock calls when no trace listeners are mounted" {
  let clk : CountingClock = { now_micros_calls: 0, fixed_micros: 1_000_000L, }
  let app = @core.App::App(clock=clk)
  ignore(app.get("/ping", _ctx => @http.Response::text("pong")))
  ignore(app.freeze())

  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/ping",
  )
  let resp = app.fetch(req)
  assert_eq(resp.status, 200)
  // Neither stage timing nor eager trace_ctx generation invoked clock.now_micros()
  assert_eq(clk.now_micros_calls, 0)
}

///|
async test "Incremental route registration scales linearly and detects duplicates eagerly" {
  let app = @core.App::App()
  for i in 0..<150 {
    let idx = i
    ignore(app.get("/items/r\{idx}", _ctx => @http.Response::text("ok-\{idx}")))
  }
  // Eager conflict detection still fires before freeze()
  let dup_detected = try {
    ignore(app.get("/items/r42", _ctx => @http.Response::text("dup")))
    false
  } catch {
    @core.AppBuildError::DuplicateRoute(..) => true
    _ => false
  }
  assert_true(dup_detected)

  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/items/r149",
  )
  let resp = app.fetch(req)
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "ok-149")
}

///|
async test "Track 2 AST passthrough strips sensitive fields and projects sparse FieldMask in one pass" {
  let app = @core.App::App()
  let opts = @core.RouteOptions::RouteOptions(allow_sparse_fields=true)
  ignore(
    app.get_typed("/profile", options=opts, _ctx => SecretProfile::{
      id: 7,
      name: "Alice",
      password_hash: "argon2id$secret",
    }),
  )

  // 1. Track 2 AST normalization without FieldMask strips password_hash
  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/profile",
    ),
  )
  assert_eq(r1.status, 200)
  let body1 = r1.body.read_all_text()
  assert_true(!body1.contains("password_hash"))
  assert_true(body1.contains("\"name\":\"Alice\""))
  assert_true(body1.contains("\"id\":7"))

  // 2. Track 2 AST normalization + sparse FieldMask strips both password_hash and unselected fields
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/profile?fields=name,password_hash",
    ),
  )
  assert_eq(r2.status, 200)
  let body2 = r2.body.read_all_text()
  assert_eq(body2, "{\"name\":\"Alice\"}")
}

///|
async test "Stage 7 fallback still enforces FieldMask when AfterHandle replaces response body" {
  let app = @core.App::App()
  let opts = @core.RouteOptions::RouteOptions(allow_sparse_fields=true, after_handle=[
    (_ctx, _resp) => {
      @http.Response::json(
        Json::object(
          Map([
            ("id", Json::number(99.0)),
            ("name", Json::string("Overridden")),
            ("password_hash", Json::string("must_not_leak")),
          ]),
        ),
      )
    },
  ])
  ignore(
    app.get_typed("/profile-override", options=opts, _ctx => SecretProfile::{
      id: 1,
      name: "Orig",
      password_hash: "secret",
    }),
  )
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/profile-override?fields=name",
    ),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "{\"name\":\"Overridden\"}")
}

///|
async test "Track 2 normalization still strips sensitive fields when AfterHandle mutates body via struct update" {
  let app = @core.App::App()
  let opts = @core.RouteOptions::RouteOptions(after_handle=[
    (_ctx, resp) => {
      // Struct update inherits `normalized: true` from Stage 5; Stage 7 must detect body mutation
      ..resp,
      body: @http.Body::Text(
        "{\"id\":2,\"name\":\"Mutated\",\"password_hash\":\"leaked_secret\"}",
      ),
    },
  ])
  ignore(
    app.get_typed("/profile-mutate", options=opts, _ctx => SecretProfile::{
      id: 1,
      name: "Orig",
      password_hash: "secret",
    }),
  )
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/profile-mutate",
    ),
  )
  assert_eq(resp.status, 200)
  let body = resp.body.read_all_text()
  assert_false(body.contains("password_hash"))
  assert_true(body.contains("\"name\":\"Mutated\""))
}

///|
async test "Context::json_response in OnError and MapResponse is not stripped by route success schema or FieldMask" {
  let app = @core.App::App()
    .on_error((ctx, _err) => {
      Some(
        ctx.json_response(
          Json::object(
            Map([
              ("error_code", Json::string("E_CUSTOM")),
              ("detail", Json::string("custom failure")),
            ]),
          ),
          status=418,
        ),
      )
    })
    .on_map_response((ctx, resp) => {
      if resp.status == 200 {
        ctx.json_response(
          Json::object(
            Map([
              ("wrapped", Json::boolean(true)),
              ("status_copy", Json::number(200.0)),
            ]),
          ),
        )
      } else {
        resp
      }
    })
  let opts = @core.RouteOptions::RouteOptions(allow_sparse_fields=true)
  ignore(
    app.get_typed("/fail-profile", options=opts, _ctx => {
      raise @core.HttpError::BadRequest("boom", loc=None)
      SecretProfile::{ id: 1, name: "A", password_hash: "x", }
    }),
  )
  ignore(
    app.get_typed("/wrap-profile", options=opts, _ctx => SecretProfile::{
      id: 1,
      name: "A",
      password_hash: "x",
    }),
  )

  let err_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/fail-profile?fields=name",
    ),
  )
  assert_eq(err_resp.status, 418)
  let err_body = err_resp.body.read_all_text()
  assert_true(err_body.contains("\"error_code\":\"E_CUSTOM\""))
  assert_true(err_body.contains("\"detail\":\"custom failure\""))

  let wrap_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/wrap-profile?fields=name",
    ),
  )
  assert_eq(wrap_resp.status, 200)
  let wrap_body = wrap_resp.body.read_all_text()
  assert_true(wrap_body.contains("\"wrapped\":true"))
  assert_true(wrap_body.contains("\"status_copy\":200"))
}

///|
async test "Failed App::use_plugin rolls back partial routes and does not poison parent App" {
  let app = @core.App::App()
  ignore(app.get("/existing", _ctx => @http.Response::text("existing")))

  let conflicting = @core.App::App()
  ignore(conflicting.get("/fresh", _ctx => @http.Response::text("fresh-bad")))
  ignore(conflicting.get("/existing", _ctx => @http.Response::text("dup")))

  let failed = try {
    ignore(
      app.use_plugin(
        meta=@core.PluginMeta::PluginMeta(name="bad-plugin"),
        conflicting,
      ),
    )
    false
  } catch {
    @core.AppBuildError::DuplicateRoute(..) => true
    _ => false
  }
  assert_true(failed)

  // `/fresh` must NOT have been committed to parent validate_router or routes
  ignore(app.get("/fresh", _ctx => @http.Response::text("fresh-ok")))
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/fresh"),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "fresh-ok")
}
