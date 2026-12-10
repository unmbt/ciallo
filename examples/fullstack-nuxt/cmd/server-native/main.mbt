///|
fn assert_cond(cond : Bool, msg : String) -> Unit {
  if !cond {
    abort("NUXT4 NATIVE E2E FAILED: \{msg}")
  }
}

///|
fn build_engine(
  pool_size~ : Int32 = 4,
  min_idle~ : Int32 = 1,
) -> @ssr_qjs.QjsSsrEngine {
  @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle=embedded_qjs_bundle(),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size~,
      min_idle~,
      max_cpu_slice_ms=1000,
      max_render_wall_ms=10000,
      max_memory_bytes=134_217_728L,
    ),
  )
}

///|
async fn run_e2e() -> Unit {
  let t0 = @async.now()
  let engine = build_engine(pool_size=2, min_idle=1)
  engine.on_start()
  let cold_start_ms = @async.now() - t0
  defer @async.protect_from_cancel(() => engine.on_stop())

  let kv = @ciallo.MemoryKv::MemoryKv()
  let assets = embedded_public_assets()
  let app = try! @nuxt_demo.build_fullstack_app(ssr_engine=engine, assets~, kv~)

  // 1. First SSR render (cold route + Promise.all loopback + unctx ALS + Vue 3.5 SSR + Nuxt hydration)
  let r0 = @async.now()
  let resp1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/?viewer=alice"),
  )
  let ttfb_cold_ms = @async.now() - r0
  let html1 = resp1.body.read_all_text()
  if resp1.status != 200 {
    println("STATUS=\{resp1.status} BODY=\{html1}")
  }
  assert_cond(resp1.status == 200, "expected 200 on /, got \{resp1.status}")
  assert_cond(
    resp1.headers.get("x-ciallo-ssr-cache") == Some("MISS"),
    "expected SWR MISS on first /",
  )
  let als_viewer = resp1.headers.get("x-nuxt-als-viewer").unwrap_or("")
  assert_cond(
    als_viewer == "alice",
    "expected Nitro unctx AsyncLocalStorage header x-nuxt-als-viewer=alice, got \{als_viewer}",
  )
  assert_cond(
    html1.contains("Ciallo + Nuxt 4 Fullstack"),
    "missing heading in Nuxt 4 HTML",
  )
  assert_cond(
    html1.contains("WinterTC Dual-Track SSR"),
    "missing post 1 title in Nuxt 4 HTML",
  )
  assert_cond(
    html1.contains("Zero-Copy QuickJS Bytecode Pool"),
    "missing post 2 title in Nuxt 4 HTML",
  )
  assert_cond(
    html1.contains("data-framework=\"nuxt4\""),
    "missing data-framework=nuxt4",
  )
  assert_cond(
    html1.contains("data-viewer=\"alice\""),
    "missing data-viewer=alice",
  )
  assert_cond(
    html1.contains("data-runtime=\"ciallo-v0.4\""),
    "missing data-runtime=ciallo-v0.4",
  )
  assert_cond(
    html1.contains("__NUXT_DATA__"),
    "missing Nuxt 4 __NUXT_DATA__ hydration payload",
  )

  // 2. Warm dynamic render
  let r1 = @async.now()
  let resp_warm = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/?viewer=bob"),
  )
  let ttfb_warm_ms = @async.now() - r1
  let html_warm = resp_warm.body.read_all_text()
  assert_cond(resp_warm.status == 200, "expected 200 on warm /?viewer=bob")
  assert_cond(
    resp_warm.headers.get("x-nuxt-als-viewer") == Some("bob"),
    "expected Nitro unctx AsyncLocalStorage header x-nuxt-als-viewer=bob",
  )
  assert_cond(
    html_warm.contains("data-viewer=\"bob\""),
    "missing data-viewer=bob on warm render",
  )

  // 3. SWR cache hit on repeated /?viewer=alice
  let resp2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/?viewer=alice"),
  )
  assert_cond(resp2.status == 200, "expected 200 on SWR hit")
  assert_cond(
    resp2.headers.get("x-ciallo-ssr-cache") == Some("HIT"),
    "expected SWR HIT on repeated /?viewer=alice",
  )

  // 4. Interactive POST /api/posts + Cookie SWR bypass
  let create_hdrs = @http.Headers::Headers()
  create_hdrs.set("content-type", "application/json")
  let created_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/api/posts",
      headers=create_hdrs,
      body=@http.Body::Text("{\"title\":\"Live Nuxt 4 Note\"}"),
    ),
  )
  assert_cond(created_resp.status == 201, "expected 201 on POST /api/posts")
  let cookie_headers = @http.Headers::Headers()
  cookie_headers.set("cookie", "session=ciallo-demo-user")
  let resp_cookie = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/?viewer=alice",
      headers=cookie_headers,
    ),
  )
  let html_cookie = resp_cookie.body.read_all_text()
  assert_cond(resp_cookie.status == 200, "expected 200 on cookie request")
  assert_cond(
    resp_cookie.headers.get("x-ciallo-ssr-cache") != Some("HIT"),
    "cookie request must bypass SWR cache",
  )
  assert_cond(
    html_cookie.contains("data-has-cookie=\"true\""),
    "Nuxt 4 SSR did not observe incoming Cookie header",
  )
  assert_cond(
    html_cookie.contains("Live Nuxt 4 Note"),
    "Nuxt 4 SSR did not reflect newly created post on fresh cookie render",
  )

  // 5. /_nuxt/* immutable precompressed static asset served directly from MemoryAssetSource
  let mut found_nuxt_asset : String? = None
  for part in html1.split("\"") {
    if part.has_prefix("/_nuxt/") && part.has_suffix(".js") {
      found_nuxt_asset = Some(part.to_owned())
      break
    }
  }
  match found_nuxt_asset {
    Some(asset_path) => {
      let ah = @http.Headers::Headers()
      ah.set("accept-encoding", "gzip")
      let a_resp = app.fetch(
        @http.Request::Request(
          meth=@http.Method::Get,
          url=asset_path,
          headers=ah,
        ),
      )
      assert_cond(
        a_resp.status == 200,
        "expected 200 for static asset \{asset_path}, got \{a_resp.status}",
      )
      assert_cond(
        a_resp.headers.get("etag") is Some(_),
        "static asset missing strong ETag",
      )
      let cc = a_resp.headers.get("cache-control").unwrap_or("")
      assert_cond(
        cc.contains("immutable"),
        "expected immutable cache-control on /_nuxt/*, got \{cc}",
      )
      assert_cond(
        a_resp.headers.get("content-encoding") == Some("gzip"),
        "expected precompressed gzip on /_nuxt/* JS asset",
      )
    }
    None =>
      assert_cond(false, "could not find /_nuxt/*.js asset link in Nuxt 4 HTML")
  }

  // 6. OpenAPI + Scalar docs + RFC 9457 404
  let docs_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/docs"),
  )
  assert_cond(docs_resp.status == 200, "expected 200 on /docs")
  let api_404 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/does-not-exist"),
  )
  assert_cond(api_404.status == 404, "expected 404 on /api/does-not-exist")
  assert_cond(
    api_404.headers
    .get("content-type")
    .unwrap_or("")
    .contains("application/problem+json"),
    "expected RFC 9457 problem+json on /api/does-not-exist",
  )

  // 7. Zero worker lease leak
  assert_cond(
    engine.pool_stats().in_use == 0,
    "expected pool_stats().in_use == 0, got \{engine.pool_stats().in_use}",
  )

  println(
    "NUXT4_NATIVE_OK cold_start_ms=\{cold_start_ms} ttfb_cold_ms=\{ttfb_cold_ms} ttfb_warm_ms=\{ttfb_warm_ms} html_bytes=\{html1.length()}",
  )
}

