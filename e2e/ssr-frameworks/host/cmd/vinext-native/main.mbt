///|
fn assert_cond(cond : Bool, msg : String) -> Unit {
  if !cond {
    abort("VINEXT NATIVE E2E FAILED: \{msg}")
  }
}

///|
async fn main {
  @async.pause()
  let t0 = @async.now()
  let engine = @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle=embedded_qjs_bundle(),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size=2,
      min_idle=1,
      max_cpu_slice_ms=1000,
      max_render_wall_ms=10000,
      max_memory_bytes=134_217_728L,
    ),
  )
  engine.on_start()
  let cold_start_ms = @async.now() - t0
  defer @async.protect_from_cancel(() => engine.on_stop())

  let kv = @ciallo.MemoryKv::MemoryKv()
  let assets = embedded_public_assets()
  let app = try! @e2e_host.build_e2e_app(
    ssr_engine=engine,
    assets~,
    kv~,
    debug=true,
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
        let next_res = Ok((stream.next_chunk)()) catch {
          @http.StreamError::StreamReadError(msg) => {
            println("REQ1_STREAM_READ_ERR (chunks=\{stream_chunks}): \{msg}")
            Err(msg)
          }
          err => {
            println("REQ1_STREAM_ERR: \{err}")
            Err("other")
          }
        }
        match next_res {
          Ok(Some(chunk)) => {
            stream_chunks = stream_chunks + 1
            sb.write_string(@utf8.decode_lossy(chunk))
          }
          Ok(None) => break
          Err(msg) => abort("REQ1 failed: \{msg}")
        }
      }
      sb.to_string()
    }
    _ => resp1.body.read_all_text()
  }
  if resp1.status != 200 {
    println("STATUS=\{resp1.status} BODY=\{html1}")
  }
  assert_cond(
    resp1.status == 200,
    "expected 200 on /stream, got \{resp1.status}",
  )
  assert_cond(
    stream_chunks >= 2,
    "expected >= 2 streamed chunks from React 19 Suspense, got \{stream_chunks}",
  )
  if !(html1.contains("Ciallo Vinext React 19 SSR (") &&
    html1.contains("posts)</h1>")) {
    let n = if html1.length() > 1600 { 1600 } else { html1.length() }
    abort(
      "missing heading (chunks=\{stream_chunks}, len=\{html1.length()}): \{html1[:n]}",
    )
  }
  if !html1.contains("<template id=\"B:0\">") {
    println("HTML_LEN=\{html1.length()} CHUNKS=\{stream_chunks}")
    let preview_end = if html1.length() > 1600 { 1600 } else { html1.length() }
    println("HTML_PREVIEW=\{html1[:preview_end]}")
  }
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
  let html_warm = resp_warm.body.read_all_text() catch {
    @http.StreamError::StreamReadError(msg) => abort("WARM_STREAM_ERR: \{msg}")
    err => abort("WARM_ERR: \{err}")
  }
  assert_cond(
    resp_warm.status == 200,
    "expected 200 on warm /stream?viewer=bob",
  )
  if !html_warm.contains("data-viewer=\"bob\"") {
    let n = if html_warm.length() > 1600 { 1600 } else { html_warm.length() }
    println("WARM_HTML_PREVIEW=\{html_warm[:n]}")
  }
  assert_cond(
    html_warm.contains("data-viewer=\"bob\""),
    "missing data-viewer=bob on warm render",
  )

  // 3. Cookie + headers() ALS propagation & SWR bypass on /
  let cookie_headers = @http.Headers::Headers()
  cookie_headers.set("cookie", "session=ciallo-secret")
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

  println(
    "VINEXT_NATIVE_OK cold_start_ms=\{cold_start_ms} ttfb_cold_ms=\{ttfb_cold_ms} ttfb_warm_ms=\{ttfb_warm_ms} stream_chunks=\{stream_chunks} html_bytes=\{html1.length()}",
  )
}
