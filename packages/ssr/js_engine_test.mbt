///|
extern "js" fn js_make_test_module_handler() -> @ssr.JsFetchHandler =
  #| () => ({
  #|   async fetch(req, env, ctx) {
  #|     const url = new URL(req.url);
  #|     if (url.pathname === "/throw") {
  #|       throw new Error("esm boom");
  #|     }
  #|     if (url.pathname === "/self") {
  #|       return await env.fetch("http://ciallo.internal/self");
  #|     }
  #|     if (url.pathname === "/proto-rel") {
  #|       return await env.fetch("//evil.example/steal");
  #|     }
  #|     if (url.pathname === "/req-init") {
  #|       const baseReq = new Request("http://ciallo.internal/api/echo");
  #|       const echoed = await env.fetch(baseReq, { method: "POST", body: "init-body" });
  #|       return new Response("echo:" + await echoed.text(), { status: 200 });
  #|     }
  #|     if (url.pathname === "/abort-slow") {
  #|       globalThis.__cialloJsSsrAborted = false;
  #|       await new Promise((resolve) => {
  #|         const timer = setTimeout(resolve, 300);
  #|         req.signal.addEventListener("abort", () => {
  #|           globalThis.__cialloJsSsrAborted = true;
  #|           clearTimeout(timer);
  #|         });
  #|       });
  #|       return new Response("late", { status: 200 });
  #|     }
  #|     let apiText = "";
  #|     if (url.pathname === "/with-loopback") {
  #|       const apiResp = await env.fetch("http://ciallo.internal/api/hello");
  #|       apiText = await apiResp.text();
  #|     }
  #|     let bgDone = false;
  #|     ctx.waitUntil(Promise.resolve().then(() => { bgDone = true; globalThis.__cialloJsSsrBg = bgDone; }));
  #|     const encoder = new TextEncoder();
  #|     const stream = new ReadableStream({
  #|       start(controller) {
  #|         controller.enqueue(encoder.encode("<h1>" + url.pathname + ":"));
  #|         controller.enqueue(encoder.encode(apiText + "</h1>"));
  #|         controller.close();
  #|       },
  #|     });
  #|     const headers = new Headers({ "content-type": "text/html; charset=utf-8", "x-esm": "module" });
  #|     headers.append("set-cookie", "a=1; Path=/");
  #|     headers.append("set-cookie", "b=2; Path=/; HttpOnly");
  #|     return new Response(stream, { status: 200, headers });
  #|   },
  #| })

///|
extern "js" fn js_read_aborted_flag() -> Bool =
  #| () => Boolean(globalThis.__cialloJsSsrAborted)

///|
extern "js" fn js_make_test_fn_handler() -> @ssr.JsFetchHandler =
  #| () => (req) => new Response("fn:" + new URL(req.url).pathname, { status: 200 })

///|
extern "js" fn js_read_bg_flag() -> Bool =
  #| () => Boolean(globalThis.__cialloJsSsrBg)

///|
async test "REQ-SSR-04 (js): JsNativeModuleEngine bridges WinterTC ESM module, streaming body, multi Set-Cookie, loopback, and waitUntil" {
  let mod_engine = @ssr.JsNativeModuleEngine::from_esm_handler(
    js_make_test_module_handler(),
  )
  let app = @core.App::App()
    .get("/api/hello", _ctx => @http.Response::text("from-ciallo-api"))
    .post("/api/echo", ctx => @http.Response::text(ctx.text()))
    .use_bundle(
      @ssr.SsrBundle::SsrBundle(
        engine=mod_engine,
        options=@ssr.SsrOptions::SsrOptions(
          max_loopback_depth=3,
          render_timeout_ms=50,
        ),
      ),
    )

  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let r = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/with-loopback"),
    exec_ctx~,
  )
  assert_eq(r.status, 200)
  assert_eq(r.headers.get("x-esm"), Some("module"))
  assert_eq(r.body.read_all_text(), "<h1>/with-loopback:from-ciallo-api</h1>")
  assert_eq(r.cookies.length(), 2)
  assert_eq(r.cookies[0].name, "a")
  assert_eq(r.cookies[1].name, "b")
  assert_true(r.cookies[1].http_only)
  exec_ctx.drain_background()
  assert_true(js_read_bg_flag())

  // Thrown JS error maps cleanly to 500 RFC 9457
  let r_err = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/throw"),
  )
  assert_eq(r_err.status, 500)

  // Recursive JS env.fetch preserves LoopbackDepthExceeded -> HTTP 508 (NOT 500)
  let r_loop = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/self"),
  )
  assert_eq(r_loop.status, 508)
  assert_true(r_loop.body.read_all_text().contains("LOOPBACK_DEPTH_EXCEEDED"))

  // env.fetch(Request, reqInit) honors reqInit overrides
  let r_init = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/req-init"),
  )
  assert_eq(r_init.status, 200)
  assert_eq(r_init.body.read_all_text(), "echo:init-body")

  // Protocol-relative "//evil.example/steal" is rejected (not rewritten to ciallo.internal)
  let r_pr = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/proto-rel"),
  )
  assert_true(r_pr.status == 500 || r_pr.status == 502)

  // Timeout aborts req.signal in JS handler and returns 504
  let r_to = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/abort-slow"),
  )
  assert_eq(r_to.status, 504)
  assert_true(js_read_aborted_flag())

  // Function-style handler also works
  let fn_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=@ssr.JsNativeModuleEngine::from_esm_handler(
        js_make_test_fn_handler(),
      ),
    ),
  )
  let r_fn = fn_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/hello-fn"),
  )
  assert_eq(r_fn.status, 200)
  assert_eq(r_fn.body.read_all_text(), "fn:/hello-fn")
}
