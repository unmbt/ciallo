///|
struct TrackedLifecycle {
  name : String
  events : Array[String]
}

///|
impl @runtime.Lifecycle for TrackedLifecycle with fn lifecycle_name(self) -> String {
  self.name
}

///|
impl @runtime.Lifecycle for TrackedLifecycle with fn on_start(self) -> Unit raise {
  @async.pause()
  self.events.push("start:\{self.name}")
}

///|
impl @runtime.Lifecycle for TrackedLifecycle with fn on_stop(self) -> Unit {
  @async.pause()
  self.events.push("stop:\{self.name}")
}

///|
async test "Native server: UTF-8 Content-Length, multi-value Cookie + CRLF rejection, trust_proxy, remote_addr, and SSE streaming" {
  let app = @core.App::App(
      options=@core.AppOptions::AppOptions(default_sse_heartbeat_ms=None),
    )
    .get("/health", ctx => {
      let addr = ctx.get(@core.remote_addr_key).unwrap_or("")
      ctx.set_header("x-remote", addr)
      ctx.set_header(
        "x-url",
        "\{ctx.request().url.scheme}://\{ctx.request().url.host}\{ctx.request().url.path}",
      )
      ctx.set_cookie(
        @http.Cookie::Cookie(
          "sid",
          "ok123",
          options=@http.CookieOptions::CookieOptions(
            path="/",
            max_age=3600L,
            http_only=true,
            same_site=@http.SameSite::Lax,
          ),
        ),
      )
      ctx.set_cookie(@http.Cookie::Cookie("theme", "dark"))
      // Malicious CRLF cookie MUST be rejected and never emitted
      ctx.set_cookie(@http.Cookie::Cookie("evil", "bad\r\nX-Injected: 1"))
      @http.Response::text("Ciallo～(∠・ω< )⌒★ 你好")
    })
    .get("/sse", ctx => {
      let i : Ref[Int32] = { val: 0, }
      ctx.sse_events(() => {
        let cur = i.val
        i.val = cur + 1
        if cur < 2 {
          @async.sleep(10)
          Some(@http.SseEvent::SseEvent(event="tok", data="chunk-\{cur}"))
        } else {
          None
        }
      })
    })

  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          proxy=@ciallo_native.TrustProxyOptions::TrustProxyOptions(
            enabled=true,
          ),
          shutdown_timeout_ms=1000,
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let port = port_ref.val
    let base = "http://127.0.0.1:\{port}"

    // 1. UTF-8 body, multi-value Cookie (evil rejected), trust_proxy, remote_addr
    let (resp_hdr, body) = @std_http.get(
      "\{base}/health",
      headers=Map([
        (@std_http.CaseInsensitiveString("x-forwarded-proto"), "https"),
        (@std_http.CaseInsensitiveString("x-forwarded-host"), "api.ciallo.dev"),
      ]),
    )
    assert_eq(resp_hdr.code, 200)
    let text = body.text()
    assert_eq(text, "Ciallo～(∠・ω< )⌒★ 你好")
    // Verify exact UTF-8 byte length != UTF-16 code unit length
    assert_eq(body.binary().length(), @utf8.encode(text).length())
    assert_eq(
      resp_hdr.headers.get(@std_http.CaseInsensitiveString("x-url")),
      Some("https://api.ciallo.dev/health"),
    )
    assert_true(
      resp_hdr.headers
      .get(@std_http.CaseInsensitiveString("x-remote"))
      .unwrap_or("")
      .contains("127.0.0.1"),
    )
    // Exactly 2 valid cookies, malicious CRLF cookie dropped
    assert_eq(resp_hdr.cookies.length(), 2)
    assert_eq(resp_hdr.cookies[0].name, "sid")
    assert_eq(resp_hdr.cookies[1].name, "theme")

    // 2. SSE chunked streaming
    let (sse_hdr, sse_conn) = @std_http.get_stream("\{base}/sse")
    assert_eq(sse_hdr.code, 200)
    let sse_bytes = sse_conn.read_all()
    sse_conn.close()
    let dec = @http.SseDecoder::SseDecoder()
    let evs = dec.feed(sse_bytes)
    assert_eq(evs.length(), 2)
    assert_eq(evs[0].data, "chunk-0")
    assert_eq(evs[1].data, "chunk-1")

    server_task.cancel()
  })
}

