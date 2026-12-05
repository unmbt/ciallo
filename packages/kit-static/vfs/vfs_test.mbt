///|
fn body_as_bytes(body : @http.Body) -> Bytes {
  match body {
    @http.Body::Bytes(b) => b
    _ => b""
  }
}

///|
test "safe_normalize_path rejects traversal, backslash, NUL, and bad encoding" {
  assert_eq(@vfs.safe_normalize_path("/"), Some("/"))
  assert_eq(@vfs.safe_normalize_path(""), Some("/"))
  assert_eq(
    @vfs.safe_normalize_path("/assets//js/./app.js"),
    Some("/assets/js/app.js"),
  )
  assert_eq(@vfs.safe_normalize_path("/%61%62%63.txt"), Some("/abc.txt"))
  assert_eq(@vfs.safe_normalize_path("/../etc/passwd"), None)
  assert_eq(@vfs.safe_normalize_path("/assets/../../secret"), None)
  assert_eq(@vfs.safe_normalize_path("/%2e%2e/secret"), None)
  assert_eq(@vfs.safe_normalize_path("/foo\\bar"), None)
  assert_eq(@vfs.safe_normalize_path("/foo%5cbar"), None)
  assert_eq(@vfs.safe_normalize_path("/foo%00bar"), None)
  assert_eq(@vfs.safe_normalize_path("/bad%ZZ"), None)
}

///|
test "mime_for_path resolves common web asset extensions" {
  assert_eq(@vfs.mime_for_path("/index.html"), "text/html; charset=utf-8")
  assert_eq(
    @vfs.mime_for_path("/_nuxt/entry.mjs"),
    "text/javascript; charset=utf-8",
  )
  assert_eq(@vfs.mime_for_path("/app.CSS"), "text/css; charset=utf-8")
  assert_eq(@vfs.mime_for_path("/mod.wasm"), "application/wasm")
  assert_eq(@vfs.mime_for_path("/logo.svg"), "image/svg+xml")
  assert_eq(@vfs.mime_for_path("/font.woff2"), "font/woff2")
  assert_eq(@vfs.mime_for_path("/unknown.bin"), "application/octet-stream")
}

///|
test "HTTP date format/parse round-trip and RFC 9110 conditional requests" {
  // 1994-11-06T08:49:37Z = 784111777
  assert_eq(@vfs.format_http_date(784111777L), "Sun, 06 Nov 1994 08:49:37 GMT")
  assert_eq(
    @vfs.parse_http_date("Sun, 06 Nov 1994 08:49:37 GMT"),
    Some(784111777L),
  )
  assert_true(@vfs.if_none_match_matches("\"abc\", \"def\"", "\"def\""))
  assert_true(@vfs.if_none_match_matches("W/\"def\"", "\"def\""))
  assert_true(@vfs.if_none_match_matches("*", "\"def\""))
  assert_false(@vfs.if_none_match_matches("\"other\"", "\"def\""))

  // If-Range requires strong ETag match or exact HTTP-date
  assert_true(@vfs.if_range_matches("\"strong\"", "\"strong\"", None))
  assert_false(@vfs.if_range_matches("W/\"strong\"", "\"strong\"", None))
  assert_true(
    @vfs.if_range_matches(
      "Sun, 06 Nov 1994 08:49:37 GMT",
      "\"strong\"",
      Some(784111777L),
    ),
  )
  assert_false(
    @vfs.if_range_matches(
      "Sun, 06 Nov 1994 08:49:38 GMT",
      "\"strong\"",
      Some(784111777L),
    ),
  )
}

