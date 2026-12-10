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

///|
extern "js" fn js_install_external_fetch_spy() -> Unit =
  #| () => {
  #|   globalThis.__cialloTestSavedFetch = globalThis.fetch;
  #|   globalThis.__cialloTestExternalCalls = [];
  #|   globalThis.fetch = async (input, _init) => {
  #|     const url = typeof input === "string"
  #|       ? input
  #|       : (input instanceof URL ? input.href : String(input?.url ?? ""));
  #|     globalThis.__cialloTestExternalCalls.push(url);
  #|     return new Response("external:" + url, { status: 200 });
  #|   };
  #| }

///|
extern "js" fn js_restore_external_fetch_spy() -> Unit =
  #| () => {
  #|   if (globalThis.__cialloTestSavedFetch) {
  #|     globalThis.fetch = globalThis.__cialloTestSavedFetch;
  #|     delete globalThis.__cialloTestSavedFetch;
  #|   }
  #| }

///|
extern "js" fn js_take_external_fetch_calls() -> FixedArray[String] =
  #| () => {
  #|   const list = Array.isArray(globalThis.__cialloTestExternalCalls)
  #|     ? globalThis.__cialloTestExternalCalls.slice()
  #|     : [];
  #|   globalThis.__cialloTestExternalCalls = [];
  #|   return list;
  #| }

///|
extern "js" fn js_make_global_fetch_test_handler() -> @ssr.JsFetchHandler =
  #| () => ({
  #|   async fetch(req, env) {
  #|     const url = new URL(req.url);
  #|     if (url.pathname === "/whoami-global") {
  #|       const delay = Number(url.searchParams.get("delay") || "0");
  #|       if (delay > 0) {
  #|         await new Promise((r) => setTimeout(r, delay));
  #|       }
  #|       const r1 = await globalThis.fetch("/api/whoami");
  #|       const t1 = await r1.text();
  #|       const r2 = await globalThis.fetch("http://ciallo.internal/api/whoami");
  #|       const t2 = await r2.text();
  #|       return new Response(t1 + "|" + t2, { status: 200 });
  #|     }
  #|     if (url.pathname === "/external-and-spoof") {
  #|       const ext = await globalThis.fetch("https://external.example/data");
  #|       const spoof = await globalThis.fetch("http://ciallo.internal.evil.com/leak");
  #|       return new Response((await ext.text()) + ";" + (await spoof.text()), { status: 200 });
  #|     }
  #|     if (url.pathname === "/no-patch") {
  #|       const g = await globalThis.fetch("/api/whoami");
  #|       const e = await env.fetch("/api/whoami");
  #|       return new Response((await g.text()) + "|" + (await e.text()), { status: 200 });
  #|     }
  #|     if (url.pathname === "/byte-stream-loopback") {
  #|       const enc = new TextEncoder();
  #|       let step = 0;
  #|       const stream = new ReadableStream({
  #|         type: "bytes",
  #|         async pull(controller) {
  #|           step += 1;
  #|           if (step === 1) {
  #|             const r = await globalThis.fetch("/api/whoami");
  #|             controller.enqueue(enc.encode("c1=" + (await r.text()) + ";"));
  #|           } else if (step === 2) {
  #|             const r = await globalThis.fetch("http://ciallo.internal/api/whoami");
  #|             controller.enqueue(enc.encode("c2=" + (await r.text())));
  #|           } else {
  #|             controller.close();
  #|           }
  #|         },
  #|       });
  #|       return new Response(stream, { status: 200 });
  #|     }
  #|     if (url.pathname === "/duck-typed") {
  #|       const r = await globalThis.fetch({ url: "/api/whoami" });
  #|       return new Response(await r.text(), { status: 200 });
  #|     }
  #|     return new Response("unknown", { status: 404 });
  #|   },
  #| })

///|
extern "js" fn js_is_loopback_als_empty() -> Bool =
  #| () => !(globalThis.__cialloLoopbackAls && globalThis.__cialloLoopbackAls.getStore() !== undefined)

///|
extern "js" fn js_fetch_patched_flag() -> Bool =
  #| () => Boolean(globalThis.__cialloFetchPatched)

