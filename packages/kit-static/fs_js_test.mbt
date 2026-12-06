///|
extern "js" fn js_test_create_static_fixture() -> @js_async.Promise[String] =
  #| async () => {
  #|   const fsp = await import("node:fs/promises");
  #|   const os = await import("node:os");
  #|   const path = await import("node:path");
  #|   const dir = await fsp.mkdtemp(path.join(os.tmpdir(), "ciallo-static-js-"));
  #|   await fsp.mkdir(path.join(dir, "assets"), { recursive: true });
  #|   await fsp.writeFile(path.join(dir, "index.html"), "<h1>js-home</h1>");
  #|   await fsp.writeFile(path.join(dir, "assets", "main.js"), "0123456789");
  #|   await fsp.writeFile(path.join(dir, "assets", "main.js.gz"), Buffer.from("FAKE_JS_GZ"));
  #|   return dir;
  #| }

///|
extern "js" fn js_test_remove_dir(dir : String) -> @js_async.Promise[Unit] =
  #| async (dir) => {
  #|   const fsp = await import("node:fs/promises");
  #|   await fsp.rm(dir, { recursive: true, force: true });
  #| }

///|
async test "FsAssetSource streams files asynchronously, supports 304/HEAD/Range/precompressed on JS" {
  let dir = js_test_create_static_fixture().wait()
  defer (@async.protect_from_cancel(() => {
    js_test_remove_dir(dir).wait() catch {
      _ => ()
    }
  }) catch {
    _ => ()
  })

  let source = @ciallo_static.FsAssetSource::FsAssetSource(root=dir)
  let app = @core.App::App().use_bundle(
    @ciallo_static.StaticBundle::StaticBundle(source~),
  )

  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/"),
  )
  assert_eq(r1.status, 200)
  assert_true(r1.body is @http.Body::Stream(_))
  assert_eq(r1.body.read_all_text(), "<h1>js-home</h1>")

  let etag = match r1.headers.get("etag") {
    Some(e) => e
    None => fail("expected ETag header from JS FsAssetSource")
  }
  let r_304 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/",
      headers=@http.Headers::Headers(entries=[("if-none-match", etag)]),
    ),
  )
  assert_eq(r_304.status, 304)

  let r_gz = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/main.js",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(r_gz.status, 200)
  assert_eq(r_gz.headers.get("content-encoding"), Some("gzip"))
  assert_eq(r_gz.body.read_all_bytes(), b"FAKE_JS_GZ")

  let r_part = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/assets/main.js",
      headers=@http.Headers::Headers(entries=[("range", "bytes=2-5")]),
    ),
  )
  assert_eq(r_part.status, 206)
  assert_eq(r_part.headers.get("content-range"), Some("bytes 2-5/10"))
  assert_eq(r_part.body.read_all_text(), "2345")

  let r_head = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Head,
      url="http://localhost/assets/main.js",
    ),
  )
  assert_eq(r_head.status, 200)
  assert_eq(r_head.headers.get("content-length"), Some("10"))
  assert_eq(r_head.body.read_all_bytes(), b"")
}
