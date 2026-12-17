///|
test "parse_byte_range: RFC 9110 closed, open-ended, suffix, clamping, unsatisfiable, and invalid cases" {
  // Closed range
  assert_eq(
    @http.parse_byte_range("bytes=0-499", 1000L),
    @http.RangeResult::Single(@http.ByteRange::ByteRange(start=0L, end=499L)),
  )
  let r0 = @http.ByteRange::ByteRange(start=0L, end=499L)
  assert_eq(r0.length(), 500L)
  assert_eq(r0.to_range_header(), "bytes=0-499")
  assert_eq(r0.to_content_range_header(1000L), "bytes 0-499/1000")

  // Case-insensitive unit & whitespace
  assert_eq(
    @http.parse_byte_range("  BYTES=10-20  ", 100L),
    @http.RangeResult::Single(@http.ByteRange::ByteRange(start=10L, end=20L)),
  )

  // End clamped to total_size - 1
  assert_eq(
    @http.parse_byte_range("bytes=900-5000", 1000L),
    @http.RangeResult::Single(@http.ByteRange::ByteRange(start=900L, end=999L)),
  )

  // Open-ended range
  assert_eq(
    @http.parse_byte_range("bytes=500-", 1000L),
    @http.RangeResult::Single(@http.ByteRange::ByteRange(start=500L, end=999L)),
  )

  // Suffix range
  assert_eq(
    @http.parse_byte_range("bytes=-500", 1000L),
    @http.RangeResult::Single(@http.ByteRange::ByteRange(start=500L, end=999L)),
  )
  // Suffix larger than total_size clamps to full range
  assert_eq(
    @http.parse_byte_range("bytes=-5000", 1000L),
    @http.RangeResult::Single(@http.ByteRange::ByteRange(start=0L, end=999L)),
  )

  // Unsatisfiable ranges
  assert_eq(
    @http.parse_byte_range("bytes=1000-", 1000L),
    @http.RangeResult::Unsatisfiable,
  )
  assert_eq(
    @http.parse_byte_range("bytes=1000-1500", 1000L),
    @http.RangeResult::Unsatisfiable,
  )
  assert_eq(
    @http.parse_byte_range("bytes=-0", 1000L),
    @http.RangeResult::Unsatisfiable,
  )
  assert_eq(
    @http.parse_byte_range("bytes=0-0", 0L),
    @http.RangeResult::Unsatisfiable,
  )
  assert_eq(
    @http.parse_byte_range("bytes=-10", 0L),
    @http.RangeResult::Unsatisfiable,
  )

  // Invalid / unsupported / multi-range safely return None
  assert_eq(@http.parse_byte_range("", 1000L), @http.RangeResult::None)
  assert_eq(@http.parse_byte_range("items=0-5", 1000L), @http.RangeResult::None)
  assert_eq(@http.parse_byte_range("bytes=-", 1000L), @http.RangeResult::None)
  assert_eq(
    @http.parse_byte_range("bytes=500-400", 1000L),
    @http.RangeResult::None,
  )
  assert_eq(
    @http.parse_byte_range("bytes=0-1, 4-5", 1000L),
    @http.RangeResult::None,
  )
  assert_eq(
    @http.parse_byte_range("bytes=abc-10", 1000L),
    @http.RangeResult::None,
  )
  assert_eq(
    @http.parse_byte_range("bytes=0-1-2", 1000L),
    @http.RangeResult::None,
  )
}

///|
test "filter_hop_by_hop_headers: strips RFC 9110 hop-by-hop, Connection-nominated, and extra_strip headers" {
  let raw = @http.Headers::Headers(entries=[
    ("Connection", "keep-alive, X-Hop-Custom, X-Temp-Token"),
    ("Keep-Alive", "timeout=5"),
    ("Proxy-Authenticate", "Basic"),
    ("Proxy-Authorization", "Basic abc"),
    ("TE", "trailers"),
    ("Trailer", "X-Checksum"),
    ("Transfer-Encoding", "chunked"),
    ("Upgrade", "websocket"),
    ("X-Hop-Custom", "secret-hop"),
    ("X-Temp-Token", "hop-2"),
    ("X-Extra-Strip", "gone"),
    ("Content-Type", "application/json"),
    ("X-Trace-Id", "trace-123"),
    ("Set-Cookie", "a=1; Path=/"),
    ("Set-Cookie", "b=2; Path=/"),
  ])
  let clean = @http.filter_hop_by_hop_headers(raw, extra_strip=["X-Extra-Strip"])
  assert_false(clean.has("connection"))
  assert_false(clean.has("keep-alive"))
  assert_false(clean.has("proxy-authenticate"))
  assert_false(clean.has("proxy-authorization"))
  assert_false(clean.has("te"))
  assert_false(clean.has("trailer"))
  assert_false(clean.has("transfer-encoding"))
  assert_false(clean.has("upgrade"))
  assert_false(clean.has("x-hop-custom"))
  assert_false(clean.has("x-temp-token"))
  assert_false(clean.has("x-extra-strip"))

  assert_eq(clean.get("content-type"), Some("application/json"))
  assert_eq(clean.get("x-trace-id"), Some("trace-123"))
  assert_eq(clean.get_set_cookie(), ["a=1; Path=/", "b=2; Path=/"])
}
