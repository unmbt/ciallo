///|
async test "Context::require_param returns value and raises 400 when missing or empty" {
  let app = @core.App::App()
    .get("/items/:id", ctx => {
      let id = ctx.require_param("id")
      ctx.text_response("item:\{id}")
    })
    .get("/missing", ctx => {
      let id = ctx.require_param("id")
      ctx.text_response(id)
    })
  let ok_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/items/abc-123",
    ),
  )
  assert_eq(ok_resp.status, 200)
  assert_eq(ok_resp.body.read_all_text(), "item:abc-123")

  let missing_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/missing",
    ),
  )
  assert_eq(missing_resp.status, 400)
  let body = missing_resp.body.read_all_text()
  assert_true(body.contains("missing path param 'id'"))
}

///|
async test "Context::read_uploaded_file extracts file, sanitizes filename, drains trailing parts, and maps 400/413" {
  let app = @core.App::App()
    .post("/upload", ctx => {
      let f = ctx.read_uploaded_file(max_bytes=16L, max_parts=4)
      ctx.text_response(
        "\{f.field_name}|\{f.file_name}|\{f.content_type}|\{f.data.length()}",
      )
    })
    .post("/upload-strict", ctx => {
      let f = ctx.read_uploaded_file(
        field="avatar",
        fallback_any_file=false,
        max_bytes=64L,
      )
      ctx.text_response("\{f.field_name}|\{f.file_name}")
    })

  // 1. Normal multi-part upload with traversal filename and trailing part that must be drained
  let form = @http.FormData::FormData()
  form.append_text("meta", "ignored-leading")
  form.append_file(
    "file",
    filename="../../etc/evil<name>.png",
    content_type="image/png",
    bytes=b"hello-png",
  )
  form.append_text("tail", "drained-tail")
  let (ct, body_bytes) = form.encode_multipart(boundary="ciallo-test-b1")
  let r_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[("content-type", ct)]),
      body=@http.Body::Bytes(body_bytes),
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_eq(r_ok.body.read_all_text(), "file|evil_name_.png|image/png|9")

  // 2. Fallback to any file part when field="file" is not present
  let form_fb = @http.FormData::FormData()
  form_fb.append_file(
    "doc",
    filename="report.pdf",
    content_type="application/pdf",
    bytes=b"pdfdata",
  )
  let (ct_fb, body_fb) = form_fb.encode_multipart(boundary="ciallo-test-b2")
  let r_fb = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[("content-type", ct_fb)]),
      body=@http.Body::Bytes(body_fb),
    ),
  )
  assert_eq(r_fb.status, 200)
  assert_eq(r_fb.body.read_all_text(), "doc|report.pdf|application/pdf|7")

  // 3. fallback_any_file=false rejects unmatched field with 400
  let r_strict = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload-strict",
      headers=@http.Headers::Headers(entries=[("content-type", ct_fb)]),
      body=@http.Body::Bytes(body_fb),
    ),
  )
  assert_eq(r_strict.status, 400)

  // 4. Exceeding max_bytes returns 413 Payload Too Large
  let form_big = @http.FormData::FormData()
  form_big.append_file(
    "file",
    filename="big.bin",
    bytes=Bytes::make(32, b'\x41'),
  )
  let (ct_big, body_big) = form_big.encode_multipart(boundary="ciallo-test-b3")
  let r_big = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[("content-type", ct_big)]),
      body=@http.Body::Bytes(body_big),
    ),
  )
  assert_eq(r_big.status, 413)

  // 5. Missing multipart/form-data Content-Type returns 400 Bad Request
  let r_not_mp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[("content-type", "text/plain")]),
      body=@http.Body::Text("plain"),
    ),
  )
  assert_eq(r_not_mp.status, 400)

  // 6. Multipart with no file part returns 400 Bad Request
  let form_empty = @http.FormData::FormData()
  form_empty.append_text("note", "only-text")
  let (ct_empty, body_empty) = form_empty.encode_multipart(
    boundary="ciallo-test-b4",
  )
  let r_missing = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[("content-type", ct_empty)]),
      body=@http.Body::Bytes(body_empty),
    ),
  )
  assert_eq(r_missing.status, 400)

  // 7. Leading empty <input type="file" name="unused" filename=""> must NOT hijack real "file" part,
  //    and exact field match overrides an earlier fallback file part
  let form_hijack = @http.FormData::FormData()
  form_hijack.append_file(
    "unused",
    filename="",
    content_type="application/octet-stream",
    bytes=b"",
  )
  form_hijack.append_file(
    "cover",
    filename="cover.jpg",
    content_type="image/jpeg",
    bytes=b"jpg",
  )
  form_hijack.append_file(
    "file",
    filename="",
    content_type="text/plain",
    bytes=b"real-data",
  )
  let (ct_hj, body_hj) = form_hijack.encode_multipart(boundary="ciallo-test-b5")
  let r_hj = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[("content-type", ct_hj)]),
      body=@http.Body::Bytes(body_hj),
    ),
  )
  assert_eq(r_hj.status, 200)
  // Exact field "file" won over "cover", and empty filename fell back to default_file_name "upload.bin"
  assert_eq(r_hj.body.read_all_text(), "file|upload.bin|text/plain|9")
}

