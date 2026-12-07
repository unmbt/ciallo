///|
struct FnSsrEngine {
  name : String
  render_fn : async (@http.Request, @ssr.SsrRenderContext) -> @http.Response raise @ssr.SsrError
}

///|
impl @ssr.SsrEngine for FnSsrEngine with fn engine_name(self) -> String {
  self.name
}

///|
impl @ssr.SsrEngine for FnSsrEngine with fn render(self, req, ctx) -> @http.Response raise @ssr.SsrError {
  (self.render_fn)(req, ctx)
}

///|
struct SpyKv {
  inner : @runtime.MemoryKv
  get_count : Ref[Int32]
  put_count : Ref[Int32]
}

///|
fn SpyKv::new(clock : &@runtime.Clock) -> SpyKv {
  {
    inner: @runtime.MemoryKv::MemoryKv(clock~),
    get_count: { val: 0, },
    put_count: { val: 0, },
  }
}

///|
impl @runtime.KvStore for SpyKv with fn get(self, key) -> String? raise @runtime.RuntimeError {
  self.get_count.val = self.get_count.val + 1
  @runtime.KvStore::get(self.inner, key)
}

///|
impl @runtime.KvStore for SpyKv with fn put(self, key, value, ttl_sec?) -> Unit raise @runtime.RuntimeError {
  @runtime.KvStore::put(self.inner, key, value, ttl_sec?)
  self.put_count.val = self.put_count.val + 1
}

///|
impl @runtime.KvStore for SpyKv with fn delete(self, key) -> Unit raise @runtime.RuntimeError {
  @runtime.KvStore::delete(self.inner, key)
}

///|
async test "REQ-SSR-01: three-stage routing, static short-circuit, API 404/405 protection, and four render modes" {
  let assets = @static.MemoryAssetSource::MemoryAssetSource(assets=[
    @static.EmbeddedAsset::from_text(
      path="/_nuxt/app.js",
      text="console.log('hi')",
    ),
    @static.EmbeddedAsset::from_text(
      path="/spa.html",
      text="<!doctype html><div id='spa'></div>",
    ),
  ])

  let render_calls : Ref[Int32] = { val: 0, }
  let engine : FnSsrEngine = {
    name: "mock-ssr",
    render_fn: (req, _ctx) => {
      render_calls.val = render_calls.val + 1
      let h = @http.Headers::Headers()
      h.set("content-type", "text/html; charset=utf-8")
      @http.Response::text(
        "<h1>\{req.meth.as_str()} \{req.url.path} #\{render_calls.val}</h1>",
        headers=h,
      )
    },
  }

  let app = @core.App::App()
    .on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
      let h = resp.headers.clone()
      h.set("x-global-hook", "yes")
      { ..resp, headers: h, }
    })
    .post("/api/items", _ctx => {
      @http.Response::json({ "created": true }, status=201)
    })
    .use_bundle(
      @ssr.SsrBundle::SsrBundle(
        engine~,
        assets~,
        options=@ssr.SsrOptions::SsrOptions(route_rules=[
          @ssr.SsrRouteRule::prerender("/about"),
          @ssr.SsrRouteRule::spa("/admin/*", shell_asset="/spa.html"),
          @ssr.SsrRouteRule::dynamic("/live"),
        ]),
      ),
    )

  // 1. Stage 1 static asset short-circuit (immutable Cache-Control, zero SSR render calls)
  let r_static = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/_nuxt/app.js"),
  )
  assert_eq(r_static.status, 200)
  assert_eq(r_static.body.read_all_text(), "console.log('hi')")
  assert_true(
    r_static.headers.get("cache-control").unwrap_or("").contains("immutable"),
  )
  assert_eq(render_calls.val, 0)

  // 2. Registered API route works; wrong method returns 405 (NOT SSR); OPTIONS returns 204
  let r_api_post = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/api/items"),
  )
  assert_eq(r_api_post.status, 201)
  let r_api_405 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/items"),
  )
  assert_eq(r_api_405.status, 405)
  assert_true(r_api_405.headers.get("allow").unwrap_or("").contains("POST"))
  let r_api_opt = app.fetch(
    @http.Request::Request(meth=@http.Method::Options, url="/api/items"),
  )
  assert_eq(r_api_opt.status, 204)
  assert_eq(render_calls.val, 0)

  // 3. Unmatched API prefix path returns RFC 9457 JSON 404 (NOT SSR HTML)
  let r_api_404 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/unknown"),
  )
  assert_eq(r_api_404.status, 404)
  assert_true(
    r_api_404.headers
    .get("content-type")
    .unwrap_or("")
    .contains("application/problem+json"),
  )
  assert_eq(render_calls.val, 0)

  // Path traversal attempt targeting /api is also blocked from SSR
  let r_trav = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/foo/../api/secret"),
  )
  assert_eq(r_trav.status, 400)
  assert_eq(render_calls.val, 0)

  // Non-prefix sibling "/apiculture" IS rendered by SSR (must not falsely match "/api")
  let r_sib = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/apiculture"),
  )
  assert_eq(r_sib.status, 200)
  assert_eq(r_sib.body.read_all_text(), "<h1>GET /apiculture #1</h1>")
  assert_eq(r_sib.headers.get("x-global-hook"), Some("yes"))

  // 4. Prerender mode caches in memory when KvStore is None
  let r_pre1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about"),
  )
  assert_eq(r_pre1.status, 200)
  assert_eq(r_pre1.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(r_pre1.body.read_all_text(), "<h1>GET /about #2</h1>")
  let r_pre2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about"),
  )
  assert_eq(r_pre2.status, 200)
  assert_eq(r_pre2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(r_pre2.body.read_all_text(), "<h1>GET /about #2</h1>")
  assert_eq(render_calls.val, 2)

  // 5. Spa mode serves shell asset for GET/HEAD and 405 for POST
  let r_spa = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/admin/users"),
  )
  assert_eq(r_spa.status, 200)
  assert_eq(r_spa.body.read_all_text(), "<!doctype html><div id='spa'></div>")
  let r_spa_post = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/admin/users"),
  )
  assert_eq(r_spa_post.status, 405)

  // 6. Dynamic mode always invokes engine (including POST form mutations)
  let r_dyn1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/live"),
  )
  let r_dyn2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/live"),
  )
  assert_eq(r_dyn1.body.read_all_text(), "<h1>GET /live #3</h1>")
  assert_eq(r_dyn2.body.read_all_text(), "<h1>POST /live #4</h1>")
}

