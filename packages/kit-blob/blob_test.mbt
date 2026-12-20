///|
test "validate_blob_key accepts valid keys and rejects traversal, separators, colons, and control chars" {
  // Valid keys
  @blob.validate_blob_key("avatar.png")
  @blob.validate_blob_key("users/u1/avatars/pic-1.webp")
  @blob.validate_blob_key("docs/a.ct")
  @blob.validate_blob_key("a/b/c.txt")

  // Invalid keys
  let bad_keys = [
    "", "/", "/abs/path", "trailing/", "..", "../secret", "a/../b", "a/..", "a..b",
    ".", "./a", "a/./b", "a//b", "a\\b", "a:b", "C:file.txt", "bad\u{0000}key", "bad\nkey",
    "bad\rkey", "bad\tkey", "foo.", "foo ", "dir./file.txt", "dir /file.txt", "nul",
    "CON", "dir/aux.txt", "com1", "lpt9.png",
  ]
  for key in bad_keys {
    let rejected = try {
      @blob.validate_blob_key(key)
      false
    } catch {
      @blob.BlobError::InvalidKey(_) => true
      _ => false
    }
    assert_true(rejected)
  }
}

///|
async test "MemoryBlobStore put/get/delete roundtrip, max_bytes, and MIME validation" {
  let store = @blob.MemoryBlobStore::MemoryBlobStore(max_bytes=16L)
  let iface : &@blob.BlobStore = store
  assert_eq(store.len(), 0)
  assert_eq(iface.get(key="missing/file.bin"), None)

  iface.put(
    key="attachments/a.txt",
    content_type="text/plain; charset=utf-8",
    data=b"hello world",
  )
  assert_eq(store.len(), 1)
  assert_true(store.contains("attachments/a.txt"))
  assert_eq(
    iface.get(key="attachments/a.txt"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="text/plain; charset=utf-8",
        data=b"hello world",
      ),
    ),
  )

  // Blank content_type defaults to application/octet-stream
  iface.put(key="raw.bin", content_type="   ", data=b"\x01\x02")
  assert_eq(
    iface.get(key="raw.bin"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="application/octet-stream",
        data=b"\x01\x02",
      ),
    ),
  )

  // TooLarge rejected
  let too_large = try {
    iface.put(
      key="big.bin",
      content_type="application/octet-stream",
      data=b"0123456789abcdefX",
    )
    false
  } catch {
    @blob.BlobError::TooLarge(17L) => true
    _ => false
  }
  assert_true(too_large)

  // CRLF in content_type rejected
  let bad_mime = try {
    iface.put(
      key="hdr.txt",
      content_type="text/plain\r\nX-Injected: 1",
      data=b"ok",
    )
    false
  } catch {
    @blob.BlobError::UnsupportedMime(_) => true
    _ => false
  }
  assert_true(bad_mime)

  // Invalid key rejected in delete as well
  let bad_del = try {
    iface.delete(key="../escape")
    false
  } catch {
    @blob.BlobError::InvalidKey(_) => true
    _ => false
  }
  assert_true(bad_del)

  iface.delete(key="attachments/a.txt")
  assert_eq(iface.get(key="attachments/a.txt"), None)
  assert_eq(store.len(), 1)
}

