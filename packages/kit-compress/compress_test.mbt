///|
test "negotiate_encoding respects q-weights, q=0 exclusion, wildcard, and tie-break order" {
  assert_eq(
    @ciallo_compress.negotiate_encoding("deflate, gzip, br", supported=[
      @ciallo_compress.ContentEncoding::Br,
      @ciallo_compress.ContentEncoding::Gzip,
      @ciallo_compress.ContentEncoding::Deflate,
    ]),
    Some(@ciallo_compress.ContentEncoding::Br),
  )
  assert_eq(
    @ciallo_compress.negotiate_encoding("gzip;q=0.5, deflate;q=0.9", supported=[
      @ciallo_compress.ContentEncoding::Gzip,
      @ciallo_compress.ContentEncoding::Deflate,
    ]),
    Some(@ciallo_compress.ContentEncoding::Deflate),
  )
  assert_eq(
    @ciallo_compress.negotiate_encoding("gzip;q=0, *;q=0.5", supported=[
      @ciallo_compress.ContentEncoding::Gzip,
      @ciallo_compress.ContentEncoding::Deflate,
    ]),
    Some(@ciallo_compress.ContentEncoding::Deflate),
  )
  assert_eq(
    @ciallo_compress.negotiate_encoding("gzip;q=0, deflate;q=0", supported=[
      @ciallo_compress.ContentEncoding::Gzip,
      @ciallo_compress.ContentEncoding::Deflate,
    ]),
    None,
  )
}

///|
async test "CompressBundle compresses buffered & streaming bodies, deduplicates Vary, and enforces skip/BREACH rules" {
  let sb = StringBuilder()
  for i in 0..<60 {
    sb.write_string("hello ciallo streaming compression line \{i}\n")
  }
  let big_text = sb.to_string()

  let app = @core.App::App()
    .use_bundle(@ciallo_compress.CompressBundle::CompressBundle())
    .get("/big", ctx => {
      ctx.set_header("vary", "Origin")
      ctx.set_header("etag", "\"v1\"")
      ctx.text_response(big_text)
    })
    .get("/small", ctx => ctx.text_response("tiny"))
    .get("/no-transform", ctx => {
      ctx.set_header("cache-control", "public, no-transform")
      ctx.text_response(big_text)
    })
    .get("/png", _ctx => {
      @http.Response::bytes(
        Bytes::make(2048, b'\x89'),
        content_type="image/png",
      )
    })
    .get("/stream", _ctx => {
      let s = @http.ByteStream::from_chunks([
        b"chunk-one-repeated-repeated-repeated\n", b"chunk-two-repeated-repeated-repeated\n",
      ])
      @http.Response::Response(
        status=200,
        headers=@http.Headers::Headers(entries=[
          ("content-type", "text/plain; charset=utf-8"),
        ]),
        body=@http.Body::Stream(s),
      )
    })
    .get("/sse", _ctx => {
      let s = @http.ByteStream::from_chunks([b"data: hello\n\n"])
      @http.Response::sse(s)
    })

  // 1. Large text response -> gzipped, Vary deduplicated, ETag weakened
  let r_gz = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/big",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_gz.status, 200)
  assert_eq(r_gz.headers.get("content-encoding"), Some("gzip"))
  assert_eq(r_gz.headers.get("vary"), Some("Origin, Accept-Encoding"))
  assert_eq(r_gz.headers.get("etag"), Some("W/\"v1\""))
  let compressed_bytes = r_gz.body.read_all_bytes()
  assert_true(compressed_bytes.length() < big_text.length() / 3)
  let inflated = @ciallo_compress.gzip_decompress(compressed_bytes[:])
  assert_eq(inflated, @utf8.encode(big_text))

  // 2. Deflate negotiation -> valid zlib stream
  let r_def = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/big",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "deflate")]),
    ),
  )
  assert_eq(r_def.headers.get("content-encoding"), Some("deflate"))
  let def_bytes = r_def.body.read_all_bytes()
  assert_eq(
    @ciallo_compress.zlib_decompress(def_bytes[:]),
    @utf8.encode(big_text),
  )

  // 3. Below min_bytes -> skipped
  let r_small = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/small",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_small.headers.get("content-encoding"), None)
  assert_eq(r_small.body.read_all_text(), "tiny")

  // 4. Cache-Control: no-transform -> skipped
  let r_nt = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/no-transform",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_nt.headers.get("content-encoding"), None)

  // 5. High-entropy binary MIME (image/png) -> skipped
  let r_png = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/png",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_png.headers.get("content-encoding"), None)

  // 6. Anti-BREACH skips authenticated dynamic request by default
  let r_breach = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/big",
      headers=@http.Headers::Headers(entries=[
        ("accept-encoding", "gzip"),
        ("cookie", "session=secret"),
      ]),
    ),
  )
  assert_eq(r_breach.headers.get("content-encoding"), None)

  // 7. SSE skipped by default
  let r_sse = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/sse",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_sse.headers.get("content-encoding"), None)

  // 8. Streaming Body::Stream compressed incrementally and round-trips via gunzip
  let r_stream = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/stream",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_stream.headers.get("content-encoding"), Some("gzip"))
  let stream_gz = r_stream.body.read_all_bytes()
  assert_eq(
    @ciallo_compress.gzip_decompress(stream_gz[:]),
    b"chunk-one-repeated-repeated-repeated\nchunk-two-repeated-repeated-repeated\n",
  )
}

