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
}
