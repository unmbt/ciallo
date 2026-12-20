///|
#derive(Debug, Eq, ToJson, FromJson)
struct CreateUserReq {
  name : String
}

///|
impl @schema.Schema for CreateUserReq with fn schema_id(_proxy) -> String? {
  Some("core_test.CreateUserReq")
}

///|
impl @schema.Schema for CreateUserReq with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "name",
        @schema.SchemaNode::string(min_len=2),
      ),
    ],
    schema_id="core_test.CreateUserReq",
  )
}

///|
#derive(Debug, Eq, ToJson, FromJson)
struct UserPublic {
  id : Int64
  name : String
}

///|
impl @schema.Schema for UserPublic with fn schema_id(_proxy) -> String? {
  Some("core_test.UserPublic")
}

///|
impl @schema.Schema for UserPublic with fn schema_node(_proxy) -> @schema.SchemaNode {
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
    schema_id="core_test.UserPublic",
  )
}

///|
#derive(Debug, Eq, ToJson, FromJson)
struct UserEntity {
  id : Int64
  name : String
  password_hash : String
}

///|
impl @schema.Schema for UserEntity with fn schema_id(_proxy) -> String? {
  Some("core_test.UserEntity")
}

///|
impl @schema.Schema for UserEntity with fn schema_node(_proxy) -> @schema.SchemaNode {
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
      @schema.ObjectField::ObjectField(
        "password_hash",
        @schema.schema_ref_of((None : String?)),
      ),
    ],
    schema_id="core_test.UserEntity",
  )
}

///|
#derive(Debug, Eq, ToJson, FromJson)
struct ListQuery {
  page : Int32
}

///|
impl @schema.Schema for ListQuery with fn schema_id(_proxy) -> String? {
  Some("core_test.ListQuery")
}

///|
impl @schema.Schema for ListQuery with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "page",
        @schema.SchemaNode::integer(min=1L),
      ),
    ],
    schema_id="core_test.ListQuery",
  )
}

///|
let auth_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
  "auth_user",
  missing_status=401,
)

///|
let tenant_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
  "tenant",
  missing_status=400,
)

///|
let db_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
  "db_dsn",
)

///|
struct DemoLifecycle {
  name : String
  log : Array[String]
}

///|
impl @runtime.Lifecycle for DemoLifecycle with fn lifecycle_name(self) -> String {
  self.name
}

///|
impl @runtime.Lifecycle for DemoLifecycle with fn on_start(self) -> Unit raise {
  @async.pause()
  self.log.push("start:\{self.name}")
}

///|
impl @runtime.Lifecycle for DemoLifecycle with fn on_stop(self) -> Unit {
  @async.pause()
  self.log.push("stop:\{self.name}")
}

///|
struct DemoBundle {
  log : Array[String]
}

///|
impl @core.CapabilityBundle for DemoBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="demo_bundle", seed="v1")
}

///|
impl @core.CapabilityBundle for DemoBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  ignore(
    app
    .provide(db_key, "postgres://demo")
    .register_lifecycle(DemoLifecycle::{ name: "db", log: self.log, }),
  )
}

///|
async test "9-stage pipeline, Stage 1-2 route anchor, 404/405 global hooks, 308 redirect, and freeze" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=100L,
    step_micros=10L,
  )
  let traces : Array[@core.TraceSummary] = []
  let parse_called : Ref[Bool] = { val: false, }
  let app = @core.App::App(
      options=@core.AppOptions::AppOptions(strict_trailing_slash_redirect=true),
      clock~,
    )
    .on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
      let h = resp.headers.clone()
      h.set("x-global", "yes")
      { ..resp, headers: h, }
    })
    .on_parse(_ctx => parse_called.val = true)
    .on_trace(scope=@core.Scope::Global, summary => traces.push(summary))
    .get("/items", _ctx => @http.Response::text("ok"))

  // 404 does NOT invoke Parse and still runs root global MapResponse + Trace
  let r404 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/missing"),
  )
  assert_eq(r404.status, 404)
  assert_false(parse_called.val)
  assert_eq(r404.headers.get("x-global"), Some("yes"))
  assert_eq(traces.length(), 1)
  assert_eq(traces[0].status, 404)

  // 405 carries Allow header and does not invoke Parse
  let r405 = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/items"),
  )
  assert_eq(r405.status, 405)
  assert_true(r405.headers.get("allow").unwrap_or("").contains("GET"))
  assert_false(parse_called.val)

  // Strict trailing slash redirect returns 308 (preserving POST method)
  let r308 = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/items/?a=1"),
  )
  assert_eq(r308.status, 308)
  assert_eq(r308.headers.get("location"), Some("/items?a=1"))

  // Mutating app after first fetch raises AlreadyFrozen
  try app.get("/after", _ctx => @http.Response::text("nope")) catch {
    @core.AppBuildError::AlreadyFrozen(..) => ()
    other => fail("expected AlreadyFrozen, got \{Repr(other)}")
  } noraise {
    _ => fail("expected AlreadyFrozen")
  }
}

