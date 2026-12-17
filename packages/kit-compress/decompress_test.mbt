///|
test "gzip_decompress and zlib_decompress enforce max_output_bytes and max_ratio against zip bombs" {
  // Build a highly compressible 64 KiB payload of zeros
  let big = Bytes::make(65536, b'A')
  let gz = @ciallo_compress.gzip_compress(big[:])
  let zl = @ciallo_compress.zlib_compress(big[:])
  assert_true(gz.length() < 2048)
  assert_true(zl.length() < 2048)

  // Exceeding max_output_bytes raises OutputLimitExceeded immediately
  let gz_over_bytes = try {
    ignore(@ciallo_compress.gzip_decompress(gz[:], max_output_bytes=4096))
    false
  } catch {
    @ciallo_compress.CompressError::OutputLimitExceeded(limit~) => limit == 4096
    _ => false
  }
  assert_true(gz_over_bytes)

  // Exceeding max_ratio raises OutputLimitExceeded even when max_output_bytes is large
  let zl_over_ratio = try {
    ignore(
      @ciallo_compress.zlib_decompress(
        zl[:],
        max_output_bytes=1_048_576,
        max_ratio=20,
      ),
    )
    false
  } catch {
    @ciallo_compress.CompressError::OutputLimitExceeded(_) => true
    _ => false
  }
  assert_true(zl_over_ratio)

  // Within limits succeeds
  assert_eq(
    @ciallo_compress.gzip_decompress(
      gz[:],
      max_output_bytes=131_072,
      max_ratio=1000,
    ),
    big,
  )
}

///|
async test "RequestDecompressBundle transparently decompresses gzip/deflate JSON, rejects corrupt 400 and zip bomb 413" {
  let app = @core.App::App()
    .use_bundle(
      @ciallo_compress.RequestDecompressBundle::RequestDecompressBundle(
        options=@ciallo_compress.RequestDecompressOptions::RequestDecompressOptions(
          max_compressed_bytes=65536L,
          max_output_bytes=8192,
          max_ratio=50,
        ),
      ),
    )
    .post("/echo", ctx => {
      let body_json = ctx.json()
      let ce = ctx.header("content-encoding").unwrap_or("none")
      @http.Response::json({ "received": body_json, "ce": Json::string(ce) })
    })

  // 1. Valid gzip JSON body
  let json_bytes = @utf8.encode("{\"hello\":\"gzip\",\"count\":42}")
  let gz_body = @ciallo_compress.gzip_compress(json_bytes[:])
  let r_gz = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
        ("content-encoding", "gzip"),
      ]),
      body=@http.Body::Bytes(gz_body),
    ),
  )
  assert_eq(r_gz.status, 200)
  let txt_gz = r_gz.body.read_all_text()
  assert_true(txt_gz.contains("\"hello\":\"gzip\""))
  assert_true(txt_gz.contains("\"ce\":\"none\""))

  // 2. Valid deflate (zlib) JSON body
  let def_bytes = @utf8.encode("{\"hello\":\"deflate\",\"ok\":true}")
  let zl_body = @ciallo_compress.zlib_compress(def_bytes[:])
  let r_def = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
        ("content-encoding", "deflate"),
      ]),
      body=@http.Body::Bytes(zl_body),
    ),
  )
  assert_eq(r_def.status, 200)
  assert_true(r_def.body.read_all_text().contains("\"hello\":\"deflate\""))

  // 3. Corrupt gzip body -> RFC 9457 400 Bad Request
  let r_bad = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
        ("content-encoding", "gzip"),
      ]),
      body=@http.Body::Bytes(b"\x1f\x8b\x08\x00corrupt-garbage-bytes"),
    ),
  )
  assert_eq(r_bad.status, 400)
  assert_eq(
    r_bad.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )

  // 4. Zip bomb (64 KiB repeated spaces) -> aborts early with RFC 9457 413
  let bomb_plain = Bytes::make(65536, b' ')
  let bomb_gz = @ciallo_compress.gzip_compress(bomb_plain[:])
  let r_bomb = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
        ("content-encoding", "gzip"),
      ]),
      body=@http.Body::Bytes(bomb_gz),
    ),
  )
  assert_eq(r_bomb.status, 413)
  assert_eq(
    r_bomb.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )

  // 5. Unsupported or multi-layer Content-Encoding returns RFC 9110 415 Unsupported Media Type
  let r_br = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
        ("content-encoding", "br"),
      ]),
      body=@http.Body::Bytes(b"raw-brotli"),
    ),
  )
  assert_eq(r_br.status, 415)
  assert_eq(
    r_br.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )

  let r_stacked = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
        ("content-encoding", "gzip, gzip"),
      ]),
      body=@http.Body::Bytes(gz_body),
    ),
  )
  assert_eq(r_stacked.status, 415)

  // 6. Plain uncompressed JSON request passes through untouched
  let r_plain = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/echo",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
      ]),
      body=@http.Body::Text("{\"plain\":true}"),
    ),
  )
  assert_eq(r_plain.status, 200)
  assert_true(r_plain.body.read_all_text().contains("\"plain\":true"))
}

///|
test "root package re-exports InflateStreamDecoder for chunked streaming inflate" {
  let payload = b"root-reexport-streaming-inflate-hello-hello-hello"
  let deflated = @ciallo_compress.deflate_raw(payload[:])
  let dec = @ciallo_compress.InflateStreamDecoder::InflateStreamDecoder(
    max_output_bytes=1024,
    max_ratio=20,
    chunk_size=16,
  )
  let out = Buffer()
  for i in 0..<deflated.length() {
    for part in dec.push(deflated[i:i + 1]) {
      out.write_bytesview(part[:])
    }
  }
  dec.finish()
  assert_eq(out.to_bytes(), payload)
}
