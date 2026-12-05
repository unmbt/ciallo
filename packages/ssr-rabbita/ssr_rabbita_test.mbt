///|
#derive(ToJson)
struct PostProps {
  id : String
  title : String
  summary : String
}

///|
fn post_view(props : PostProps) -> @html.Html {
  @html.article(class="post", [
    @html.h1(props.title),
    @html.p(props.summary),
    @html.span(class="post-id", props.id),
  ])
}

///|
struct SpyKv {
  inner : @runtime.MemoryKv
  put_count : Ref[Int32]
}

///|
fn SpyKv::new() -> SpyKv {
  { inner: @runtime.MemoryKv::MemoryKv(), put_count: { val: 0, }, }
}

///|
impl @runtime.KvStore for SpyKv with fn get(self, key) -> String? raise @runtime.RuntimeError {
  @runtime.KvStore::get(self.inner, key)
}

///|
impl @runtime.KvStore for SpyKv with fn put(self, key, value, ttl_sec?) -> Unit raise @runtime.RuntimeError {
  self.put_count.val = self.put_count.val + 1
  @runtime.KvStore::put(self.inner, key, value, ttl_sec?)
}

///|
impl @runtime.KvStore for SpyKv with fn delete(self, key) -> Unit raise @runtime.RuntimeError {
  @runtime.KvStore::delete(self.inner, key)
}

///|
test "REQ-SSR-05: escape_html_json neutralizes XSS vectors, preserves valid JSON, and falls back on empty id" {
  let xss_payload = "</script><script>alert(1)</script><!-- --> a & b \u{2028}\u{2029} 你好🚀"
  let raw_json = Json::object({ "payload": Json::string(xss_payload) }).stringify()
  let escaped = @ssr_rabbita.escape_html_json(raw_json)

  assert_false(escaped.contains("</script"))
  assert_false(escaped.contains("<script"))
  assert_false(escaped.contains("<!--"))
  assert_false(escaped.contains("<"))
  assert_false(escaped.contains(">"))
  assert_false(escaped.contains("&"))
  assert_false(escaped.contains("\u{2028}"))
  assert_false(escaped.contains("\u{2029}"))
  assert_true(
    escaped.contains(
      "\\u003c/script\\u003e\\u003cscript\\u003ealert(1)\\u003c/script\\u003e",
    ),
  )
  assert_true(escaped.contains("\\u0026"))
  assert_true(escaped.contains("\\u2028"))
  assert_true(escaped.contains("\\u2029"))
  assert_true(escaped.contains("你好🚀"))

  // Idempotent on already-escaped JSON
  assert_eq(@ssr_rabbita.escape_html_json(escaped), escaped)

  // Fast path when no special characters exist
  let clean = "{\"ok\":true,\"count\":42}"
  assert_eq(@ssr_rabbita.escape_html_json(clean), clean)

  // Exact lossless JSON round-trip
  let reparsed = @json.parse(escaped)
  assert_eq(reparsed, Json::object({ "payload": Json::string(xss_payload) }))

  // Defense-in-depth inside hydration_state_script even if raw JSON is passed
  let script_html = @ssr_rabbita.hydration_state_script(raw_json).render_to_string()
  assert_true(
    script_html.contains("id=\"__ciallo_rabbita_state__\"") &&
    script_html.contains("type=\"application/json\""),
  )
  assert_false(script_html.contains("</script><script>"))
  assert_true(script_html.contains("\\u003c/script\\u003e"))

  // Empty/whitespace element_id falls back to default_state_element_id
  let fallback_id_html = @ssr_rabbita.hydration_state_script(
    clean,
    element_id="   ",
  ).render_to_string()
  assert_true(fallback_id_html.contains("id=\"__ciallo_rabbita_state__\""))
}