///|
async test "Body 3-state cache, with_query cache reuse, and 400/413/415/422 error matrix" {
  let read_count : Ref[Int32] = { val: 0, }
  let app = @core.App::App(
      options=@core.AppOptions::AppOptions(default_max_body_bytes=32L),
    )
    .post("/echo", ctx => {
      let b = ctx.bytes()
      let j = ctx.json()
      @http.Response::json({ "len": b.length(), "json": j })
    })
    .get(
      "/list",
      options=@core.RouteOptions::RouteOptions().with_query((None : ListQuery?)),
      ctx => {
        let q : ListQuery = ctx.query_as()
        @http.Response::json({ "page": q.page })
      },
    )
    .get("/users/:id", ctx => {
      let id : Int64 = ctx.param_as("id")
      @http.Response::json({ "id": @json.to_json(id) })
    })
    .post_typed("/users", status=201, (_ctx, body : CreateUserReq) => UserPublic::{
      id: 1L,
      name: body.name,
    })

  // Body 3-state: bytes() -> json() reads stream strictly once
  let chunks = @http.ByteStream::ByteStream(next_chunk=() => {
    if read_count.val == 0 {
      read_count.val = 1
      Some(b"{\"k\":1}")
    } else {
      None
    }
  })
  let h_json = @http.Headers::Headers(entries=[
    ("content-type", "application/json"),
  ])
  let r_echo = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=h_json,
      body=@http.Body::Stream(chunks),
    ),
  )
  assert_eq(r_echo.status, 200)
  assert_eq(read_count.val, 1)

  // 415 missing/wrong Content-Type
  let r415 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/users",
      body=@http.Body::Text("{\"name\":\"Alice\"}"),
    ),
  )
  assert_eq(r415.status, 415)

  // 413 exceeding 32-byte limit
  let r413 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/users",
      headers=h_json,
      body=@http.Body::Text(
        "{\"name\":\"this-string-is-definitely-longer-than-32-bytes\"}",
      ),
    ),
  )
  assert_eq(r413.status, 413)

  // 400 malformed JSON syntax
  let r400 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/users",
      headers=h_json,
      body=@http.Body::Text("{bad"),
    ),
  )
  assert_eq(r400.status, 400)

  // Unified 422: bad path param, bad query param, and invalid body schema
  let r422_path = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/users/abc"),
  )
  assert_eq(r422_path.status, 422)

  let r422_query = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/list?page=abc"),
  )
  assert_eq(r422_query.status, 422)

  let r422_body = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/users",
      headers=h_json,
      body=@http.Body::Text("{\"name\":\"a\"}"),
    ),
  )
  assert_eq(r422_body.status, 422)

  // Valid with_query reuse
  let r_list = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/list?page=3"),
  )
  assert_eq(r_list.status, 200)
  assert_eq(r_list.body.read_all_text(), "{\"page\":3}")
}

