///|
async test "native_http_client performs real loopback GET, POST, redirect, and timeout" {
  let app = @core.App::App()
    .get("/hello", _ctx => @http.Response::text("hi from native server"))
    .post("/echo", ctx => {
      let body = ctx.text()
      @http.Response::text("echo:\{body}")
    })
    .get("/old", _ctx => @http.Response::redirect("/hello", status=302))
    .get("/slow", _ctx => {
      @async.sleep(300)
      @http.Response::text("too late")
    })

  let ready_port : Ref[Int32] = { val: 0, }
  let ready_cond = @async.Cond::Cond()

  @async.with_task_group(group => {
    let server_task = group.spawn(() => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=1000,
        ),
        on_listen=p => {
          ready_port.val = p
          ready_cond.broadcast()
        },
      )
    })
    while ready_port.val == 0 {
      ready_cond.wait()
    }
    let base = "http://127.0.0.1:\{ready_port.val}"
    let client = @ciallo_native.native_http_client(timeout_ms=5000)

    // GET
    let r1 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/hello"),
    )
    inspect(r1.status, content="200")
    inspect(r1.body.read_all_text(), content="hi from native server")

    // POST
    let r2 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(
        meth=@http.Method::Post,
        url="\{base}/echo",
        body=@http.Body::Text("payload"),
      ),
    )
    inspect(r2.status, content="200")
    inspect(r2.body.read_all_text(), content="echo:payload")

    // Redirect 302 -> /hello
    let r3 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/old"),
    )
    inspect(r3.status, content="200")
    inspect(r3.body.read_all_text(), content="hi from native server")

    // Timeout enforcement
    let fast_client = @ciallo_native.native_http_client(timeout_ms=50)
    try
      ignore(
        @runtime.HttpClient::send(
          fast_client,
          @http.Request::Request(meth=@http.Method::Get, url="\{base}/slow"),
        ),
      )
    catch {
      @runtime.RuntimeError::Timeout(_) => ()
      other => fail("expected Timeout, got \{Repr(other)}")
    } noraise {
      _ => fail("expected timeout error")
    }

    server_task.cancel()
  })
}