///|
async test "REQ-SSR-02: SWR privacy anti-cache-poisoning guards and large stream bypass" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_000_000_000L,
    step_micros=0L,
  )
  let kv = SpyKv::new(clock)
  let mode : Ref[String] = { val: "ok", }
  let engine : FnSsrEngine = {
    name: "privacy-ssr",
    render_fn: (req, _ctx) => {
      let lang = req.headers.get("accept-language").unwrap_or("en")
      match mode.val {
        "set_cookie" =>
          @http.Response::text("with-cookie").with_cookie("sid", "secret")
        "set_cookie_hdr" => {
          let h = @http.Headers::Headers()
          h.append("set-cookie", "sid=raw; Path=/")
          @http.Response::text("raw-cookie", headers=h)
        }
        "private" => {
          let h = @http.Headers::Headers()
          h.set("cache-control", "private, max-age=60")
          @http.Response::text("priv", headers=h)
        }
        "no_store" => {
          let h = @http.Headers::Headers()
          h.set("cache-control", "no-store")
          @http.Response::text("nostore", headers=h)
        }
        "no_cache" => {
          let h = @http.Headers::Headers()
          h.set("cache-control", "no-cache")
          @http.Response::text("nocache", headers=h)
        }
        "error_500" => @http.Response::text("oops", status=500)
        "large_stream" => {
          // 2 chunks of 300 KiB = 600 KiB > 512 KiB limit
          let big_chunk = Bytes::make(307_200, b'A')
          @http.Response::Response(
            status=200,
            body=@http.Body::Stream(
              @http.ByteStream::from_chunks([big_chunk, big_chunk]),
            ),
          )
        }
        _ => @http.Response::text("page:\{req.url.path}:\{lang}")
      }
    },
  }

  let app = @core.App::App(clock~).use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::swr("/posts/*", ttl_secs=60),
        @ssr.SsrRouteRule::swr("/i18n/*", ttl_secs=60, cache_vary_headers=[
          "Accept-Language",
        ]),
      ]),
    ),
  )

  // 1. Request carrying Cookie or Authorization MUST bypass KvStore (0 gets, 0 puts)
  let h_cookie = @http.Headers::Headers()
  h_cookie.set("cookie", "sid=alice")
  let r_c = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/1",
      headers=h_cookie,
    ),
  )
  assert_eq(r_c.status, 200)
  assert_eq(r_c.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))

  let h_auth = @http.Headers::Headers()
  h_auth.set("authorization", "Bearer tok123")
  let r_a = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/1",
      headers=h_auth,
    ),
  )
  assert_eq(r_a.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))

  let r_post = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/posts/1"),
  )
  assert_eq(r_post.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))
  assert_eq(kv.get_count.val, 0)
  assert_eq(kv.put_count.val, 0)

  // 2. Response-side guards: Set-Cookie / private / no-store / no-cache / 500 / >512KiB stream MUST NOT write KvStore
  for
    scenario in [
      "set_cookie", "set_cookie_hdr", "private", "no_store", "no_cache", "error_500",
    ] {
    mode.val = scenario
    let r = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/posts/\{scenario}"),
    )
    assert_eq(r.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))
  }
  assert_eq(kv.put_count.val, 0)

  // >512KiB stream bypasses cache without losing any bytes
  mode.val = "large_stream"
  let r_big = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/posts/big"),
  )
  assert_eq(r_big.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))
  let big_bytes = r_big.body.read_all_bytes()
  assert_eq(big_bytes.length(), 614_400)
  assert_eq(kv.put_count.val, 0)

  // 3. cache_vary_headers isolates variants without poisoning across languages
  mode.val = "ok"
  let h_zh = @http.Headers::Headers()
  h_zh.set("accept-language", "zh-CN")
  let h_en = @http.Headers::Headers()
  h_en.set("accept-language", "en-US")
  let r_zh1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/i18n/home",
      headers=h_zh,
    ),
  )
  let r_en1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/i18n/home",
      headers=h_en,
    ),
  )
  let r_zh2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/i18n/home",
      headers=h_zh,
    ),
  )
  assert_eq(r_zh1.body.read_all_text(), "page:/i18n/home:zh-CN")
  assert_eq(r_en1.body.read_all_text(), "page:/i18n/home:en-US")
  assert_eq(r_zh2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(r_zh2.body.read_all_text(), "page:/i18n/home:zh-CN")
  assert_eq(kv.put_count.val, 2)
}