///|
async test "RFC 9457 ProblemDetails, HttpError loc~, NoContent 204, and cancel-safe queued SSE heartbeat" {
  let err = @core.HttpError::custom(
    status=409,
    code="CONFLICT",
    message="email taken",
    extensions=Map([
      ("field", Json::string("email")),
      ("type", Json::string("should-not-override")),
    ]),
  )
  let prod_json = err.to_problem(debug=false).to_json()
  guard prod_json is Object(pm) else { fail("expected object") }
  assert_eq(pm.get("type"), Some(Json::string("about:blank")))
  assert_eq(pm.get("field"), Some(Json::string("email")))
  assert_false(pm.contains("source_loc"))
  assert_false(pm.contains("instance"))

  let debug_json = err.to_problem(debug=true).to_json()
  guard debug_json is Object(dm) else { fail("expected object") }
  assert_true(dm.contains("source_loc"))

  // NoContent 204 & Context metadata merge
  let app = @core.App::App(
      options=@core.AppOptions::AppOptions(default_sse_heartbeat_ms=Some(25)),
    )
    .delete_typed("/users/:id", ctx => {
      ctx.set_header("x-deleted", "1")
      @schema.NoContent::{ }
    })
    .get("/stream", ctx => {
      let sent : Ref[Bool] = { val: false, }
      ctx.sse_events(() => {
        if sent.val {
          None
        } else {
          sent.val = true
          // Sleep longer than 25ms heartbeat to prove heartbeat does NOT cancel producer!
          @async.sleep(70)
          Some(@http.SseEvent::SseEvent(event="done", data="survived-ping"))
        }
      })
    })

  let r204 = app.fetch(
    @http.Request::Request(meth=@http.Method::Delete, url="/users/1"),
  )
  assert_eq(r204.status, 204)
  assert_false(r204.headers.has("content-type"))
  assert_eq(r204.headers.get("x-deleted"), Some("1"))
  assert_true(r204.body.is_empty())

  // Cancel-safe SSE heartbeat with live TaskGroup scheduler
  @async.with_task_group(group => {
    let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=task => {
      group.spawn_bg(no_wait=true, allow_failure=true, task)
    })
    let resp = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/stream"),
      exec_ctx~,
    )
    let chunks : Array[Bytes] = []
    match resp.body {
      @http.Body::Stream(s) =>
        for ;; {
          match (s.next_chunk)() {
            Some(c) => chunks.push(c)
            None => break
          }
        }
      _ => fail("expected stream body")
    }
    let has_ping = chunks.iter().any(c => c == b": ping\n\n")
    let has_data = chunks
      .iter()
      .any(c => c == b"event: done\ndata: survived-ping\n\n")
    assert_true(has_ping)
    assert_true(has_data)
  })
}

