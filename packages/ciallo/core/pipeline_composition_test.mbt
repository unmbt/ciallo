///|
async test "App::freeze merges deferred Scope::Global hooks without duplicating or leaking Local hooks" {
  let events : Array[String] = []
  let app = @core.App::App()
    .on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
      events.push("global-before")
      let h = resp.headers.clone()
      h.set("x-global-before", "1")
      { ..resp, headers: h, }
    })
    .get("/early", _ctx => @http.Response::text("early"))
    .get("/early-fail", _ctx => {
      raise @core.HttpError::BadRequest("boom", loc=None)
      @http.Response::empty()
    })
    .on_map_response(scope=@core.Scope::Local, (_ctx, resp) => {
      events.push("local-after")
      let h = resp.headers.clone()
      h.set("x-local-after", "1")
      { ..resp, headers: h, }
    })
    .on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
      events.push("global-after")
      let h = resp.headers.clone()
      h.set("x-global-after", "1")
      { ..resp, headers: h, }
    })
    .on_error(scope=@core.Scope::Global, (_ctx, _err) => {
      Some(@http.Response::text("global-err-handled", status=418))
    })
    .get("/late", _ctx => @http.Response::text("late"))

  let r_early = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/early"),
  )
  assert_eq(r_early.status, 200)
  assert_eq(r_early.headers.get("x-global-before"), Some("1"))
  assert_eq(r_early.headers.get("x-global-after"), Some("1"))
  // Local hook registered after /early must NOT retroactively apply to /early
  assert_eq(r_early.headers.get("x-local-after"), None)
  // Global hook registered before /early must NOT run twice
  assert_eq(events, ["global-before", "global-after"])

  events.clear()
  let r_late = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/late"),
  )
  assert_eq(r_late.status, 200)
  assert_eq(r_late.headers.get("x-local-after"), Some("1"))
  assert_eq(events, ["global-before", "local-after", "global-after"])

  let r_fail = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/early-fail"),
  )
  assert_eq(r_fail.status, 418)
  assert_eq(r_fail.body.read_all_text(), "global-err-handled")
}

///|
async test "AroundHook executes in onion order and supports async rollback on handler error" {
  let trace : Array[String] = []
  let tx_log : Array[String] = []
  let app = @core.App::App()
    .on_around(scope=@core.Scope::Global, (ctx, next) => {
      trace.push("outer:before")
      let resp = next(ctx)
      trace.push("outer:after")
      let h = resp.headers.clone()
      h.set("x-wrapped", "outer")
      { ..resp, headers: h, }
    })
    .get(
      "/tx-ok",
      options=@core.RouteOptions::RouteOptions(around=[
        (ctx, next) => {
          trace.push("inner:before")
          tx_log.push("BEGIN")
          errdefer tx_log.push("ROLLBACK")
          let r = next(ctx)
          tx_log.push("COMMIT")
          trace.push("inner:after")
          r
        },
      ]),
      _ctx => {
        trace.push("handler")
        @http.Response::text("committed")
      },
    )
    .get(
      "/tx-fail",
      options=@core.RouteOptions::RouteOptions(around=[
        (ctx, next) => {
          tx_log.push("BEGIN")
          errdefer tx_log.push("ROLLBACK")
          let r = next(ctx)
          tx_log.push("COMMIT")
          r
        },
      ]),
      _ctx => {
        raise @core.HttpError::BadRequest("conflict", loc=None)
        @http.Response::empty()
      },
    )

  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/tx-ok"),
  )
  assert_eq(r1.status, 200)
  assert_eq(r1.body.read_all_text(), "committed")
  assert_eq(r1.headers.get("x-wrapped"), Some("outer"))
  assert_eq(trace, [
    "outer:before", "inner:before", "handler", "inner:after", "outer:after",
  ])
  assert_eq(tx_log, ["BEGIN", "COMMIT"])

  tx_log.clear()
  let r2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/tx-fail"),
  )
  assert_eq(r2.status, 400)
  assert_eq(tx_log, ["BEGIN", "ROLLBACK"])
}