///|
async test "BlobBundle singleton, per-request Env binding, override, missing 503, and RFC 9457 error mapping" {
  // 1. Singleton mode
  let singleton = @blob.MemoryBlobStore::MemoryBlobStore(max_bytes=4L)
  let app1 = @core.App::App()
    .use_bundle(@blob.bundle(singleton as &@blob.BlobStore))
    .post("/upload/:name", ctx => {
      let store = ctx.require(@blob.blob_store_key)
      let name = ctx.param("name").unwrap_or("")
      let data = ctx.bytes()
      store.put(key=name, content_type="application/octet-stream", data~)
      ctx.text_response("ok", status=201)
    })
    .get("/files/:name", ctx => {
      let store = ctx.require(@blob.blob_store_key)
      let name = ctx.param("name").unwrap_or("")
      match store.get(key=name) {
        Some(obj) => {
          let headers = @http.Headers::Headers()
          headers.set("content-type", obj.content_type)
          @http.Response::Response(
            status=200,
            headers~,
            body=@http.Body::Bytes(obj.data),
          )
        }
        None => raise @core.HttpError::not_found("blob not found")
      }
    })
    .get("/err/:kind", ctx => {
      match ctx.param("kind").unwrap_or("") {
        "key" => raise @blob.BlobError::InvalidKey("../bad")
        "size" => raise @blob.BlobError::TooLarge(999L)
        "mime" => raise @blob.BlobError::UnsupportedMime("application/x-bad")
        _ => raise @blob.BlobError::StorageFailure("disk full")
      }
    })

  let put_resp = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload/a.bin",
      body=@http.Body::Bytes(b"1234"),
    ),
  )
  assert_eq(put_resp.status, 201)
  let get_resp = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/files/a.bin",
    ),
  )
  assert_eq(get_resp.status, 200)
  assert_eq(get_resp.body.read_all_bytes(), b"1234")

  // Exceeding max_bytes maps to 413 RFC 9457
  let big_resp = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload/big.bin",
      body=@http.Body::Bytes(b"12345"),
    ),
  )
  assert_eq(big_resp.status, 413)
  assert_true(
    big_resp.headers
    .get("content-type")
    .unwrap_or("")
    .contains("application/problem+json"),
  )

  // Verify all 4 BlobError variants map cleanly to RFC 9457
  let r_key = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/err/key",
    ),
  )
  assert_eq(r_key.status, 400)
  assert_true(r_key.body.read_all_text().contains("Invalid blob key"))
  let r_size = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/err/size",
    ),
  )
  assert_eq(r_size.status, 413)
  assert_true(
    r_size.body.read_all_text().contains("Blob payload size (999 bytes)"),
  )
  let r_mime = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/err/mime",
    ),
  )
  assert_eq(r_mime.status, 415)
  let r_fail = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/err/fail",
    ),
  )
  assert_eq(r_fail.status, 500)
  assert_true(
    r_fail.headers
    .get("content-type")
    .unwrap_or("")
    .contains("application/problem+json"),
  )
  let parsed_fail = @json.parse(r_fail.body.read_all_text())
  assert_true(parsed_fail.stringify().contains("Internal Server Error"))

  // 2. Per-request Env mode (Cloudflare Workers R2 style)
  let app2 = @core.App::App()
    .use_bundle(@blob.bundle_per_request())
    .get("/get", ctx => {
      let store = ctx.require(@blob.blob_store_key)
      match store.get(key="k1") {
        Some(obj) => ctx.text_response(obj.content_type)
        None => ctx.text_response("none")
      }
    })

  // Without Env binding -> 503 Service Unavailable
  let missing_resp = app2.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/get"),
  )
  assert_eq(missing_resp.status, 503)

  // With per-request Env binding -> 200 OK
  let req_store = @blob.MemoryBlobStore::MemoryBlobStore()
  (req_store as &@blob.BlobStore).put(
    key="k1",
    content_type="image/png",
    data=b"\x89PNG",
  )
  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(@blob.blob_store_key, req_store as &@blob.BlobStore)
    .build()
  let ok_resp = app2.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/get"),
    env~,
  )
  assert_eq(ok_resp.status, 200)
  assert_eq(ok_resp.body.read_all_text(), "image/png")

  // 3. Per-request Env binding overrides the singleton provider when both are present
  // (BlobBundle promotes the Env binding into request locals before the unified lookup)
  let override_resp = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/files/k1",
    ),
    env~,
  )
  assert_eq(override_resp.status, 200)
  assert_eq(override_resp.headers.get("content-type"), Some("image/png"))
  assert_eq(override_resp.body.read_all_bytes(), b"\x89PNG")
}

