///|
struct StubSsrEngine {}

///|
impl @ssr.SsrEngine for StubSsrEngine with fn engine_name(_self) -> String {
  "stub"
}

///|
impl @ssr.SsrEngine for StubSsrEngine with fn render(_self, req, ctx) -> @http.Response raise @ssr.SsrError {
  let sub_req = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://ciallo.internal/api/posts",
  ) catch {
    _ => raise @ssr.SsrError::EngineUnavailable("invalid loopback url")
  }
  let api_resp = (ctx.loopback_fetch)(sub_req)
  let payload = api_resp.body.read_all_text() catch { _ => "{}" }
  @http.Response::text(
    "<html><body>path=\{req.url.path} data=\{payload}</body></html>",
    headers=@http.Headers::Headers(entries=[
      ("content-type", "text/html; charset=utf-8"),
    ]),
  )
}

///|
async test "TASK-6.2 (native/js/wasm): shared fullstack-ssr API, OpenAPI contract, static assets, and loopback SSR" {
  let app = @ssr_demo.build_fullstack_app(ssr_engine=StubSsrEngine::{ })
  let client = @ciallo_testing.TestClient::TestClient(app)

  // Contracted API endpoints
  let posts = client.get("/api/posts")
  assert_eq(posts.status, 200)
  assert_true(posts.body.read_all_text().contains("WinterTC Dual-Track SSR"))

  let stats = client.get("/api/stats")
  assert_eq(stats.status, 200)
  assert_true(stats.body.read_all_text().contains("ciallo-v0.4"))

  // Unmatched API route yields RFC 9457 JSON 404 (not SSR HTML)
  let api_404 = client.get("/api/missing")
  assert_eq(api_404.status, 404)
  assert_eq(
    api_404.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )

  // Static asset served in Stage 1
  let asset = client.get("/assets/app.js")
  assert_eq(asset.status, 200)
  assert_true(asset.body.read_all_text().contains("http://ciallo.internal"))

  // OpenAPI document contains contracted endpoints (and excludes App::fallback)
  let doc = app.openapi_document(@ssr_demo.api_info()).to_json().stringify()
  assert_true(doc.contains("/api/posts"))
  assert_true(doc.contains("/api/stats"))
  assert_true(!doc.contains("<fallback>"))

  // Export/verify openapi.json snapshot for `ciallo-gen eden --target ts`
  @ciallo_testing.sync_openapi(app, @ssr_demo.api_info(), "openapi.json")
  @ciallo_testing.sync_openapi(
    app,
    @ssr_demo.api_info(),
    "openapi.json",
    check_only=true,
  )

  // Loopback SSR rendering works across all 3 targets
  let page = client.get("/")
  assert_eq(page.status, 200)
  assert_true(
    page.body.read_all_text().contains("Zero-Copy QuickJS Bytecode Pool"),
  )
}