///|
async test "guard_group scopes on_request to segment prefix and rejects prefixless on_request" {
  let app = @core.App::App()
    .guard_group(prefix="/admin", sub => {
      ignore(
        sub
        .on_request(ctx => {
          match ctx.header("x-admin") {
            Some("yes") => None
            _ => Some(@http.Response::text("blocked", status=403))
          }
        })
        .get("/panel", _ctx => @http.Response::text("secret-panel")),
      )
    })
    .get("/public", _ctx => @http.Response::text("open"))
    .get("/administrator", _ctx => @http.Response::text("not-admin-prefix"))

  let r_pub = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/public"),
  )
  assert_eq(r_pub.status, 200)
  assert_eq(r_pub.body.read_all_text(), "open")

  // Segment boundary: /administrator must not trigger /admin guard
  let r_sib = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/administrator"),
  )
  assert_eq(r_sib.status, 200)
  assert_eq(r_sib.body.read_all_text(), "not-admin-prefix")

  let r_denied = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/admin/panel"),
  )
  assert_eq(r_denied.status, 403)

  let ok_headers = @http.Headers::Headers()
  ok_headers.set("x-admin", "yes")
  let r_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/admin/panel",
      headers=ok_headers,
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_eq(r_ok.body.read_all_text(), "secret-panel")

  // Prefixless guard_group must reject Stage 1 on_request
  let rejected = try {
    ignore(
      @core.App::App().guard_group(sub => ignore(sub.on_request(_ctx => None))),
    )
    false
  } catch {
    @core.AppBuildError::InvalidGuardConfig(..) => true
    _ => false
  }
  assert_true(rejected)
}

///|
async test "App::mount strips prefix with longest-prefix priority, inherits global hooks, and exposes OpenAPI" {
  let v2 = @core.App::App()
    .get("/", _ctx => @http.Response::text("v2-root"))
    .get("/users/:id", ctx => {
      let id = ctx.param("id").unwrap_or("")
      let q = ctx.query("q").unwrap_or("")
      @http.Response::text("v2:\{id}:\{q}")
    })
    .fallback(_ctx => @http.Response::text("v2-fallback", status=404))

  let v2_beta = @core.App::App().get("/info", _ctx => {
    @http.Response::text("beta-info")
  })

  let root = @core.App::App()
    .get("/v20/other", _ctx => @http.Response::text("v20-other"))
    .mount("/v2", v2)
    .mount("/v2/beta", v2_beta)
    .on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
      let h = resp.headers.clone()
      h.set("x-root", "applied")
      { ..resp, headers: h, }
    })

  let r_root = root.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/v2"),
  )
  assert_eq(r_root.status, 200)
  assert_eq(r_root.body.read_all_text(), "v2-root")
  assert_eq(r_root.headers.get("x-root"), Some("applied"))

  let r_user = root.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/v2/users/42?q=hi"),
  )
  assert_eq(r_user.status, 200)
  assert_eq(r_user.body.read_all_text(), "v2:42:hi")

  let r_beta = root.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/v2/beta/info"),
  )
  assert_eq(r_beta.status, 200)
  assert_eq(r_beta.body.read_all_text(), "beta-info")

  let r_fb = root.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/v2/missing"),
  )
  assert_eq(r_fb.status, 404)
  assert_eq(r_fb.body.read_all_text(), "v2-fallback")

  let r_v20 = root.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/v20/other"),
  )
  assert_eq(r_v20.status, 200)
  assert_eq(r_v20.body.read_all_text(), "v20-other")

  let doc = root.openapi_document(
    @openapi.OpenApiInfo::OpenApiInfo(title="Mount API", version="1.0.0"),
  )
  let rendered = doc.to_json().stringify()
  assert_true(rendered.contains("\"/v2/users/{id}\""))
  assert_true(rendered.contains("\"/v2/beta/info\""))
}

///|
async test "Context::get_state resolves locals -> app providers -> env bindings uniformly" {
  let host_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "host.binding",
  )
  let prov_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "app.provider",
  )
  let app = @core.App::App()
    .provide(prov_key, "from-provider")
    .get("/state", ctx => {
      let a = ctx.get_state(host_key).unwrap_or("none")
      let b = ctx.get_state(prov_key).unwrap_or("none")
      let c = ctx.get(host_key).unwrap_or("none")
      @http.Response::text("\{a}|\{b}|\{c}")
    })
    .get("/override", ctx => {
      ctx.set(prov_key, "from-local")
      @http.Response::text(ctx.state(prov_key))
    })

  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(host_key, "from-env")
    .bind(prov_key, "shadowed-by-provider")
    .build()

  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/state"),
    env~,
  )
  assert_eq(r1.body.read_all_text(), "from-env|from-provider|from-env")

  let r2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/override"),
    env~,
  )
  assert_eq(r2.body.read_all_text(), "from-local")
}