///|
async test "REQ-SSR-02: SWR SingleFlight stampede protection, stale window, and bounded wait_until revalidation" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_000_000_000L,
    step_micros=0L,
  )
  let kv = SpyKv::new(clock)
  let render_count : Ref[Int32] = { val: 0, }
  let slow_reval : Ref[Bool] = { val: false, }

  let engine : FnSsrEngine = {
    name: "swr-engine",
    render_fn: (_req, _ctx) => {
      if slow_reval.val {
        @async.sleep(1200)
      } else {
        @async.sleep(15)
      }
      render_count.val = render_count.val + 1
      @http.Response::text("ver-\{render_count.val}")
    },
  }

  let app = @core.App::App(clock~).use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(
        route_rules=[
          @ssr.SsrRouteRule::swr(
            "/articles/*",
            ttl_secs=10,
            stale_while_revalidate_secs=30,
          ),
        ],
        swr_revalidate_timeout_ms=250,
      ),
    ),
  )

  // 1. 8 concurrent cold requests coalesce into strictly 1 origin render via SingleFlight
  let results : Array[String] = []
  @async.with_task_group(group => {
    for _ in 0..<8 {
      group.spawn_bg(() => {
        let r = app.fetch(
          @http.Request::Request(meth=@http.Method::Get, url="/articles/1"),
        )
        assert_eq(r.status, 200)
        results.push(r.body.read_all_text())
      })
    }
  })
  assert_eq(results.length(), 8)
  for body in results {
    assert_eq(body, "ver-1")
  }
  assert_eq(render_count.val, 1)
  assert_eq(kv.put_count.val, 1)

  // 2. Within TTL (t = +5s): fresh HIT without invoking engine
  clock.advance(5_000_000L)
  let r_fresh = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/articles/1"),
  )
  assert_eq(r_fresh.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(r_fresh.body.read_all_text(), "ver-1")
  assert_eq(render_count.val, 1)

  // 3. Inside SWR stale window (t = +15s): returns STALE immediately & refreshes in wait_until
  clock.advance(10_000_000L)
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let r_stale = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/articles/1"),
    exec_ctx~,
  )
  assert_eq(r_stale.headers.get("x-ciallo-ssr-cache"), Some("STALE"))
  assert_eq(r_stale.body.read_all_text(), "ver-1")
  exec_ctx.drain_background()
  assert_eq(render_count.val, 2)
  assert_eq(kv.put_count.val, 2)

  // Next hit serves freshly revalidated ver-2
  clock.advance(1_000_000L)
  let r_v2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/articles/1"),
  )
  assert_eq(r_v2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(r_v2.body.read_all_text(), "ver-2")

  // 4. Slow background revalidation is bounded by swr_revalidate_timeout_ms (250ms < 1200ms)
  slow_reval.val = true
  clock.advance(15_000_000L)
  let exec_ctx2 = @runtime.ExecutionContext::ExecutionContext()
  let r_stale2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/articles/1"),
    exec_ctx=exec_ctx2,
  )
  assert_eq(r_stale2.headers.get("x-ciallo-ssr-cache"), Some("STALE"))
  assert_eq(r_stale2.body.read_all_text(), "ver-2")
  exec_ctx2.drain_background()
  // Timed out before incrementing render_count or overwriting cached ver-2
  assert_eq(render_count.val, 2)
  assert_eq(kv.put_count.val, 2)

  // 5. Past ttl + swr window (t = +100s): synchronous miss fetches fresh ver-3
  slow_reval.val = false
  clock.advance(100_000_000L)
  let r_exp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/articles/1"),
  )
  assert_eq(r_exp.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(r_exp.body.read_all_text(), "ver-3")
  assert_eq(render_count.val, 3)
}