///|
test "REQ-SSR-05: render_page_html options (mount_id, doctype, lang, head, state_element_id, warren)" {
  let doc = @ssr_rabbita.RabbitaDocumentOptions::RabbitaDocumentOptions(
    lang="",
    title="Base Title",
    mount_id="",
    state_element_id="__custom_state__",
    head=[@html.meta(name="description", content="ciallo")],
    include_doctype=false,
    inject_warren_client=false,
  )
  let dev_env = @runtime.EnvBuilder::EnvBuilder()
    .set_var("WARREN_MODE", "development")
    .set_var("WARREN_CLIENT", "/@warren/client.js")
    .build()
  let warren = @ssr_rabbita.WarrenConfig::from_env(dev_env)
  let rendered = @ssr_rabbita.render_page_html(
    { "hello": "world" },
    _ => @html.main_(@html.p("Bare body")),
    document=doc,
    title="Override Title",
    extra_head=[@html.meta(name="robots", content="noindex")],
    warren~,
  )
  assert_false(rendered.has_prefix("<!DOCTYPE html>"))
  assert_true(rendered.has_prefix("<html><head>"))
  assert_true(rendered.contains("<title>Override Title</title>"))
  assert_true(rendered.contains("content=\"ciallo\""))
  assert_true(rendered.contains("content=\"noindex\""))
  assert_true(rendered.contains("id=\"__custom_state__\""))
  assert_false(rendered.contains("id=\"app\""))
  assert_true(rendered.contains("<body><main><p>Bare body</p></main></body>"))
  // inject_warren_client=false suppresses Warren script even in dev mode
  assert_false(rendered.contains("/@warren/client.js"))
}

///|
async test "REQ-SSR-05: RabbitaPageEngine renders typed loader + loopback_fetch + XSS-safe hydration + defensive clone" {
  let stylesheets = ["/_rabbita/app.css"]
  let doc = @ssr_rabbita.RabbitaDocumentOptions::RabbitaDocumentOptions(
    lang="zh-CN",
    title="Ciallo Rabbita",
    stylesheets~,
    scripts=[
      @html.script(src="/_rabbita/client.js", type_="module", @html.nothing),
    ],
  )
  let engine = @ssr_rabbita.RabbitaPageEngine::RabbitaPageEngine(document=doc).route(
    pathname="/posts/:id",
    loader=async fn(_req, params, ctx) {
      let id = params.get("id").unwrap_or("0")
      let api_resp = (ctx.loopback_fetch)(
        @http.Request::Request(
          meth=@http.Method::Get,
          url="http://ciallo.internal/api/posts/\{id}",
        ),
      )
      let body_text = api_resp.body.read_all_text()
      let parsed = @json.parse(body_text)
      let title = match parsed {
        Object(m) =>
          match m.get("title") {
            Some(String(s)) => s
            _ => "Untitled"
          }
        _ => "Untitled"
      }
      let summary = match parsed {
        Object(m) =>
          match m.get("summary") {
            Some(String(s)) => s
            _ => ""
          }
        _ => ""
      }
      PostProps::{ id, title, summary, }
    },
    view=post_view,
    title="Static Fallback",
    title_fn=props => "\{props.title} | Ciallo",
    head=[@html.meta(name="og:site", content="ciallo")],
    head_fn=props => [@html.meta(name="og:post-id", content=props.id)],
  )
  // Mutating caller's RabbitaDocumentOptions arrays after construction must not affect engine
  doc.stylesheets.push("/mutated.css")
  assert_eq(engine.engine_name(), "rabbita-page")

  let app = @core.App::App()
    .get("/api/posts/:id", ctx => {
      let id = ctx.param("id").unwrap_or("missing")
      @http.Response::json({
        "id": id,
        "title": "Hello </script><script>alert(1)</script>",
        "summary": "Safe & fast \u{2028} SSR",
      })
    })
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/posts/42"),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.headers.get("content-type"), Some("text/html; charset=utf-8"))
  let html = resp.body.read_all_text()
  assert_true(html.has_prefix("<!DOCTYPE html><html lang=\"zh-CN\"><head>"))
  assert_true(
    html.contains("<link href=\"/_rabbita/app.css\" rel=\"stylesheet\">") ||
    html.contains("<link rel=\"stylesheet\" href=\"/_rabbita/app.css\">"),
  )
  assert_false(html.contains("/mutated.css"))
  assert_true(html.contains("content=\"ciallo\""))
  assert_true(html.contains("content=\"42\""))
  assert_true(
    html.contains(
      "<title>Hello &lt;/script&gt;&lt;script&gt;alert(1)&lt;/script&gt; | Ciallo</title>",
    ),
  )
  assert_true(html.contains("<div id=\"app\"><article class=\"post\">"))
  assert_true(
    html.contains(
      "<h1>Hello &lt;/script&gt;&lt;script&gt;alert(1)&lt;/script&gt;</h1>",
    ),
  )
  assert_true(html.contains("<span class=\"post-id\">42</span>"))
  assert_true(html.contains("id=\"__ciallo_rabbita_state__\""))
  assert_true(
    html.contains(
      "\\u003c/script\\u003e\\u003cscript\\u003ealert(1)\\u003c/script\\u003e",
    ),
  )
  assert_false(html.contains("<script>alert(1)</script>"))
  assert_true(html.contains("/_rabbita/client.js"))

  // API boundary guard remains RFC 9457 JSON 404
  let api_404 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/unknown"),
  )
  assert_eq(api_404.status, 404)
  assert_eq(
    api_404.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )
}

