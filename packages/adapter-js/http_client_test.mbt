///|
async test "fetch_http_client performs real loopback GET, POST, and timeout against serve()" {
  let app = @core.App::App()
    .get("/ping", _ctx => @http.Response::text("pong-js"))
    .post("/echo", ctx => {
      let t = ctx.text()
      @http.Response::text("got:\{t}")
    })
    .get("/slow", _ctx => {
      @async.sleep(300)
      @http.Response::text("slow")
    })

  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(host="127.0.0.1", port=0),
  )
  defer @async.protect_from_cancel(() => srv.close())
  let base = "http://127.0.0.1:\{srv.port()}"
  let client = @ciallo_js.fetch_http_client(timeout_ms=5000)

  let r1 = @runtime.HttpClient::send(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/ping"),
  )
  inspect(r1.status, content="200")
  inspect(r1.body.read_all_text(), content="pong-js")

  let r2 = @runtime.HttpClient::send(
    client,
    @http.Request::Request(
      meth=@http.Method::Post,
      url="\{base}/echo",
      body=@http.Body::Text("hello"),
    ),
  )
  inspect(r2.status, content="200")
  inspect(r2.body.read_all_text(), content="got:hello")

  let fast = @ciallo_js.fetch_http_client(timeout_ms=40)
  try
    ignore(
      @runtime.HttpClient::send(
        fast,
        @http.Request::Request(meth=@http.Method::Get, url="\{base}/slow"),
      ),
    )
  catch {
    @runtime.RuntimeError::Timeout(_) => ()
    other => fail("expected Timeout, got \{Repr(other)}")
  } noraise {
    _ => fail("expected Timeout")
  }
}