///|
async test "compress review regressions: 206 skip, identity q-weight, empty stream chunks, HEAD Vary" {
  // 1. identity;q=1.0 outranking gzip;q=0.5 returns None
  assert_eq(
    @ciallo_compress.negotiate_encoding("identity;q=1.0, gzip;q=0.5", supported=[
      @ciallo_compress.ContentEncoding::Gzip,
    ]),
    None,
  )
  // Tie between identity and gzip still selects gzip
  assert_eq(
    @ciallo_compress.negotiate_encoding("identity;q=1.0, gzip;q=1.0", supported=[
      @ciallo_compress.ContentEncoding::Gzip,
    ]),
    Some(@ciallo_compress.ContentEncoding::Gzip),
  )

  // 2. 206 Partial Content / Content-Range is never compressed
  let sb = StringBuilder()
  for _i in 0..<60 {
    sb.write_string("partial-content-line-0123456789\n")
  }
  let big_bytes = @utf8.encode(sb.to_string())
  let req_gz = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/range",
    headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
  )
  let resp_206 = @http.Response::Response(
    status=206,
    headers=@http.Headers::Headers(entries=[
      ("content-type", "text/plain; charset=utf-8"),
      ("content-range", "bytes 0-1919/4000"),
    ]),
    body=@http.Body::Bytes(big_bytes),
  )
  let out_206 = @ciallo_compress.compress_response(req_gz, resp_206)
  assert_eq(out_206.status, 206)
  assert_eq(out_206.headers.get("content-encoding"), None)

  // 3. HEAD preserves Vary: Accept-Encoding without touching body
  let req_head = @http.Request::Request(
    meth=@http.Method::Head,
    url="http://localhost/big",
    headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
  )
  let resp_head = @http.Response::Response(
    status=200,
    headers=@http.Headers::Headers(entries=[
      ("content-type", "text/plain; charset=utf-8"),
      ("content-length", "2048"),
    ]),
    body=@http.Body::Empty,
  )
  let out_head = @ciallo_compress.compress_response(req_head, resp_head)
  assert_eq(out_head.headers.get("vary"), Some("Accept-Encoding"))
  assert_eq(out_head.headers.get("content-encoding"), None)
  assert_true(out_head.body.is_empty())

  // 4. Empty chunks in Body::Stream are skipped without emitting empty chunks mid-stream
  let raw_stream = @http.ByteStream::from_chunks([
    b"", b"alpha-chunk-repeated-repeated\n", b"", b"beta-chunk-repeated-repeated\n",
    b"",
  ])
  let resp_stream = @http.Response::Response(
    status=200,
    headers=@http.Headers::Headers(entries=[
      ("content-type", "text/plain; charset=utf-8"),
    ]),
    body=@http.Body::Stream(raw_stream),
  )
  let out_stream = @ciallo_compress.compress_response(req_gz, resp_stream)
  assert_eq(out_stream.headers.get("content-encoding"), Some("gzip"))
  match out_stream.body {
    @http.Body::Stream(s) => {
      let buf = Buffer()
      for ;; {
        match (s.next_chunk)() {
          Some(c) => {
            assert_true(!c.is_empty())
            buf.write_bytesview(c[:])
          }
          None => break
        }
      }
      assert_eq(
        @ciallo_compress.gzip_decompress(buf.to_bytes()[:]),
        b"alpha-chunk-repeated-repeated\nbeta-chunk-repeated-repeated\n",
      )
    }
    _ => fail("expected compressed ByteStream")
  }
}
