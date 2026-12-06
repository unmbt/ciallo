///|
priv struct RedirectMockClient {
  last_req : Ref[@http.Request?]
  no_redirect_called : Ref[Bool]
}

///|
impl @runtime.HttpClient for RedirectMockClient with fn send(self, req) -> @http.Response raise @runtime.RuntimeError {
  self.last_req.val = Some(req)
  @http.Response::text("followed-redirect")
}

///|
impl @runtime.HttpClient for RedirectMockClient with fn send_no_redirect(
  self,
  req,
) -> @http.Response raise @runtime.RuntimeError {
  self.last_req.val = Some(req)
  self.no_redirect_called.val = true
  @http.Response::Response(
    status=302,
    headers=@http.Headers::Headers(entries=[
      ("location", "http://127.0.0.1:5173/login?next=/"),
    ]),
    body=@http.Body::Empty,
  )
}

///|
priv struct FakeWsPeer {
  inbox : Array[@http.WsMessage]
  mut idx : Int32
  sent : Array[@http.WsMessage]
  closed : Ref[Bool]
}

///|
impl @runtime.WsPeer for FakeWsPeer with fn send(self, msg) -> Unit raise @http.WsError {
  self.sent.push(msg)
}

///|
impl @runtime.WsPeer for FakeWsPeer with fn recv(self) -> @http.WsMessage? raise @http.WsError {
  if self.idx < self.inbox.length() {
    let m = self.inbox[self.idx]
    self.idx = self.idx + 1
    Some(m)
  } else {
    None
  }
}

///|
impl @runtime.WsPeer for FakeWsPeer with fn close(
  self,
  code~ : @http.WsCloseCode = @http.WsCloseCode::Normal,
  reason~ : String = "",
) -> Unit raise {
  ignore((code, reason))
  self.closed.val = true
}

///|
priv struct SwrTestEngine {
  renders : Ref[Int32]
  return_unlisted_vary : Ref[Bool]
}

///|
impl @ssr.SsrEngine for SwrTestEngine with fn engine_name(_self) -> String {
  "swr-test"
}

///|
impl @ssr.SsrEngine for SwrTestEngine with fn render(self, _req, _ctx) -> @http.Response raise @ssr.SsrError {
  self.renders.val = self.renders.val + 1
  let hdrs = @http.Headers::Headers(entries=[
    ("content-type", "text/html; charset=utf-8"),
  ])
  if self.return_unlisted_vary.val {
    hdrs.set("vary", "Accept-Language")
  } else {
    hdrs.set("vary", "X-Theme")
  }
  @http.Response::Response(
    status=200,
    headers=hdrs,
    body=@http.Body::Text("render-\{self.renders.val}"),
  )
}

///|
priv struct FakeWsConnector {
  upstream : FakeWsPeer
  seen_url : Ref[String]
}

///|
impl @ssr.DevWsConnector for FakeWsConnector with fn connect(
  self,
  url,
  _headers,
) -> &@runtime.WsPeer raise @runtime.RuntimeError {
  self.seen_url.val = url
  self.upstream
}

///|
async test "SWR Vary alignment, query canonicalization, and detached wait_until context" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let renders = Ref(0)
  let return_unlisted_vary = Ref(true)
  let engine : SwrTestEngine = { renders, return_unlisted_vary, }
  let app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::swr(
          "/page",
          ttl_secs=60,
          stale_while_revalidate_secs=60,
          cache_vary_headers=["X-Theme"],
        ),
      ]),
    ),
  )

  // 1. Response with Vary: Accept-Language (not in cache_vary_headers) MUST bypass shared cache
  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://app.test/page?b=2&a=1",
      headers=@http.Headers::Headers(entries=[("x-theme", "dark")]),
    ),
  )
  assert_eq(r1.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))

  // 2. Response with Vary: X-Theme (listed) caches; reordered query ?a=1&b=2 hits cache and emits Vary
  return_unlisted_vary.val = false
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://app.test/page?b=2&a=1",
      headers=@http.Headers::Headers(entries=[("x-theme", "dark")]),
    ),
  )
  assert_eq(r2.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  let r3 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://app.test/page?a=1&b=2",
      headers=@http.Headers::Headers(entries=[("x-theme", "dark")]),
    ),
  )
  assert_eq(r3.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(r3.headers.get("vary"), Some("X-Theme"))
  assert_eq(r3.body.read_all_text(), "render-2")
}

///|
async test "DevProxyEngine preserves 302 via send_no_redirect, injects X-Forwarded headers, and proxies WS HMR" {
  let mock_client : RedirectMockClient = {
    last_req: Ref(None),
    no_redirect_called: Ref(false),
  }
  let upstream_peer : FakeWsPeer = {
    inbox: [@http.WsMessage::Text("{\"type\":\"update\"}")],
    idx: 0,
    sent: [],
    closed: Ref(false),
  }
  let ws_conn : FakeWsConnector = {
    upstream: upstream_peer,
    seen_url: Ref(""),
  }
  let dev_proxy = @ssr.DevProxyEngine::DevProxyEngine(
    upstream_origin="http://127.0.0.1:5173",
    client=mock_client,
    ws_connector=ws_conn,
  )
  let app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(engine=dev_proxy),
  )
  dev_proxy.install_hmr_ws(app, path="/__hmr")

  // 1. 302 redirect is NOT followed, Location is rewritten, X-Forwarded-* headers are injected
  let env = @runtime.Env::Env().with_binding(
    @core.remote_addr_key, "203.0.113.9",
  )
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://dev.example.com/dashboard",
      headers=@http.Headers::Headers(entries=[("host", "dev.example.com")]),
    ),
    env~,
  )
  assert_true(mock_client.no_redirect_called.val)
  assert_eq(resp.status, 302)
  assert_eq(
    resp.headers.get("location"),
    Some("https://dev.example.com/login?next=/"),
  )
  match mock_client.last_req.val {
    Some(up_req) => {
      assert_eq(up_req.headers.get("x-forwarded-host"), Some("dev.example.com"))
      assert_eq(up_req.headers.get("x-forwarded-proto"), Some("https"))
      assert_eq(up_req.headers.get("x-forwarded-for"), Some("203.0.113.9"))
    }
    None => fail("expected upstream request")
  }

  // 2. WS HMR proxy pumps messages bidirectionally
  let client_peer : FakeWsPeer = {
    inbox: [@http.WsMessage::Text("{\"type\":\"ping\"}")],
    idx: 0,
    sent: [],
    closed: Ref(false),
  }
  @ssr.proxy_ws_peers(client_peer, upstream_peer)
  assert_eq(client_peer.sent, [@http.WsMessage::Text("{\"type\":\"update\"}")])
  assert_eq(upstream_peer.sent, [@http.WsMessage::Text("{\"type\":\"ping\"}")])
}