///|
async test "REQ-SSR-03: in-process http://ciallo.internal loopback_fetch, trace propagation, external rejection, and 4-hop recursion breaker" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_000_000_000L,
    step_micros=1000L,
  )
  let seen_depths : Array[String] = []
  let seen_api_trace_id : Ref[String] = { val: "", }
  let seen_api_span_id : Ref[String] = { val: "", }
  let seen_page_span_id : Ref[String] = { val: "", }

  let engine : FnSsrEngine = {
    name: "loopback-ssr",
    render_fn: (req, ssr_ctx) => {
      if req.url.path == "/profile" {
        seen_page_span_id.val = ssr_ctx.app_ctx.trace_ctx().span_id
        let api_req = @http.Request::Request(
          meth=@http.Method::Get,
          url="http://ciallo.internal/api/me",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        let api_resp = (ssr_ctx.loopback_fetch)(api_req)
        let rel_req = @http.Request::Request(
          meth=@http.Method::Get,
          url="/api/ping",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        let rel_resp = (ssr_ctx.loopback_fetch)(rel_req)
        let api_txt = api_resp.body.read_all_text() catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{err}")
        }
        let rel_txt = rel_resp.body.read_all_text() catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{err}")
        }
        @http.Response::text("profile:\{api_txt}|\{rel_txt}")
      } else if req.url.path == "/self" {
        let depth = req.headers.get("x-ciallo-ssr-depth").unwrap_or("0")
        seen_depths.push(depth)
        let self_req = @http.Request::Request(
          meth=@http.Method::Get,
          url="http://ciallo.internal/self",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        (ssr_ctx.loopback_fetch)(self_req)
      } else if req.url.path == "/external" {
        let ext_req = @http.Request::Request(
          meth=@http.Method::Get,
          url="https://evil.example/steal",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        (ssr_ctx.loopback_fetch)(ext_req)
      } else if req.url.path == "/slow" {
        @async.sleep(200)
        @http.Response::text("too-late")
      } else {
        @http.Response::text("other")
      }
    },
  }

  let app = @core.App::App(clock~)
    .get("/api/me", ctx => {
      seen_api_trace_id.val = ctx.trace_ctx().trace_id
      seen_api_span_id.val = ctx.trace_ctx().span_id
      let sid = ctx.cookie("sid").unwrap_or("none")
      let auth = ctx.header("authorization").unwrap_or("none")
      let depth = ctx.header("x-ciallo-ssr-depth").unwrap_or("0")
      @http.Response::text("\{sid}:\{auth}:d=\{depth}")
    })
    .get("/api/ping", _ctx => @http.Response::text("pong"))
    .use_bundle(
      @ssr.SsrBundle::SsrBundle(
        engine~,
        options=@ssr.SsrOptions::SsrOptions(
          max_loopback_depth=4,
          render_timeout_ms=50,
        ),
      ),
    )

  // 1. In-process loopback forwards Cookie, Authorization, and derives child W3C traceparent
  let h = @http.Headers::Headers()
  h.set("cookie", "sid=u42")
  h.set("authorization", "Bearer jwt-1")
  h.set(
    "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  let r_prof = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/profile", headers=h),
  )
  assert_eq(r_prof.status, 200)
  assert_eq(r_prof.body.read_all_text(), "profile:u42:Bearer jwt-1:d=1|pong")
  assert_eq(seen_api_trace_id.val, "4bf92f3577b34da6a3ce929d0e0e4736")
  assert_true(seen_api_span_id.val != seen_page_span_id.val)
  assert_true(seen_api_span_id.val != "00f067aa0ba902b7")

  // 2. Recursive self-fetch trips circuit breaker at depth 4 -> HTTP 508 RFC 9457 ProblemDetails
  let r_loop = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/self"),
  )
  assert_eq(r_loop.status, 508)
  let loop_body = r_loop.body.read_all_text()
  assert_true(loop_body.contains("LOOPBACK_DEPTH_EXCEEDED"))
  debug_inspect(seen_depths, content="[\"0\", \"1\", \"2\", \"3\", \"4\"]")

  // 3. External host rejected with 502 (never leaks cookies/auth)
  let r_ext = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/external", headers=h),
  )
  assert_eq(r_ext.status, 502)
  assert_true(r_ext.body.read_all_text().contains("SSR_UPSTREAM_FAILURE"))

  // 4. Render exceeding render_timeout_ms returns 504 RFC 9457 ProblemDetails
  let r_to = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/slow"),
  )
  assert_eq(r_to.status, 504)
  assert_true(r_to.body.read_all_text().contains("SSR_RENDER_TIMEOUT"))
}