///|
test "serve_embedded_asset handles ETag 304, Range/If-Range 206/416, precompressed br/gzip, and immutable cache" {
  let asset = @vfs.EmbeddedAsset::EmbeddedAsset(
    path="/_nuxt/app.js",
    bytes=b"0123456789abcdef",
    last_modified_secs=784111777L,
    br_bytes=b"BR_COMPRESSED",
    gzip_bytes=b"GZ_COMPRESSED",
  )

  // 1. Default GET without Accept-Encoding -> 200 + immutable Cache-Control + Vary
  let req0 = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
  )
  let resp0 = @vfs.serve_embedded_asset(req0, asset)
  assert_eq(resp0.status, 200)
  assert_eq(
    resp0.headers.get("cache-control"),
    Some("public, max-age=31536000, immutable"),
  )
  assert_eq(resp0.headers.get("vary"), Some("Accept-Encoding"))
  assert_eq(resp0.headers.get("content-encoding"), None)
  let etag = resp0.headers.get("etag").unwrap()

  // 2. If-None-Match -> 304 Not Modified
  let req304 = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
    headers=@http.Headers::Headers(entries=[("if-none-match", etag)]),
  )
  let resp304 = @vfs.serve_embedded_asset(req304, asset)
  assert_eq(resp304.status, 304)
  assert_true(resp304.body.is_empty())

  // 3. If-Modified-Since -> 304 Not Modified
  let req_ims = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
    headers=@http.Headers::Headers(entries=[
      ("if-modified-since", "Sun, 06 Nov 1994 08:49:37 GMT"),
    ]),
  )
  assert_eq(@vfs.serve_embedded_asset(req_ims, asset).status, 304)

  // 4. Precompressed Accept-Encoding negotiation (br > gzip, q-weight respected)
  let req_br = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
    headers=@http.Headers::Headers(entries=[
      ("accept-encoding", "gzip;q=0.8, br;q=1.0"),
    ]),
  )
  let resp_br = @vfs.serve_embedded_asset(req_br, asset)
  assert_eq(resp_br.status, 200)
  assert_eq(resp_br.headers.get("content-encoding"), Some("br"))
  assert_eq(body_as_bytes(resp_br.body), b"BR_COMPRESSED")

  let req_gz = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
    headers=@http.Headers::Headers(entries=[
      ("accept-encoding", "br;q=0, gzip;q=0.9"),
    ]),
  )
  let resp_gz = @vfs.serve_embedded_asset(req_gz, asset)
  assert_eq(resp_gz.headers.get("content-encoding"), Some("gzip"))
  assert_eq(body_as_bytes(resp_gz.body), b"GZ_COMPRESSED")

  // 5. Range: bytes=2-5 -> 206 Partial Content
  let req_206 = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
    headers=@http.Headers::Headers(entries=[
      ("range", "bytes=2-5"),
      ("if-range", etag),
    ]),
  )
  let resp_206 = @vfs.serve_embedded_asset(req_206, asset)
  assert_eq(resp_206.status, 206)
  assert_eq(resp_206.headers.get("content-range"), Some("bytes 2-5/16"))
  assert_eq(body_as_bytes(resp_206.body), b"2345")

  // 6. Range with mismatched If-Range -> 200 Full Content
  let req_ir_miss = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
    headers=@http.Headers::Headers(entries=[
      ("range", "bytes=2-5"),
      ("if-range", "\"stale-etag\""),
    ]),
  )
  let resp_ir_miss = @vfs.serve_embedded_asset(req_ir_miss, asset)
  assert_eq(resp_ir_miss.status, 200)
  assert_eq(body_as_bytes(resp_ir_miss.body), b"0123456789abcdef")

  // 7. Out-of-bounds Range -> 416 Range Not Satisfiable
  let req_416 = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/_nuxt/app.js",
    headers=@http.Headers::Headers(entries=[("range", "bytes=100-200")]),
  )
  let resp_416 = @vfs.serve_embedded_asset(req_416, asset)
  assert_eq(resp_416.status, 416)
  assert_eq(resp_416.headers.get("content-range"), Some("bytes */16"))

  // 8. HEAD returns headers with empty body
  let req_head = @http.Request::Request(
    meth=@http.Method::Head,
    url="http://localhost/_nuxt/app.js",
  )
  let resp_head = @vfs.serve_embedded_asset(req_head, asset)
  assert_eq(resp_head.status, 200)
  assert_eq(resp_head.headers.get("content-length"), Some("16"))
  assert_true(resp_head.body.is_empty())
}

