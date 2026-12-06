///|
test "Method parse and status_reason" {
  assert_eq(@http.Method::parse("get"), @http.Method::Get)
  assert_eq(@http.Method::parse("POST"), @http.Method::Post)
  assert_eq(@http.Method::parse("purge"), @http.Method::Custom("PURGE"))
  assert_eq(@http.Method::Delete.as_str(), "DELETE")
  assert_eq(@http.status_reason(200), "OK")
  assert_eq(@http.status_reason(204), "No Content")
  assert_eq(@http.status_reason(308), "Permanent Redirect")
  assert_eq(@http.status_reason(422), "Unprocessable Content")
  assert_eq(@http.status_reason(999), "")
}

///|
test "Headers case-insensitive operations, order preservation, and get_set_cookie" {
  let h = @http.Headers::Headers()
  h.set("Content-Type", "application/json")
  assert_eq(h.get("content-type"), Some("application/json"))
  assert_true(h.has("CONTENT-TYPE"))
  h.append("X-Multi", "first")
  h.append("x-multi", "second")
  assert_eq(h.get_all("X-MULTI"), ["first", "second"])
  assert_eq(h.get("x-multi"), Some("first, second"))
  h.set("x-multi", "only")
  assert_eq(h.get_all("x-multi"), ["only"])
  h.append("Set-Cookie", "a=1; Path=/")
  h.append("set-cookie", "b=2; HttpOnly")
  assert_eq(h.get_set_cookie(), ["a=1; Path=/", "b=2; HttpOnly"])
  h.remove("CONTENT-TYPE")
  assert_false(h.has("content-type"))
}

///|
test "Structured Cookie formatting, parsing, Response.cookies, and CRLF rejection" {
  let opts = @http.CookieOptions::CookieOptions(
    path="/",
    domain="example.com",
    max_age=3600L,
    http_only=true,
    secure=true,
    same_site=@http.SameSite::Lax,
    partitioned=true,
  )
  let c = @http.Cookie::Cookie("sid", "abc123", options=opts)
  let header = c.to_set_cookie_header()
  assert_eq(
    header, "sid=abc123; Path=/; Domain=example.com; Max-Age=3600; HttpOnly; Secure; SameSite=Lax; Partitioned",
  )
  let parsed = @http.Cookie::parse_set_cookie(header)
  assert_eq(parsed, Some(c))
  // Reject CRLF and semicolon injection
  let evil = @http.Cookie::Cookie("sid", "x\r\nSet-Cookie: admin=1")
  assert_eq(evil.to_set_cookie_header(), "")
  let evil_semi = @http.Cookie::Cookie("sid", "x; HttpOnly")
  assert_eq(evil_semi.to_set_cookie_header(), "")
  assert_eq(@http.Cookie::parse_set_cookie("sid=x\r\nEvil: 1"), None)
  // Request Cookie header parsing
  let req_cookies = @http.parse_cookies("a=1; theme=dark; empty=")
  assert_eq(req_cookies.get("a"), Some("1"))
  assert_eq(req_cookies.get("theme"), Some("dark"))
  assert_eq(req_cookies.get("empty"), Some(""))
  // Multi-cookie Response storage
  let resp = @http.Response::text("hi")
    .set_cookie(c)
    .with_cookie("pref", "compact")
  assert_eq(resp.cookies.length(), 2)
  assert_eq(resp.cookies[0].name, "sid")
  assert_eq(resp.cookies[1].name, "pref")
}

///|
test "Response constructors and SseEvent::encode" {
  let j = @http.Response::json({ "ok": true })
  assert_eq(j.status, 200)
  assert_eq(
    j.headers.get("content-type"),
    Some("application/json; charset=utf-8"),
  )
  let r = @http.Response::redirect("/login", status=308)
  assert_eq(r.status, 308)
  assert_eq(r.headers.get("location"), Some("/login"))
  let ev = @http.SseEvent::SseEvent(
    id="1",
    event="token",
    data="line1\nline2",
    retry_ms=3000,
  )
  let encoded = ev.encode()
  assert_eq(
    encoded, b"id: 1\nevent: token\nretry: 3000\ndata: line1\ndata: line2\n\n",
  )
}

