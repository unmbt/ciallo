///|
test "Url::parse handles absolute and relative URLs and rejects invalid inputs" {
  let u = @url.Url::parse("HTTPS://Example.COM:8080/users/me?tag=a&tag=b#frag")
  assert_eq(u.scheme, "https")
  assert_eq(u.host, "Example.COM:8080")
  assert_eq(u.path, "/users/me")
  assert_eq(u.raw_query, "tag=a&tag=b")
  let rel = @url.Url::parse("/items?q=hello+world&tag=a&tag=b")
  assert_eq(rel.scheme, "")
  assert_eq(rel.host, "")
  assert_eq(rel.path, "/items")
  assert_eq(rel.query_first("q"), Some("hello world"))
  let params = rel.query_params()
  assert_eq(params.get("tag"), Some(["a", "b"]))
  let root = @url.Url::parse("https://ciallo.dev")
  assert_eq(root.path, "/")
  try @url.Url::parse("") catch {
    @url.UrlError::InvalidUrl(_) => ()
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidUrl for empty URL")
  }
  try @url.Url::parse("relative/no-slash") catch {
    @url.UrlError::InvalidUrl(_) => ()
    other => fail("unexpected error: \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidUrl for relative path without leading slash")
  }
}

///|
test "percent_decode preserves '+' while decode_query_component converts '+' to space" {
  assert_eq(@url.percent_decode("a+b%20c%2Fd"), "a+b c/d")
  assert_eq(@url.percent_decode("%E4%BD%A0%E5%A5%BD"), "你好")
  assert_eq(@url.decode_query_component("hello+world%2B1"), "hello world+1")
  assert_eq(@url.percent_encode("a/b c+d"), "a%2Fb%20c%2Bd")
  assert_eq(@url.encode_query_component("hello world+1"), "hello+world%2B1")
}

///|
test "percent_decode and decode_query_component reject null byte and malformed UTF-8" {
  try @url.percent_decode("abc%00def") catch {
    @url.UrlError::NullByteForbidden => ()
    other => fail("expected NullByteForbidden, got \{Repr(other)}")
  } noraise {
    _ => fail("expected NullByteForbidden")
  }
  try @url.percent_decode("abc%ZZ") catch {
    @url.UrlError::InvalidPercentEncoding(_) => ()
    other => fail("expected InvalidPercentEncoding, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidPercentEncoding")
  }
  try @url.decode_query_component("%FF%FE") catch {
    @url.UrlError::InvalidPercentEncoding(_) => ()
    other => fail("expected InvalidPercentEncoding, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidPercentEncoding")
  }
}

///|
test "Url splits hostname and port including IPv6 brackets and default port normalization" {
  let u1 = @url.Url::parse("http://localhost:8080/api")
  assert_eq(u1.hostname(), "localhost")
  assert_eq(u1.port(), "8080")

  let u2 = @url.Url::parse("http://example.com:80/default")
  assert_eq(u2.hostname(), "example.com")
  assert_eq(u2.port(), "")
  assert_eq(u2.host, "example.com")

  let u3 = @url.Url::parse("https://[::1]:8443/v1")
  assert_eq(u3.hostname(), "[::1]")
  assert_eq(u3.port(), "8443")

  let u4 = @url.Url::parse("https://[2001:db8::1]:443/v1")
  assert_eq(u4.hostname(), "[2001:db8::1]")
  assert_eq(u4.port(), "")

  try @url.Url::parse("http://::1:8080/bad") catch {
    @url.UrlError::InvalidUrl(_) => ()
    other => fail("expected InvalidUrl, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidUrl for unbracketed IPv6")
  }

  try @url.Url::parse("http://localhost:99999/bad") catch {
    @url.UrlError::InvalidUrl(_) => ()
    other => fail("expected InvalidUrl, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidUrl for port > 65535")
  }
}

///|
test "percent_decode ASCII fast path and Url::query_first cursor scan handle edge cases" {
  // Pure ASCII fast path (path & query)
  assert_eq(
    @url.percent_decode("plain-segment_123.json"),
    "plain-segment_123.json",
  )
  assert_eq(@url.decode_query_component("simple_value-42"), "simple_value-42")
  // Literal NUL in ASCII fast path must still raise NullByteForbidden
  let nul_rejected = try {
    ignore(@url.percent_decode("abc\u0000def"))
    false
  } catch {
    @url.UrlError::NullByteForbidden => true
    _ => false
  }
  assert_true(nul_rejected)

  // query_first direct cursor scan: first value wins, encoded key match, empty value, bare key, missing key
  let u = @url.Url::parse(
    "/search?&&flag&page=2&page=9&user%20name=alice+smith&empty=&last=ok",
  )
  assert_eq(u.query_first("flag"), Some(""))
  assert_eq(u.query_first("page"), Some("2"))
  assert_eq(u.query_first("user name"), Some("alice smith"))
  assert_eq(u.query_first("empty"), Some(""))
  assert_eq(u.query_first("last"), Some("ok"))
  assert_eq(u.query_first("missing"), None)

  // Strict full-query validation parity with query_params(): malformed values or trailing params still raise
  let bad_urls = [
    "/s?other=%ZZ&target=ok", "/s?target=ok&other=%00", "/s?target=ok&%ZZ=1",
  ]
  for raw_u in bad_urls {
    let parsed_u = @url.Url::parse(raw_u)
    let rejected = try {
      ignore(parsed_u.query_first("target"))
      false
    } catch {
      @url.UrlError::InvalidPercentEncoding(_)
      | @url.UrlError::NullByteForbidden => true
      _ => false
    }
    assert_true(rejected)
  }
}