///|
async test "use_plugin deep-copy 6-item merge, require vs state, dedup, CapabilityBundle, and dual-track normalization" {
  // Reusable plugin mounted to two independent parent apps
  let auth_hits : Ref[Int32] = { val: 0, }
  let plugin = @core.App::App().on_before_handle(scope=@core.Scope::Scoped, ctx => {
    auth_hits.val = auth_hits.val + 1
    ctx.set(auth_key, "alice")
    None
  })

  let meta = @core.PluginMeta::PluginMeta(name="auth", seed="v1")
  let lifecycle_log : Array[String] = []
  let app1 = @core.App::App()
    .get("/public", ctx => {
      // Lexical snapshot: /public registered BEFORE plugin does NOT have auth_key
      ignore(ctx.require(auth_key))
      @http.Response::text("never")
    })
    .use_plugin(meta~, plugin)
    .use_plugin(meta~, plugin) // Dedup: mounted twice -> auth_hits increments only once per request
    .use_bundle(DemoBundle::{ log: lifecycle_log, })
    .get("/me", ctx => {
      let u = ctx.require(auth_key)
      let dsn = ctx.state(db_key)
      @http.Response::json({ "user": u, "dsn": dsn })
    })
    .get("/need-tenant", ctx => {
      let t = ctx.require(tenant_key)
      @http.Response::text(t)
    })
    // Dynamic route returning full entity with response_schema=UserPublic -> Track 2 strips password_hash!
    .get(
      "/safe-user",
      options=@core.RouteOptions::RouteOptions(
        response_schema=@schema.schema_of((None : UserPublic?)),
      ),
      ctx => {
        let entity : UserEntity = {
          id: 9L,
          name: "Bob",
          password_hash: "TOP_SECRET",
        }
        ctx.ok(entity)
      },
    )

  // Mount the SAME plugin instance onto a second parent app without cross-pollution
  let app2 = @core.App::App()
    .use_plugin(meta~, plugin)
    .get("/ping", ctx => @http.Response::text(ctx.require(auth_key)))

  // DuplicateProvider check
  try app2.provide(db_key, "a").provide(db_key, "b") catch {
    @core.AppBuildError::DuplicateProvider(key_name~, ..) =>
      assert_eq(key_name, "db_dsn")
    other => fail("expected DuplicateProvider, got \{Repr(other)}")
  } noraise {
    _ => fail("expected DuplicateProvider")
  }
  ignore(app2.provide(db_key, "c", allow_override=true))

  let r_pub = app1.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/public"),
  )
  assert_eq(r_pub.status, 401)
  assert_eq(auth_hits.val, 0)

  let r_me = app1.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/me"),
  )
  assert_eq(r_me.status, 200)
  assert_eq(auth_hits.val, 1)
  assert_eq(
    r_me.body.read_all_text(),
    "{\"user\":\"alice\",\"dsn\":\"postgres://demo\"}",
  )

  // Custom missing_status=400 on tenant_key
  let r_ten = app1.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/need-tenant"),
  )
  assert_eq(r_ten.status, 400)

  // Track 2 sanitization strips password_hash when entity schema_id != UserPublic
  let r_safe = app1.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/safe-user"),
  )
  assert_eq(r_safe.status, 200)
  let safe_text = r_safe.body.read_all_text()
  assert_false(safe_text.contains("TOP_SECRET"))
  assert_false(safe_text.contains("password_hash"))
  assert_true(safe_text.contains("Bob"))

  // Lifecycle start & reverse stop
  app1.start_lifecycles()
  app1.stop_lifecycles()
  assert_eq(lifecycle_log, ["start:db", "stop:db"])

  // Second app works cleanly
  let r2 = app2.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ping"),
  )
  assert_eq(r2.status, 200)
  assert_eq(r2.body.read_all_text(), "alice")
}

///|
async test "Context lazy containers preserve remote_addr fallback, overrides, headers, cookies, and LIFO cleanups" {
  let cleanup_order : Array[String] = []
  let custom_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "ciallo.remote_addr",
  )
  let app = @core.App::App()
    .get("/fast-remote", ctx => {
      // Reads remote_addr_key directly from env without allocating locals, while distinct key with same name stays None
      let ip = ctx.get(@core.remote_addr_key).unwrap_or("missing")
      let fake = ctx.get(custom_key).unwrap_or("none")
      @http.Response::text("\{ip}|\{fake}")
    })
    .get("/override-remote", ctx => {
      ctx.set(@core.remote_addr_key, "10.9.8.7")
      ctx.set_header("x-one", "a")
      ctx.append_header("x-one", "b")
      ctx.set_cookie(@http.Cookie::Cookie("c1", "v1"))
      ctx.on_cleanup(() => cleanup_order.push("first"))
      ctx.on_cleanup(() => cleanup_order.push("second"))
      let ip = ctx.require(@core.remote_addr_key)
      @http.Response::text(ip)
    })

  let env = @runtime.Env::Env().with_binding(
    @core.remote_addr_key, "203.0.113.5",
  )
  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/fast-remote"),
    env~,
  )
  assert_eq(r1.status, 200)
  assert_eq(r1.body.read_all_text(), "203.0.113.5|none")

  let r2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/override-remote"),
    env~,
  )
  assert_eq(r2.status, 200)
  assert_eq(r2.body.read_all_text(), "10.9.8.7")
  assert_eq(r2.headers.get_all("x-one"), ["a", "b"])
  assert_eq(r2.cookies.length(), 1)
  assert_eq(r2.cookies[0].name, "c1")
  assert_eq(cleanup_order, ["second", "first"])

  // Mutating ctx.params().values on an unmatched request MUST NOT leak across requests
  let seen_before : Array[Int32] = []
  let app_iso = @core.App::App().on_request(ctx => {
    let p = ctx.params()
    seen_before.push(p.values.length())
    p.values.push(("poison", "leaked"))
    None
  })
  let _ = app_iso.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/missing-1"),
  )
  let _ = app_iso.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/missing-2"),
  )
  assert_eq(seen_before, [0, 0])
}

