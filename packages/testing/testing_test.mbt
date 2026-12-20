///|
async test "TestClient maintains Cookie Jar, Bearer auth, and sync_openapi check_only" {
  let app = @core.App::App()
    .post("/login", ctx => {
      let body = ctx.json()
      guard body is Object(m) && m.get("user") is Some(String(u)) else {
        raise @core.HttpError::bad_request("missing user")
      }
      ctx.set_cookie(
        @http.Cookie::Cookie(
          "session",
          "tok-\{u}",
          options=@http.CookieOptions::CookieOptions(path="/", http_only=true),
        ),
      )
      @http.Response::json({ "logged_in": u })
    })
    .get("/whoami", ctx => {
      let sid = ctx.cookie("session").unwrap_or("")
      let auth = ctx.header("authorization").unwrap_or("")
      @http.Response::json({ "session": sid, "auth": auth })
    })

  let client = @ciallo_testing.TestClient::TestClient(app).with_bearer(
    "secret-jwt",
  )
  let login_resp = client.post_json("/login", { "user": "alice" })
  assert_eq(login_resp.status, 200)
  let me_resp = client.get("/whoami")
  assert_eq(me_resp.status, 200)
  assert_eq(
    me_resp.body.read_all_text(),
    "{\"session\":\"tok-alice\",\"auth\":\"Bearer secret-jwt\"}",
  )
  client.clear_cookies()
  let after_clear = client.get("/whoami")
  assert_eq(
    after_clear.body.read_all_text(),
    "{\"session\":\"\",\"auth\":\"Bearer secret-jwt\"}",
  )

  // sync_openapi write + check_only pass
  let info = @openapi.OpenApiInfo::OpenApiInfo(
    title="TestClient API",
    version="0.1.0",
  )
  let tmp_oa = "../../_build/_ciallo_testing_openapi_check.json"
  @ciallo_testing.sync_openapi(app, info, tmp_oa)
  @ciallo_testing.sync_openapi(app, info, tmp_oa, check_only=true)
}

///|
async test "TestClient::ws tests App::ws bidirectional messaging, guards, and deferred cleanups" {
  let cleaned : Ref[Bool] = { val: false, }
  let app = @core.App::App()
    .on_before_handle(ctx => {
      match ctx.header("authorization") {
        Some("Bearer ws-ok") => {
          ctx.on_cleanup(() => cleaned.val = true)
          None
        }
        _ => Some(@http.Response::text("denied", status=401))
      }
    })
    .ws("/rooms/:room", (ctx, peer) => {
      let room = ctx.param("room").unwrap_or("")
      for ;; {
        match peer.recv() {
          Some(@http.WsMessage::Text(msg)) =>
            peer.send(@http.WsMessage::Text("\{room}:\{msg}"))
          Some(_) => ()
          None => break
        }
      }
    })

  // Unauthenticated client gets 401 without running on_open
  let unauth = @ciallo_testing.TestClient::TestClient(app)
  let mut opened = false
  let r401 = unauth.ws("/rooms/lobby", _sess => opened = true)
  assert_eq(r401.status, 401)
  assert_false(opened)

  // Authenticated client upgrades, exchanges frames, and runs deferred cleanup upon close
  let auth = @ciallo_testing.TestClient::TestClient(app).with_bearer("ws-ok")
  let replies : Array[String] = []
  let r101 = auth.ws("/rooms/lobby", session => {
    assert_false(cleaned.val)
    session.send_text("hello")
    match session.recv() {
      Some(@http.WsMessage::Text(s)) => replies.push(s)
      _ => fail("expected text echo")
    }
    session.close()
  })
  assert_eq(r101.status, 101)
  assert_eq(replies, ["lobby:hello"])
  assert_true(cleaned.val)
}

///|
async test "TestClient RFC 6265 Cookie Jar respects Path, Secure, empty values, and Max-Age=0" {
  let app = @core.App::App()
    .get("/set", _ctx => {
      let c1 = @http.Cookie::Cookie(
        "empty_ok",
        "",
        options=@http.CookieOptions::CookieOptions(path="/"),
      )
      let c2 = @http.Cookie::Cookie(
        "scoped",
        "yes",
        options=@http.CookieOptions::CookieOptions(path="/app"),
      )
      let c3 = @http.Cookie::Cookie(
        "sec",
        "secret",
        options=@http.CookieOptions::CookieOptions(path="/", secure=true),
      )
      @http.Response::Response(
        status=200,
        headers=@http.Headers::Headers(),
        body=@http.Body::Text("set"),
        cookies=[c1, c2, c3],
      )
    })
    .get("/app/page", ctx => {
      @http.Response::text(ctx.header("cookie").unwrap_or(""))
    })
    .get("/apple", ctx => {
      @http.Response::text(ctx.header("cookie").unwrap_or(""))
    })
    .get("/clear", _ctx => {
      let del = @http.Cookie::Cookie(
        "scoped",
        "",
        options=@http.CookieOptions::CookieOptions(path="/app", max_age=0L),
      )
      @http.Response::Response(
        status=200,
        headers=@http.Headers::Headers(),
        body=@http.Body::Text("cleared"),
        cookies=[del],
      )
    })

  let client = @ciallo_testing.TestClient::TestClient(app)
  ignore(client.get("/set"))

  // /app/page over https gets scoped, empty_ok, and sec
  let r_https = client.get("https://example.com/app/page")
  let hdr_https = r_https.body.read_all_text()
  assert_true(hdr_https.contains("scoped=yes"))
  assert_true(hdr_https.contains("empty_ok="))
  assert_true(hdr_https.contains("sec=secret"))

  // /app/page over plain http must NOT send Secure cookie
  let r_http = client.get("http://example.com/app/page")
  let hdr_http = r_http.body.read_all_text()
  assert_true(hdr_http.contains("scoped=yes"))
  assert_false(hdr_http.contains("sec=secret"))

  // /apple must NOT receive path=/app cookie
  let r_apple = client.get("https://example.com/apple")
  assert_false(r_apple.body.read_all_text().contains("scoped=yes"))

  // Max-Age=0 deletes cookie
  ignore(client.get("/clear"))
  let r_after = client.get("https://example.com/app/page")
  assert_false(r_after.body.read_all_text().contains("scoped=yes"))
}