///|
async test "REQ-SSR-05: WARREN_MODE and WARREN_CLIENT dev hot-reload injection and dangerous URL rejection" {
  let engine = @ssr_rabbita.RabbitaPageEngine::RabbitaPageEngine(
    document=@ssr_rabbita.RabbitaDocumentOptions::RabbitaDocumentOptions(
      title="Warren Test",
    ),
  ).route(pathname="/", loader=(_req, _params, _ctx) => "ok", view=msg => {
    @html.p(msg)
  })

  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // 1. WARREN_MODE=development injects client script at end of <head>
  let dev_env = @runtime.EnvBuilder::EnvBuilder()
    .set_var("WARREN_MODE", "development")
    .set_var("WARREN_DIST", "./dist")
    .set_var("WARREN_CLIENT", "/@warren/client.js")
    .build()
  let warren_cfg = @ssr_rabbita.WarrenConfig::from_env(dev_env)
  assert_eq(warren_cfg.is_dev, true)
  assert_eq(warren_cfg.dist, Some("./dist"))
  assert_eq(warren_cfg.client, Some("/@warren/client.js"))

  let dev_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/"),
    env=dev_env,
  )
  let dev_html = dev_resp.body.read_all_text()
  assert_true(
    dev_html.contains("src=\"/@warren/client.js\"") &&
    dev_html.contains("</script></head>"),
  )

  // 2. WARREN_MODE=DEV (warren CLI convention) + explicit http:// URL also accepted
  let cli_dev_env = @runtime.EnvBuilder::EnvBuilder()
    .set_var("WARREN_MODE", "DEV")
    .set_var("WARREN_CLIENT", "http://127.0.0.1:5173/warren-hmr.js")
    .build()
  let cli_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/"),
    env=cli_dev_env,
  )
  let cli_html = cli_resp.body.read_all_text()
  assert_true(cli_html.contains("src=\"http://127.0.0.1:5173/warren-hmr.js\""))

  // 3. Production mode does NOT inject Warren script
  let prod_env = @runtime.EnvBuilder::EnvBuilder()
    .set_var("WARREN_MODE", "production")
    .set_var("WARREN_CLIENT", "/@warren/client.js")
    .build()
  let prod_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/"),
    env=prod_env,
  )
  let prod_html = prod_resp.body.read_all_text()
  assert_false(prod_html.contains("/@warren/client.js"))

  // 4. Dangerous schemes, protocol-relative URLs, and control chars are rejected
  let dangerous_clients = [
    "   ", "javascript:alert(1)", "data:text/javascript,alert(1)", "da\tta:text/javascript,alert(1)",
    "//evil.com/hmr.js", "/\\evil.com/hmr.js", "ftp://evil.com/hmr.js", "/@warren/bad\n.js",
  ]
  for bad_src in dangerous_clients {
    let bad_env = @runtime.EnvBuilder::EnvBuilder()
      .set_var("WARREN_MODE", "development")
      .set_var("WARREN_CLIENT", bad_src)
      .build()
    let cfg = @ssr_rabbita.WarrenConfig::from_env(bad_env)
    assert_true(cfg.client_script() is None)
    let bad_resp = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/"),
      env=bad_env,
    )
    let bad_html = bad_resp.body.read_all_text()
    assert_false(bad_html.contains("defer"))
  }
}

