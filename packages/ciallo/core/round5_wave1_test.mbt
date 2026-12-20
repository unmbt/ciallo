///|
priv struct TestLifecycle {
  name : String
  deps : Array[String]
  events : Array[String]
  fail_start : Bool
  fail_bg : Bool
}

///|
priv suberror BgBoom {
  BgBoom(String)
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn lifecycle_name(self) -> String {
  self.name
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn depends_on(self) -> Array[
  String,
] {
  self.deps
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn on_start(self) -> Unit {
  if self.fail_start {
    raise BgBoom("start failed: \{self.name}")
  }
  self.events.push("start:\{self.name}")
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn on_stop(self) -> Unit {
  self.events.push("stop:\{self.name}")
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn run_background(self) -> Unit {
  if self.fail_bg {
    raise BgBoom("bg failed: \{self.name}")
  }
}

///|
async test "R5 TASK-01: App::mount is not intercepted by parent 405 and merges Allow header" {
  let child = @core.App::App()
    .post("/users", _ctx => @http.Response::text("child-post-users"))
    .get("/only-child", _ctx => @http.Response::text("only-child"))
  let app = @core.App::App()
    .get("/sub/users", _ctx => @http.Response::text("parent-get-users"))
    .get("/parent-only", _ctx => @http.Response::text("parent-only"))
    .mount("/sub", child)
    .fallback(_ctx => @http.Response::text("fallback", status=200))

  // Parent route wins for GET /sub/users
  let r_get = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/sub/users",
    ),
  )
  assert_eq(r_get.status, 200)
  assert_eq(r_get.body.read_all_text(), "parent-get-users")

  // Child route is reached for POST /sub/users (not blocked by parent's 405!)
  let r_post = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/sub/users",
    ),
  )
  assert_eq(r_post.status, 200)
  assert_eq(r_post.body.read_all_text(), "child-post-users")

  // Unmatched method on shared path returns 405 with merged Allow (GET + POST)
  let r_del = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Delete,
      url="http://localhost/sub/users",
    ),
  )
  assert_eq(r_del.status, 405)
  let allow_del = r_del.headers.get("allow").unwrap_or("")
  assert_true(allow_del.contains("GET"))
  assert_true(allow_del.contains("POST"))

  // OPTIONS on shared path returns 204 with merged Allow
  let r_opt = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Options,
      url="http://localhost/sub/users",
    ),
  )
  assert_eq(r_opt.status, 204)
  let allow_opt = r_opt.headers.get("allow").unwrap_or("")
  assert_true(allow_opt.contains("GET"))
  assert_true(allow_opt.contains("POST"))

  // Parent-only path still returns 405 (does not hit fallback)
  let r_parent_405 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/parent-only",
    ),
  )
  assert_eq(r_parent_405.status, 405)

  // Completely unknown path hits fallback
  let r_fb = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/unknown",
    ),
  )
  assert_eq(r_fb.status, 200)
  assert_eq(r_fb.body.read_all_text(), "fallback")
}

///|
async test "R5 TASK-02: on_background_error observes background failures and start_lifecycles rolls back on failure" {
  let events : Array[String] = []
  let errors : Array[String] = []
  let app = @core.App::App()
    .register_lifecycle({
      name: "bg-crash",
      deps: [],
      events,
      fail_start: false,
      fail_bg: true,
    })
    .on_background_error((lname, _err) => errors.push(lname))
  @async.with_task_group(group => {
    app.start_lifecycles(group~)
    @async.sleep(20)
  })
  assert_eq(errors, ["bg-crash"])

  // Partial start_lifecycles failure rolls back already-started lifecycles in reverse order
  let rb_events : Array[String] = []
  let rb_app = @core.App::App()
    .register_lifecycle({
      name: "a",
      deps: [],
      events: rb_events,
      fail_start: false,
      fail_bg: false,
    })
    .register_lifecycle({
      name: "b",
      deps: ["a"],
      events: rb_events,
      fail_start: false,
      fail_bg: false,
    })
    .register_lifecycle({
      name: "c",
      deps: ["b"],
      events: rb_events,
      fail_start: true,
      fail_bg: false,
    })
  let failed = try {
    rb_app.start_lifecycles()
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  assert_eq(rb_events, ["start:a", "start:b", "stop:b", "stop:a"])
}

///|
async test "R5 TASK-05: Stage 7 FieldMask after AfterHandle mutation projects and redacts cleanly; OpenApiDocsBundle fails fast at freeze" {
  let resp_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::string()),
    @schema.ObjectField::ObjectField("name", @schema.SchemaNode::string()),
  ])
  let app = @core.App::App()
    .on_after_handle((_ctx, resp) => {
      // Replace Stage 5 body with a new string containing an extra secret field
      ..resp,
      body: @http.Body::Text(
        "{\"id\":\"1\",\"name\":\"alice\",\"secret\":\"leak\"}",
      ),
    })
    .get(
      "/user",
      options=@core.RouteOptions::RouteOptions(
        response_schema=resp_schema,
        allow_sparse_fields=true,
      ),
      ctx => {
        ctx.ok(
          Json::object(
            Map([("id", Json::string("1")), ("name", Json::string("orig"))]),
          ),
        )
      },
    )
  let r = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/user?fields=id,secret",
    ),
  )
  assert_eq(r.status, 200)
  // `secret` must be redacted by response_schema intersection and `name` pruned by FieldMask
  assert_eq(r.body.read_all_text(), "{\"id\":\"1\"}")

  // OpenApiDocsBundle fails fast in App::freeze() on DuplicateOperationId
  let info = @openapi.OpenApiInfo::OpenApiInfo(title="Dup", version="1.0.0")
  let dup_app = @core.App::App()
    .use_bundle(
      @core.OpenApiDocsBundle::OpenApiDocsBundle(
        options=@core.OpenApiDocsOptions::OpenApiDocsOptions(info~),
      ),
    )
    .get(
      "/a",
      options=@core.RouteOptions::RouteOptions(operation_id="sameOp"),
      ctx => ctx.text_response("a"),
    )
    .get(
      "/b",
      options=@core.RouteOptions::RouteOptions(operation_id="sameOp"),
      ctx => ctx.text_response("b"),
    )
  let caught_dup = try {
    ignore(dup_app.freeze())
    false
  } catch {
    @core.AppBuildError::DuplicateOperationId(operation_id~, ..) =>
      operation_id == "sameOp"
    _ => false
  }
  assert_true(caught_dup)
}