///|
async test "TestClient request builders reject invalid URLs with @url.UrlError" {
  let app = @core.App::App().get("/", _ctx => @http.Response::text("ok"))
  let client = @ciallo_testing.TestClient::TestClient(app)
  let mut raised_relative = false
  ignore(client.get("not a url")) catch {
    @url.UrlError::InvalidUrl(_) => raised_relative = true
    _ => ()
  }
  assert_true(raised_relative)
  let mut raised_empty = false
  ignore(client.post_json("", { "a": 1 })) catch {
    @url.UrlError::InvalidUrl(_) => raised_empty = true
    _ => ()
  }
  assert_true(raised_empty)
  let mut raised_ws = false
  ignore(client.ws("not a url", _sess => ())) catch {
    @url.UrlError::InvalidUrl(_) => raised_ws = true
    _ => ()
  }
  assert_true(raised_ws)
}

///|
async test "TestClient::ws exits cleanly with push-only server and RFC 6265 Jar isolates host-only/IPv6/ws cookies" {
  // 1. Push-only server WsHandler must terminate without deadlock when client on_open exits
  let ws_app = @core.App::App().ws("/ticker", (_ctx, peer) => {
    for i in 0..<10000 {
      peer.send(@http.WsMessage::Text("tick-\{i}")) catch {
        _ => break
      }
      @async.pause()
    }
  })
  let ws_client = @ciallo_testing.TestClient::TestClient(ws_app)
  let first : Ref[String] = { val: "", }
  let r_ws = ws_client.ws("/ticker", sess => {
    match sess.recv() {
      Some(@http.WsMessage::Text(t)) => first.val = t
      _ => fail("expected tick-0")
    }
  })
  assert_eq(r_ws.status, 101)
  assert_eq(first.val, "tick-0")

  // 2. Host-only cookies do not leak cross-origin; IPv6 host works; ws:// blocks Secure cookies
  let jar_app = @core.App::App()
    .get("/login", _ctx => {
      let host_cookie = @http.Cookie::Cookie(
        "sid",
        "origin-only",
        options=@http.CookieOptions::CookieOptions(path="/", secure=true),
      )
      @http.Response::Response(
        status=200,
        headers=@http.Headers::Headers(),
        body=@http.Body::Text("ok"),
        cookies=[host_cookie],
      )
    })
    .get("/echo", ctx => {
      @http.Response::text(ctx.header("cookie").unwrap_or(""))
    })
    .ws("/ws-echo", (ctx, peer) => {
      peer.send(@http.WsMessage::Text(ctx.header("cookie").unwrap_or("")))
    })

  let c = @ciallo_testing.TestClient::TestClient(jar_app)
  ignore(c.get("https://a.example.com/login"))
  assert_true(
    c.get("https://a.example.com/echo").body
    .read_all_text()
    .contains("sid=origin-only"),
  )
  assert_false(
    c.get("https://evil.com/echo").body
    .read_all_text()
    .contains("sid=origin-only"),
  )
  assert_false(
    c.get("https://sub.a.example.com/echo").body
    .read_all_text()
    .contains("sid=origin-only"),
  )
  // Secure cookie MUST NOT be sent over plain ws://
  let ws_cookie_seen : Ref[String] = { val: "unset", }
  ignore(
    c.ws("ws://a.example.com/ws-echo", sess => {
      match sess.recv() {
        Some(@http.WsMessage::Text(t)) => ws_cookie_seen.val = t
        _ => ()
      }
    }),
  )
  assert_false(ws_cookie_seen.val.contains("sid=origin-only"))

  // IPv6 host-only cookie works with port
  ignore(c.get("https://[::1]:8443/login"))
  assert_true(
    c.get("https://[::1]:8443/echo").body
    .read_all_text()
    .contains("sid=origin-only"),
  )
}