///|
test "review regressions: strict_fs path guards, no double decode, identity q-weight, ETag variant 304, ranges and legacy HTTP dates" {
  // 1. Literal percent signs in normalized paths must NOT be double-decoded
  assert_eq(
    @vfs.validate_normalized_path("/assets/100%25.txt"),
    Some("/assets/100%25.txt"),
  )
  assert_eq(
    @vfs.validate_normalized_path("/assets/a%2eb.txt"),
    Some("/assets/a%2eb.txt"),
  )
  // 2. strict_fs rejects NTFS ADS colons, DOS device names, and trailing dot/space
  assert_eq(
    @vfs.validate_normalized_path("/index.html::$DATA", strict_fs=true),
    None,
  )
  assert_eq(@vfs.validate_normalized_path("/CON.txt", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/CONIN$", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/CONOUT$.txt", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/COM0", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/LPT0.js", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/NUL .txt", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/nul", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/lpt1.js", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/app.js.", strict_fs=true), None)
  assert_eq(@vfs.validate_normalized_path("/app.js ", strict_fs=true), None)
  assert_eq(
    @vfs.validate_normalized_path("/assets/app.js", strict_fs=true),
    Some("/assets/app.js"),
  )

  // 3. identity q-weight outranking compressed encodings keeps uncompressed body
  let asset = @vfs.EmbeddedAsset::EmbeddedAsset(
    path="/app.js",
    bytes=b"0123456789abcdef",
    br_bytes=b"BR_COMPRESSED",
    gzip_bytes=b"GZ_COMPRESSED",
  )
  let req_id = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/app.js",
    headers=@http.Headers::Headers(entries=[
      ("accept-encoding", "identity;q=1.0, gzip;q=0.1, br;q=0.2"),
    ]),
  )
  let resp_id = @vfs.serve_embedded_asset(req_id, asset)
  assert_eq(resp_id.status, 200)
  assert_eq(resp_id.headers.get("content-encoding"), None)
  assert_eq(body_as_bytes(resp_id.body), b"0123456789abcdef")

  // 4. Uncompressed ETag must NOT trigger 304 when a different (br) representation is selected
  let raw_etag = resp_id.headers.get("etag").unwrap()
  let req_br_mismatch = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/app.js",
    headers=@http.Headers::Headers(entries=[
      ("accept-encoding", "br"),
      ("if-none-match", raw_etag),
    ]),
  )
  let resp_br_mismatch = @vfs.serve_embedded_asset(req_br_mismatch, asset)
  assert_eq(resp_br_mismatch.status, 200)
  assert_eq(resp_br_mismatch.headers.get("content-encoding"), Some("br"))
  let br_etag = resp_br_mismatch.headers.get("etag").unwrap()
  assert_true(br_etag != raw_etag)

  // Matching br ETag DOES return 304
  let req_br_304 = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/app.js",
    headers=@http.Headers::Headers(entries=[
      ("accept-encoding", "br"),
      ("if-none-match", br_etag),
    ]),
  )
  assert_eq(@vfs.serve_embedded_asset(req_br_304, asset).status, 304)

  // 5. Case-insensitive range unit & strict ASCII digits (reject signed values)
  assert_eq(
    @vfs.parse_single_byte_range("Bytes=0-3", 16L),
    @vfs.RangeParseResult::Valid({ start: 0L, end: 3L, }),
  )
  assert_eq(
    @vfs.parse_single_byte_range("bytes=--5", 16L),
    @vfs.RangeParseResult::Invalid,
  )
  assert_eq(
    @vfs.parse_single_byte_range("bytes=+0-+5", 16L),
    @vfs.RangeParseResult::Invalid,
  )

  // 6. RFC 850, asctime, and invalid calendar date rejection
  assert_eq(
    @vfs.parse_http_date("Sunday, 06-Nov-94 08:49:37 GMT"),
    Some(784111777L),
  )
  assert_eq(@vfs.parse_http_date("Sun Nov  6 08:49:37 1994"), Some(784111777L))
  assert_eq(@vfs.parse_http_date("Tue, 31 Feb 2024 00:00:00 GMT"), None)
  assert_eq(@vfs.parse_http_date("Thu, 29 Feb 2023 00:00:00 GMT"), None)
  assert_true(@vfs.parse_http_date("Thu, 29 Feb 2024 00:00:00 GMT") is Some(_))

  // 7. Empty q= is rejected as invalid, and wildcard *;q=0.8 gives identity q=0.8 > gzip q=0.5
  assert_eq(
    @vfs.choose_precompressed_encoding("gzip;q=", has_br=false, has_gzip=true),
    None,
  )
  assert_eq(
    @vfs.choose_precompressed_encoding(
      "gzip;q=0.5, *;q=0.8",
      has_br=false,
      has_gzip=true,
    ),
    None,
  )
}