///|
async test "fetch_http_client send_with_options: streaming upload/download, early cancel, idle timeout, and max_response_bytes" {
  let seen_accept_encoding : Ref[String] = { val: "", }
  let loop_hits : Ref[Int32] = { val: 0, }
  let app = @core.App::App()
    .post("/upload", ctx => {
      let body = ctx.bytes(max_bytes=1_048_576L)
      @http.Response::text("uploaded:\{body.length()}")
    })
    .get("/download", ctx => {
      seen_accept_encoding.val = ctx.header("accept-encoding").unwrap_or("")
      let chunk = Bytes::make(16_384, b'\x62')
      let sent : Ref[Int32] = { val: 0, }
      let stream = @http.ByteStream::ByteStream(next_chunk=() => {
        if sent.val >= 8 {
          None
        } else {
          sent.val = sent.val + 1
          Some(chunk)
        }
      })
      @http.Response::Response(
        status=200,
        headers=@http.Headers::Headers(entries=[
          ("content-type", "application/octet-stream"),
        ]),
        body=@http.Body::Stream(stream),
      )
    })
    .get("/drip", _ctx => {
      let step : Ref[Int32] = { val: 0, }
      let stream = @http.ByteStream::ByteStream(next_chunk=() => {
        if step.val == 0 {
          step.val = 1
          Some(b"chunk-one")
        } else if step.val == 1 {
          step.val = 2
          @async.sleep(400)
          Some(b"chunk-two")
        } else {
          None
        }
      })
      @http.Response::Response(
        status=200,
        headers=@http.Headers::Headers(entries=[
          ("content-type", "application/octet-stream"),
        ]),
        body=@http.Body::Stream(stream),
      )
    })
    .get("/redir", _ctx => @http.Response::redirect("/download", status=302))
    .get("/api/v1/items", _ctx => @http.Response::redirect("next", status=302))
    .get("/api/v1/next", ctx => {
      let page = ctx.query("page").unwrap_or("")
      if page.is_empty() {
        @http.Response::redirect("?page=2", status=302)
      } else {
        @http.Response::text("page:\{page}")
      }
    })
    .get("/loop", _ctx => {
      loop_hits.val = loop_hits.val + 1
      @http.Response::redirect("/loop", status=302)
    })

  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(host="127.0.0.1", port=0),
  )
  defer @async.protect_from_cancel(() => srv.close())
  let base = "http://127.0.0.1:\{srv.port()}"
  let client = @ciallo_js.fetch_http_client(timeout_ms=5000)

  // 1. Streaming outbound Body::Stream via Web ReadableStream + duplex: "half" (12 x 16KiB = 196,608 bytes)
  let up_chunk = Bytes::make(16_384, b'\x43')
  let up_idx : Ref[Int32] = { val: 0, }
  let up_stream = @http.ByteStream::ByteStream(next_chunk=() => {
    if up_idx.val >= 12 {
      None
    } else {
      up_idx.val = up_idx.val + 1
      Some(up_chunk)
    }
  })
  let up_resp = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(
      meth=@http.Method::Post,
      url="\{base}/upload",
      body=@http.Body::Stream(up_stream),
    ),
    @runtime.HttpSendOptions::HttpSendOptions(stream_response=false),
  )
  assert_eq(up_resp.status, 200)
  assert_eq(up_resp.body.read_all_text(), "uploaded:196608")

  // 2. Streaming inbound download (application/octet-stream) + decompress=false
  let dl_resp = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/download"),
    @runtime.HttpSendOptions::HttpSendOptions(
      stream_response=true,
      decompress=false,
    ),
  )
  assert_eq(dl_resp.status, 200)
  assert_eq(seen_accept_encoding.val, "identity")
  match dl_resp.body {
    @http.Body::Stream(s) => {
      let mut total = 0
      for ;; {
        match (s.next_chunk)() {
          Some(c) => total += c.length()
          None => break
        }
      }
      assert_eq(total, 131_072)
    }
    _ => fail("expected Body::Stream for stream_response=true")
  }

  // 3. Early client cancel immediately cancels reader & aborts upstream
  let early_resp = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/download"),
    @runtime.HttpSendOptions::HttpSendOptions(stream_response=true),
  )
  match early_resp.body {
    @http.Body::Stream(s) => {
      assert_true((s.next_chunk)() is Some(_))
      (s.cancel)("client_abort")
      assert_eq((s.next_chunk)(), None)
    }
    _ => fail("expected Body::Stream")
  }

  // 4. idle_read_timeout_ms triggers Timeout on stalled upstream
  let drip_resp = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/drip"),
    @runtime.HttpSendOptions::HttpSendOptions(
      stream_response=true,
      idle_read_timeout_ms=60,
    ),
  )
  match drip_resp.body {
    @http.Body::Stream(s) => {
      assert_eq((s.next_chunk)(), Some(b"chunk-one"))
      let timed_out = try {
        ignore((s.next_chunk)())
        false
      } catch {
        @runtime.RuntimeError::Timeout(_) => true
        other => fail("expected Timeout on idle stream, got \{Repr(other)}")
      }
      assert_true(timed_out)
    }
    _ => fail("expected Body::Stream")
  }

  // 5. max_response_bytes enforces payload ceiling on streaming response
  let capped_resp = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/download"),
    @runtime.HttpSendOptions::HttpSendOptions(
      stream_response=true,
      max_response_bytes=32_768L,
    ),
  )
  let hit_cap = try {
    ignore(capped_resp.body.read_all_bytes())
    false
  } catch {
    @http.StreamError::PayloadTooLarge(limit) => {
      assert_eq(limit, 32_768L)
      true
    }
    other => fail("expected PayloadTooLarge, got \{Repr(other)}")
  }
  assert_true(hit_cap)

  // 6. follow_redirects=false returns 302 directly
  let no_redir = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/redir"),
    @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=false),
  )
  assert_eq(no_redir.status, 302)

  // 7. R5 TASK-13: on_redirect Follow, Stop, and Reject
  let seen_hops : Array[String] = []
  let followed = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/redir"),
    @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=true, on_redirect=(
      hop,
      _cur,
      target,
    ) => {
      seen_hops.push("\{hop}:\{target}")
      @runtime.RedirectDecision::Follow
    }),
  )
  assert_eq(followed.status, 200)
  assert_eq(seen_hops.length(), 1)

  let stopped = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/redir"),
    @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=true, on_redirect=(
      _hop,
      _cur,
      _target,
    ) => @runtime.RedirectDecision::Stop),
  )
  assert_eq(stopped.status, 302)

  let rejected = try {
    ignore(
      @runtime.HttpClient::send_with_options(
        client,
        @http.Request::Request(meth=@http.Method::Get, url="\{base}/redir"),
        @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=true, on_redirect=(
          _hop,
          _cur,
          _target,
        ) => @runtime.RedirectDecision::Reject("blocked_ssrf_target")),
      ),
    )
    false
  } catch {
    @runtime.RuntimeError::IoFailure(msg) => msg.contains("blocked_ssrf_target")
    _ => false
  }
  assert_true(rejected)

  // 8. Relative path (`next`) and query-only (`?page=2`) redirect resolution via WHATWG URL
  let rel_hops : Array[String] = []
  let rel_resp = @runtime.HttpClient::send_with_options(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/api/v1/items"),
    @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=true, on_redirect=(
      hop,
      _cur,
      target,
    ) => {
      rel_hops.push("\{hop}:\{target}")
      @runtime.RedirectDecision::Follow
    }),
  )
  assert_eq(rel_resp.status, 200)
  assert_eq(rel_resp.body.read_all_text(), "page:2")
  assert_eq(rel_hops.length(), 2)
  assert_true(rel_hops[0].has_suffix("/api/v1/next"))
  assert_true(rel_hops[1].has_suffix("/api/v1/next?page=2"))

  // 9. Exceeding max_redirects terminates at 302 without looping forever
  let capped_client = @ciallo_js.fetch_http_client(
    timeout_ms=5000,
    max_redirects=2,
  )
  let loop_hops : Ref[Int32] = { val: 0, }
  let loop_resp = @runtime.HttpClient::send_with_options(
    capped_client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/loop"),
    @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=true, on_redirect=(
      _hop,
      _cur,
      _target,
    ) => {
      loop_hops.val = loop_hops.val + 1
      @runtime.RedirectDecision::Follow
    }),
  )
  assert_eq(loop_resp.status, 302)
  assert_eq(loop_hops.val, 2)
  assert_eq(loop_hits.val, 3)

  // 10. max_redirects is enforced even without an on_redirect hook (initial + N requests),
  // default cap is 5, max_redirects=0 performs no follow, and factory max_response_bytes caps buffered responses
  loop_hits.val = 0
  let capped_no_hook = @runtime.HttpClient::send(
    @ciallo_js.fetch_http_client(timeout_ms=5000, max_redirects=2),
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/loop"),
  )
  assert_eq(capped_no_hook.status, 302)
  assert_eq(loop_hits.val, 3)

  loop_hits.val = 0
  let zero_resp = @runtime.HttpClient::send(
    @ciallo_js.fetch_http_client(timeout_ms=5000, max_redirects=0),
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/loop"),
  )
  assert_eq(zero_resp.status, 302)
  assert_eq(loop_hits.val, 1)

  loop_hits.val = 0
  let default_loop = @runtime.HttpClient::send(
    @ciallo_js.fetch_http_client(timeout_ms=5000),
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/loop"),
  )
  assert_eq(default_loop.status, 302)
  assert_eq(loop_hits.val, 6)

  let small_cap = try {
    ignore(
      @runtime.HttpClient::send(
        @ciallo_js.fetch_http_client(timeout_ms=5000, max_response_bytes=1024L),
        @http.Request::Request(meth=@http.Method::Get, url="\{base}/download"),
      ),
    )
    false
  } catch {
    @runtime.RuntimeError::IoFailure(msg) => msg.contains("max_response_bytes")
    _ => false
  }
  assert_true(small_cap)
}

