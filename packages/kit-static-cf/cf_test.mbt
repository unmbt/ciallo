///|
extern "js" fn js_make_test_env() -> @ciallo_js.JsEnv =
  #| () => ({
  #|   ASSETS: {
  #|     async fetch(req) {
  #|       const url = new URL(req.url);
  #|       if (url.pathname === "/_next/static/chunk.js") {
  #|         if (req.headers.get("if-none-match") === '"v1"') {
  #|           return new Response(null, { status: 304, headers: { etag: '"v1"' } });
  #|         }
  #|         return new Response("console.log('chunk');", {
  #|           status: 200,
  #|           headers: { "content-type": "application/javascript", etag: '"v1"' },
  #|         });
  #|       }
  #|       if (url.pathname === "/index.html") {
  #|         return new Response("<html>spa</html>", {
  #|           status: 200,
  #|           headers: { "content-type": "text/html; charset=utf-8" },
  #|         });
  #|       }
  #|       if (url.pathname === "/assets/file%23v1.js" && url.hash === "") {
  #|         return new Response("hash-asset", { status: 200 });
  #|       }
  #|       if (url.pathname === "/assets/a%3Fb.js" && url.search === "") {
  #|         return new Response("query-asset", { status: 200 });
  #|       }
  #|       if (url.pathname === "/assets/a%2520b.js") {
  #|         return new Response("pct-asset", { status: 200 });
  #|       }
  #|       if (url.pathname === "/assets/cookies.js") {
  #|         const h = new Headers({ "content-type": "application/javascript", connection: "keep-alive" });
  #|         h.append("set-cookie", "c1=1; Path=/");
  #|         h.append("set-cookie", "c2=2; Path=/; HttpOnly");
  #|         return new Response("ok", { status: 200, headers: h });
  #|       }
  #|       return new Response("Not Found", { status: 404 });
  #|     },
  #|   },
  #| })

///|
async test "CfAssetsSource: 200/304/404 fallthrough, URL escaping, hop-by-hop headers and cookies" {
  let js_env = js_make_test_env()
  let assets = match @cf.CfAssetsSource::from_js_env(js_env) {
    Some(src) => src
    None => fail("expected CfAssetsSource from env.ASSETS")
  }

  // 1. CfAssetsSource::load_asset
  let loaded = @static.AssetSource::load_asset(assets, "/index.html")
  match loaded {
    Some(a) => {
      assert_eq(a.path, "/index.html")
      assert_eq(a.content_type, "text/html; charset=utf-8")
      assert_eq(@utf8.decode(a.bytes[:]), "<html>spa</html>")
    }
    None => fail("expected /index.html asset")
  }
  assert_true(@static.AssetSource::load_asset(assets, "/missing.txt") is None)

  // 2. CfAssetsSource mounted in App: serves 200 immutable asset, 304 conditional, and passes 404 through to SSR fallback
  let app = @core.App::App()
    .use_bundle(@static.StaticBundle::StaticBundle(source=assets))
    .fallback(ctx => @http.Response::text("ssr:\{ctx.request().url.path}"))

  let r_js = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://example.com/_next/static/chunk.js",
    ),
  )
  assert_eq(r_js.status, 200)
  assert_eq(r_js.body.read_all_text(), "console.log('chunk');")
  assert_eq(
    r_js.headers.get("cache-control"),
    Some("public, max-age=31536000, immutable"),
  )

  let h_304 = @http.Headers::Headers()
  h_304.set("if-none-match", "\"v1\"")
  let r_304 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://example.com/_next/static/chunk.js",
      headers=h_304,
    ),
  )
  assert_eq(r_304.status, 304)

  // 404 from ASSETS returns None -> falls through cleanly to SSR fallback!
  let r_ssr = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://example.com/boards/42",
    ),
  )
  assert_eq(r_ssr.status, 200)
  assert_eq(r_ssr.body.read_all_text(), "ssr:/boards/42")

  // 3. Percent-encoded special chars (#, ?, %20) are safely re-encoded so URL parser never splits them
  let r_hash = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://example.com/assets/file%23v1.js",
    ),
  )
  assert_eq(r_hash.status, 200)
  assert_eq(r_hash.body.read_all_text(), "hash-asset")

  let r_q = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://example.com/assets/a%3Fb.js",
    ),
  )
  assert_eq(r_q.status, 200)
  assert_eq(r_q.body.read_all_text(), "query-asset")

  let r_pct = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://example.com/assets/a%2520b.js",
    ),
  )
  assert_eq(r_pct.status, 200)
  assert_eq(r_pct.body.read_all_text(), "pct-asset")

  // 4. Hop-by-hop response headers stripped, multiple Set-Cookie preserved, non-GET/HEAD ignored directly
  let r_ck = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://example.com/assets/cookies.js",
    ),
  )
  assert_eq(r_ck.status, 200)
  assert_eq(r_ck.headers.get("connection"), None)
  assert_eq(r_ck.cookies.length(), 2)
  assert_eq(r_ck.cookies[0].name, "c1")
  assert_eq(r_ck.cookies[1].name, "c2")

  let post_direct = @static.AssetSource::serve_asset(
    assets,
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://example.com/_next/static/chunk.js",
    ),
    "/_next/static/chunk.js",
    default_cache_control=None,
    immutable_prefixes=[],
    precompressed=false,
  )
  assert_true(post_direct is None)
}