///|
async test "native_http_client reuses 1 TCP connection across 100 same-origin requests, folds multi-value headers, and preserves Cookie extensions" {
  let accept_count : Ref[Int32] = { val: 0, }
  let seen_cookie : Ref[String] = { val: "", }
  let seen_tags : Ref[String] = { val: "", }

  let bind_addr = @socket.Addr::parse("127.0.0.1:0")
  let raw_server = @std_http.Server::Server(bind_addr, reuse_addr=true)
  let port = raw_server.local_addr().port.to_int()

  @async.with_task_group(group => {
    let srv_task = group.spawn(allow_failure=true, () => {
      defer raw_server.close()
      for ;; {
        let conn = raw_server.accept() catch { _ => break }
        accept_count.val = accept_count.val + 1
        group.spawn_bg(no_wait=true, allow_failure=true, () => {
          defer conn.close()
          for ;; {
            let req = conn.read_request() catch { _ => break }
            if req.path == "/headers" {
              seen_cookie.val = req.headers
                .get(@std_http.CaseInsensitiveString("cookie"))
                .unwrap_or("")
              seen_tags.val = req.headers
                .get(@std_http.CaseInsensitiveString("x-tag"))
                .unwrap_or("")
              let c1 = @std_http.Cookie::Cookie(
                "__Host-sid",
                "tok99",
                path="/",
                secure=true,
                http_only=true,
                extensions=["SameSite=Strict", "Partitioned"],
              )
              let c2 = @std_http.Cookie::Cookie("prefs", "dark", path="/", extensions=[
                "SameSite=Lax",
              ])
              let body = b"hdr-ok"
              conn.send_response(
                200,
                "OK",
                extra_headers=Map([
                  (
                    @std_http.CaseInsensitiveString("content-length"),
                    body.length().to_string(),
                  ),
                ]),
                cookies=[c1, c2],
              )
              conn.write(body)
              conn.end_response()
            } else if req.path == "/close-me" {
              let body = b"bye"
              conn.send_response(
                200,
                "OK",
                extra_headers=Map([
                  (
                    @std_http.CaseInsensitiveString("content-length"),
                    body.length().to_string(),
                  ),
                  (@std_http.CaseInsensitiveString("connection"), "close"),
                ]),
              )
              conn.write(body)
              conn.end_response()
              break
            } else if req.path == "/sse-head" {
              conn.send_response(
                200,
                "OK",
                extra_headers=Map([
                  (
                    @std_http.CaseInsensitiveString("content-type"),
                    "text/event-stream",
                  ),
                ]),
              )
              conn.end_response()
            } else {
              let body = b"pong"
              conn.send_response(
                200,
                "OK",
                extra_headers=Map([
                  (
                    @std_http.CaseInsensitiveString("content-length"),
                    body.length().to_string(),
                  ),
                ]),
              )
              conn.write(body)
              conn.end_response()
            }
          }
        })
      }
    })

    let base = "http://127.0.0.1:\{port}"
    let client = @ciallo_native.native_http_client(timeout_ms=5000)
    defer client.close()

    // 1. 100 consecutive same-origin requests MUST reuse exactly 1 underlying TCP connection!
    for i in 0..<100 {
      let resp = @runtime.HttpClient::send(
        client,
        @http.Request::Request(
          meth=@http.Method::Get,
          url="\{base}/ping?n=\{i}",
        ),
      )
      assert_eq(resp.status, 200)
      assert_eq(resp.body.read_all_text(), "pong")
    }
    assert_eq(accept_count.val, 1)

    // 2. Multi-value headers (Cookie with "; ", X-Tag with ", ") & Set-Cookie extensions (SameSite + Partitioned)
    let hdrs = @http.Headers::Headers()
    hdrs.append("cookie", "a=1")
    hdrs.append("cookie", "b=2")
    hdrs.append("x-tag", "alpha")
    hdrs.append("x-tag", "beta")
    let r_hdr = @runtime.HttpClient::send(
      client,
      @http.Request::Request(
        meth=@http.Method::Get,
        url="\{base}/headers",
        headers=hdrs,
      ),
    )
    assert_eq(r_hdr.status, 200)
    assert_eq(seen_cookie.val, "a=1; b=2")
    assert_eq(seen_tags.val, "alpha, beta")
    assert_eq(r_hdr.cookies.length(), 2)
    assert_eq(r_hdr.cookies[0].name, "__Host-sid")
    assert_eq(r_hdr.cookies[0].same_site, Some(@http.SameSite::Strict))
    assert_eq(r_hdr.cookies[0].partitioned, true)
    assert_eq(r_hdr.cookies[1].name, "prefs")
    assert_eq(r_hdr.cookies[1].same_site, Some(@http.SameSite::Lax))
    assert_eq(r_hdr.cookies[1].partitioned, false)
    // Still the exact same single pooled connection!
    assert_eq(accept_count.val, 1)

    // 2b. HEAD to text/event-stream MUST return Body::Empty (not Body::Stream) and reuse pooled connection!
    let r_sse_head = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Head, url="\{base}/sse-head"),
    )
    assert_eq(r_sse_head.status, 200)
    assert_true(r_sse_head.body is @http.Body::Empty)
    assert_eq(accept_count.val, 1)

    // 3. Server response with `Connection: close` is NOT pooled -> next request dials connection #2
    let r_close = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/close-me"),
    )
    assert_eq(r_close.status, 200)
    assert_eq(accept_count.val, 1)

    let r_next = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/ping"),
    )
    assert_eq(r_next.status, 200)
    assert_eq(accept_count.val, 2)

    srv_task.cancel()
  })
}

///|
async test "native_http_client transparently redials when idle Keep-Alive connection is closed by server" {
  let app = @core.App::App().get("/ok", _ctx => @http.Response::text("alive"))
  let ready_port : Ref[Int32] = { val: 0, }
  let ready_cond = @async.Cond::Cond()

  @async.with_task_group(group => {
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          keep_alive_timeout_ms=40,
          shutdown_timeout_ms=500,
        ),
        on_listen=p => {
          ready_port.val = p
          ready_cond.broadcast()
        },
      )
    })
    while ready_port.val == 0 {
      ready_cond.wait()
    }
    let base = "http://127.0.0.1:\{ready_port.val}"
    let client = @ciallo_native.native_http_client(timeout_ms=5000)
    defer client.close()

    let r1 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/ok"),
    )
    assert_eq(r1.status, 200)
    assert_eq(r1.body.read_all_text(), "alive")

    // Let server evict the idle Keep-Alive socket
    @async.sleep(90)

    // Client retries stale pooled socket transparently on a fresh connection
    let r2 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/ok"),
    )
    assert_eq(r2.status, 200)
    assert_eq(r2.body.read_all_text(), "alive")

    server_task.cancel()
  })
}