///|
async test "REQ-SSR-04: DevProxyEngine forwards URL/query/traceparent and strips hop-by-hop headers" {
  let captured_url : Ref[String] = { val: "", }
  let captured_has_host : Ref[Bool] = { val: true, }
  let captured_has_hop : Ref[Bool] = { val: true, }
  let captured_trace : Ref[String] = { val: "", }

  let mock_client = @runtime.MockHttpClient::MockHttpClient(req => {
    captured_url.val = req.url.to_string()
    captured_has_host.val = req.headers.has("host")
    captured_has_hop.val = req.headers.has("x-custom-hop") ||
      req.headers.has("connection")
    captured_trace.val = req.headers.get("traceparent").unwrap_or("")
    if req.url.path == "/fail-timeout" {
      raise @runtime.RuntimeError::Timeout("vite hung")
    }
    let resp_h = @http.Headers::Headers()
    resp_h.set("content-type", "text/html; charset=utf-8")
    resp_h.set("connection", "keep-alive")
    resp_h.set("x-dev-server", "vite")
    @http.Response::text("<html data-dev='1'></html>", headers=resp_h)
  })

  let proxy = @ssr.DevProxyEngine::DevProxyEngine(
    upstream_origin="http://127.0.0.1:5173/",
    client=mock_client,
  )
  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine=proxy))

  let req_h = @http.Headers::Headers()
  req_h.set("host", "example.com")
  req_h.set("connection", "keep-alive, x-custom-hop")
  req_h.set("x-custom-hop", "strip-me")
  req_h.set(
    "traceparent", "00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-1111111111111111-01",
  )
  let r = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/posts/1?draft=true",
      headers=req_h,
    ),
  )
  assert_eq(r.status, 200)
  assert_eq(r.body.read_all_text(), "<html data-dev='1'></html>")
  assert_eq(r.headers.get("x-dev-server"), Some("vite"))
  assert_eq(r.headers.get("connection"), None)
  assert_eq(captured_url.val, "http://127.0.0.1:5173/posts/1?draft=true")
  assert_false(captured_has_host.val)
  assert_false(captured_has_hop.val)
  assert_true(captured_trace.val.contains("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))

  // Upstream timeout maps cleanly to 502 SSR_UPSTREAM_FAILURE
  let r_err = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/fail-timeout"),
  )
  assert_eq(r_err.status, 502)
  assert_true(r_err.body.read_all_text().contains("SSR_UPSTREAM_FAILURE"))
}