///|
test "SseDecoder handles chunk splitting and split multi-byte UTF-8" {
  let dec = @http.SseDecoder::SseDecoder()
  // "你好" in UTF-8 is E4 BD A0 E5 A5 BD; split right across bytes!
  let c1 : Bytes = b": ping\n\nevent: msg\nid: 42\ndata: \xe4\xbd"
  let c2 : Bytes = b"\xa0\xe5\xa5\xbd\ndata: second\r\n\r\ndata: tail"
  let evs1 = dec.feed(c1)
  assert_eq(evs1.length(), 0)
  let evs2 = dec.feed(c2)
  assert_eq(evs2.length(), 1)
  assert_eq(evs2[0].id, Some("42"))
  assert_eq(evs2[0].event, Some("msg"))
  assert_eq(evs2[0].data, "你好\nsecond")
  let evs3 = dec.finish()
  // WHATWG HTML §9.2.6: incomplete trailing event without blank line is discarded on EOF
  assert_eq(evs3.length(), 0)
}

///|
test "NdjsonDecoder handles chunk splitting and rejects malformed JSON" {
  let dec = @http.NdjsonDecoder::NdjsonDecoder()
  let a = dec.feed(b"{\"n\":1}\n{\"n\":")
  assert_eq(a.length(), 1)
  assert_eq(a[0], { "n": 1 })
  let b = dec.feed(b"2}\r\n\n{\"n\":3}")
  assert_eq(b.length(), 1)
  assert_eq(b[0], { "n": 2 })
  let c = dec.finish()
  assert_eq(c.length(), 1)
  assert_eq(c[0], { "n": 3 })
  let bad = @http.NdjsonDecoder::NdjsonDecoder()
  try bad.feed(b"{bad\n") catch {
    @http.StreamError::StreamReadError(_) => ()
    other => fail("expected StreamReadError, got \{Repr(other)}")
  } noraise {
    _ => fail("expected StreamReadError")
  }
}

///|
test "Headers and Response::redirect guard against CRLF/NUL header injection" {
  let h = @http.Headers::Headers()
  try h.try_set("X-Bad\r\nInjected", "val") catch {
    @http.HeaderError::InvalidHeaderName(_) => ()
    other => fail("expected InvalidHeaderName, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidHeaderName")
  }
  try h.try_set("Location", "https://ok.dev\r\nSet-Cookie: evil=1") catch {
    @http.HeaderError::InvalidHeaderValue(_) => ()
    other => fail("expected InvalidHeaderValue, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidHeaderValue")
  }
  // Non-raising set & Response::redirect strip CR/LF/NUL safely
  let redir = @http.Response::redirect("https://ok.dev\r\nSet-Cookie: evil=1")
  assert_eq(
    redir.headers.get("location"),
    Some("https://ok.devSet-Cookie: evil=1"),
  )
}

