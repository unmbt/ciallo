///|
test "build_rabbita_render_url anchors origin by default and sanitizes query delimiters" {
  let h = @http.Headers::Headers()
  h.set("host", "169.254.169.254")
  h.set("x-forwarded-proto", "http")
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/login?next=https://example.com/home&q=why?",
    headers=h,
  )
  let anchored = build_rabbita_render_url(
    req,
    "https://trusted.example.com:8443",
    false,
    [],
    false,
  )
  assert_eq(
    anchored, "https://trusted.example.com:8443/login?next=https%3A//example.com/home&q=why%3F",
  )

  // Non-HTTP absolute request URL still anchors to default_origin
  let ftp_req = @http.Request::Request(
    meth=@http.Method::Get,
    url="ftp://evil.example/a?x=1",
  )
  let safe_ftp = build_rabbita_render_url(
    ftp_req,
    "https://trusted.example.com",
    true,
    ["evil.example"],
    false,
  )
  assert_eq(safe_ftp, "https://evil.example/a?x=1")

  // Opt-in trust_host + allowlist + trust_proxy
  let h_ok = @http.Headers::Headers()
  h_ok.set("host", "app.example.com:8080")
  h_ok.set("x-forwarded-proto", "https, http")
  let req_ok = @http.Request::Request(
    meth=@http.Method::Get,
    url="/guide",
    headers=h_ok,
  )
  assert_eq(
    build_rabbita_render_url(
      req_ok,
      "http://127.0.0.1:3000",
      true,
      ["app.example.com:8080"],
      true,
    ),
    "https://app.example.com:8080/guide",
  )

  // Disallowed host and IPv6 host fall back to default_origin
  let h_bad = @http.Headers::Headers()
  h_bad.set("host", "attacker.invalid")
  let req_bad = @http.Request::Request(
    meth=@http.Method::Get,
    url="/guide",
    headers=h_bad,
  )
  assert_eq(
    build_rabbita_render_url(
      req_bad,
      "http://127.0.0.1:3000",
      true,
      ["app.example.com:8080"],
      false,
    ),
    "http://127.0.0.1:3000/guide",
  )

  let h_v6 = @http.Headers::Headers()
  h_v6.set("host", "[::1]:8080")
  let req_v6 = @http.Request::Request(
    meth=@http.Method::Get,
    url="/guide",
    headers=h_v6,
  )
  assert_eq(
    build_rabbita_render_url(req_v6, "http://127.0.0.1:3000", true, [], false),
    "http://127.0.0.1:3000/guide",
  )
}

///|
test "sanitize_rabbita_transcript_html neutralizes HTML5 double-escaped script breakout" {
  let malicious = "<html><body><script/><script src=\"/x.js\"/><div title='id=\"__rabbita_transcript\"'>decoy</div><script =stray data-x=\">\" id=\"__rabbita_transcript\" type=\"application/json\">{\"msg\":\"<!-- <script>alert(1)</script>\"}</script ><div id=\"app\">ok</div><script>window.__ok = 1;</script></body></html>"
  let safe = sanitize_rabbita_transcript_html(malicious)
  assert_false(safe.contains("<!-- <script>"))
  assert_false(safe.contains("alert(1)</script>"))
  assert_true(
    safe.contains(
      "\\u003c!-- \\u003cscript\\u003ealert(1)\\u003c/script\\u003e",
    ),
  )
  assert_true(safe.contains("<script/><script src=\"/x.js\"/>"))
  assert_true(safe.contains("<div id=\"app\">ok</div>"))
  assert_true(safe.contains("<script>window.__ok = 1;</script>"))
}
