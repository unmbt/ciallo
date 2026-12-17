///|
async test "Context::stream_file_response: 200, 206 Partial Content, 416 Unsatisfiable, 304 ETag, HEAD, and RFC 5987" {
  let content = b"0123456789abcdefghij" // 20 bytes
  let total_size = content.length().to_int64()
  let cancelled_reasons : Array[String] = []
  let make_stream = (slice : Bytes) => {
    let base = @http.ByteStream::from_chunks([slice])
    @http.ByteStream::ByteStream(next_chunk=base.next_chunk, cancel=reason => {
      cancelled_reasons.push(reason)
      (base.cancel)(reason)
    })
  }

  let app = @core.App::App()
    .route(@http.Method::Get, "/files/report", ctx => {
      let range_hdr = ctx.header("range").unwrap_or("")
      match @http.parse_byte_range(range_hdr[:], total_size) {
        @http.RangeResult::Unsatisfiable =>
          ctx.stream_file_response(
            stream=Some(make_stream(b"")),
            total_size~,
            content_type="application/pdf",
            filename="年度报告 2026.pdf",
            inline_disposition=true,
            etag="\"v1-abc\"",
            cache_control="public, max-age=60",
            unsatisfiable=true,
          )
        @http.RangeResult::Single(r) => {
          let slice = content[r.start.to_int():r.end.to_int() + 1].to_owned()
          ctx.stream_file_response(
            stream=Some(make_stream(slice)),
            total_size~,
            content_type="application/pdf",
            filename="年度报告 2026.pdf",
            inline_disposition=true,
            etag="\"v1-abc\"",
            cache_control="public, max-age=60",
            range=r,
          )
        }
        @http.RangeResult::None | @http.RangeResult::.. =>
          ctx.stream_file_response(
            stream=Some(make_stream(content)),
            total_size~,
            content_type="application/pdf",
            filename="年度报告 2026.pdf",
            inline_disposition=false,
            etag="\"v1-abc\"",
            cache_control="public, max-age=60",
          )
      }
    })
    .route(@http.Method::Head, "/files/report", ctx => {
      ctx.stream_file_response(
        stream=Some(make_stream(content)),
        total_size~,
        content_type="application/pdf",
        filename="report.pdf",
        etag="\"v1-abc\"",
      )
    })

  // 1. Full 200 download with RFC 5987 attachment filename
  let r200 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/files/report",
    ),
  )
  assert_eq(r200.status, 200)
  assert_eq(r200.headers.get("accept-ranges"), Some("bytes"))
  assert_eq(r200.headers.get("content-length"), Some("20"))
  assert_eq(r200.headers.get("x-content-type-options"), Some("nosniff"))
  assert_eq(r200.headers.get("etag"), Some("\"v1-abc\""))
  let disp = r200.headers.get("content-disposition").unwrap()
  assert_true(disp.has_prefix("attachment; "))
  assert_true(disp.contains("filename*=UTF-8''"))
  assert_eq(r200.body.read_all_bytes(), content)

  // 2. 206 Partial Content with inline preview
  let r206 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/files/report",
      headers=@http.Headers::Headers(entries=[("range", "bytes=5-14")]),
    ),
  )
  assert_eq(r206.status, 206)
  assert_eq(r206.headers.get("content-range"), Some("bytes 5-14/20"))
  assert_eq(r206.headers.get("content-length"), Some("10"))
  assert_eq(r206.headers.get("accept-ranges"), Some("bytes"))
  assert_true(
    r206.headers.get("content-disposition").unwrap().has_prefix("inline; "),
  )
  assert_eq(r206.body.read_all_bytes(), b"56789abcde")

  // 3. 416 Range Not Satisfiable cancels unused stream and sets Content-Range: bytes */20
  let r416 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/files/report",
      headers=@http.Headers::Headers(entries=[("range", "bytes=100-200")]),
    ),
  )
  assert_eq(r416.status, 416)
  assert_eq(r416.headers.get("content-range"), Some("bytes */20"))
  assert_eq(r416.headers.get("x-content-type-options"), Some("nosniff"))
  assert_eq(r416.body.read_all_bytes(), b"")
  assert_true(cancelled_reasons.contains("range_unsatisfiable"))

  // 4. 304 Not Modified on weak/strong If-None-Match (cancels stream)
  let r304 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/files/report",
      headers=@http.Headers::Headers(entries=[
        ("if-none-match", "\"other\", W/\"v1-abc\""),
      ]),
    ),
  )
  assert_eq(r304.status, 304)
  assert_eq(r304.headers.get("etag"), Some("\"v1-abc\""))
  assert_eq(r304.headers.get("cache-control"), Some("public, max-age=60"))
  assert_eq(r304.body.read_all_bytes(), b"")
  assert_true(cancelled_reasons.contains("not_modified"))

  // 5. HEAD request cancels stream and returns headers only
  let rhead = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Head,
      url="http://localhost/files/report",
    ),
  )
  assert_eq(rhead.status, 200)
  assert_eq(rhead.headers.get("content-length"), Some("20"))
  assert_eq(rhead.body.read_all_bytes(), b"")
  assert_true(cancelled_reasons.contains("head_request"))
}
