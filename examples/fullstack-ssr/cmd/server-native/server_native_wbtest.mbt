///|
async test "TASK-6.2 (native QuickJS rom_data=true): Promise.all loopback fetch, Streaming Suspense, SWR, and zero lease leak" {
  let engine = build_native_engine(pool_size=2, min_idle=2)
  engine.on_start()
  defer @async.protect_from_cancel(() => engine.on_stop())

  let kv = @ciallo.MemoryKv::MemoryKv()
  let app = @ssr_demo.build_fullstack_app(ssr_engine=engine, kv~)

  // 1. SSR Home page: concurrent Promise.all loopback_fetch (/api/posts + /api/stats) + AsyncLocalStorage
  let home1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/?viewer=alice"),
  )
  assert_eq(home1.status, 200)
  assert_eq(home1.headers.get("x-ssr-viewer"), Some("alice"))
  assert_eq(home1.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  let html1 = home1.body.read_all_text()
  assert_true(html1.contains("Ciallo WinterTC SSR (2 posts)"))
  assert_true(html1.contains("WinterTC Dual-Track SSR"))
  assert_true(html1.contains("Zero-Copy QuickJS Bytecode Pool"))
  assert_true(html1.contains("data-viewer=\"alice\""))
  assert_true(html1.contains("data-runtime=\"ciallo-v0.4\""))

  // Second request hits SWR cache
  let home2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/?viewer=alice"),
  )
  assert_eq(home2.status, 200)
  assert_eq(home2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))

  // 2. Streaming Suspense SSR (/stream returns chunked ReadableStream)
  let stream_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/stream?viewer=bob"),
  )
  assert_eq(stream_resp.status, 200)
  assert_eq(stream_resp.headers.get("x-ssr-mode"), Some("stream"))
  let stream_html = stream_resp.body.read_all_text()
  assert_true(stream_html.contains("Loading feed for bob..."))
  assert_true(stream_html.contains("<template id=\"B:0\">"))
  assert_true(stream_html.contains("Zero-Copy QuickJS Bytecode Pool"))

  // 3. Prerender route (/about)
  let about = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about"),
  )
  assert_eq(about.status, 200)
  assert_true(about.body.read_all_text().contains("About Ciallo WinterTC SSR"))

  // All worker leases returned cleanly
  assert_eq(engine.pool_stats().in_use, 0)
}