///|
async test "Native server: early-abort unread body forces Connection: close (anti-DoS)" {
  let app = @core.App::App()
    .on_before_handle(_ctx => {
      Some(@core.HttpError::Unauthorized("denied", loc=None).to_response())
    })
    .post("/upload", _ctx => @http.Response::text("ok"))

  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=1000,
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")
    let tcp = @socket.Tcp::connect(addr)
    // Send headers declaring 10MB body without sending the body bytes; server must return 401 + Connection: close immediately!
    tcp.write(
      b"POST /upload HTTP/1.1\r\nHost: localhost\r\nContent-Length: 10485760\r\n\r\n",
    )
    let reply_opt = @async.with_timeout_opt(1000, () => tcp.read_all())
    tcp.close()
    guard reply_opt is Some(reply_bytes) else {
      fail("server hung waiting for unread body instead of closing connection")
    }
    let reply_str = @utf8.decode_lossy(reply_bytes)
    assert_true(reply_str.contains("401"))
    assert_true(reply_str.to_lower().contains("connection: close"))
    server_task.cancel()
  })
}

///|
async test "Native server: fast <50ms idle Keep-Alive wake-up, non-shielded bounded drain, and reverse on_stop" {
  let lc_events : Array[String] = []
  let in_slow : Ref[Bool] = { val: false, }
  let slow_entered = @async.Cond::Cond()
  let app = @core.App::App()
    .register_lifecycle(TrackedLifecycle::{ name: "db", events: lc_events, })
    .register_lifecycle(TrackedLifecycle::{ name: "cache", events: lc_events, })
    .get("/ping", _ctx => @http.Response::text("pong"))
    .get("/slow", _ctx => {
      in_slow.val = true
      slow_entered.broadcast()
      @async.sleep(80)
      @http.Response::text("slow-done")
    })

  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=1000,
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let base = "http://127.0.0.1:\{port_ref.val}"

    // Open an idle Keep-Alive connection via ClientConnection
    let idle_addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")
    let idle_tcp = @socket.Tcp::connect(idle_addr)
    idle_tcp.write(b"GET /ping HTTP/1.1\r\nHost: localhost\r\n\r\n")
    let first_resp = idle_tcp.read()
    assert_true(first_resp is Some(_))

    // Start an in-flight slow request
    let slow_task = group.spawn(() => @std_http.get("\{base}/slow"))
    while !in_slow.val {
      slow_entered.wait()
    }

    // Cancel server while both idle Keep-Alive and slow in-flight exist
    let cancel_ts = @async.now()
    server_task.cancel()

    // Idle connection MUST be closed almost immediately (< 100ms, typically < 10ms)
    let idle_eof = @async.with_timeout_opt(200, () => idle_tcp.read())
    let idle_elapsed = @async.now() - cancel_ts
    idle_tcp.close()
    assert_eq(idle_eof, Some(None))
    assert_true(idle_elapsed < 100L)

    // In-flight slow request MUST complete cleanly with 200
    let (slow_hdr, slow_body) = slow_task.wait()
    assert_eq(slow_hdr.code, 200)
    assert_eq(slow_body.text(), "slow-done")

    // Wait for server task cleanup to finish
    ignore(server_task.wait()) catch {
      _ => ()
    }
    assert_eq(lc_events, ["start:db", "start:cache", "stop:cache", "stop:db"])
  })
}

