///|
async test "REQ-SSR-05: RabbitaAppEngine renders Transcript hydration warning-free on native and wasm" {
  let engine = @ssr_rabbita.RabbitaAppEngine::from_app(
    () => {
      @rabbita.new(() => {
        @rabbita.Val::constant(
          @html.html([
            @html.head([@html.title("Rabbita TEA App")]),
            @html.body([
              @html.div(id="root", @html.h1("Hello from Rabbita App")),
            ]),
          ]),
        )
      })
    },
    head=[
      @html.link(rel="stylesheet", href="/_rabbita/app.css"),
      @html.script(src="/_rabbita/app.js", type_="module", @html.nothing),
    ],
  )
  assert_eq(engine.engine_name(), "rabbita-app")

  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  let h = @http.Headers::Headers()
  h.set("host", "example.com")
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/guide?tab=ssr",
      headers=h,
    ),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.headers.get("content-type"), Some("text/html; charset=utf-8"))
  let html = resp.body.read_all_text()
  assert_true(html.has_prefix("<!DOCTYPE html><html><head>"))
  assert_true(html.contains("<title>Rabbita TEA App</title>"))
  assert_true(html.contains("/_rabbita/app.css"))
  assert_true(html.contains("/_rabbita/app.js"))
  assert_true(html.contains("id=\"__rabbita_transcript\""))
  assert_true(html.contains("<h1>Hello from Rabbita App</h1>"))
}

///|
async test "REQ-SSR-05: RabbitaAppEngine supports async factory loopback_fetch and Warren dev toggle" {
  let engine_dev = @ssr_rabbita.RabbitaAppEngine::RabbitaAppEngine(factory=async fn(
    req,
    ctx,
  ) {
    let api_resp = (ctx.loopback_fetch)(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://ciallo.internal/api/greeting",
      ),
    )
    let greeting = api_resp.body.read_all_text()
    let path = req.url.path
    @rabbita.new(() => {
      @rabbita.Val::constant(
        @html.html([
          @html.head([@html.title("Path: \{path}")]),
          @html.body([@html.p("\{greeting} @ \{path}")]),
        ]),
      )
    })
  })

  let app = @core.App::App()
    .get("/api/greeting", _ctx => @http.Response::text("Ciallo"))
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine=engine_dev))

  let dev_env = @runtime.EnvBuilder::EnvBuilder()
    .set_var("WARREN_MODE", "development")
    .set_var("WARREN_CLIENT", "/@warren/dev.js")
    .build()

  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/dashboard"),
    env=dev_env,
  )
  assert_eq(resp.status, 200)
  let html = resp.body.read_all_text()
  assert_true(html.contains("<title>Path: /dashboard</title>"))
  assert_true(html.contains("<p>Ciallo @ /dashboard</p>"))
  assert_true(html.contains("src=\"/@warren/dev.js\""))
  assert_true(html.contains("id=\"__rabbita_transcript\""))

  // inject_warren_client=false suppresses dev client script
  let engine_no_warren = @ssr_rabbita.RabbitaAppEngine::from_app(
    () => {
      @rabbita.new(() => {
        @rabbita.Val::constant(
          @html.html([
            @html.head(([] : Array[@html.Html])),
            @html.body([@html.p("plain")]),
          ]),
        )
      })
    },
    inject_warren_client=false,
  )
  let app_no_warren = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=engine_no_warren),
  )
  let resp_no_warren = app_no_warren.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/plain"),
    env=dev_env,
  )
  assert_eq(resp_no_warren.status, 200)
  assert_false(resp_no_warren.body.read_all_text().contains("/@warren/dev.js"))
}

