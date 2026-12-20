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

///|
async test "native_http_client send_with_options: streaming upload/download, bounded chunks, early cancel, idle timeout, and max_response_bytes" {
  let seen_accept_encoding : Ref[String] = { val: "", }
  let app = @core.App::App()
    .post("/upload", ctx => {
      let body = ctx.bytes(max_bytes=1_048_576L)
      @http.Response::text("uploaded:\{body.length()}")
    })
    .get("/download", ctx => {
      seen_accept_encoding.val = ctx.header("accept-encoding").unwrap_or("")
      let chunk = Bytes::make(20_000, b'\x61')
      let sent : Ref[Int32] = { val: 0, }
      let stream = @http.ByteStream::ByteStream(next_chunk=() => {
        if sent.val >= 10 {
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
          ("content-length", "200000"),
        ]),
        body=@http.Body::Stream(stream),
      )
    })
    .get("/drip", _ctx => {
      let step : Ref[Int32] = { val: 0, }
      let stream = @http.ByteStream::ByteStream(next_chunk=() => {
        if step.val == 0 {
          step.val = 1
          Some(b"first-chunk")
        } else if step.val == 1 {
          step.val = 2
          @async.sleep(400)
          Some(b"late-chunk")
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
    .get("/loop", _ctx => @http.Response::redirect("/loop", status=302))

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

    // 1. Streaming outbound Body::Stream upload (16 x 16KiB = 262,144 bytes)
    let upload_chunk = Bytes::make(16_384, b'\x42')
    let up_idx : Ref[Int32] = { val: 0, }
    let up_stream = @http.ByteStream::ByteStream(next_chunk=() => {
      if up_idx.val >= 16 {
        None
      } else {
        up_idx.val = up_idx.val + 1
        Some(upload_chunk)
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
    assert_eq(up_resp.body.read_all_text(), "uploaded:262144")

    // 2. Streaming inbound download (application/octet-stream) with bounded chunks <= 64KiB + decompress=false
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
            Some(c) => {
              assert_true(c.length() <= 65_536)
              total += c.length()
            }
            None => break
          }
        }
        assert_eq(total, 200_000)
      }
      _ => fail("expected Body::Stream for stream_response=true")
    }

    // 3. Early client cancel closes stream cleanly and subsequent request succeeds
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

    // 4. idle_read_timeout_ms fires when upstream stalls mid-stream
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
        assert_eq((s.next_chunk)(), Some(b"first-chunk"))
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

    // 5. max_response_bytes rejects oversized streaming download with PayloadTooLarge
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

    // 6. follow_redirects=false preserves 302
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
      @runtime.RuntimeError::IoFailure(msg) =>
        msg.contains("blocked_ssrf_target")
      _ => false
    }
    assert_true(rejected)

    // 8. Relative path (`next`) and query-only (`?page=2`) redirect resolution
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
    let capped_client = @ciallo_native.native_http_client(
      timeout_ms=5000,
      max_redirects=2,
    )
    defer capped_client.close()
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

    // 10. Factory follow_redirects=false disables redirects for HttpClient::send
    let no_follow_client = @ciallo_native.native_http_client(
      timeout_ms=5000,
      follow_redirects=false,
    )
    defer no_follow_client.close()
    let no_follow_resp = @runtime.HttpClient::send(
      no_follow_client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/redir"),
    )
    assert_eq(no_follow_resp.status, 302)

    // 11. timeout_ms=0 (no timeout) still invokes the on_redirect hook
    let zero_timeout_client = @ciallo_native.native_http_client(timeout_ms=0)
    defer zero_timeout_client.close()
    let zero_hops : Ref[Int32] = { val: 0, }
    let zero_resp = @runtime.HttpClient::send_with_options(
      zero_timeout_client,
      @http.Request::Request(meth=@http.Method::Get, url="\{base}/redir"),
      @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=true, on_redirect=(
        _hop,
        _cur,
        _target,
      ) => {
        zero_hops.val = zero_hops.val + 1
        @runtime.RedirectDecision::Follow
      }),
    )
    assert_eq(zero_resp.status, 200)
    assert_eq(zero_hops.val, 1)

    server_task.cancel()
  })
}