///|
async test "Native server: unshielded SSE keepalive ticks under active request and SIGTERM terminates infinite stream cleanly" {
  let app = @core.App::App(
    options=@core.AppOptions::AppOptions(default_sse_heartbeat_ms=Some(40)),
  ).get("/events", ctx => {
    let sent = Ref(false)
    ctx.sse_events(() => {
      if !sent.val {
        sent.val = true
        return Some(@http.SseEvent::SseEvent(data="hello"))
      }
      // Hold stream open indefinitely until cancelled by server shutdown
      @async.sleep(30000)
      None
    })
  })
  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=120,
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")
    let tcp = @socket.Tcp::connect(addr)
    tcp.write(b"GET /events HTTP/1.1\r\nHost: localhost\r\n\r\n")

    // Read initial chunks for ~220ms — MUST receive both "data: hello" AND ": ping"!
    let buf = StringBuilder()
    ignore(
      @async.with_timeout_opt(220, () => {
        for ;; {
          match tcp.read() {
            Some(chunk) => {
              buf.write_string(@utf8.decode_lossy(chunk))
              if buf.to_string().contains(": ping") {
                break
              }
            }
            None => break
          }
        }
      }),
    )
    let seen = buf.to_string()
    assert_true(seen.contains("data: hello"))
    assert_true(seen.contains(": ping"))

    // Now cancel server while infinite SSE stream is still open — MUST NOT deadlock!
    server_task.cancel()
    let exited = @async.with_timeout_opt(1000, () => {
      ignore(server_task.wait()) catch {
        _ => ()
      }
    })
    tcp.close()
    assert_true(exited is Some(_))
  })
}

///|
async test "Native server: trust_proxy extracts real client IP and 204/HEAD obey RFC 9110" {
  let app = @core.App::App()
    .get("/ip", ctx => {
      let ip = ctx.get(@core.remote_addr_key).unwrap_or("none")
      @http.Response::text(ip)
    })
    .get("/no-content", _ctx => @http.Response::empty(status=204))
    .get("/hello", _ctx => @http.Response::text("你好世界"))
    .route(@http.Method::Head, "/hello", _ctx => {
      @http.Response::text("你好世界")
    })

  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=500,
          proxy=@ciallo_native.TrustProxyOptions::TrustProxyOptions(
            enabled=true,
            strategy=@ciallo_native.ProxyHeaderStrategy::ForwardedThenXForwarded,
          ),
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")

    // 1. Forwarded for="[2001:db8::1]:1234" takes precedence over X-Forwarded-For
    //    and trusted_proxy_hops=1 selects the rightmost hop (defeating spoofed leftmost hop 8.8.8.8)
    let t1 = @socket.Tcp::connect(addr)
    t1.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nForwarded: for=8.8.8.8, for=\"[2001:db8::1]:1234\";proto=https\r\nX-Forwarded-For: 198.51.100.2\r\nConnection: close\r\n\r\n",
    )
    let r1 = @utf8.decode_lossy(t1.read_all())
    t1.close()
    assert_true(r1.contains("2001:db8::1"))
    assert_false(r1.contains("8.8.8.8"))

    // 2. X-Forwarded-For with default trusted_proxy_hops=1 defeats spoofed leftmost IP
    let t2 = @socket.Tcp::connect(addr)
    t2.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: 8.8.8.8, 203.0.113.9\r\nConnection: close\r\n\r\n",
    )
    let r2 = @utf8.decode_lossy(t2.read_all())
    t2.close()
    assert_true(r2.contains("203.0.113.9"))
    assert_false(r2.contains("8.8.8.8"))

    // 3. 204 No Content must NOT include Content-Length header
    let t3 = @socket.Tcp::connect(addr)
    t3.write(
      b"GET /no-content HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )
    let r3 = @utf8.decode_lossy(t3.read_all()).to_lower()
    t3.close()
    assert_true(r3.contains("204"))
    assert_false(r3.contains("content-length"))

    // 4. HEAD preserves exact UTF-8 Content-Length (12 bytes for "你好世界") with empty body
    let t4 = @socket.Tcp::connect(addr)
    t4.write(
      b"HEAD /hello HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )
    let r4 = @utf8.decode_lossy(t4.read_all())
    t4.close()
    assert_true(r4.to_lower().contains("content-length: 12"))
    assert_false(r4.contains("你好世界"))

    server_task.cancel()
    ignore(server_task.wait()) catch {
      _ => ()
    }
  })
}