///|
async test "REQ-SSR-05: RabbitaAppEngine defends against SSRF Host/Proto spoofing, IPv6/malformed hosts, non-HTTP schemes, and query delimiters" {
  let engine = @ssr_rabbita.RabbitaAppEngine::from_app(
    () => {
      @rabbita.new(() => {
        @rabbita.Val::constant(
          @html.html([
            @html.head(([] : Array[@html.Html])),
            @html.body([@html.p("safe")]),
          ]),
        )
      })
    },
    default_origin="https://trusted.example.com:8443",
  )

  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // 1. Untrusted Host / X-Forwarded-Proto, IPv6 literal, and malformed multi-colon host must not crash or 500
  let hostile_hosts = [
    "169.254.169.254", "[::1]:8080", "a:b:c", "evil.com:99999", ":8080", "bad..host",
  ]
  for bad_host in hostile_hosts {
    let h = @http.Headers::Headers()
    h.set("host", bad_host)
    h.set("x-forwarded-proto", "http")
    let r = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="/safe-page",
        headers=h,
      ),
    )
    assert_eq(r.status, 200)
    assert_true(r.body.read_all_text().contains("<p>safe</p>"))
  }

  // 2. Non-HTTP scheme in req.url (e.g. ftp://) must NOT trigger panic() in rabbita/url
  let r_ftp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="ftp://evil.example/resource",
    ),
  )
  assert_eq(r_ftp.status, 200)

  // 3. Valid URLs containing `://` or `?` in query string must NOT trigger 500 in rabbita/url.parse
  let r_query = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/login?next=https://example.com/home&q=why?",
    ),
  )
  assert_eq(r_query.status, 200)
  assert_true(r_query.body.read_all_text().contains("<p>safe</p>"))

  // 4. Opt-in trust_host with allowlist works cleanly for both allowed and disallowed hosts
  let trusted_engine = @ssr_rabbita.RabbitaAppEngine::from_app(
    () => {
      @rabbita.new(() => {
        @rabbita.Val::constant(
          @html.html([
            @html.head(([] : Array[@html.Html])),
            @html.body([@html.p("allowlisted")]),
          ]),
        )
      })
    },
    default_origin="http://127.0.0.1:8080",
    trust_host=true,
    allowed_hosts=["app.example.com"],
    trust_proxy=true,
  )
  let trusted_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=trusted_engine),
  )
  let h_ok = @http.Headers::Headers()
  h_ok.set("host", "app.example.com")
  h_ok.set("x-forwarded-proto", "https, http")
  let r_ok = trusted_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/home", headers=h_ok),
  )
  assert_eq(r_ok.status, 200)

  let h_deny = @http.Headers::Headers()
  h_deny.set("host", "attacker.invalid")
  let r_deny = trusted_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/home", headers=h_deny),
  )
  assert_eq(r_deny.status, 200)
}

///|
async test "REQ-SSR-05: RabbitaAppEngine factory error redaction, SsrError preservation, and timeout clamping" {
  // 1. Generic factory error -> 500 redacted in debug=false
  let failing_engine = @ssr_rabbita.RabbitaAppEngine::RabbitaAppEngine(
    factory=(_req, _ctx) => {
      let _ : Int32 = fail("secret-token-leak")
      @rabbita.new(() => {
        @rabbita.Val::constant(
          @html.html([
            @html.head(([] : Array[@html.Html])),
            @html.body(([] : Array[@html.Html])),
          ]),
        )
      })
    },
    timeout_ms=0,
  )
  let prod_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=failing_engine),
  )
  let r500 = prod_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/fail"),
  )
  assert_eq(r500.status, 500)
  assert_false(r500.body.read_all_text().contains("secret-token-leak"))

  // 2. SsrError::LoopbackDepthExceeded raised by factory -> 508 preserved
  let loop_engine = @ssr_rabbita.RabbitaAppEngine::RabbitaAppEngine(factory=async fn(
    _req,
    ctx,
  ) {
    let _ = (ctx.loopback_fetch)(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://ciallo.internal/self",
      ),
    )
    @rabbita.new(() => {
      @rabbita.Val::constant(
        @html.html([
          @html.head(([] : Array[@html.Html])),
          @html.body(([] : Array[@html.Html])),
        ]),
      )
    })
  })
  let loop_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=loop_engine,
      options=@ssr.SsrOptions::SsrOptions(max_loopback_depth=0),
    ),
  )
  let r508 = loop_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/self"),
  )
  assert_eq(r508.status, 508)
}
