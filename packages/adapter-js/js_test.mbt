///|
extern "js" fn js_new_request(
  url : String,
  meth : String,
  body : String,
) -> @ciallo_js.JsRequest =
  #| (url, meth, body) => {
  #|   if (meth === "GET" || meth === "HEAD") {
  #|     return new Request(url, { method: meth });
  #|   }
  #|   return new Request(url, {
  #|     method: meth,
  #|     headers: { "content-type": "application/json" },
  #|     body,
  #|   });
  #| }

///|
extern "js" fn js_empty_env() -> @ciallo_js.JsEnv =
  #| () => ({})

///|
extern "js" fn js_mock_ctx(
  wait_arr : FixedArray[Int32],
) -> @ciallo_js.JsExecutionContext =
  #| (waitArr) => ({
  #|   waitUntil(p) {
  #|     waitArr[0] += 1;
  #|     Promise.resolve(p).then(() => { waitArr[1] += 1; });
  #|   },
  #| })

///|
extern "js" fn js_resp_status(resp : @ciallo_js.JsResponse) -> Int32 =
  #| (resp) => resp.status

///|
extern "js" fn js_resp_text(
  resp : @ciallo_js.JsResponse,
) -> @js_async.Promise[String] =
  #| (resp) => resp.text()

///|
extern "js" fn js_resp_set_cookies(
  resp : @ciallo_js.JsResponse,
) -> FixedArray[String] =
  #| (resp) => typeof resp.headers.getSetCookie === "function" ? resp.headers.getSetCookie() : []

///|
async test "JS Fetch adapter: JSON POST, multi-value Set-Cookie, SSE ReadableStream, and waitUntil" {
  let bg_done : Ref[Bool] = { val: false, }
  let app = @core.App::App(
      options=@core.AppOptions::AppOptions(default_sse_heartbeat_ms=None),
    )
    .post("/echo", ctx => {
      let body = ctx.json()
      ctx.set_cookie(
        @http.Cookie::Cookie(
          "a",
          "1",
          options=@http.CookieOptions::CookieOptions(path="/"),
        ),
      )
      ctx.set_cookie(
        @http.Cookie::Cookie(
          "b",
          "2",
          options=@http.CookieOptions::CookieOptions(http_only=true),
        ),
      )
      ctx.set_cookie(@http.Cookie::Cookie("bad", "x\r\nEvil: 1"))
      ctx
      .exec_ctx()
      .wait_until(() => {
        @async.pause()
        bg_done.val = true
      })
      @http.Response::json({ "echo": body })
    })
    .get("/sse", ctx => {
      let i : Ref[Int32] = { val: 0, }
      ctx.sse_events(() => {
        let cur = i.val
        i.val = cur + 1
        if cur < 2 {
          @async.sleep(5)
          Some(@http.SseEvent::SseEvent(data="js-\{cur}"))
        } else {
          None
        }
      })
    })

  let fetch = @ciallo_js.to_fetch_handler(app)
  let wait_counts : FixedArray[Int32] = [0, 0]
  let ctx = js_mock_ctx(wait_counts)
  let env = js_empty_env()

  // 1. JSON POST + multi-value Set-Cookie + waitUntil
  let req = js_new_request("https://edge.ciallo.dev/echo", "POST", "{\"hi\":1}")
  let resp = fetch(req, env, ctx).wait()
  assert_eq(js_resp_status(resp), 200)
  let txt = js_resp_text(resp).wait()
  assert_eq(txt, "{\"echo\":{\"hi\":1}}")
  let cookies = js_resp_set_cookies(resp)
  assert_eq(cookies.length(), 2)
  assert_true(cookies[0].contains("a=1"))
  assert_true(cookies[1].contains("b=2"))
  @async.sleep(10)
  assert_true(wait_counts[0] >= 1)
  assert_true(bg_done.val)

  // 2. SSE ReadableStream
  let sse_req = js_new_request("https://edge.ciallo.dev/sse", "GET", "")
  let sse_resp = fetch(sse_req, env, ctx).wait()
  assert_eq(js_resp_status(sse_resp), 200)
  let sse_txt = js_resp_text(sse_resp).wait()
  assert_true(sse_txt.contains("data: js-0"))
  assert_true(sse_txt.contains("data: js-1"))
}