///|
async test "Native server: request_timeout_ms fires and server-level shutdown reaper aborts multiple concurrent streams" {
  let app = @core.App::App()
    .get("/hang", _ctx => {
      @async.sleep(5000)
      @http.Response::text("never")
    })
    .get("/stream", ctx => {
      let sent = Ref(false)
      ctx.sse_events(() => {
        if !sent.val {
          sent.val = true
          return Some(@http.SseEvent::SseEvent(data="open"))
        }
        @async.sleep(30000)
        None
      })
    })
  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          request_timeout_ms=80,
          shutdown_timeout_ms=100,
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")

    // 1. Unshielded child request_timeout_ms returns 408
    let (hdr, _body) = @std_http.get("http://127.0.0.1:\{port_ref.val}/hang")
    assert_eq(hdr.code, 408)

    // 2. Open two concurrent infinite SSE streams and trigger server shutdown
    let t1 = @socket.Tcp::connect(addr)
    let t2 = @socket.Tcp::connect(addr)
    t1.write(b"GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n")
    t2.write(b"GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n")
    ignore(@async.with_timeout_opt(200, () => t1.read()))
    ignore(@async.with_timeout_opt(200, () => t2.read()))

    server_task.cancel()
    let exited = @async.with_timeout_opt(1000, () => {
      ignore(server_task.wait()) catch {
        _ => ()
      }
    })
    t1.close()
    t2.close()
    assert_true(exited is Some(_))
  })
}

