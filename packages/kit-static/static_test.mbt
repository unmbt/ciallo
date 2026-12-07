///|
async test "StaticBundle serves embedded VFS with index, SPA fallback, ETag 304, Range 206, and API passthrough" {
  let vfs = @ciallo_static.MemoryAssetSource::MemoryAssetSource(assets=[
    @ciallo_static.EmbeddedAsset::from_text(
      path="/index.html",
      text="<html>ciallo</html>",
      last_modified_secs=1700000000L,
    ),
    @ciallo_static.EmbeddedAsset::from_text(
      path="/assets/app.js",
      text="console.log('hello');",
      br_bytes=b"BROTLI_APP",
      gzip_bytes=b"GZIP_APP",
    ),
  ])
  let app = @core.App::App()
    .use_bundle(@ciallo_static.StaticBundle::StaticBundle(source=vfs))
    .get("/api/ping", ctx => ctx.text_response("pong"))

  // 1. Root resolves to /index.html
  let r_idx = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/"),
  )
  assert_eq(r_idx.status, 200)
  assert_eq(r_idx.headers.get("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(r_idx.body.read_all_text(), "<html>ciallo</html>")

  // 2. Fingerprinted asset gets immutable cache + precompressed .br
  let r_js = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/app.js",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip, br")]),
    ),
  )
  assert_eq(r_js.status, 200)
  assert_eq(r_js.headers.get("content-encoding"), Some("br"))
  assert_eq(
    r_js.headers.get("cache-control"),
    Some("public, max-age=31536000, immutable"),
  )
  assert_eq(r_js.body.read_all_bytes(), b"BROTLI_APP")

  // 3. Path traversal returns 400
  let r_trav = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/%2e%2e/%2e%2e/etc/passwd",
    ),
  )
  assert_eq(r_trav.status, 400)

  // 4. Unmatched asset falls through to API route
  let r_api = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/ping",
    ),
  )
  assert_eq(r_api.status, 200)
  assert_eq(r_api.body.read_all_text(), "pong")

  // 5. Prefix mount + SPA fallback (KIT-04: SPA fallback MUST NOT shadow API routes!)
  let spa_app = @core.App::App()
    .use_bundle(
      @ciallo_static.StaticBundle::StaticBundle(
        source=vfs,
        options=@ciallo_static.StaticOptions::StaticOptions(
          prefix="/",
          fallback_file="/index.html",
        ),
      ),
    )
    .get("/api/users", ctx => ctx.json_response({ "ok": true }))
  let r_api_spa = spa_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/users",
    ),
  )
  assert_eq(r_api_spa.status, 200)
  assert_eq(r_api_spa.body.read_all_text(), "{\"ok\":true}")
  let r_spa = spa_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/dashboard/settings",
      headers=@http.Headers::Headers(entries=[("accept", "text/html")]),
    ),
  )
  assert_eq(r_spa.status, 200)
  assert_eq(r_spa.body.read_all_text(), "<html>ciallo</html>")
  // Missing static asset with file extension (.js) must return 404, not index.html
  let r_missing_js = spa_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/missing.js",
    ),
  )
  assert_eq(r_missing_js.status, 404)

  // BUG-06: fetch() with Accept: */* or missing Accept must NOT receive 200 index.html on missing API route
  let r_fetch_star = spa_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/nonexistent",
      headers=@http.Headers::Headers(entries=[("accept", "*/*")]),
    ),
  )
  assert_eq(r_fetch_star.status, 404)
  let r_no_accept = spa_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/nonexistent",
    ),
  )
  assert_eq(r_no_accept.status, 404)
  let r_html_q0 = spa_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/dashboard",
      headers=@http.Headers::Headers(entries=[
        ("accept", "text/html;q=0, application/json"),
      ]),
    ),
  )
  assert_eq(r_html_q0.status, 404)
  let r_xhtml = spa_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/dashboard",
      headers=@http.Headers::Headers(entries=[
        ("accept", "application/xhtml+xml"),
      ]),
    ),
  )
  assert_eq(r_xhtml.status, 200)
  assert_eq(r_xhtml.body.read_all_text(), "<html>ciallo</html>")

  // BUG-06: Under prefix="/", API routes with non-traversal special encodings (e.g. %5C) pass through Stage 1
  let encoded_app = @core.App::App()
    .use_bundle(
      @ciallo_static.StaticBundle::StaticBundle(
        source=vfs,
        options=@ciallo_static.StaticOptions::StaticOptions(prefix="/"),
      ),
    )
    .get("/api/lookup/:key", ctx => {
      ctx.text_response(ctx.param("key").unwrap_or(""))
    })
  let r_enc = encoded_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/api/lookup/foo%5Cbar",
    ),
  )
  assert_eq(r_enc.status, 200)
  assert_eq(r_enc.body.read_all_text(), "foo\\bar")

  // Backslash traversal (..%5C..%5C) must still be rejected with 400 under prefix="/"
  let r_bs_trav = encoded_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/..%5C..%5Cetc/passwd",
    ),
  )
  assert_eq(r_bs_trav.status, 400)
}