///|
async test "Hardening: HEAD miss does not poison cache, bounded prerender eviction, index.html root SSR, path normalization, and Int32 TTL safety" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_000_000_000L,
    step_micros=0L,
  )
  let kv = SpyKv::new(clock)
  let assets = @static.MemoryAssetSource::MemoryAssetSource(assets=[
    @static.EmbeddedAsset::from_text(
      path="/index.html",
      text="<!doctype html><div id='spa-shell'></div>",
    ),
  ])
  let hits : Ref[Int32] = { val: 0, }
  let engine : FnSsrEngine = {
    name: "hardening-ssr",
    render_fn: (req, _ctx) => {
      hits.val = hits.val + 1
      // Strict HTTP engine that would return Empty for HEAD
      if req.meth == @http.Method::Head {
        return @http.Response::empty(status=200)
      }
      @http.Response::text(
        "html:\{req.url.path}:\{req.url.raw_query}#\{hits.val}",
      )
    },
  }
  let app = @core.App::App(clock~).use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      assets~,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(
        route_rules=[
          @ssr.SsrRouteRule::swr("/posts/*", ttl_secs=60),
          @ssr.SsrRouteRule::swr(
            "/huge-ttl/*",
            ttl_secs=2_000_000_000,
            stale_while_revalidate_secs=2_000_000_000,
          ),
          @ssr.SsrRouteRule::dynamic("/admin/*"),
          @ssr.SsrRouteRule::spa("/spa/*"),
        ],
        default_mode=@ssr.SsrRenderMode::Swr(
          ttl_secs=60,
          stale_while_revalidate_secs=60,
        ),
      ),
    ),
  )

  // 1. Cold HEAD /posts/head-test MUST NOT poison GET /posts/head-test with empty body
  let r_head = app.fetch(
    @http.Request::Request(meth=@http.Method::Head, url="/posts/head-test"),
  )
  assert_eq(r_head.status, 200)
  assert_true(r_head.body.is_empty())
  assert_eq(r_head.headers.get("content-length"), Some("24"))
  let r_get = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/posts/head-test"),
  )
  assert_eq(r_get.status, 200)
  assert_eq(r_get.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(r_get.body.read_all_text(), "html:/posts/head-test:#1")

  // 2. With /index.html in AssetSource, GET / STILL reaches SSR while /spa/* serves /index.html
  let r_root = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/"),
  )
  assert_eq(r_root.status, 200)
  assert_eq(r_root.body.read_all_text(), "html:/:#2")
  let r_spa = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/spa/settings"),
  )
  assert_eq(r_spa.status, 200)
  assert_eq(
    r_spa.body.read_all_text(),
    "<!doctype html><div id='spa-shell'></div>",
  )

  // 3. Non-canonical path //admin/dashboard matches Dynamic rule (NOT default Swr!)
  let r_dyn1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="//admin/dashboard"),
  )
  let r_dyn2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/admin/dashboard"),
  )
  assert_eq(r_dyn1.headers.get("x-ciallo-ssr-cache"), None)
  assert_eq(r_dyn2.headers.get("x-ciallo-ssr-cache"), None)
  assert_true(r_dyn1.body.read_all_text() != r_dyn2.body.read_all_text())

  // 4. POST traversal /foo/../api/secret returns 400 (never reaches SSR)
  let hits_before_trav = hits.val
  let r_post_trav = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/foo/../api/secret"),
  )
  assert_eq(r_post_trav.status, 400)
  assert_eq(hits.val, hits_before_trav)

  // 5. Large TTL sum (2e9 + 2e9 > Int32::max) does not overflow negative
  let r_huge1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/huge-ttl/page"),
  )
  let r_huge2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/huge-ttl/page"),
  )
  assert_eq(r_huge1.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  assert_eq(r_huge2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))

  // 6. Bounded prerender_mem (when kv=None) evicts oldest entry beyond 256 entries,
  //    and GET /foo/../api/secret with assets=None also returns 400
  let pre_hits : Ref[Int32] = { val: 0, }
  let pre_engine : FnSsrEngine = {
    name: "bounded-prerender",
    render_fn: (req, _ctx) => {
      pre_hits.val = pre_hits.val + 1
      @http.Response::text("p:\{req.url.raw_query}#\{pre_hits.val}")
    },
  }
  let pre_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=pre_engine,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::prerender("/about"),
      ]),
    ),
  )
  let r_no_assets_trav = pre_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/foo/../api/secret"),
  )
  assert_eq(r_no_assets_trav.status, 400)
  for i in 0..<260 {
    let r = pre_app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/about?k=\{i}"),
    )
    assert_eq(r.status, 200)
  }
  // Entry k=0 was evicted (FIFO beyond 256), while k=259 is still a HIT
  let r_latest = pre_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about?k=259"),
  )
  assert_eq(r_latest.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  let r_evicted = pre_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about?k=0"),
  )
  assert_eq(r_evicted.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
}