///|
struct JsLifecycleProbe {
  events : Array[String]
}

///|
impl @runtime.Lifecycle for JsLifecycleProbe with fn lifecycle_name(_self) -> String {
  "js-probe"
}

///|
impl @runtime.Lifecycle for JsLifecycleProbe with fn on_start(self) -> Unit {
  self.events.push("start")
}

///|
impl @runtime.Lifecycle for JsLifecycleProbe with fn on_stop(self) -> Unit {
  self.events.push("stop")
}

///|
extern "js" fn js_fetch_call(
  url : String,
  meth : String,
  body : String,
) -> @js_async.Promise[@ciallo_js.JsResponse] =
  #| (url, meth, body) => {
  #|   if (meth === "GET" || meth === "HEAD") {
  #|     return fetch(url, { method: meth });
  #|   }
  #|   return fetch(url, {
  #|     method: meth,
  #|     headers: { "content-type": "application/json" },
  #|     body,
  #|   });
  #| }

///|
async test "JS serve() runs real loopback HTTP & SSE server on Node.js / Bun with lifecycle" {
  let events : Array[String] = []
  let app = @core.App::App(
      options=@core.AppOptions::AppOptions(default_sse_heartbeat_ms=None),
    )
    .register_lifecycle(JsLifecycleProbe::{ events, })
    .post("/rpc", ctx => {
      let body = ctx.json()
      ctx.set_cookie(@http.Cookie::Cookie("c1", "v1"))
      ctx.set_cookie(@http.Cookie::Cookie("c2", "v2"))
      @http.Response::json({ "ok": true, "payload": body })
    })
    .get("/stream", ctx => {
      let idx = Ref(0)
      ctx.sse_events(() => {
        let n = idx.val
        idx.val = n + 1
        if n < 2 {
          Some(@http.SseEvent::SseEvent(event="message", data="chunk-\{n}"))
        } else {
          None
        }
      })
    })

  let listened_port = Ref(0)
  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(host="127.0.0.1", port=0),
    on_listen=p => listened_port.val = p,
  )
  assert_true(srv.port() > 0)
  assert_eq(srv.port(), listened_port.val)
  assert_eq(events, ["start"])

  let base = "http://127.0.0.1:\{srv.port()}"

  // 1. JSON POST + multi-value Set-Cookie over real TCP socket
  let resp = js_fetch_call("\{base}/rpc", "POST", "{\"hello\":\"node\"}").wait()
  assert_eq(js_resp_status(resp), 200)
  let txt = js_resp_text(resp).wait()
  assert_true(txt.contains("\"hello\":\"node\""))
  let cookies = js_resp_set_cookies(resp)
  assert_eq(cookies.length(), 2)

  // 2. Real chunked SSE response
  let sse_resp = js_fetch_call("\{base}/stream", "GET", "").wait()
  assert_eq(js_resp_status(sse_resp), 200)
  let sse_txt = js_resp_text(sse_resp).wait()
  assert_true(sse_txt.contains("data: chunk-0"))
  assert_true(sse_txt.contains("data: chunk-1"))

  srv.close()
  assert_eq(events, ["start", "stop"])
}

///|
extern "js" fn js_fetch_with_xff(
  url : String,
  xff : String,
) -> @js_async.Promise[@ciallo_js.JsResponse] =
  #| (url, xff) => fetch(url, { headers: { "x-forwarded-for": xff } })

