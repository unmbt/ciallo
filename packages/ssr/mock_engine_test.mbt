///|
async test "MockSsrEngine::static_html renders HTML responses via SsrBundle" {
  let engine = @ssr.MockSsrEngine::static_html(
    "<!doctype html><html><body>Hello SSR</body></html>",
    status=200,
  )
  let app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=engine as &@ssr.SsrEngine),
  )
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/home"),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.headers.get("content-type"), Some("text/html; charset=utf-8"))
  assert_eq(
    resp.body.read_all_text(),
    "<!doctype html><html><body>Hello SSR</body></html>",
  )
}

///|
async test "MockSsrEngine::from_fn exercises loopback_fetch against host App API routes" {
  let engine = @ssr.MockSsrEngine::from_fn(name="test-loopback-ssr", (
    req,
    ssr_ctx,
  ) => {
    let sub_req = @http.Request::Request(
      meth=@http.Method::Get,
      url="http://ciallo.internal/api/health",
    ) catch {
      _ => raise @ssr.SsrError::UpstreamFailure("invalid loopback URL")
    }
    let api_resp = (ssr_ctx.loopback_fetch)(sub_req)
    let api_text = api_resp.body.read_all_text() catch { _ => "" }
    let hdrs = @http.Headers::Headers()
    hdrs.set("content-type", "text/html; charset=utf-8")
    @http.Response::Response(
      status=200,
      headers=hdrs,
      body=@http.Body::Text("<main path=\"\{req.url.path}\">\{api_text}</main>"),
    )
  })
  let app = @core.App::App()
    .get("/api/health", ctx => ctx.text_response("{\"ok\":true}"))
    .use_bundle(@ssr.SsrBundle::SsrBundle(engine=engine as &@ssr.SsrEngine))
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/boards/42",
    ),
  )
  assert_eq(resp.status, 200)
  assert_eq(
    resp.body.read_all_text(),
    "<main path=\"/boards/42\">{\"ok\":true}</main>",
  )
}