///|
async test "BlobBundle Env override reaches route hooks and explicit locals win" {
  let singleton = @blob.MemoryBlobStore::MemoryBlobStore()
  (singleton as &@blob.BlobStore).put(
    key="k1",
    content_type="image/png",
    data=b"single",
  )
  let request_store = @blob.MemoryBlobStore::MemoryBlobStore()
  (request_store as &@blob.BlobStore).put(
    key="k1",
    content_type="application/json",
    data=b"env",
  )
  let local_store = @blob.MemoryBlobStore::MemoryBlobStore()
  (local_store as &@blob.BlobStore).put(
    key="k1",
    content_type="text/plain",
    data=b"local",
  )
  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(@blob.blob_store_key, request_store as &@blob.BlobStore)
    .build()
  let hook_seen : Ref[String] = { val: "", }
  let app = @core.App::App()
    .use_bundle(@blob.bundle(singleton as &@blob.BlobStore))
    .get(
      "/hook",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        ctx => {
          let store = ctx.require(@blob.blob_store_key)
          match store.get(key="k1") {
            Some(obj) => hook_seen.val = obj.content_type
            None => hook_seen.val = "missing"
          }
          None
        },
      ]),
      ctx => {
        let store = ctx.require(@blob.blob_store_key)
        match store.get(key="k1") {
          Some(obj) => ctx.text_response(obj.content_type)
          None => ctx.text_response("missing")
        }
      },
    )
    .get(
      "/local",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        ctx => {
          ctx.set(@blob.blob_store_key, local_store as &@blob.BlobStore)
          None
        },
      ]),
      ctx => {
        let store = ctx.require(@blob.blob_store_key)
        match store.get(key="k1") {
          Some(obj) => ctx.text_response(obj.content_type)
          None => ctx.text_response("missing")
        }
      },
    )

  // Route-level before_handle sees the per-request Env binding, not the singleton provider
  let r_hook = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/hook"),
    env~,
  )
  assert_eq(r_hook.status, 200)
  assert_eq(hook_seen.val, "application/json")
  assert_eq(r_hook.body.read_all_text(), "application/json")

  // A request-local set by a route hook overrides the seeded Env binding
  let r_local = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/local"),
    env~,
  )
  assert_eq(r_local.status, 200)
  assert_eq(r_local.body.read_all_text(), "text/plain")

  // An earlier request hook setting the local is preserved (Env seeding is skipped)
  let early_app = @core.App::App()
    .on_request(ctx => {
      ctx.set(@blob.blob_store_key, local_store as &@blob.BlobStore)
      None
    })
    .use_bundle(@blob.bundle(singleton as &@blob.BlobStore))
    .get("/early", ctx => {
      let store = ctx.require(@blob.blob_store_key)
      match store.get(key="k1") {
        Some(obj) => ctx.text_response(obj.content_type)
        None => ctx.text_response("missing")
      }
    })
  let r_early = early_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/early"),
    env~,
  )
  assert_eq(r_early.status, 200)
  assert_eq(r_early.body.read_all_text(), "text/plain")

  // Bundle installed inside a prefixless guard_group still builds and honors Env overrides
  let grouped_app = @core.App::App().guard_group(sub => {
    ignore(
      sub
      .use_bundle(@blob.bundle(singleton as &@blob.BlobStore))
      .get("/grouped", ctx => {
        let store = ctx.require(@blob.blob_store_key)
        match store.get(key="k1") {
          Some(obj) => ctx.text_response(obj.content_type)
          None => ctx.text_response("missing")
        }
      }),
    )
  })
  let r_grouped = grouped_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/grouped",
    ),
    env~,
  )
  assert_eq(r_grouped.status, 200)
  assert_eq(r_grouped.body.read_all_text(), "application/json")
}