///|
async test "REQ-SSR-05: path normalization, percent-decoding, wildcard capture, and 400 on malformed params" {
  let engine = @ssr_rabbita.RabbitaPageEngine::RabbitaPageEngine()
    .route(pathname="/about/", loader=(_req, _params, _ctx) => "about", view=s => {
      @html.p(s)
    })
    .route(
      pathname="/posts/:slug",
      loader=(_req, params, _ctx) => params.get("slug").unwrap_or(""),
      view=slug => @html.h1(slug),
    )
    .route(
      pathname="/files/*rest",
      loader=(_req, params, _ctx) => params.get("rest").unwrap_or(""),
      view=rest => @html.code(rest),
    )

  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // Trailing slash, duplicate slashes, and `.` segments normalize cleanly
  let r_about = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/./about/"),
  )
  assert_eq(r_about.status, 200)
  assert_true(r_about.body.read_all_text().contains("<p>about</p>"))

  // Path traversal (`..`) is rejected with 400 Bad Request
  let r_traversal = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/a/../about/"),
  )
  assert_eq(r_traversal.status, 400)

  // Percent-decoded UTF-8 & spaces in :slug
  let r_slug = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="//posts/hello%20%E4%B8%AD%E6%96%87/",
    ),
  )
  assert_eq(r_slug.status, 200)
  assert_true(r_slug.body.read_all_text().contains("<h1>hello 中文</h1>"))

  // Wildcard capture decodes segments
  let r_wild = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/files/guides/getting%20started.md",
    ),
  )
  assert_eq(r_wild.status, 200)
  assert_true(
    r_wild.body
    .read_all_text()
    .contains("<code>guides/getting started.md</code>"),
  )

  // Null-byte (%00) and invalid percent-encoding (%ZZ) return 400 Bad Request
  let r_nul = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/posts/bad%00id"),
  )
  assert_eq(r_nul.status, 400)
  let r_bad_pct = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/posts/bad%ZZ"),
  )
  assert_eq(r_bad_pct.status, 400)
}

///|
async test "REQ-SSR-05: PageOutcome supports redirects, custom headers/cookies, hydrate=false, raw, and custom not_found" {
  let engine = @ssr_rabbita.RabbitaPageEngine::RabbitaPageEngine()
    .route_outcome(
      pathname="/private",
      loader=(_req, _params, _ctx) => {
        @ssr_rabbita.PageOutcome::redirect("/login", status=302)
      },
      view=(_ : String) => @html.nothing,
    )
    .route_outcome(
      pathname="/static-page",
      loader=(_req, _params, _ctx) => {
        let h = @http.Headers::Headers()
        h.set("x-page-mode", "static-only")
        @ssr_rabbita.PageOutcome::render(
          "No JS needed",
          status=200,
          title="Static Page",
          head=[@html.meta(name="page-kind", content="outcome")],
          headers=h,
          cookies=[@http.Cookie::Cookie("theme", "dark")],
          hydrate=false,
        )
      },
      view=msg => @html.main_(@html.p(msg)),
    )
    .route_outcome(
      pathname="/raw-text",
      loader=(_req, _params, _ctx) => {
        @ssr_rabbita.PageOutcome::raw(
          @http.Response::text("raw-ok", status=202),
        )
      },
      view=(_ : String) => @html.nothing,
    )
    .not_found((req, _ctx) => {
      let h = @http.Headers::Headers()
      h.set("content-type", "text/html; charset=utf-8")
      @http.Response::text(
        "<h1>Missing: \{req.url.path}</h1>",
        status=404,
        headers=h,
      )
    })

  let app = @core.App::App().use_bundle(@ssr.SsrBundle::SsrBundle(engine~))

  // Redirect outcome
  let r_redir = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/private"),
  )
  assert_eq(r_redir.status, 302)
  assert_eq(r_redir.headers.get("location"), Some("/login"))

  // Custom headers, cookie, outcome head, hydrate=false
  let r_static = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/static-page"),
  )
  assert_eq(r_static.status, 200)
  assert_eq(r_static.headers.get("x-page-mode"), Some("static-only"))
  assert_eq(r_static.cookies.length(), 1)
  assert_eq(r_static.cookies[0].name, "theme")
  let static_html = r_static.body.read_all_text()
  assert_true(static_html.contains("content=\"outcome\""))
  assert_true(static_html.contains("<main><p>No JS needed</p></main>"))
  assert_false(static_html.contains("__ciallo_rabbita_state__"))

  // Raw outcome
  let r_raw = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/raw-text"),
  )
  assert_eq(r_raw.status, 202)
  assert_eq(r_raw.body.read_all_text(), "raw-ok")

  // Custom not_found handler
  let r_nf = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/nope"),
  )
  assert_eq(r_nf.status, 404)
  assert_eq(r_nf.body.read_all_text(), "<h1>Missing: /nope</h1>")
}