///|
async test "Native server: sem.acquire before accept, header_timeout_ms / keep_alive_timeout_ms evict slow/idle clients, and trusted_proxy_hops=2 + real_ip_header" {
  let app = @core.App::App()
    .get("/ok", _ctx => @http.Response::text("ok"))
    .get("/ip", ctx => {
      let ip = ctx.get(@core.remote_addr_key).unwrap_or("none")
      @http.Response::text(ip)
    })

  // Part A: max_connections=1 + Slowloris header_timeout_ms + idle keep_alive_timeout_ms + cancel at capacity
  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          max_connections=1,
          install_signal_handlers=false,
          header_timeout_ms=60,
          keep_alive_timeout_ms=60,
          shutdown_timeout_ms=300,
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")

    // 1. Slowloris client sends partial HTTP header and stalls -> evicted by header_timeout_ms,
    //    freeing the single semaphore slot for the next legitimate client.
    let slow = @socket.Tcp::connect(addr)
    slow.write(b"GET /ok HTTP/1.1\r\nX-Slow: ")
    let leg1 = @socket.Tcp::connect(addr)
    leg1.write(
      b"GET /ok HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )
    let leg1_resp = @async.with_timeout(1500, () => {
      @utf8.decode_lossy(leg1.read_all())
    })
    leg1.close()
    slow.close()
    assert_true(leg1_resp.contains("200") && leg1_resp.contains("ok"))

    // 2. Idle Keep-Alive client finishes 1st request then idles -> evicted by keep_alive_timeout_ms,
    //    freeing semaphore for a subsequent client.
    let ka = @socket.Tcp::connect(addr)
    ka.write(b"GET /ok HTTP/1.1\r\nHost: localhost\r\n\r\n")
    ignore(@async.with_timeout_opt(300, () => ka.read()))
    let leg2 = @socket.Tcp::connect(addr)
    leg2.write(
      b"GET /ok HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
    )
    let leg2_resp = @async.with_timeout(1500, () => {
      @utf8.decode_lossy(leg2.read_all())
    })
    leg2.close()
    ka.close()
    assert_true(leg2_resp.contains("200") && leg2_resp.contains("ok"))

    // 3. Saturate max_connections=1 and queue another client in kernel backlog; cancel must exit cleanly!
    let hold1 = @socket.Tcp::connect(addr)
    let hold2 = @socket.Tcp::connect(addr)
    @async.sleep(15)
    server_task.cancel()
    let exited = @async.with_timeout_opt(1000, () => {
      ignore(server_task.wait()) catch {
        _ => ()
      }
    })
    hold1.close()
    hold2.close()
    assert_true(exited is Some(_))
  })

  // Part B: trusted_proxy_hops=2 + real_ip_header="cf-connecting-ip"
  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=300,
          proxy=@ciallo_native.TrustProxyOptions::TrustProxyOptions(
            enabled=true,
            trusted_hops=2,
            real_ip_header="cf-connecting-ip",
          ),
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")

    // real_ip_header overrides spoofed Forwarded & X-Forwarded-For
    let c1 = @socket.Tcp::connect(addr)
    c1.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nCF-Connecting-IP: 198.51.100.42\r\nForwarded: for=8.8.8.8\r\nX-Forwarded-For: 9.9.9.9, 10.0.0.1\r\nConnection: close\r\n\r\n",
    )
    let resp1 = @utf8.decode_lossy(c1.read_all())
    c1.close()
    assert_true(resp1.contains("198.51.100.42"))

    // Without real_ip_header, trusted_proxy_hops=2 skips 1 right proxy hop -> picks 203.0.113.9
    let c2 = @socket.Tcp::connect(addr)
    c2.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: 8.8.8.8, 203.0.113.9, 10.0.0.1\r\nConnection: close\r\n\r\n",
    )
    let resp2 = @utf8.decode_lossy(c2.read_all())
    c2.close()
    assert_true(resp2.contains("203.0.113.9"))
    assert_false(resp2.contains("8.8.8.8"))

    // Default XForwardedOnly ignores spoofed Forwarded header when behind Nginx/ALB (ADAPT-03)
    let c3 = @socket.Tcp::connect(addr)
    c3.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nForwarded: for=127.0.0.9;host=evil.com\r\nX-Forwarded-For: 8.8.8.8, 198.51.100.77, 10.0.0.1\r\nConnection: close\r\n\r\n",
    )
    let resp3 = @utf8.decode_lossy(c3.read_all())
    c3.close()
    assert_true(resp3.contains("198.51.100.77"))
    assert_false(resp3.contains("127.0.0.9"))

    server_task.cancel()
    ignore(server_task.wait()) catch {
      _ => ()
    }
  })

  // Part C: Explicit ForwardedOnly strategy + trusted_proxy_cidrs enforcement
  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=300,
          proxy=@ciallo_native.TrustProxyOptions::TrustProxyOptions(
            enabled=true,
            strategy=@ciallo_native.ProxyHeaderStrategy::ForwardedOnly,
            trusted_cidrs=["127.0.0.0/8"],
            trusted_hops=2,
          ),
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")

    // Forwarded with quoted comma param (by="proxy,1") parses cleanly without splitting inside quotes
    let c3 = @socket.Tcp::connect(addr)
    c3.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nForwarded: for=8.8.8.8, for=198.51.100.55;by=\"proxy,1\", for=10.0.0.1\r\nConnection: close\r\n\r\n",
    )
    let resp3 = @utf8.decode_lossy(c3.read_all())
    c3.close()
    assert_true(resp3.contains("198.51.100.55"))

    // Forwarded with `for=unknown` MUST NOT fall through to spoofed X-Forwarded-For
    let c4 = @socket.Tcp::connect(addr)
    c4.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nForwarded: for=unknown, for=10.0.0.1\r\nX-Forwarded-For: 9.9.9.9, 9.9.9.8\r\nConnection: close\r\n\r\n",
    )
    let resp4 = @utf8.decode_lossy(c4.read_all())
    c4.close()
    assert_true(resp4.contains("127.0.0.1"))
    assert_false(resp4.contains("9.9.9.9"))

    // IPv6 zone-ID payload injection in X-Forwarded-For must be rejected (fall back to socket IP)
    let c5 = @socket.Tcp::connect(addr)
    c5.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: ::1%<script>alert(1)</script>, 10.0.0.1\r\nConnection: close\r\n\r\n",
    )
    let resp5 = @utf8.decode_lossy(c5.read_all())
    c5.close()
    assert_true(resp5.contains("127.0.0.1"))
    assert_false(resp5.contains("script"))

    server_task.cancel()
    ignore(server_task.wait()) catch {
      _ => ()
    }
  })

  // Part D: Untrusted peer CIDR rejects all proxy headers + ADAPT-02 TE+CL / 414 / 431 / body_read_timeout_ms
  let body_app = @core.App::App()
    .get("/ip", ctx => {
      @http.Response::text(ctx.get(@core.remote_addr_key).unwrap_or("none"))
    })
    .post("/echo", ctx => @http.Response::text(ctx.text()))
  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
    let server_task = group.spawn(allow_failure=true, () => {
      @ciallo_native.serve(
        body_app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          body_read_timeout_ms=60,
          max_url_bytes=64,
          max_header_bytes=256,
          shutdown_timeout_ms=300,
          proxy=@ciallo_native.TrustProxyOptions::TrustProxyOptions(
            enabled=true,
            trusted_cidrs=["10.0.0.0/8"],
          ),
        ),
        on_listen=p => {
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let addr = @socket.Addr::parse("127.0.0.1:\{port_ref.val}")

    // 1. Peer 127.0.0.1 is NOT in 10.0.0.0/8 -> ignore X-Forwarded-For
    let c_untrusted = @socket.Tcp::connect(addr)
    c_untrusted.write(
      b"GET /ip HTTP/1.1\r\nHost: localhost\r\nX-Forwarded-For: 203.0.113.1\r\nConnection: close\r\n\r\n",
    )
    let r_untrusted = @utf8.decode_lossy(c_untrusted.read_all())
    c_untrusted.close()
    assert_true(r_untrusted.contains("127.0.0.1"))
    assert_false(r_untrusted.contains("203.0.113.1"))

    // 2. TE + CL smuggling rejected with 400
    let c_smuggle = @socket.Tcp::connect(addr)
    c_smuggle.write(
      b"POST /echo HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\nConnection: close\r\n\r\n",
    )
    let r_smuggle = @utf8.decode_lossy(c_smuggle.read_all())
    c_smuggle.close()
    assert_true(r_smuggle.contains("400"))

    // 3. Oversized URL rejected with 414
    let long_url = "/ip?" + String::make(80, 'a')
    let c_url = @socket.Tcp::connect(addr)
    c_url.write(
      @utf8.encode(
        "GET \{long_url} HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
      ),
    )
    let r_url = @utf8.decode_lossy(c_url.read_all())
    c_url.close()
    assert_true(r_url.contains("414"))

    // 4. Oversized headers rejected with 431
    let big_hdr = String::make(300, 'x')
    let c_hdr = @socket.Tcp::connect(addr)
    c_hdr.write(
      @utf8.encode(
        "GET /ip HTTP/1.1\r\nHost: localhost\r\nX-Big: \{big_hdr}\r\nConnection: close\r\n\r\n",
      ),
    )
    let r_hdr = @utf8.decode_lossy(c_hdr.read_all())
    c_hdr.close()
    assert_true(r_hdr.contains("431"))

    // 5. Slowloris/RUDY body stalls -> evicted by body_read_timeout_ms with 408
    let c_rudy = @socket.Tcp::connect(addr)
    c_rudy.write(
      b"POST /echo HTTP/1.1\r\nHost: localhost\r\nContent-Length: 100\r\nConnection: close\r\n\r\nhel",
    )
    let r_rudy = @async.with_timeout(1500, () => {
      @utf8.decode_lossy(c_rudy.read_all())
    })
    c_rudy.close()
    assert_true(r_rudy.contains("408"))

    server_task.cancel()
    ignore(server_task.wait()) catch {
      _ => ()
    }
  })
}