///|
async test "Context::attachment_response sets nosniff, sanitized Content-Disposition, and rejects CRLF content_type" {
  let app = @core.App::App()
    .get("/download", ctx => {
      ctx.attachment_response(
        filename="../../secret/report\"2026.pdf",
        content_type="application/pdf",
        data=b"%PDF-1.7",
      )
    })
    .get("/inline-evil-ct", ctx => {
      ctx.attachment_response(
        filename="preview.png",
        content_type="image/png\r\nX-Injected: evil",
        data=b"PNG",
        inline_disposition=true,
      )
    })
    .get("/unicode", ctx => {
      ctx.attachment_response(
        filename="需求文档.pdf",
        content_type="application/pdf; charset=中文",
        data=b"PDF",
      )
    })

  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/download",
    ),
  )
  assert_eq(r1.status, 200)
  assert_eq(r1.headers.get("content-type"), Some("application/pdf"))
  assert_eq(r1.headers.get("x-content-type-options"), Some("nosniff"))
  assert_eq(
    r1.headers.get("content-disposition"),
    Some("attachment; filename=\"report_2026.pdf\""),
  )
  assert_eq(r1.body.read_all_bytes(), b"%PDF-1.7")

  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/inline-evil-ct",
    ),
  )
  assert_eq(r2.status, 200)
  assert_eq(r2.headers.get("content-type"), Some("application/octet-stream"))
  assert_eq(r2.headers.get("x-content-type-options"), Some("nosniff"))
  assert_eq(
    r2.headers.get("content-disposition"),
    Some("inline; filename=\"preview.png\""),
  )
  assert_eq(r2.headers.get("x-injected"), None)

  // Non-ASCII filename emits ASCII-safe fallback + RFC 5987 filename*=UTF-8''...,
  // and non-ASCII content_type falls back to application/octet-stream (safe for Fetch ByteString)
  let r3 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/unicode",
    ),
  )
  assert_eq(r3.status, 200)
  assert_eq(r3.headers.get("content-type"), Some("application/octet-stream"))
  let disp3 = r3.headers.get("content-disposition").unwrap()
  assert_true(disp3.contains("filename=\"____.pdf\""))
  assert_true(disp3.contains("filename*=UTF-8''"))
  for ch in disp3 {
    assert_true(ch.to_int() >= 0x20 && ch.to_int() < 0x7F)
  }
}

///|
async test "require_key_guard enforces ContextKey presence with declared missing_status and optional Cache-Control" {
  let auth_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "test.auth_actor",
    missing_status=401,
    missing_detail="login required",
  )
  let svc_key : @runtime.ContextKey[String] = @runtime.ContextKey::ContextKey(
    "test.upstream_svc",
    missing_status=503,
    missing_detail="service unavailable",
  )
  let app = @core.App::App()
    .on_before_handle(scope=@core.Scope::Global, ctx => {
      match ctx.header("x-user") {
        Some(u) if !u.is_empty() => ctx.set(auth_key, u)
        _ => ()
      }
      None
    })
    .get(
      "/private",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @core.require_key_guard(auth_key, cache_control="no-store"),
      ]),
      ctx => {
        let user = ctx.require(auth_key)
        ctx.text_response("hi:\{user}")
      },
    )
    .get(
      "/svc",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @core.require_key_guard(svc_key),
      ]),
      ctx => ctx.text_response(ctx.require(svc_key)),
    )

  // Missing auth_key -> 401 RFC 9457 ProblemDetails + Cache-Control: no-store
  let r_unauth = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/private",
    ),
  )
  assert_eq(r_unauth.status, 401)
  assert_eq(r_unauth.headers.get("cache-control"), Some("no-store"))
  let unauth_body = r_unauth.body.read_all_text()
  assert_true(unauth_body.contains("login required"))
  assert_true(unauth_body.contains("\"/private\""))

  // Present auth_key -> 200 + Cache-Control: no-store
  let r_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/private",
      headers=@http.Headers::Headers(entries=[("x-user", "alice")]),
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_eq(r_ok.headers.get("cache-control"), Some("no-store"))
  assert_eq(r_ok.body.read_all_text(), "hi:alice")

  // Missing custom 503 key -> 503 with missing_detail
  let r_svc = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/svc"),
  )
  assert_eq(r_svc.status, 503)
  assert_true(r_svc.body.read_all_text().contains("service unavailable"))

  // include_providers=true allows keys registered via app.provide(...)
  let prov_app = @core.App::App()
    .provide(svc_key, "ready")
    .get(
      "/prov",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @core.require_key_guard(svc_key, include_providers=true),
      ]),
      ctx => ctx.text_response(ctx.state(svc_key)),
    )
  let r_prov = prov_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/prov"),
  )
  assert_eq(r_prov.status, 200)
  assert_eq(r_prov.body.read_all_text(), "ready")
}