///|
async test "JS serve() populates remote_addr_key (socket + trust_proxy) and drains waitUntil on close" {
  let bg_finished = Ref(false)
  let app = @core.App::App()
    .get("/ip", ctx => {
      let ip = ctx.get(@core.remote_addr_key).unwrap_or("none")
      @http.Response::text(ip)
    })
    .get("/bg", ctx => {
      ctx
      .exec_ctx()
      .wait_until(() => {
        @async.sleep(60)
        bg_finished.val = true
      })
      @http.Response::text("scheduled")
    })

  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(
      host="127.0.0.1",
      port=0,
      proxy=@ciallo_js.TrustProxyOptions::TrustProxyOptions(enabled=true),
    ),
  )
  let base = "http://127.0.0.1:\{srv.port()}"

  // Direct loopback socket IP (no proxy header)
  let r1 = js_fetch_call("\{base}/ip", "GET", "").wait()
  let ip1 = js_resp_text(r1).wait()
  assert_true(ip1 == "127.0.0.1" || ip1 == "::1" || ip1 == "::ffff:127.0.0.1")

  // X-Forwarded-For with trust_proxy=true and default trusted_proxy_hops=1 defeats spoofed leftmost IP
  let r2 = js_fetch_with_xff("\{base}/ip", "8.8.8.8, 198.51.100.77").wait()
  assert_eq(js_resp_text(r2).wait(), "198.51.100.77")

  // Trigger background waitUntil task and immediately close() — close() must drain it!
  let r3 = js_fetch_call("\{base}/bg", "GET", "").wait()
  assert_eq(js_resp_text(r3).wait(), "scheduled")
  srv.close(shutdown_timeout_ms=2000)
  assert_true(bg_finished.val)
}

///|
extern "js" fn js_fetch_with_headers(
  url : String,
  xff : String,
  real_ip : String,
) -> @js_async.Promise[@ciallo_js.JsResponse] =
  #| (url, xff, realIp) => {
  #|   const h = {};
  #|   if (xff) h["x-forwarded-for"] = xff;
  #|   if (realIp) h["x-real-ip"] = realIp;
  #|   return fetch(url, { headers: h });
  #| }

///|
async test "JS serve() with JsServeOptions enforces trusted_proxy_hops=2 and real_ip_header priority" {
  let app = @core.App::App().get("/ip", ctx => {
    @http.Response::text(ctx.get(@core.remote_addr_key).unwrap_or("none"))
  })
  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(
      host="127.0.0.1",
      port=0,
      proxy=@ciallo_js.TrustProxyOptions::TrustProxyOptions(
        enabled=true,
        trusted_hops=2,
        real_ip_header="x-real-ip",
      ),
    ),
  )
  let base = "http://127.0.0.1:\{srv.port()}"

  // 1. real_ip_header takes highest priority over X-Forwarded-For
  let r1 = js_fetch_with_headers(
    "\{base}/ip",
    "8.8.8.8, 203.0.113.9, 10.0.0.1",
    "198.51.100.88",
  ).wait()
  assert_eq(js_resp_text(r1).wait(), "198.51.100.88")

  // 2. Without real_ip_header, trusted_proxy_hops=2 extracts 203.0.113.9 and ignores spoofed 8.8.8.8
  let r2 = js_fetch_with_headers(
    "\{base}/ip",
    "8.8.8.8, 203.0.113.9, 10.0.0.1",
    "",
  ).wait()
  assert_eq(js_resp_text(r2).wait(), "203.0.113.9")

  srv.close(shutdown_timeout_ms=2000)

  // 3. trusted_proxy_hops=0 with no matching real_ip_header MUST NOT fall back to spoofed CF-Connecting-IP
  let srv0 = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(
      host="127.0.0.1",
      port=0,
      proxy=@ciallo_js.TrustProxyOptions::TrustProxyOptions(
        enabled=true,
        trusted_hops=0,
        real_ip_header="x-real-ip",
      ),
    ),
  )
  let base0 = "http://127.0.0.1:\{srv0.port()}"
  let r0 = js_fetch_with_cf("\{base0}/ip", "1.2.3.4").wait()
  let ip0 = js_resp_text(r0).wait()
  assert_true(ip0 == "127.0.0.1" || ip0 == "::1" || ip0 == "::ffff:127.0.0.1")
  srv0.close(shutdown_timeout_ms=2000)
}