///|
struct FallbackOnlyBundle {
  label : String
}

///|
impl @core.CapabilityBundle for FallbackOnlyBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ssr-fallback-only", seed="v1")
}

///|
impl @core.CapabilityBundle for FallbackOnlyBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  let label = self.label
  ignore(
    app.fallback(ctx => {
      let pat = ctx.route_pattern().unwrap_or("none")
      @http.Response::text("\{label}:\{ctx.request().url.path}:\{pat}")
    }),
  )
}

///|
async test "App::fallback handles root/unmatched routes while preserving 405, 204 OPTIONS, lexical hooks, and OpenAPI" {
  let trace_patterns : Array[String?] = []
  let hook_order : Array[String] = []
  let fb_plugin = @core.App::App()
    .on_before_handle(scope=@core.Scope::Local, _ctx => {
      hook_order.push("plugin_before")
      None
    })
    .fallback(ctx => {
      hook_order.push("fallback_handle")
      let pat = ctx.route_pattern().unwrap_or("none")
      if ctx.request().url.path == "/boom" {
        raise @core.HttpError::not_found("fallback boom")
      }
      @http.Response::text("fb:\{ctx.request().url.path}:\{pat}")
    })

  let app = @core.App::App()
    .on_before_handle(scope=@core.Scope::Global, _ctx => {
      hook_order.push("parent_before")
      None
    })
    .on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
      let h = resp.headers.clone()
      h.set("x-mapped", "1")
      { ..resp, headers: h, }
    })
    .on_trace(scope=@core.Scope::Global, summary => {
      trace_patterns.push(summary.pattern)
    })
    .post("/api/users", _ctx => @http.Response::text("created", status=201))
    .use_plugin(fb_plugin)

  // 1. Root path "/" hits fallback with inherited parent + plugin hooks
  let r_root = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/"),
  )
  assert_eq(r_root.status, 200)
  assert_eq(r_root.body.read_all_text(), "fb:/:<fallback>")
  assert_eq(r_root.headers.get("x-mapped"), Some("1"))
  debug_inspect(
    hook_order,
    content="[\"parent_before\", \"plugin_before\", \"fallback_handle\"]",
  )

  // 2. Deep unmatched path hits fallback
  let r_deep = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/posts/42"),
  )
  assert_eq(r_deep.status, 200)
  assert_eq(r_deep.body.read_all_text(), "fb:/posts/42:<fallback>")

  // 3. HEAD on unmatched path hits fallback and strips body while preserving UTF-8 Content-Length
  let r_head = app.fetch(
    @http.Request::Request(meth=@http.Method::Head, url="/"),
  )
  assert_eq(r_head.status, 200)
  assert_true(r_head.body.is_empty())
  assert_eq(r_head.headers.get("content-length"), Some("15"))

  // 4. GET on POST-only /api/users MUST return 405 (NOT enter fallback)
  let r_405 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/users"),
  )
  assert_eq(r_405.status, 405)
  assert_true(r_405.headers.get("allow").unwrap_or("").contains("POST"))

  // 5. OPTIONS on /api/users MUST return 204 with Allow header (NOT enter fallback)
  let r_opt = app.fetch(
    @http.Request::Request(meth=@http.Method::Options, url="/api/users"),
  )
  assert_eq(r_opt.status, 204)
  assert_true(r_opt.headers.get("allow").unwrap_or("").contains("POST"))

  // 6. Error raised inside fallback flows to RFC 9457 / OnError
  let r_boom = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/boom"),
  )
  assert_eq(r_boom.status, 404)

  // 7. Trace recorded "<fallback>" for fallback hits and None for 405/OPTIONS
  assert_eq(trace_patterns[0], Some("<fallback>"))
  assert_eq(trace_patterns[3], None)
  assert_eq(trace_patterns[4], None)

  // 8. Fallback MUST NOT pollute OpenAPI document
  let doc = app.openapi_document(
    @openapi.OpenApiInfo::OpenApiInfo(title="Fallback Test", version="1.0.0"),
  )
  assert_eq(doc.operations.length(), 1)
  assert_eq(doc.operations[0].path, "/api/users")

  // 9. DuplicateFallback & allow_override & frozen guard & bundle dedup
  let dup_app = @core.App::App().fallback(_ctx => @http.Response::text("v1"))
  try dup_app.fallback(_ctx => @http.Response::text("v2")) catch {
    @core.AppBuildError::DuplicateFallback(loc~) => assert_true(loc is Some(_))
    other => fail("expected DuplicateFallback, got \{Repr(other)}")
  } noraise {
    _ => fail("expected DuplicateFallback")
  }
  ignore(
    dup_app.fallback(allow_override=true, _ctx => @http.Response::text("v2")),
  )
  let r_v2 = dup_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/any"),
  )
  assert_eq(r_v2.body.read_all_text(), "v2")
  // AlreadyFrozen after fetch
  try
    dup_app.fallback(allow_override=true, _ctx => @http.Response::text("v3"))
  catch {
    @core.AppBuildError::AlreadyFrozen(..) => ()
    other => fail("expected AlreadyFrozen, got \{Repr(other)}")
  } noraise {
    _ => fail("expected AlreadyFrozen")
  }

  // Plugin conflict rolls back cleanly without mutating parent routes
  let parent = @core.App::App()
    .get("/keep", _ctx => @http.Response::text("ok"))
    .fallback(_ctx => @http.Response::text("parent-fb"))
  let conflict_plugin = @core.App::App()
    .get("/should-rollback", _ctx => @http.Response::text("no"))
    .fallback(_ctx => @http.Response::text("child-fb"))
  try parent.use_plugin(conflict_plugin) catch {
    @core.AppBuildError::DuplicateFallback(..) => ()
    other => fail("expected DuplicateFallback, got \{Repr(other)}")
  } noraise {
    _ => fail("expected DuplicateFallback")
  }
  let r_rb = parent.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/should-rollback"),
  )
  assert_eq(r_rb.body.read_all_text(), "parent-fb")

  // Plugin with allow_override=true cleanly replaces parent fallback
  let override_parent = @core.App::App().fallback(_ctx => {
    @http.Response::text("old-fb")
  })
  let override_plugin = @core.App::App().fallback(allow_override=true, _ctx => {
    @http.Response::text("new-plugin-fb")
  })
  ignore(override_parent.use_plugin(override_plugin))
  let r_ov = override_parent.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/any-page"),
  )
  assert_eq(r_ov.body.read_all_text(), "new-plugin-fb")

  // Fallback-only CapabilityBundle deduplicates cleanly via PluginMeta
  let bundle_app = @core.App::App()
    .use_bundle(FallbackOnlyBundle::{ label: "ssr", })
    .use_bundle(FallbackOnlyBundle::{ label: "ssr-dup", })
  let r_b = bundle_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/page"),
  )
  assert_eq(r_b.body.read_all_text(), "ssr:/page:<fallback>")
}