///|
test "SseDecoder and NdjsonDecoder enforce bounded buffers, WHATWG lastEventId, and strip UTF-8 BOM" {
  // UTF-8 BOM split across chunks + persistent lastEventId + reset on empty id:
  let dec = @http.SseDecoder::SseDecoder()
  let ev1 = dec.feed(b"\xef\xbb")
  assert_eq(ev1.length(), 0)
  let ev2 = dec.feed(
    b"\xbfid: evt-1\ndata: first\n\ndata: second\n\nid:\ndata: third\n\n",
  )
  assert_eq(ev2.length(), 3)
  assert_eq(ev2[0].id, Some("evt-1"))
  assert_eq(ev2[0].data, "first")
  assert_eq(ev2[1].id, Some("evt-1"))
  assert_eq(ev2[1].data, "second")
  assert_eq(ev2[2].id, Some(""))
  assert_eq(ev2[2].data, "third")
  assert_eq(dec.last_event_id(), Some(""))

  // Bounded buffer protection
  let tiny_sse = @http.SseDecoder::SseDecoder(max_buffer_bytes=8)
  try ignore(tiny_sse.feed(b"data: 1234567890")) catch {
    @http.StreamError::PayloadTooLarge(limit) => assert_eq(limit, 8L)
    other => fail("expected PayloadTooLarge, got \{Repr(other)}")
  } noraise {
    _ => fail("expected PayloadTooLarge for unbounded SSE line")
  }

  // Multi-line data: without \n\n must ALSO enforce max_buffer_bytes (prevent OOM)
  let multi_sse = @http.SseDecoder::SseDecoder(max_buffer_bytes=20)
  try ignore(multi_sse.feed(b"data: 123456\ndata: 123456\n")) catch {
    @http.StreamError::PayloadTooLarge(limit) => assert_eq(limit, 20L)
    other =>
      fail("expected PayloadTooLarge for multi-line SSE, got \{Repr(other)}")
  } noraise {
    _ => fail("expected PayloadTooLarge for multi-line SSE without blank line")
  }

  let nd = @http.NdjsonDecoder::NdjsonDecoder(max_line_bytes=16)
  let items = nd.feed(b"\xef\xbb\xbf{\"ok\":true}\n")
  assert_eq(items, [{ "ok": true }])
  try ignore(nd.feed(b"{\"too_long_key\":1234567890}")) catch {
    @http.StreamError::PayloadTooLarge(limit) => assert_eq(limit, 16L)
    other => fail("expected PayloadTooLarge, got \{Repr(other)}")
  } noraise {
    _ => fail("expected PayloadTooLarge for unbounded NDJSON line")
  }
  // Consecutive CR bytes must also be bounded by max_line_bytes (CORE-03)
  let nd_cr = @http.NdjsonDecoder::NdjsonDecoder(max_line_bytes=4)
  try ignore(nd_cr.feed(b"\r\r\r\r\r")) catch {
    @http.StreamError::PayloadTooLarge(limit) => assert_eq(limit, 4L)
    other => fail("expected PayloadTooLarge for CR flood, got \{Repr(other)}")
  } noraise {
    _ => fail("expected PayloadTooLarge for consecutive CR flood")
  }
  // Exact max_line_bytes followed by CRLF remains allowed
  let nd_crlf = @http.NdjsonDecoder::NdjsonDecoder(max_line_bytes=4)
  assert_eq(nd_crlf.feed(b"true\r\n"), [true])
}

