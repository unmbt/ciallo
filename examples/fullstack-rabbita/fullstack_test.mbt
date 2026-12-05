///|
async test "TASK-6.1 (native/js/wasm): fullstack-rabbita shares #ciallo.schema API, SWR, HTML-safe hydration, and precompressed static assets" {
  let kv = @ciallo.MemoryKv::MemoryKv()
  let renders : Ref[Int32] = { val: 0, }
  let app = @rabbita_demo.build_fullstack_app(kv~, render_counter=renders)

  // 1. Contracted #ciallo.schema API: GET + POST (422 validation + 201 creation)
  let bad_post = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/api/articles",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
      ]),
      body=@http.Body::Text("{\"title\":\"\",\"summary\":\"too short title\"}"),
    ),
  )
  assert_eq(bad_post.status, 422)

  let ok_post = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="/api/articles",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
      ]),
      body=@http.Body::Text(
        "{\"title\":\"Created via Schema API\",\"summary\":\"Safe payload </script><script>alert(1)</script>\"}",
      ),
    ),
  )
  assert_eq(ok_post.status, 201)

  // 2. Method preservation (405) & API prefix 404 RFC 9457 JSON guard
  let m405 = app.fetch(
    @http.Request::Request(meth=@http.Method::Delete, url="/api/articles"),
  )
  assert_eq(m405.status, 405)
  let api404 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/api/unknown"),
  )
  assert_eq(api404.status, 404)
  assert_eq(
    api404.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )

  // 3. Stage 1 precompressed static asset serving + strong ETag 304
  let js_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/_rabbita/client.js",
      headers=@http.Headers::Headers(entries=[("accept-encoding", "gzip")]),
    ),
  )
  assert_eq(js_resp.status, 200)
  assert_eq(js_resp.headers.get("content-encoding"), Some("gzip"))
  let raw_js = @compress_codec.gzip_decompress(js_resp.body.read_all_bytes()[:])
  assert_true(raw_js.length() > 100)
  let etag = js_resp.headers.get("etag").unwrap()
  let js_304 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/_rabbita/client.js",
      headers=@http.Headers::Headers(entries=[
        ("accept-encoding", "gzip"),
        ("if-none-match", etag),
      ]),
    ),
  )
  assert_eq(js_304.status, 304)

  // 4. SSR Home page via in-process loopback_fetch + HTML-safe JSON hydration escaping + SWR hit
  let home1 = app.fetch(@http.Request::Request(meth=@http.Method::Get, url="/"))
  assert_eq(home1.status, 200)
  assert_eq(home1.headers.get("x-ciallo-ssr-cache"), Some("MISS"))
  let html1 = home1.body.read_all_text()
  assert_true(html1.contains("<!DOCTYPE html>"))
  assert_true(html1.contains("Created via Schema API"))
  assert_true(html1.contains("__ciallo_rabbita_state__"))
  // Must escape `</script>` inside embedded JSON state!
  assert_true(!html1.contains("</script><script>alert(1)</script>"))
  assert_true(html1.contains("\\u003c/script\\u003e"))
  assert_eq(renders.val, 1)

  // Second request hits SWR cache without re-rendering
  let home2 = app.fetch(@http.Request::Request(meth=@http.Method::Get, url="/"))
  assert_eq(home2.status, 200)
  assert_eq(home2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
  assert_eq(renders.val, 1)

  // Request with Cookie bypasses shared SWR cache (anti-cache-poisoning)
  let home_priv = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/",
      headers=@http.Headers::Headers(entries=[("cookie", "sid=user-1")]),
    ),
  )
  assert_eq(home_priv.status, 200)
  assert_eq(home_priv.headers.get("x-ciallo-ssr-cache"), Some("BYPASS"))
  assert_eq(renders.val, 2)

  // 5. Prerender route `/about`
  let about1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about"),
  )
  assert_eq(about1.status, 200)
  assert_true(about1.body.read_all_text().contains("About Ciallo + Rabbita"))
  let about2 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/about"),
  )
  assert_eq(about2.status, 200)
  assert_eq(about2.headers.get("x-ciallo-ssr-cache"), Some("HIT"))
}
