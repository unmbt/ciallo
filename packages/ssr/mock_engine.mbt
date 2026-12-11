///|
/// Lightweight test double implementing `SsrEngine` for fullstack integration tests
/// without spinning up QuickJS-NG or Node/Bun JS runtimes.
pub struct MockSsrEngine {
  priv name : String
  priv handler : async (@http.Request, SsrRenderContext) -> @http.Response raise SsrError
}

///|
/// Creates a `MockSsrEngine` backed by a custom async render closure (with full access
/// to `ctx.loopback_fetch` and `ctx.app_ctx`).
pub fn MockSsrEngine::from_fn(
  name~ : String = "mock-ssr",
  handler : async (@http.Request, SsrRenderContext) -> @http.Response raise SsrError,
) -> MockSsrEngine {
  { name, handler, }
}

///|
/// Creates a `MockSsrEngine` that always responds with static `text/html; charset=utf-8`.
pub fn MockSsrEngine::static_html(
  html : String,
  status~ : Int32 = 200,
  name~ : String = "mock-ssr",
) -> MockSsrEngine {
  let base_headers = @http.Headers::Headers()
  base_headers.set("content-type", "text/html; charset=utf-8")
  {
    name,
    handler: (_req, _ctx) => {
      @http.Response::Response(
        status~,
        headers=base_headers.clone(),
        body=@http.Body::Text(html),
      )
    },
  }
}

///|
pub impl SsrEngine for MockSsrEngine with fn engine_name(self) -> String {
  self.name
}

///|
pub impl SsrEngine for MockSsrEngine with fn render(self, req, ctx) -> @http.Response raise SsrError {
  (self.handler)(req, ctx)
}