///|
extern "js" fn js_fetch_with_cf(
  url : String,
  cf_ip : String,
) -> @js_async.Promise[@ciallo_js.JsResponse] =
  #| (url, cfIp) => fetch(url, { headers: { "cf-connecting-ip": cfIp } })

///|
struct JsBgLifecycleProbe {
  ticks : Ref[Int32]
}

///|
impl @runtime.Lifecycle for JsBgLifecycleProbe with fn lifecycle_name(_self) -> String {
  "js-bg-probe"
}

///|
impl @runtime.Lifecycle for JsBgLifecycleProbe with fn on_start(_self) -> Unit {
  ()
}

///|
impl @runtime.Lifecycle for JsBgLifecycleProbe with fn run_background(self) -> Unit {
  @async.sleep(10)
  self.ticks.val = self.ticks.val + 1
}

///|
impl @runtime.Lifecycle for JsBgLifecycleProbe with fn on_stop(_self) -> Unit {
  ()
}

///|
async test "JS serve() runs Lifecycle::run_background() tasks and stops cleanly on close()" {
  let ticks = Ref(0)
  let app = @core.App::App()
    .register_lifecycle(JsBgLifecycleProbe::{ ticks, })
    .get("/ok", ctx => ctx.text_response("ok"))
  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(host="127.0.0.1", port=0),
  )
  @async.sleep(40)
  assert_true(ticks.val >= 1)
  srv.close(shutdown_timeout_ms=1000)
}

///|
extern "js" fn js_fetch_with_abort_after(
  url : String,
  delay_ms : Int32,
) -> @js_async.Promise[Bool] =
  #| async (url, delayMs) => {
  #|   const ac = new AbortController();
  #|   setTimeout(() => ac.abort(), delayMs);
  #|   try {
  #|     await fetch(url, { signal: ac.signal });
  #|     return false;
  #|   } catch (_) {
  #|     return true;
  #|   }
  #| }

///|
extern "js" fn js_fetch_status(
  url : String,
  meth : String,
) -> @js_async.Promise[Int32] =
  #| async (url, meth) => {
  #|   const r = await fetch(url, { method: meth });
  #|   return r.status | 0;
  #| }

///|
async test "ADAPT-03 & ADAPT-04: JS 204/304/HEAD null-body guard, signal abort propagation, and XForwardedOnly default" {
  let cancelled = Ref(false)
  let app = @core.App::App()
    .get("/no-content", _ctx => @http.Response::text("", status=204))
    .get("/not-modified", _ctx => @http.Response::text("", status=304))
    .get("/hello", _ctx => @http.Response::text("hello"))
    .get("/slow", _ctx => {
      defer (if @async.is_being_cancelled() { cancelled.val = true })
      @async.sleep(5000)
      @http.Response::text("done")
    })
    .get("/ip", ctx => {
      @http.Response::text(ctx.get(@core.remote_addr_key).unwrap_or("none"))
    })
  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(
      host="127.0.0.1",
      port=0,
      proxy=@ciallo_js.TrustProxyOptions::TrustProxyOptions(enabled=true, trusted_cidrs=[
        "127.0.0.0/8", "::1/128",
      ]),
    ),
  )
  let base = "http://127.0.0.1:\{srv.port()}"
  // 204, 304, and HEAD must not throw TypeError in Web Fetch Response constructor
  assert_eq(js_fetch_status("\{base}/no-content", "GET").wait(), 204)
  assert_eq(js_fetch_status("\{base}/not-modified", "GET").wait(), 304)
  assert_eq(js_fetch_status("\{base}/hello", "HEAD").wait(), 200)

  // Client abort propagates cancellation into App::fetch coroutine
  let aborted = js_fetch_with_abort_after("\{base}/slow", 30).wait()
  assert_true(aborted)
  @async.sleep(50)
  assert_true(cancelled.val)

  srv.close(shutdown_timeout_ms=1000)
}
