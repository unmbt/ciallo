///|
test "wintertc: CSPRNG random bytes, quota enforcement, and RFC 4122 v4 UUID" {
  assert_eq(@wintertc.host_random_bytes(0), Ok(b""))
  match @wintertc.host_random_bytes(32) {
    Ok(b) => assert_eq(b.length(), 32)
    Err(e) => abort("expected 32 random bytes, got error: \{e}")
  }
  assert_true(@wintertc.host_random_bytes(-1) is Err(_))
  assert_true(@wintertc.host_random_bytes(65537) is Err(_))

  let u1 = match @wintertc.host_random_uuid() {
    Ok(u) => u
    Err(e) => abort("uuid failed: \{e}")
  }
  let u2 = match @wintertc.host_random_uuid() {
    Ok(u) => u
    Err(e) => abort("uuid failed: \{e}")
  }
  assert_eq(u1.length(), 36)
  assert_eq(u2.length(), 36)
  assert_true(u1 != u2)
  assert_eq(u1.code_unit_at(14).to_int(), '4'.to_int())
}

///|
test "wintertc: URL dot-segment collapsing, scheme detection, and relative resolution" {
  assert_eq(@wintertc.collapse_dot_segments("/a/b/../c/./d"), "/a/c/d")
  assert_eq(@wintertc.collapse_dot_segments("/a/b/.."), "/a/")
  assert_eq(@wintertc.collapse_dot_segments("/../../"), "/")

  assert_true(@wintertc.has_url_scheme_prefix("https://example.com/a"))
  assert_true(@wintertc.has_url_scheme_prefix("custom+1.0://host/path"))
  assert_false(@wintertc.has_url_scheme_prefix("/redirect?next=https://a.test"))
  assert_false(@wintertc.has_url_scheme_prefix("://missing"))

  match
    @wintertc.resolve_url_against_base(
      "../api/items?x=1#top",
      Some("https://ciallo.test/app/page"),
    ) {
    Ok((u, hash)) => {
      assert_eq(u.scheme, "https")
      assert_eq(u.host, "ciallo.test")
      assert_eq(u.path, "/api/items")
      assert_eq(u.raw_query, "x=1")
      assert_eq(hash, "#top")
    }
    Err(e) => abort("unexpected resolve error: \{e}")
  }
  assert_true(
    @wintertc.resolve_url_against_base("/relative-only", None) is Err(_),
  )
}

///|
test "wintertc: headers JSON round-trip, hop-by-hop filtering, cookies, and loopback target" {
  let req_h = @http.Headers::Headers()
  req_h.set("x-trace", "abc")
  req_h.append("accept", "text/html")
  let json = @wintertc.headers_to_json(req_h)
  let parsed_req = @wintertc.parse_js_request_headers(json)
  assert_eq(parsed_req.get("x-trace"), Some("abc"))
  assert_eq(parsed_req.get("accept"), Some("text/html"))

  let resp_json = Json::array([
    Json::array([Json::string("content-type"), Json::string("text/html")]),
    Json::array([Json::string("content-length"), Json::string("999")]),
    Json::array([Json::string("transfer-encoding"), Json::string("chunked")]),
    Json::array([Json::string("set-cookie"), Json::string("a=1; Path=/")]),
    Json::array([
      Json::string("set-cookie"),
      Json::string("b=2; Path=/; HttpOnly"),
    ]),
  ]).stringify()
  let (resp_h, cookies) = @wintertc.parse_js_response_headers(resp_json)
  assert_eq(resp_h.get("content-type"), Some("text/html"))
  assert_eq(resp_h.get("content-length"), None)
  assert_eq(resp_h.get("transfer-encoding"), None)
  assert_eq(cookies.length(), 2)
  assert_eq(cookies[0].name, "a")
  assert_eq(cookies[1].name, "b")

  let rel_req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/posts?page=2",
  )
  assert_eq(
    @wintertc.build_js_request_url(rel_req),
    "http://ciallo.internal/posts?page=2",
  )
  assert_true(@wintertc.is_loopback_target(rel_req.url))
  assert_true(
    @wintertc.is_loopback_target(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://ciallo.internal/api/ping",
      ).url,
    ),
  )
  assert_false(
    @wintertc.is_loopback_target(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="https://example.com/api",
      ).url,
    ),
  )
}

///|
test "wintertc: two-phase snapshot JS seals host bridge without top-level __ciallo_host read" {
  assert_true(@wintertc.wintertc_snapshot_js.contains("__ciallo_init_host"))
  assert_false(
    @wintertc.wintertc_snapshot_js.contains(
      "const rawHost = globalThis.__ciallo_host",
    ),
  )
  assert_true(
    @wintertc.wintertc_bootstrap_js.contains(
      "globalThis.__ciallo_runtime = globalThis.__ciallo_init_host(globalThis.__ciallo_host)",
    ),
  )
  assert_true(
    @wintertc.node_async_hooks_esm_source.contains("AsyncLocalStorage"),
  )
}

///|
async test "wintertc: execute_fetches_concurrently routes loopback and gates external hosts" {
  let app = @core.App::App()
    .get("/api/a", _ctx => @http.Response::text("alpha"))
    .get("/api/b", _ctx => @http.Response::text("beta"))

  let req = @http.Request::Request(meth=@http.Method::Get, url="/page")
  let captured : Ref[@ssr.SsrRenderContext?] = { val: None, }
  let probe_engine = @ssr.MockSsrEngine::from_fn((_r, ssr_ctx) => {
    captured.val = Some(ssr_ctx)
    @http.Response::text("ok")
  })
  let wrapped = app.use_bundle(@ssr.SsrBundle::SsrBundle(engine=probe_engine))
  let _ = wrapped.fetch(req)
  let ssr_ctx = match captured.val {
    Some(c) => c
    None => abort("expected captured SsrRenderContext")
  }

  let items : Array[@wintertc.PendingJsFetch] = [
    {
      id: 1,
      meth: "GET",
      url: "http://ciallo.internal/api/a",
      headers_json: "[]",
      body_bytes: b"",
    },
    { id: 2, meth: "GET", url: "/api/b", headers_json: "[]", body_bytes: b"", },
    {
      id: 3,
      meth: "GET",
      url: "https://blocked.example/x",
      headers_json: "[]",
      body_bytes: b"",
    },
  ]
  let (outcomes, used_count, used_bytes) = @wintertc.execute_fetches_concurrently(
    items,
    ssr_ctx,
    allow_external_fetch=false,
    None,
    10,
    1024L * 1024L,
    engine_label="V8",
  )
  assert_eq(used_count, 3)
  assert_eq(used_bytes, 9L) // "alpha" (5) + "beta" (4)
  assert_eq(outcomes.length(), 3)
  match outcomes[0] {
    @wintertc.SubFetchOutcome::Resolved(id=1, status=200, body~, ..) =>
      assert_eq(body, b"alpha")
    _ => abort("expected resolved alpha")
  }
  match outcomes[1] {
    @wintertc.SubFetchOutcome::Resolved(id=2, status=200, body~, ..) =>
      assert_eq(body, b"beta")
    _ => abort("expected resolved beta")
  }
  match outcomes[2] {
    @wintertc.SubFetchOutcome::Rejected(id=3, message~) =>
      assert_true(message.contains("V8 SSR"))
    _ => abort("expected rejected external fetch")
  }
}
