///|
fn assert_cond(cond : Bool, msg : String) -> Unit {
  if !cond {
    abort("VINEXT NATIVE E2E FAILED: \{msg}")
  }
}

///|
fn is_esm_module_file(name : String) -> Bool {
  let lower = name.to_lower()
  lower.has_suffix(".js") ||
  lower.has_suffix(".mjs") ||
  lower.has_suffix(".ts") ||
  lower.has_suffix(".mts")
}

///|
const MAX_SCAN_DEPTH : Int32 = 32

///|
async fn scan_esm_dir(
  abs_dir : String,
  rel_prefix : String,
  depth : Int32,
  out : Array[(String, Bytes)],
) -> Unit {
  if depth > MAX_SCAN_DEPTH {
    abort(
      "VINEXT NATIVE V8 FAILED: directory depth limit exceeded under '\{abs_dir}'",
    )
  }
  let entries = @fs.readdir(abs_dir, sort=true)
  for name in entries {
    let full_path = "\{abs_dir}/\{name}"
    let rel_path = if rel_prefix == "" {
      "/\{name}"
    } else {
      "\{rel_prefix}/\{name}"
    }
    match @fs.kind(full_path) {
      @fs.FileKind::Directory =>
        scan_esm_dir(full_path, rel_path, depth + 1, out)
      @fs.FileKind::Regular =>
        if is_esm_module_file(name) {
          let bytes = @fs.read_binary(full_path)
          out.push((rel_path, bytes))
        }
      _ => ()
    }
  }
}

///|
async fn load_esm_modules(server_dir : String) -> Array[(String, Bytes)] {
  let modules : Array[(String, Bytes)] = []
  scan_esm_dir(server_dir, "", 0, modules)
  if modules.is_empty() {
    abort(
      "VINEXT NATIVE V8 FAILED: no ESM modules found under '\{server_dir}' (run `bun run build:frontend` first)",
    )
  }
  modules
}

///|
fn build_engine(
  modules : Array[(String, Bytes)],
  pool_size~ : Int32 = 4,
  min_idle~ : Int32 = 1,
) -> @ssr_v8.V8SsrEngine {
  @ssr_v8.V8SsrEngine::from_embedded_sources(
    entry_specifier="/index.js",
    modules~,
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(
      pool_size~,
      min_idle~,
      max_cpu_slice_ms=1000,
      max_render_wall_ms=10000,
      max_heap_mb=128,
      enable_snapshot=true,
      enable_code_cache=true,
    ),
  )
}