///|
async test "Custom ErrorMapper preserves pre-error headers and cookies without clobbering status or applying route schema" {
  let sess_cookie = @http.Cookie::Cookie(
    "ciallo_sid",
    "renewed-xyz",
    options=@http.CookieOptions::CookieOptions(path="/", http_only=true),
  )
  let app = @core.App::App()
    .on_request(ctx => {
      ctx.set_header("x-request-id", "req-err-99")
      ctx.set_cookie(sess_cookie)
      None
    })
    .on_error((_ctx, err) => {
      match err {
        @core.HttpError::NotFound(_, ..) => {
          let h = @http.Headers::Headers()
          h.set("content-type", "text/html; charset=utf-8")
          Some(
            @http.Response::text("<h1>Custom 404</h1>", status=404, headers=h),
          )
        }
        @core.HttpError::InternalError(_, ..) => {
          let h = @http.Headers::Headers()
          h.set("content-type", "text/html; charset=utf-8")
          Some(
            @http.Response::text("<h1>Custom 500</h1>", status=500, headers=h),
          )
        }
        _ => None
      }
    })
    .get_typed(
      "/fail-500",
      options=@core.RouteOptions::RouteOptions(allow_sparse_fields=true),
      ctx => {
        // Stale status override set before raising MUST NOT overwrite ErrorMapper's 500
        ctx.status(201)
        raise @core.HttpError::internal("db down")
        UserPublic::{ id: 1L, name: "never", }
      },
    )
    .get("/unrecovered-400", ctx => {
      ctx.status(201)
      raise @core.HttpError::bad_request("bad input")
      @http.Response::text("never")
    })

  // 1. Custom 404 HTML page retains X-Request-Id and Session Cookie
  let r404 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/no-such-page"),
  )
  assert_eq(r404.status, 404)
  assert_eq(r404.headers.get("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(r404.headers.get("x-request-id"), Some("req-err-99"))
  assert_eq(r404.cookies.length(), 1)
  assert_eq(r404.cookies[0].name, "ciallo_sid")
  assert_eq(r404.cookies[0].value, "renewed-xyz")
  assert_eq(r404.body.read_all_text(), "<h1>Custom 404</h1>")

  // 2. Custom 500 HTML page retains metadata, keeps status=500, and skips FieldMask/response_schema
  let r500 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/fail-500?fields=name"),
  )
  assert_eq(r500.status, 500)
  assert_eq(r500.headers.get("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(r500.headers.get("x-request-id"), Some("req-err-99"))
  assert_eq(r500.cookies.length(), 1)
  assert_eq(r500.cookies[0].value, "renewed-xyz")
  assert_eq(r500.body.read_all_text(), "<h1>Custom 500</h1>")

  // 3. Unrecovered error falls back to RFC 9457 without applying ctx metadata/status
  let r400 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/unrecovered-400"),
  )
  assert_eq(r400.status, 400)
  assert_eq(r400.headers.get("x-request-id"), None)
  assert_eq(r400.cookies.length(), 0)

  // 4. Error raised during Stage 7 map_response recovered by ErrorMapper also preserves metadata
  let map_err_app = @core.App::App()
    .on_request(ctx => {
      ctx.set_header("x-request-id", "req-map-err")
      ctx.set_cookie(sess_cookie)
      None
    })
    .on_map_response((_ctx, _resp) => {
      raise @core.HttpError::internal("map hook exploded")
    })
    .on_error((_ctx, _err) => {
      let h = @http.Headers::Headers()
      h.set("content-type", "text/html; charset=utf-8")
      Some(@http.Response::text("<h1>Map 500</h1>", status=500, headers=h))
    })
    .get("/ok", ctx => {
      ctx.status(201)
      @http.Response::text("ok")
    })
  let r_map = map_err_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ok"),
  )
  assert_eq(r_map.status, 500)
  assert_eq(r_map.headers.get("x-request-id"), Some("req-map-err"))
  assert_eq(r_map.cookies.length(), 1)
  assert_eq(r_map.cookies[0].value, "renewed-xyz")
  assert_eq(r_map.body.read_all_text(), "<h1>Map 500</h1>")

  // 5. 3-layer chronological precedence: pre-error ctx < ErrorMapper resp < in-mapper ctx
  let csrf_cookie = @http.Cookie::Cookie(
    "csrf_tok",
    "tok-1",
    options=@http.CookieOptions::CookieOptions(path="/"),
  )
  let clear_sid = @http.Cookie::Cookie(
    "ciallo_sid",
    "",
    options=@http.CookieOptions::CookieOptions(path="/", max_age=0L),
  )
  let prec_app = @core.App::App()
    .on_request(ctx => {
      ctx.set_header("x-request-id", "req-prec")
      ctx.set_header("cache-control", "public, max-age=3600")
      ctx.set_header("content-type", "application/json")
      ctx.set_cookie(sess_cookie)
      ctx.set_cookie(csrf_cookie)
      None
    })
    .on_error((ctx, _err) => {
      ctx.status(503)
      ctx.set_header("x-mapper-ctx", "from-mapper")
      ctx.set_cookie(@http.Cookie::Cookie("err_flag", "1"))
      let h = @http.Headers::Headers()
      h.set("content-type", "text/html; charset=utf-8")
      h.set("cache-control", "no-store")
      Some(
        @http.Response::text("<h1>503</h1>", status=500, headers=h).set_cookie(
          clear_sid,
        ),
      )
    })
    .get("/prec", ctx => {
      ctx.remove_header("content-type")
      raise @core.HttpError::internal("boom")
      @http.Response::text("never")
    })
  let r_prec = prec_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/prec"),
  )
  assert_eq(r_prec.status, 503)
  assert_eq(
    r_prec.headers.get("content-type"),
    Some("text/html; charset=utf-8"),
  )
  assert_eq(r_prec.headers.get("cache-control"), Some("no-store"))
  assert_eq(r_prec.headers.get("x-request-id"), Some("req-prec"))
  assert_eq(r_prec.headers.get("x-mapper-ctx"), Some("from-mapper"))
  assert_eq(r_prec.cookies.length(), 3)
  assert_eq(r_prec.cookies[0].name, "ciallo_sid")
  assert_eq(r_prec.cookies[0].value, "")
  assert_eq(r_prec.cookies[0].max_age, Some(0L))
  assert_eq(r_prec.cookies[1].name, "csrf_tok")
  assert_eq(r_prec.cookies[1].value, "tok-1")
  assert_eq(r_prec.cookies[2].name, "err_flag")
  assert_eq(r_prec.cookies[2].value, "1")
}