///|
async test "App::ws hides from OpenAPI, rejects missing adapter slot with 501, and defers cleanups" {
  let cleaned : Ref[Bool] = { val: false, }
  let app = @core.App::App()
    .on_before_handle(ctx => {
      ctx.on_cleanup(() => cleaned.val = true)
      None
    })
    .ws("/chat", (_ctx, _peer) => ())
    .get("/health", _ctx => @http.Response::text("ok"))

  let doc = app.openapi_document(
    @openapi.OpenApiInfo::OpenApiInfo(title="WS API", version="1.0.0"),
  )
  let rendered = doc.to_json().stringify()
  assert_false(rendered.contains("\"/chat\""))
  assert_true(rendered.contains("\"/health\""))

  // Missing ws_upgrade_slot_key returns 501
  let h = @http.Headers::Headers()
  h.set("upgrade", "h2c, WebSocket")
  let r501 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/chat", headers=h),
  )
  assert_eq(r501.status, 501)
  assert_true(cleaned.val)

  // With ws_upgrade_slot_key, cleanup is deferred until after WsHandler runs
  cleaned.val = false
  let slot = @runtime.WsUpgradeSlot::WsUpgradeSlot()
  let env = @runtime.Env::Env().with_binding(@runtime.ws_upgrade_slot_key, slot)
  let r101 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/chat", headers=h),
    env~,
  )
  assert_eq(r101.status, 101)
  assert_false(cleaned.val)
  assert_true(slot.take() is Some(_))
}

///|
async test "Diamond use_plugin deduplicates hooks, App::mount forwards buffered streams, and prefixed guard_group re-prefixes on_request" {
  // 1. Diamond plugin deduplication
  let hits : Ref[Int32] = { val: 0, }
  let meta = @core.PluginMeta::PluginMeta(name="shared-counter")
  let shared = @core.App::App().on_before_handle(scope=Global, _ctx => {
    hits.val += 1
    None
  })
  let branch_a = @core.App::App()
    .use_plugin(shared, meta~)
    .get("/a", _ctx => @http.Response::text("a"))
  let root = @core.App::App()
    .use_plugin(shared, meta~)
    .use_plugin(branch_a)
    .get("/b", _ctx => @http.Response::text("b"))

  ignore(root.fetch(@http.Request::Request(meth=@http.Method::Get, url="/a")))
  assert_eq(hits.val, 1)
  ignore(root.fetch(@http.Request::Request(meth=@http.Method::Get, url="/b")))
  assert_eq(hits.val, 2)

  // 2. App::mount forwards buffered Body::Stream cleanly after parent hook reads ctx.bytes()
  let child = @core.App::App().post("/echo", ctx => {
    @http.Response::text(ctx.text())
  })
  let parent = @core.App::App()
    .on_before_handle(scope=Global, ctx => {
      ignore(ctx.bytes())
      None
    })
    .mount("/v2", child)
  let stream_req = @http.Request::Request(
    meth=@http.Method::Post,
    url="/v2/echo",
    body=@http.Body::Stream(
      @http.ByteStream::from_chunks([b"hello-", b"stream"]),
    ),
  )
  let r_stream = parent.fetch(stream_req)
  assert_eq(r_stream.status, 200)
  assert_eq(r_stream.body.read_all_text(), "hello-stream")

  // 3. guard_group on_request inside plugin later mounted under prefixed parent
  let admin_plugin = @core.App::App().guard_group(prefix="/admin", sub => {
    ignore(
      sub
      .on_request(ctx => {
        if ctx.header("x-admin") == Some("1") {
          None
        } else {
          Some(@http.Response::text("blocked", status=403))
        }
      })
      .get("/panel", _ctx => @http.Response::text("panel")),
    )
  })
  let api_app = @core.App::App(prefix="/api")
    .use_plugin(admin_plugin)
    .get("/public", _ctx => @http.Response::text("pub"))

  let r_pub = api_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/public"),
  )
  assert_eq(r_pub.status, 200)
  let r_blocked = api_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/admin/panel"),
  )
  assert_eq(r_blocked.status, 403)
  let h_ok = @http.Headers::Headers()
  h_ok.set("x-admin", "1")
  let r_ok = api_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/api/admin/panel",
      headers=h_ok,
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_eq(r_ok.body.read_all_text(), "panel")

  // 4. Context::multipart_reader auto-registers cleanup cancelling upstream stream on early return
  let mp_cleaned : Ref[Bool] = { val: false, }
  let mp_app = @core.App::App().post("/up", ctx => {
    let reader = ctx.multipart_reader()
    ignore(reader.next_part())
    @http.Response::text("early-ok")
  })
  let mp_hdrs = @http.Headers::Headers()
  mp_hdrs.set("content-type", "multipart/form-data; boundary=bnd")
  let mp_stream = @http.ByteStream::from_chunks([
    b"--bnd\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\n12345\r\n--bnd\r\nContent-Disposition: form-data; name=\"b\"\r\n\r\n67890\r\n--bnd--\r\n",
  ]).with_cleanup(() => mp_cleaned.val = true)
  let mp_resp = mp_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/up",
      headers=mp_hdrs,
      body=@http.Body::Stream(mp_stream),
    ),
  )
  assert_eq(mp_resp.status, 200)
  assert_true(mp_cleaned.val)
}