///|
async test "TASK-01 (js): JsNativeModuleEngine auto-patches globalThis.fetch via AsyncLocalStorage with zero concurrent cross-talk and external passthrough" {
  js_install_external_fetch_spy()
  defer js_restore_external_fetch_spy()

  let api_als_was_empty : Ref[Bool] = { val: false, }
  let engine = @ssr.JsNativeModuleEngine::from_esm_handler(
    js_make_global_fetch_test_handler(),
  )
  let app = @core.App::App()
    .get("/api/whoami", ctx => {
      api_als_was_empty.val = js_is_loopback_als_empty()
      let sid = ctx.cookie("sid").unwrap_or("anon")
      let tag = ctx.header("x-tag").unwrap_or("none")
      @http.Response::text("\{sid}:\{tag}")
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // 1. Two concurrent SSR renders with staggered delays and different cookies/headers must never cross-talk
  let res_alice : Ref[String] = { val: "", }
  let res_bob : Ref[String] = { val: "", }
  @async.with_task_group(group => {
    ignore(
      group.spawn(() => {
        let h = @http.Headers::Headers()
        h.set("cookie", "sid=alice")
        let r = app.fetch(
          @http.Request::Request(
            meth=@http.Method::Get,
            url="/whoami-global?delay=30",
            headers=h,
          ),
        )
        assert_eq(r.status, 200)
        res_alice.val = r.body.read_all_text()
      }),
    )
    ignore(
      group.spawn(() => {
        let h = @http.Headers::Headers()
        h.set("cookie", "sid=bob")
        let r = app.fetch(
          @http.Request::Request(
            meth=@http.Method::Get,
            url="/whoami-global?delay=5",
            headers=h,
          ),
        )
        assert_eq(r.status, 200)
        res_bob.val = r.body.read_all_text()
      }),
    )
  })
  assert_eq(res_alice.val, "alice:none|alice:none")
  assert_eq(res_bob.val, "bob:none|bob:none")
  assert_true(api_als_was_empty.val)
  assert_true(js_fetch_patched_flag())
  assert_eq(js_take_external_fetch_calls().length(), 0)

  // 1b. Lazy Web Byte Stream (type: "bytes", highWaterMark: 0 like React 19 renderToReadableStream)
  //     retains per-request loopback ALS inside pull() across concurrent streams!
  let bs_alice : Ref[String] = { val: "", }
  let bs_bob : Ref[String] = { val: "", }
  @async.with_task_group(group => {
    ignore(
      group.spawn(() => {
        let h = @http.Headers::Headers()
        h.set("cookie", "sid=stream-alice")
        let r = app.fetch(
          @http.Request::Request(
            meth=@http.Method::Get,
            url="/byte-stream-loopback",
            headers=h,
          ),
        )
        assert_eq(r.status, 200)
        bs_alice.val = r.body.read_all_text()
      }),
    )
    ignore(
      group.spawn(() => {
        let h = @http.Headers::Headers()
        h.set("cookie", "sid=stream-bob")
        let r = app.fetch(
          @http.Request::Request(
            meth=@http.Method::Get,
            url="/byte-stream-loopback",
            headers=h,
          ),
        )
        assert_eq(r.status, 200)
        bs_bob.val = r.body.read_all_text()
      }),
    )
  })
  assert_eq(bs_alice.val, "c1=stream-alice:none;c2=stream-alice:none")
  assert_eq(bs_bob.val, "c1=stream-bob:none;c2=stream-bob:none")
  assert_true(js_is_loopback_als_empty())
  assert_eq(js_take_external_fetch_calls().length(), 0)

  // 1c. Duck-typed { url: "/api/whoami" } is NOT intercepted as Request and falls through to origFetch
  let r_duck = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/duck-typed"),
  )
  assert_eq(r_duck.status, 200)
  assert_eq(r_duck.body.read_all_text(), "external:/api/whoami")
  ignore(js_take_external_fetch_calls())

  // 2. External URLs and host-spoofed `ciallo.internal.evil.com` pass through to original fetch
  let r_ext = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/external-and-spoof"),
  )
  assert_eq(r_ext.status, 200)
  assert_eq(
    r_ext.body.read_all_text(),
    "external:https://external.example/data;external:http://ciallo.internal.evil.com/leak",
  )
  let ext_calls = js_take_external_fetch_calls()
  assert_eq(ext_calls.length(), 2)
  assert_eq(ext_calls[0], "https://external.example/data")
  assert_eq(ext_calls[1], "http://ciallo.internal.evil.com/leak")

  // 3. patch_global_fetch=false leaves globalThis.fetch untouched while env.fetch still loops back
  let no_patch_engine = @ssr.JsNativeModuleEngine::from_esm_handler(
    js_make_global_fetch_test_handler(),
    patch_global_fetch=false,
  )
  let no_patch_app = @core.App::App()
    .get("/api/whoami", ctx => {
      @http.Response::text(ctx.cookie("sid").unwrap_or("anon"))
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine=no_patch_engine))
  let h_np = @http.Headers::Headers()
  h_np.set("cookie", "sid=carol")
  let r_np = no_patch_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/no-patch",
      headers=h_np,
    ),
  )
  assert_eq(r_np.status, 200)
  assert_eq(r_np.body.read_all_text(), "external:/api/whoami|carol")
}