///|
test "Cookie enforces RFC 6265bis __Host- / __Secure- prefixes (case-insensitive) and RFC 9110 token names" {
  // 1. Valid __Host- cookie (Secure=true, Path="/", no Domain)
  let valid_host = @http.Cookie::Cookie(
    "__Host-sid",
    "tok123",
    options=@http.CookieOptions::CookieOptions(
      path="/",
      secure=true,
      http_only=true,
      same_site=@http.SameSite::Lax,
    ),
  )
  assert_eq(
    valid_host.to_set_cookie_header(),
    "__Host-sid=tok123; Path=/; HttpOnly; Secure; SameSite=Lax",
  )
  assert_eq(
    @http.Cookie::parse_set_cookie(valid_host.to_set_cookie_header()),
    Some(valid_host),
  )

  // 2. __Host- violations (case-insensitive prefix matching)
  let host_no_secure = @http.Cookie::Cookie(
    "__HOST-sid",
    "tok",
    options=@http.CookieOptions::CookieOptions(path="/", secure=false),
  )
  assert_eq(host_no_secure.to_set_cookie_header(), "")
  assert_eq(@http.Cookie::parse_set_cookie("__HOST-sid=tok; Path=/"), None)

  let host_bad_path = @http.Cookie::Cookie(
    "__host-sid",
    "tok",
    options=@http.CookieOptions::CookieOptions(path="/api", secure=true),
  )
  assert_eq(host_bad_path.to_set_cookie_header(), "")
  assert_eq(
    @http.Cookie::parse_set_cookie("__host-sid=tok; Path=/api; Secure"),
    None,
  )

  let host_missing_path = @http.Cookie::Cookie(
    "__Host-sid",
    "tok",
    options=@http.CookieOptions::CookieOptions(secure=true),
  )
  assert_eq(host_missing_path.to_set_cookie_header(), "")

  let host_with_domain = @http.Cookie::Cookie(
    "__Host-sid",
    "tok",
    options=@http.CookieOptions::CookieOptions(
      path="/",
      domain="example.com",
      secure=true,
    ),
  )
  assert_eq(host_with_domain.to_set_cookie_header(), "")
  assert_eq(
    @http.Cookie::parse_set_cookie(
      "__Host-sid=tok; Path=/; Domain=example.com; Secure",
    ),
    None,
  )
  // RFC 6265bis §5.2.3: trailing empty Domain= MUST NOT erase earlier Domain=example.com
  assert_eq(
    @http.Cookie::parse_set_cookie(
      "__Host-sid=tok; Path=/; Domain=example.com; Domain=; Secure",
    ),
    None,
  )

  // 3. __Secure- prefix (case-insensitive) requires Secure=true
  let valid_secure = @http.Cookie::Cookie(
    "__SeCuRe-tok",
    "abc",
    options=@http.CookieOptions::CookieOptions(
      path="/app",
      domain="example.com",
      secure=true,
    ),
  )
  assert_eq(
    valid_secure.to_set_cookie_header(),
    "__SeCuRe-tok=abc; Path=/app; Domain=example.com; Secure",
  )
  let invalid_secure = @http.Cookie::Cookie(
    "__SECURE-tok",
    "abc",
    options=@http.CookieOptions::CookieOptions(secure=false),
  )
  assert_eq(invalid_secure.to_set_cookie_header(), "")
  assert_eq(@http.Cookie::parse_set_cookie("__secure-tok=abc"), None)

  // 4. RFC 9110 token delimiter rejection on cookie name
  let bad_names = [
    "a(b", "a)b", "a<b", "a>b", "a@b", "a,b", "a;b", "a:b", "a\\b", "a\"b", "a/b",
    "a[b", "a]b", "a?b", "a=b", "a{b", "a}b", "a b", "café",
  ]
  for bad in bad_names {
    assert_eq(@http.Cookie::Cookie(bad, "1").to_set_cookie_header(), "")
    if !bad.contains("=") && !bad.contains(";") {
      assert_eq(@http.Cookie::parse_set_cookie("\{bad}=1"), None)
    }
  }
}

///|
test "ByteStream::with_cleanup and Body::stream_with_cleanup cancel idempotency" {
  let events : Array[String] = []
  let base = @http.ByteStream::ByteStream(next_chunk=() => None, cancel=reason => {
    events.push("inner_cancel:\{reason}")
  })
  let wrapped = base.with_cleanup(() => events.push("cleanup"))
  (wrapped.cancel)("client_disconnect")
  (wrapped.cancel)("duplicate_cancel")
  debug_inspect(
    events,
    content="[\"inner_cancel:client_disconnect\", \"cleanup\"]",
  )

  let body_events : Array[String] = []
  let body = @http.Body::stream_with_cleanup(
    @http.ByteStream::ByteStream(next_chunk=() => None, cancel=reason => {
      body_events.push("inner:\{reason}")
    }),
    () => body_events.push("body_cleanup"),
  )
  assert_false(body.is_empty())
  match body {
    @http.Body::Stream(s) => {
      (s.cancel)("body_stripped")
      (s.cancel)("again")
    }
    _ => fail("expected Body::Stream")
  }
  debug_inspect(
    body_events,
    content="[\"inner:body_stripped\", \"body_cleanup\"]",
  )

  // Re-entrant cancel from both inner cancel and on_cleanup must execute each once
  let reentrant_events : Array[String] = []
  let cancel_ref : Ref[((String) -> Unit)?] = { val: None, }
  let reentrant = @http.ByteStream::ByteStream(next_chunk=() => None, cancel=reason => {
    reentrant_events.push("inner:\{reason}")
    match cancel_ref.val {
      Some(f) => f("from_inner")
      None => ()
    }
  }).with_cleanup(() => {
    reentrant_events.push("cleanup")
    match cancel_ref.val {
      Some(f) => f("from_cleanup")
      None => ()
    }
  })
  cancel_ref.val = Some(reentrant.cancel)
  (reentrant.cancel)("outer")
  debug_inspect(reentrant_events, content="[\"inner:outer\", \"cleanup\"]")
}