///|
async fn run_e2e(server_dir : String) -> Unit {
  let modules = load_esm_modules(server_dir)
  let t0 = @async.now()
  let engine = build_engine(modules, pool_size=2, min_idle=1)
  engine.on_start()
  let cold_start_ms = @async.now() - t0
  defer @async.protect_from_cancel(() => engine.on_stop())

  let kv = @ciallo.MemoryKv::MemoryKv()
  let assets = embedded_public_assets()
  let app = try! @vinext_demo.build_fullstack_app(
    ssr_engine=engine,
    assets~,
    kv~,
  )

  // 1. Streaming SSR render on /stream?viewer=alice (real React 19 renderToReadableStream + <Suspense>)
  let r0 = @async.now()
  let resp1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/stream?viewer=alice"),
  )
  let ttfb_cold_ms = @async.now() - r0
  let mut stream_chunks : Int32 = 0
  let html1 = match resp1.body {
    @http.Body::Stream(stream) => {
      let sb = StringBuilder()
      while true {
        match (stream.next_chunk)() {
          Some(chunk) => {
            stream_chunks = stream_chunks + 1
            sb.write_string(@utf8.decode_lossy(chunk))
          }
          None => break
        }
      }
      sb.to_string()
    }
    _ => resp1.body.read_all_text()
  }
  assert_cond(
    resp1.status == 200,
    "expected 200 on /stream, got \{resp1.status}",
  )
  assert_cond(
    stream_chunks >= 2,
    "expected >= 2 streamed chunks from React 19 Suspense, got \{stream_chunks}",
  )
  assert_cond(
    html1.contains("Ciallo + Vinext React 19 (") &&
    html1.contains("posts)</h1>"),
    "missing heading in Vinext HTML",
  )
  assert_cond(
    html1.contains("<template id=\"B:0\">"),
    "missing React 19 <Suspense> streaming template <template id=\"B:0\">",
  )
  assert_cond(
    html1.contains("data-suspense=\"fallback\""),
    "missing React 19 <Suspense> fallback shell",
  )
  assert_cond(
    html1.contains("WinterTC Dual-Track SSR"),
    "missing post 1 title in Vinext HTML",
  )
  assert_cond(
    html1.contains("Zero-Copy QuickJS Bytecode Pool"),
    "missing post 2 title in Vinext HTML",
  )
  assert_cond(
    html1.contains("data-framework=\"vinext-react19\""),
    "missing data-framework=vinext-react19",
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
    html1.contains("data-slow-count=\"2\""),
    "missing data-slow-count=2",
  )

  // 2. Warm render timing
  let r1 = @async.now()
  let resp_warm = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/stream?viewer=bob"),
  )
  let ttfb_warm_ms = @async.now() - r1
  let html_warm = resp_warm.body.read_all_text()
  assert_cond(
    resp_warm.status == 200,
    "expected 200 on warm /stream?viewer=bob",
  )
  assert_cond(
    html_warm.contains("data-viewer=\"bob\""),
    "missing data-viewer=bob on warm render",
  )

  // 3. Interactive POST /api/posts + Cookie/headers() ALS propagation & SWR bypass on /
  let create_hdrs = @http.Headers::Headers()
  create_hdrs.set("content-type", "application/json")
  let created_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/api/posts",
      headers=create_hdrs,
      body=@http.Body::Text("{\"title\":\"Live React 19 Note\"}"),
    ),
  )
  assert_cond(created_resp.status == 201, "expected 201 on POST /api/posts")

  let cookie_headers = @http.Headers::Headers()
  cookie_headers.set("cookie", "session=ciallo-demo-user")
  let resp_cookie = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/?viewer=cookie-user",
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
    "Vinext cookies()/headers() ALS did not observe Cookie header",
  )
  assert_cond(
    html_cookie.contains("Live React 19 Note"),
    "Vinext SSR did not reflect newly created post",
  )

  // 4. Mid-stream cancel test: read first chunk then cancel, verify pool_stats().in_use == 0
  let cancel_exec_ctx = @ciallo.ExecutionContext::ExecutionContext()
  let resp_cancel = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/stream?viewer=cancel-user",
    ),
    exec_ctx=cancel_exec_ctx,
  )
  assert_cond(resp_cancel.status == 200, "expected 200 before cancel")
  match resp_cancel.body {
    @http.Body::Stream(stream) => {
      let first = (stream.next_chunk)()
      assert_cond(first is Some(_), "expected at least one streaming chunk")
      assert_cond(
        engine.pool_stats().in_use == 1,
        "expected in_use == 1 while streaming",
      )
      (stream.cancel)("client disconnected mid-stream")
    }
    _ => assert_cond(false, "expected Body::Stream on /stream for cancel test")
  }
  cancel_exec_ctx.drain_background()
  assert_cond(
    engine.pool_stats().in_use == 0,
    "expected pool_stats().in_use == 0 after mid-stream cancel, got \{engine.pool_stats().in_use}",
  )

  // 5. Subsequent request after tainted worker teardown succeeds cleanly
  let resp_after = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/stream?viewer=recovered",
    ),
  )
  let html_after = resp_after.body.read_all_text()
  assert_cond(resp_after.status == 200, "expected 200 after worker recovery")
  assert_cond(
    html_after.contains("data-viewer=\"recovered\""),
    "missing data-viewer=recovered after cancel recovery",
  )
  assert_cond(
    engine.pool_stats().in_use == 0,
    "expected pool_stats().in_use == 0 after recovery request",
  )

  // 6. Scalar /docs + RFC 9457 /api 404
  let docs_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/docs"),
  )
  assert_cond(docs_resp.status == 200, "expected 200 on /docs")
  let api_404 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/missing"),
  )
  assert_cond(api_404.status == 404, "expected 404 on /api/missing")

  println(
    "VINEXT_NATIVE_V8_OK modules=\{modules.length()} cold_start_ms=\{cold_start_ms} ttfb_cold_ms=\{ttfb_cold_ms} ttfb_warm_ms=\{ttfb_warm_ms} stream_chunks=\{stream_chunks} html_bytes=\{html1.length()}",
  )
}

///|
async fn main {
  @async.pause()
  let args = @env.args()
  let mut is_e2e = false
  let mut port : Int32 = 8081
  let mut server_dir = "dist/server"
  let mut i = 1
  while i < args.length() {
    if args[i] == "--e2e" {
      is_e2e = true
    } else if args[i] == "--port" && i + 1 < args.length() {
      port = @string.parse_int(args[i + 1]) catch { _ => 8081 }
      i = i + 1
    } else if args[i] == "--server-dir" && i + 1 < args.length() {
      server_dir = args[i + 1]
      i = i + 1
    }
    i = i + 1
  }
  if is_e2e {
    run_e2e(server_dir) catch {
      @http.StreamError::StreamReadError(msg) =>
        abort("VINEXT NATIVE V8 E2E StreamReadError: \{msg}")
      err => abort("VINEXT NATIVE V8 E2E Error: \{err}")
    }
    return
  }

  let modules = load_esm_modules(server_dir)
  let engine = build_engine(modules, pool_size=4, min_idle=1)
  let assets = embedded_public_assets()
  let app = try! @vinext_demo.build_fullstack_app(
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
        "  Ciallo + Vinext React 19 Fullstack Demo (Native V8 15.9 JIT + Heap Snapshot + Code Cache)",
      )
      println("  ➜  App:            http://127.0.0.1:\{bound_port}/")
      println(
        "  ➜  Streaming Demo: http://127.0.0.1:\{bound_port}/stream?delay=600",
      )
      println("  ➜  API Docs:       http://127.0.0.1:\{bound_port}/docs")
      println(
        "  ➜  OpenAPI:        http://127.0.0.1:\{bound_port}/openapi.json",
      )
      println("")
    },
  )
}
