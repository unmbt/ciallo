///|
async test "FsAssetSource serves files, precompressed siblings, Range 206, and blocks traversal on native" {
  let dir = @fs.tmpdir(prefix="ciallo-static-test-")
  defer @fs.remove(dir, recursive=true, allow_missing=true)
  @fs.mkdir("\{dir}/assets", recursive=true, allow_existing=true)
  @fs.write_text("\{dir}/index.html", "<h1>home</h1>")
  @fs.write_text("\{dir}/assets/main.js", "0123456789")
  @fs.write_binary("\{dir}/assets/main.js.gz", b"FAKE_GZ_DATA"[:])

  let source = @ciallo_static.FsAssetSource::FsAssetSource(root=dir)
  let app = @core.App::App().use_bundle(
    @ciallo_static.StaticBundle::StaticBundle(source~),
  )

  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/"),
  )
  assert_eq(r1.status, 200)
  assert_eq(r1.body.read_all_text(), "<h1>home</h1>")

  // Precompressed .gz sibling served automatically
  let r_gz = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/main.js",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_gz.status, 200)
  assert_eq(r_gz.headers.get("content-encoding"), Some("gzip"))
  assert_eq(r_gz.body.read_all_bytes(), b"FAKE_GZ_DATA")

  // Range 206 partial content
  let r_part = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/main.js",
      headers=@http.Headers::Headers(entries=[("range", "bytes=3-6")]),
    ),
  )
  assert_eq(r_part.status, 206)
  assert_eq(r_part.headers.get("content-range"), Some("bytes 3-6/10"))
  assert_eq(r_part.body.read_all_text(), "3456")

  // Traversal blocked
  let r_bad = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/../secret.txt",
    ),
  )
  assert_eq(r_bad.status, 400)

  // Stat-first 304 Not Modified and HEAD with exact Content-Length
  let etag = match r1.headers.get("etag") {
    Some(e) => e
    None => fail("expected ETag header from FsAssetSource")
  }
  let r_304 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/",
      headers=@http.Headers::Headers(entries=[("if-none-match", etag)]),
    ),
  )
  assert_eq(r_304.status, 304)
  assert_eq(r_304.body.read_all_bytes(), b"")

  let r_head = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Head,
      url="http://localhost/assets/main.js",
    ),
  )
  assert_eq(r_head.status, 200)
  assert_eq(r_head.headers.get("content-length"), Some("10"))
  assert_eq(r_head.body.read_all_bytes(), b"")

  // Multi-chunk (> 128 KiB) streaming file read & Range slice & early cancel cleanup
  let big_bytes = Bytes::makei(150_000, i => (65 + i % 26).to_byte())
  @fs.write_binary("\{dir}/assets/big.bin", big_bytes[:])
  let r_big = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/big.bin",
    ),
  )
  assert_eq(r_big.status, 200)
  assert_eq(r_big.headers.get("content-length"), Some("150000"))
  assert_true(r_big.body is @http.Body::Stream(_))
  assert_eq(r_big.body.read_all_bytes(), big_bytes)

  // Early stream cancel closes file descriptor cleanly (allowing defer directory removal on Windows!)
  let r_cancel = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/big.bin",
    ),
  )
  match r_cancel.body {
    @http.Body::Stream(st) => {
      let first = (st.next_chunk)()
      assert_true(first is Some(_))
      (st.cancel)("client_aborted")
    }
    _ => fail("expected streaming body for FsAssetSource")
  }
}
