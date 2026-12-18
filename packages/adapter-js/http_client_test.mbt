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
}