///|
async test "REQ-SSR-05: default 404 HTML page, production error redaction, and SsrError preservation" {
  let engine = @ssr_rabbita.RabbitaPageEngine::RabbitaPageEngine()
    .route(
      pathname="/loop",
      loader=(_req, _params, ctx) => {
        let _ = (ctx.loopback_fetch)(
          @http.Request::Request(
            meth=@http.Method::Get,
            url="http://ciallo.internal/loop",
          ),
        )
        "unreachable"
      },
      view=s => @html.p(s),
    )
    .route(
      pathname="/boom",
      loader=(_req, _params, _ctx) => {
        let _ : String = fail("postgres://secret-password@internal-db/prod")
        "unreachable"
      },
      view=s => @html.p(s),
    )

  // Production app (debug=false)
  let prod_app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      options=@ssr.SsrOptions::SsrOptions(max_loopback_depth=0),
    ),
  )

  // Default 404 HTML page (no custom not_found handler)
  let r404 = prod_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/unknown-page"),
  )
  assert_eq(r404.status, 404)
  assert_eq(r404.headers.get("content-type"), Some("text/html; charset=utf-8"))
  let body404 = r404.body.read_all_text()
  assert_true(body404.contains("<title>404 Not Found</title>"))
  assert_true(body404.contains("<h1>404 Not Found</h1>"))
  assert_false(body404.contains("__ciallo_rabbita_state__"))

  // Loopback depth exceeded error preserved verbatim -> 508 Loop Detected
  let r508 = prod_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/loop"),
  )
  assert_eq(r508.status, 508)

  // Generic loader failure -> 500 with internal detail REDACTED in debug=false
  let r500 = prod_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/boom"),
  )
  assert_eq(r500.status, 500)
  let r500_body = r500.body.read_all_text()
  assert_false(r500_body.contains("secret-password"))

  // Debug app (debug=true) exposes detail for diagnostics
  let debug_app = @core.App::App(
    options=@core.AppOptions::AppOptions(debug=true),
  ).use_bundle(@ssr.SsrBundle::SsrBundle(engine~))
  let r500_dbg = debug_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/boom"),
  )
  assert_eq(r500_dbg.status, 500)
  assert_true(r500_dbg.body.read_all_text().contains("secret-password"))
}

///|
async test "REQ-SSR-05: RabbitaPageEngine integrates with SsrBundle SWR cache and privacy bypass" {
  let kv = SpyKv::new()
  let renders : Ref[Int32] = { val: 0, }
  let engine = @ssr_rabbita.RabbitaPageEngine::RabbitaPageEngine()
    .route(
      pathname="/articles/:slug",
      loader=(_req, params, _ctx) => {
        renders.val = renders.val + 1
        let slug = params.get("slug").unwrap_or("")
        "\{slug}#\{renders.val}"
      },
      view=s => @html.h1(s),
    )
    .route_outcome(
      pathname="/personalized",
      loader=(_req, _params, _ctx) => {
        renders.val = renders.val + 1
        @ssr_rabbita.PageOutcome::render("user#\{renders.val}", cookies=[
          @http.Cookie::Cookie("sid", "abc"),
        ])
      },
      view=s => @html.p(s),
    )

  let app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::swr("/articles/*", ttl_secs=60),
        @ssr.SsrRouteRule::swr("/personalized", ttl_secs=60),
      ]),
    ),
  )

  // Public page: MISS then HIT (KvStore put once, engine rendered once)
  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/articles/intro"),
  )
  assert_eq(r1.status, 200)
  assert_true(r1.body.read_all_text().contains("<h1>intro#1</h1>"))
  assert_eq(kv.put_count.val, 1)

  let r2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/articles/intro"),
  )
  assert_eq(r2.status, 200)
  assert_true(r2.body.read_all_text().contains("<h1>intro#1</h1>"))
  assert_eq(renders.val, 1)

  // Personalized page returning Set-Cookie must bypass KvStore writes
  let puts_before = kv.put_count.val
  let p1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/personalized"),
  )
  assert_eq(p1.status, 200)
  assert_eq(kv.put_count.val, puts_before)
}