///|
priv struct MountedDummyWsPeer {}

///|
impl @runtime.WsPeer for MountedDummyWsPeer with fn recv(_self) -> @http.WsMessage? {
  None
}

///|
impl @runtime.WsPeer for MountedDummyWsPeer with fn send(_self, _msg) -> Unit {
  ()
}

///|
impl @runtime.WsPeer for MountedDummyWsPeer with fn close(_self, code?, reason?) -> Unit {
  ignore(code)
  ignore(reason)
}

///|
async test "App::mount shares locals/providers/trace_id, defers parent WS cleanups, and preserves parent 405" {
  let db_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "test.db",
  )
  let user_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "test.user",
  )
  let parent_trace_id : Ref[String] = { val: "", }
  let parent_span_id : Ref[String] = { val: "", }
  let child_trace_id : Ref[String] = { val: "", }
  let child_parent_span : Ref[String?] = { val: None, }
  let cleanup_events : Array[String] = []

  let child = @core.App::App()
    .get("/info", ctx => {
      let db = ctx.state(db_key)
      let user = ctx.require(user_key)
      let tc = ctx.trace_ctx()
      child_trace_id.val = tc.trace_id
      child_parent_span.val = tc.parent_span_id
      @http.Response::text("\{db}:\{user}")
    })
    .ws("/chat", (ctx, _peer) => {
      ctx.on_cleanup(() => cleanup_events.push("child-ws"))
      cleanup_events.push("ws-running")
    })

  let parent = @core.App::App()
    .provide(db_key, "pg-main")
    .on_before_handle(scope=Global, ctx => {
      ctx.set(user_key, "alice")
      let tc = ctx.trace_ctx()
      parent_trace_id.val = tc.trace_id
      parent_span_id.val = tc.span_id
      ctx.on_cleanup(() => cleanup_events.push("parent-cleanup"))
      None
    })
    .get("/api/health", _ctx => @http.Response::text("healthy"))
    .mount("/api", child)

  // 1. Mounted child inherits parent providers, locals, and trace_id (with child span)
  let r_info = parent.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/info"),
  )
  assert_eq(r_info.status, 200)
  assert_eq(r_info.body.read_all_text(), "pg-main:alice")
  assert_true(!parent_trace_id.val.is_empty())
  assert_eq(child_trace_id.val, parent_trace_id.val)
  assert_eq(child_parent_span.val, Some(parent_span_id.val))

  // 2. Parent exact route /api/health returns 405 on POST instead of falling into child 404
  let r_405 = parent.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/api/health"),
  )
  assert_eq(r_405.status, 405)

  // 3. Mounted child App::ws defers parent on_cleanup until after WS session completes
  cleanup_events.clear()
  let slot = @runtime.WsUpgradeSlot::WsUpgradeSlot()
  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(@runtime.ws_upgrade_slot_key, slot)
    .build()
  let ws_hdrs = @http.Headers::Headers()
  ws_hdrs.set("upgrade", "websocket")
  let r_ws = parent.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/api/chat",
      headers=ws_hdrs,
    ),
    env~,
  )
  assert_eq(r_ws.status, 101)
  // Parent cleanup must NOT have fired yet before WS session runs
  assert_eq(cleanup_events.length(), 0)
  guard slot.take() is Some(ws_cb) else { fail("expected ws callback in slot") }
  ws_cb((MountedDummyWsPeer::{ } : MountedDummyWsPeer) as &@runtime.WsPeer)
  assert_eq(cleanup_events, ["ws-running", "child-ws", "parent-cleanup"])
}