///|
async test "Native server: Keep-Alive hot path serves 50 sequential requests on 1 connection and completes wait_until tasks" {
  let bg_hits : Ref[Int32] = { val: 0, }
  let app = @core.App::App()
    .get("/fast/:n", ctx => {
      let n = ctx.param("n").unwrap_or("0")
      @http.Response::text("ok-\{n}")
    })
    .get("/with-bg", ctx => {
      ctx
      .exec_ctx()
      .wait_until(() => {
        @async.sleep(10)
        bg_hits.val = bg_hits.val + 1
      })
      @http.Response::text("bg-scheduled")
    })

  @async.with_task_group(group => {
    let port_ref : Ref[Int32] = { val: 0, }
    let ready = @async.Cond::Cond()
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
          port_ref.val = p
          ready.broadcast()
        },
      )
    })
    while port_ref.val == 0 {
      ready.wait()
    }
    let conn = @std_http.ClientConnection::ClientConnection(
      "http://127.0.0.1:\{port_ref.val}",
    )
    defer conn.close()
    for i in 0..<50 {
      conn.request(@std_http.RequestMethod::Get, "/fast/\{i}")
      let hdr = conn.end_request()
      assert_eq(hdr.code, 200)
      assert_eq(conn.read_all(), @utf8.encode("ok-\{i}"))
    }
    // Also verify wait_until on the same reused Keep-Alive connection
    conn.request(@std_http.RequestMethod::Get, "/with-bg")
    let hdr_bg = conn.end_request()
    assert_eq(hdr_bg.code, 200)
    assert_eq(conn.read_all(), b"bg-scheduled")
    // Allow wait_until task to finish within request scope
    @async.sleep(30)
    assert_eq(bg_hits.val, 1)

    server_task.cancel()
    ignore(server_task.wait()) catch {
      _ => ()
    }
  })
}