///|
async fn main {
  @async.pause()
  let args = @env.args()
  let mut is_e2e = false
  let mut port : Int32 = 8080
  let mut i = 1
  while i < args.length() {
    if args[i] == "--e2e" {
      is_e2e = true
    } else if args[i] == "--port" && i + 1 < args.length() {
      port = @string.parse_int(args[i + 1]) catch { _ => 8080 }
      i = i + 1
    }
    i = i + 1
  }
  if is_e2e {
    run_e2e()
    return
  }

  let engine = build_engine(pool_size=4, min_idle=1)
  let assets = embedded_public_assets()
  let app = try! @nuxt_demo.build_fullstack_app(
    ssr_engine=engine,
    assets~,
    ssr_lifecycle=engine,
    ssr_health_check=engine,
  )
  @ciallo_native.serve(
    app,
    options=@ciallo_native.NativeServerOptions::NativeServerOptions(port~),
    on_listen=bound_port => {
      println("")
      println(
        "  Ciallo + Nuxt 4 Fullstack Demo (Native QuickJS-NG .rodata single binary)",
      )
      println("  ➜  App:      http://127.0.0.1:\{bound_port}/")
      println("  ➜  API Docs: http://127.0.0.1:\{bound_port}/docs")
      println("  ➜  OpenAPI:  http://127.0.0.1:\{bound_port}/openapi.json")
      println("")
    },
  )
}