///|
async test "R5 TASK-07: Lifecycle topological depends_on sorts start/stop order and detects cycles at freeze" {
  let events : Array[String] = []
  let app = @core.App::App()
    .register_lifecycle({
      name: "worker",
      deps: ["db", "redis"],
      events,
      fail_start: false,
      fail_bg: false,
    })
    .register_lifecycle({
      name: "redis",
      deps: ["config"],
      events,
      fail_start: false,
      fail_bg: false,
    })
    .register_lifecycle({
      name: "db",
      deps: ["config"],
      events,
      fail_start: false,
      fail_bg: false,
    })
    .register_lifecycle({
      name: "config",
      deps: [],
      events,
      fail_start: false,
      fail_bg: false,
    })
  ignore(app.freeze())
  app.start_lifecycles()
  app.stop_lifecycles()
  // Stable Kahn order: config -> redis (registered before db) -> db -> worker
  assert_eq(events, [
    "start:config", "start:redis", "start:db", "start:worker", "stop:worker", "stop:db",
    "stop:redis", "stop:config",
  ])

  // Cycle detection at freeze()
  let cyc_events : Array[String] = []
  let cyc_app = @core.App::App()
    .register_lifecycle({
      name: "a",
      deps: ["b"],
      events: cyc_events,
      fail_start: false,
      fail_bg: false,
    })
    .register_lifecycle({
      name: "b",
      deps: ["a"],
      events: cyc_events,
      fail_start: false,
      fail_bg: false,
    })
  let caught_cycle = try {
    ignore(cyc_app.freeze())
    false
  } catch {
    @core.AppBuildError::LifecycleCycle(cycle~, ..) =>
      cycle.contains("a") && cycle.contains("b")
    _ => false
  }
  assert_true(caught_cycle)

  // Missing dependency rejected at freeze()
  let missing_app = @core.App::App().register_lifecycle({
    name: "svc",
    deps: ["nonexistent"],
    events: cyc_events,
    fail_start: false,
    fail_bg: false,
  })
  let caught_missing = try {
    ignore(missing_app.freeze())
    false
  } catch {
    @core.AppBuildError::MissingLifecycleDependency(lifecycle~, dependency~, ..) =>
      lifecycle == "svc" && dependency == "nonexistent"
    _ => false
  }
  assert_true(caught_missing)

  // Mounted child lifecycle depending on parent lifecycle must succeed during parent.freeze()
  let m_events : Array[String] = []
  let mounted_child = @core.App::App()
    .register_lifecycle({
      name: "child-worker",
      deps: ["parent-db"],
      events: m_events,
      fail_start: false,
      fail_bg: false,
    })
    .get("/ping", _ctx => @http.Response::text("ok"))
  let mounted_parent = @core.App::App()
    .register_lifecycle({
      name: "parent-db",
      deps: [],
      events: m_events,
      fail_start: false,
      fail_bg: false,
    })
    .mount("/sub", mounted_child)
  ignore(mounted_parent.freeze())
  mounted_parent.start_lifecycles()
  mounted_parent.stop_lifecycles()
  assert_eq(m_events, [
    "start:parent-db", "start:child-worker", "stop:child-worker", "stop:parent-db",
  ])
}