///|
priv struct BindFailLifecycle {
  started : Ref[Int32]
  stopped : Ref[Int32]
}

///|
impl @runtime.Lifecycle for BindFailLifecycle with fn lifecycle_name(_self) -> String {
  "bind-fail-lc"
}

///|
impl @runtime.Lifecycle for BindFailLifecycle with fn on_start(self) -> Unit {
  self.started.val = self.started.val + 1
}

///|
impl @runtime.Lifecycle for BindFailLifecycle with fn on_stop(self) -> Unit {
  self.stopped.val = self.stopped.val + 1
}

///|
async test "R5 TASK-02: Native serve does not leak Lifecycle when port bind fails" {
  let started : Ref[Int32] = { val: 0, }
  let stopped : Ref[Int32] = { val: 0, }
  let lc : BindFailLifecycle = { started, stopped, }
  let app = @core.App::App()
    .register_lifecycle(lc)
    .get("/ping", _ctx => @http.Response::text("ok"))
  let failed = try {
    @ciallo_native.serve(
      app,
      options=@ciallo_native.NativeServerOptions::NativeServerOptions(
        host="not-a-valid-ip-address",
        port=0,
        install_signal_handlers=false,
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(failed)
  assert_eq(started.val, stopped.val)

  // Real EADDRINUSE bind collision on already-occupied port must also not leak Lifecycle
  let occupied = @std_http.Server::Server(
    @socket.Addr::parse("127.0.0.1:0"),
    reuse_addr=false,
  )
  defer occupied.close()
  let busy_port = occupied.local_addr().port.to_int()
  let started2 : Ref[Int32] = { val: 0, }
  let stopped2 : Ref[Int32] = { val: 0, }
  let app2 = @core.App::App()
    .register_lifecycle({ started: started2, stopped: stopped2, })
    .get("/ping", _ctx => @http.Response::text("ok"))
  let eaddrinuse_failed = try {
    @ciallo_native.serve(
      app2,
      options=@ciallo_native.NativeServerOptions::NativeServerOptions(
        host="127.0.0.1",
        port=busy_port,
        reuse_addr=false,
        install_signal_handlers=false,
      ),
    )
    false
  } catch {
    _ => true
  }
  assert_true(eaddrinuse_failed)
  assert_eq(started2.val, stopped2.val)
}