///|
async test "fetch_http_client default follow_redirects does not kill long-lived SSE stream at timeout_ms" {
  let app = @core.App::App(
    options=@core.AppOptions::AppOptions(default_sse_heartbeat_ms=None),
  ).get("/sse-slow", ctx => {
    let step : Ref[Int32] = { val: 0, }
    ctx.sse_events(() => {
      let cur = step.val
      step.val = cur + 1
      if cur == 0 {
        Some(@http.SseEvent::SseEvent(data="first"))
      } else if cur == 1 {
        @async.sleep(150)
        Some(@http.SseEvent::SseEvent(data="second"))
      } else {
        None
      }
    })
  })
  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(host="127.0.0.1", port=0),
  )
  defer @async.protect_from_cancel(() => srv.close())
  let base = "http://127.0.0.1:\{srv.port()}"
  // timeout_ms=80 is shorter than the 150ms inter-event delay; with default
  // follow_redirects=true and no explicit total_timeout_ms, the SSE stream
  // must stay alive past timeout_ms once response headers arrive.
  let client = @ciallo_js.fetch_http_client(timeout_ms=80)
  let resp = @runtime.HttpClient::send(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="\{base}/sse-slow"),
  )
  assert_eq(resp.status, 200)
  let body = resp.body.read_all_text()
  assert_true(body.contains("data: first"))
  assert_true(body.contains("data: second"))
}