///|
async test "Abandoned Body::stream_with_cleanup is cancelled when AfterHandle or MapResponse hooks raise" {
  // 1. AfterHandle error cancels abandoned stream from fallback/handler
  let after_cleanups : Ref[Int32] = { val: 0, }
  let after_app = @core.App::App()
    .on_after_handle((_ctx, _resp) => {
      raise @core.HttpError::internal("after_handle failed")
    })
    .fallback(_ctx => {
      let body = @http.Body::stream_with_cleanup(
        @http.ByteStream::from_chunks([b"chunk1", b"chunk2"]),
        () => after_cleanups.val = after_cleanups.val + 1,
      )
      @http.Response::Response(status=200, body~)
    })
  let r1 = after_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/stream-after"),
  )
  assert_eq(r1.status, 500)
  assert_eq(after_cleanups.val, 1)

  // 2. MapResponse error cancels abandoned stream from route
  let map_cleanups : Ref[Int32] = { val: 0, }
  let map_app = @core.App::App()
    .on_map_response((_ctx, _resp) => {
      raise @core.HttpError::internal("map_response failed")
    })
    .get("/stream-map", _ctx => {
      let body = @http.Body::stream_with_cleanup(
        @http.ByteStream::from_chunks([b"chunk1"]),
        () => map_cleanups.val = map_cleanups.val + 1,
      )
      @http.Response::Response(status=200, body~)
    })
  let r2 = map_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/stream-map"),
  )
  assert_eq(r2.status, 500)
  assert_eq(map_cleanups.val, 1)
}

///|
async test "CORE-01: strict_trailing_slash_redirect collapses leading slashes to prevent open redirect" {
  let app = @core.App::App(
    options=@core.AppOptions::AppOptions(strict_trailing_slash_redirect=true),
  ).get("/users", _ctx => @http.Response::text("ok"))
  let r_open = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="//evil.com/phish/?x=1"),
  )
  assert_eq(r_open.status, 308)
  assert_eq(r_open.headers.get("location"), Some("/evil.com/phish?x=1"))

  let r_slashes = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="///"),
  )
  assert_eq(r_slashes.status, 308)
  assert_eq(r_slashes.headers.get("location"), Some("/"))

  // Backslash and ASCII control chars (e.g. `/\evil.com/`, `/\t/evil.com/`) must NEVER emit 308 open redirect
  let r_bs = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/\\evil.com/"),
  )
  assert_not_eq(r_bs.status, 308)
  assert_eq(r_bs.headers.get("location"), None)

  let r_tab = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/\t/evil.com/"),
  )
  assert_not_eq(r_tab.status, 308)
  assert_eq(r_tab.headers.get("location"), None)
}
