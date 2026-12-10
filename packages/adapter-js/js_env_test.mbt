///|
#external
priv type MockCustomBinding

///|
extern "js" fn js_make_test_env() -> @ciallo_js.JsEnv =
  #| () => ({
  #|   APP_ENV: "production",
  #|   EMPTY_STR: "",
  #|   NUM_VAL: 42,
  #|   NULL_VAL: null,
  #|   CUSTOM_OBJ: { tag: "r2-like" },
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
extern "js" fn js_read_custom_tag(b : MockCustomBinding) -> String =
  #| (b) => String(b?.tag ?? "")

///|
async test "TASK-04: JsEnv has/get_var/copy_vars/get_fetcher/get_binding_raw and CfAssetsSource 200/304/404 fallthrough" {
  let js_env = js_make_test_env()

  // 1. JsEnv::has ignores missing/null/prototype keys
  assert_true(js_env.has("APP_ENV"))
  assert_true(js_env.has("EMPTY_STR"))
  assert_true(js_env.has("NUM_VAL"))
  assert_false(js_env.has("NULL_VAL"))
  assert_false(js_env.has("MISSING"))
  assert_false(js_env.has("toString"))
  assert_false(js_env.has("constructor"))

  // 2. JsEnv::get_var only returns JS string values
  assert_eq(js_env.get_var("APP_ENV"), Some("production"))
  assert_eq(js_env.get_var("EMPTY_STR"), Some(""))
  assert_eq(js_env.get_var("NUM_VAL"), None)
  assert_eq(js_env.get_var("ASSETS"), None)
  assert_eq(js_env.get_var("MISSING"), None)

  // 3. JsEnv::copy_vars copies only existing string keys into EnvBuilder
  let env = js_env
    .copy_vars(@runtime.EnvBuilder::EnvBuilder(), [
      "APP_ENV", "EMPTY_STR", "NUM_VAL", "MISSING",
    ])
    .build()
  assert_eq(env.get_var("APP_ENV"), Some("production"))
  assert_eq(env.get_var("EMPTY_STR"), Some(""))
  assert_eq(env.get_var("NUM_VAL"), None)
  assert_eq(env.get_var("MISSING"), None)

  // 4. JsEnv::get_binding_raw extracts custom external bindings cleanly
  let custom : MockCustomBinding? = js_env.get_binding_raw("CUSTOM_OBJ")
  match custom {
    Some(b) => assert_eq(js_read_custom_tag(b), "r2-like")
    None => fail("expected CUSTOM_OBJ binding")
  }
  let missing_custom : MockCustomBinding? = js_env.get_binding_raw("NULL_VAL")
  assert_true(missing_custom is None)

  // 5. JsEnv::get_fetcher & CfAssetsSource::from_js_env
  assert_true(js_env.get_fetcher("APP_ENV") is None)
  assert_true(js_env.get_fetcher("CUSTOM_OBJ") is None)
  let assets = match @ciallo_js.CfAssetsSource::from_js_env(js_env) {
    Some(src) => src
    None => fail("expected CfAssetsSource from env.ASSETS")
  }

  // 6. CfAssetsSource::load_asset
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

  // 7. CfAssetsSource mounted in App: serves 200 immutable asset, 304 conditional, and passes 404 through to SSR fallback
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

  // 8. Percent-encoded special chars (#, ?, %20) are safely re-encoded so URL parser never splits them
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

  // 9. Hop-by-hop response headers stripped, multiple Set-Cookie preserved, non-GET/HEAD ignored directly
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