///|
async test "Hardening: stream cancel on SWR buffer timeout/reval discard, Vary:* isolation, and unspoofable loopback security" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_000_000_000L,
    step_micros=0L,
  )
  let kv = SpyKv::new(clock)
  let buffer_timeout_cleanups : Ref[Int32] = { val: 0, }
  let reval_discard_cleanups : Ref[Int32] = { val: 0, }
  let vary_calls : Ref[Int32] = { val: 0, }
  let reval_mode : Ref[Bool] = { val: false, }

  let engine : FnSsrEngine = {
    name: "stream-security-ssr",
    render_fn: (req, ssr_ctx) => {
      if req.url.path == "/swr/slow-stream" {
        let idx : Ref[Int32] = { val: 0, }
        let stream = @http.ByteStream::ByteStream(next_chunk=() => {
          idx.val = idx.val + 1
          if idx.val == 1 {
            Some(b"part1")
          } else {
            @async.sleep(1000)
            Some(b"late")
          }
        }).with_cleanup(() => {
          buffer_timeout_cleanups.val = buffer_timeout_cleanups.val + 1
        })
        @http.Response::Response(status=200, body=@http.Body::Stream(stream))
      } else if req.url.path == "/swr/reval-private" {
        if !reval_mode.val {
          @http.Response::text("initial-ok")
        } else {
          let stream = @http.ByteStream::from_chunks([b"priv-stream"]).with_cleanup(() => {
              reval_discard_cleanups.val = reval_discard_cleanups.val + 1
            },
          )
          @http.Response::Response(
            status=200,
            cookies=[@http.Cookie::Cookie("sid", "priv")],
            body=@http.Body::Stream(stream),
          )
        }
      } else if req.url.path == "/swr/vary-star" {
        @async.sleep(15)
        vary_calls.val = vary_calls.val + 1
        let h = @http.Headers::Headers()
        h.set("vary", "*")
        @http.Response::text("vary-\{vary_calls.val}", headers=h)
      } else if req.url.path == "/spoof-check" {
        let sub = @http.Request::Request(
          meth=@http.Method::Get,
          url="http://ciallo.internal/api/cookies",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        (ssr_ctx.loopback_fetch)(sub)
      } else if req.url.path == "/bad-proto-rel" {
        let sub = @http.Request::Request(
          meth=@http.Method::Get,
          url="//evil.example/steal",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        (ssr_ctx.loopback_fetch)(sub)
      } else if req.url.path == "/bad-port" {
        let sub = @http.Request::Request(
          meth=@http.Method::Get,
          url="http://ciallo.internal:8080/api/cookies",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        (ssr_ctx.loopback_fetch)(sub)
      } else {
        let sub = @http.Request::Request(
          meth=@http.Method::Get,
          url="ftp://ciallo.internal/api/cookies",
        ) catch {
          err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
        }
        (ssr_ctx.loopback_fetch)(sub)
      }
    },
  }

  let app = @core.App::App(clock~)
    .get("/api/cookies", ctx => {
      let raw_cookie = ctx.header("cookie").unwrap_or("none")
      let depth = ctx.header("x-ciallo-ssr-depth").unwrap_or("0")
      @http.Response::text("\{raw_cookie}|d=\{depth}")
    })
    .use_bundle(
      @ssr.SsrBundle::SsrBundle(
        engine~,
        kv~,
        options=@ssr.SsrOptions::SsrOptions(
          route_rules=[
            @ssr.SsrRouteRule::swr(
              "/swr/*",
              ttl_secs=10,
              stale_while_revalidate_secs=30,
            ),
          ],
          render_timeout_ms=200,
          swr_revalidate_timeout_ms=200,
        ),
      ),
    )

  // 1. Slow stream inside SWR buffering hits unified render_timeout_ms (504) and cancels stream once
  let r_slow = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/swr/slow-stream"),
  )
  assert_eq(r_slow.status, 504)
  assert_eq(buffer_timeout_cleanups.val, 1)

  // 2. Background SWR revalidation returning uncacheable private stream cancels stream instead of leaking
  let r_init = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/swr/reval-private"),
  )
  assert_eq(r_init.body.read_all_text(), "initial-ok")
  reval_mode.val = true
  clock.advance(15_000_000L)
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let r_stale = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/swr/reval-private"),
    exec_ctx~,
  )
  assert_eq(r_stale.headers.get("x-ciallo-ssr-cache"), Some("STALE"))
  exec_ctx.drain_background()
  assert_eq(reval_discard_cleanups.val, 1)

  // 3. Vary: * is NOT shared across coalesced SingleFlight callers
  let vary_bodies : Array[String] = []
  @async.with_task_group(group => {
    for _ in 0..<2 {
      group.spawn_bg(() => {
        let r = app.fetch(
          @http.Request::Request(meth=@http.Method::Get, url="/swr/vary-star"),
        )
        vary_bodies.push(r.body.read_all_text())
      })
    }
  })
  assert_eq(vary_calls.val, 2)
  assert_true(vary_bodies[0] != vary_bodies[1])

  // 4. External spoofed x-ciallo-ssr-depth: 999 cannot DoS loopback, and multi Cookie headers join with "; "
  let spoof_h = @http.Headers::Headers()
  spoof_h.set("x-ciallo-ssr-depth", "999")
  spoof_h.append("cookie", "a=1")
  spoof_h.append("cookie", "b=2")
  let r_spoof = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/spoof-check",
      headers=spoof_h,
    ),
  )
  assert_eq(r_spoof.status, 200)
  assert_eq(r_spoof.body.read_all_text(), "a=1; b=2|d=1")

  // 5. Protocol-relative //evil.example, non-default port :8080, and non-http scheme ftp:// are rejected (502)
  for bad_path in ["/bad-proto-rel", "/bad-port", "/bad-scheme"] {
    let r_bad = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url=bad_path),
    )
    assert_eq(r_bad.status, 502)
  }
}

///|
async test "SSR-01: loopback_fetch propagates Set-Cookie back to outer SSR response, bypasses SWR cache, and strips accept-encoding" {
  let seen_accept_enc : Ref[String?] = { val: Some("untouched"), }
  let engine : FnSsrEngine = {
    name: "cookie-prop-ssr",
    render_fn: (_req, ssr_ctx) => {
      let sub_h = @http.Headers::Headers()
      sub_h.set("accept-encoding", "gzip, br")
      let sub_req = @http.Request::Request(
        meth=@http.Method::Get,
        url="http://ciallo.internal/api/auth/refresh",
        headers=sub_h,
      ) catch {
        err => raise @ssr.SsrError::UpstreamFailure("\{Repr(err)}")
      }
      let sub_resp = (ssr_ctx.loopback_fetch)(sub_req)
      let txt = sub_resp.body.read_all_text() catch {
        err => raise @ssr.SsrError::UpstreamFailure("\{err}")
      }
      @http.Response::text("<html>\{txt}</html>")
    },
  }
  let kv = @runtime.MemoryKv::MemoryKv()
  let app = @core.App::App()
    .get("/api/auth/refresh", ctx => {
      seen_accept_enc.val = ctx.header("accept-encoding")
      let rotated = @http.Cookie::Cookie(
        "__Host-refresh",
        "tok-v2",
        options=@http.CookieOptions::CookieOptions(
          path="/",
          http_only=true,
          secure=true,
        ),
      )
      @http.Response::text("refreshed").set_cookie(rotated)
    })
    .use_bundle(
      @ssr.SsrBundle::SsrBundle(
        engine~,
        kv~,
        options=@ssr.SsrOptions::SsrOptions(route_rules=[
          @ssr.SsrRouteRule::swr("/dashboard", ttl_secs=60),
        ]),
      ),
    )

  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/dashboard"),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "<html>refreshed</html>")
  // accept-encoding was stripped on internal loopback request
  assert_eq(seen_accept_enc.val, None)
  // Rotated Set-Cookie from internal API propagated to outer browser HTML response
  assert_eq(resp.cookies.length(), 1)
  assert_eq(resp.cookies[0].name, "__Host-refresh")
  assert_eq(resp.cookies[0].value, "tok-v2")
  // Presence of propagated Set-Cookie forced SWR cache BYPASS (zero cross-user leakage)
  assert_eq(resp.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))
}
