///|
test "FormData urlencoded round-trip" {
  let fd = @http.FormData::FormData()
  fd.append_text("name", "ciallo world")
  fd.append_text("tag", "a")
  fd.append_text("tag", "b+c")
  let encoded = fd.encode_urlencoded()
  let decoded = @http.FormData::parse_urlencoded(encoded)
  assert_eq(decoded.get_text("name"), Some("ciallo world"))
  assert_eq(decoded.get_all("tag"), [
    @http.FormEntry::Text("a"),
    @http.FormEntry::Text("b+c"),
  ])
}

///|
test "FormData multipart text and file round-trip" {
  let fd = @http.FormData::FormData()
  fd.append_text("title", "hello")
  fd.append_file(
    "avatar",
    filename="pic.bin",
    content_type="application/octet-stream",
    bytes=b"\x01\x02\x03\x04",
  )
  let (ct, body) = fd.encode_multipart(boundary="cialloTestBoundary")
  let parsed = @http.FormData::parse_multipart(ct, body[:])
  assert_eq(parsed.get_text("title"), Some("hello"))
  assert_eq(
    parsed.get("avatar"),
    Some(
      @http.FormEntry::File(
        filename="pic.bin",
        content_type="application/octet-stream",
        bytes=b"\x01\x02\x03\x04",
      ),
    ),
  )
}

///|
test "TransformStream sync chunk pipeline and WsMessage primitives" {
  let ts = @http.TransformStream::TransformStream(transform=chunk => [chunk], flush=() => {
    [b"!"]
  })
  let out = ts.process_chunks([b"hi", b""])
  assert_eq(out, [b"hi", b"!"])
  assert_eq(@http.WsCloseCode::from_code(1000), @http.WsCloseCode::Normal)
  assert_eq(@http.WsCloseCode::Normal.code(), 1000)
  let msg = @http.WsMessage::Close(
    code=@http.WsCloseCode::GoingAway,
    reason="bye",
  )
  assert_eq(
    msg,
    @http.WsMessage::Close(code=@http.WsCloseCode::GoingAway, reason="bye"),
  )
}

///|
test "FormData avoids boundary collision, enforces max_parts/headers, and decodes RFC 5987 filename*" {
  // Payload containing the default boundary literal must auto-adjust boundary and round-trip cleanly
  let fd = @http.FormData::FormData()
  let tricky = "before --\u{2d}---cialloFormBoundary7MA4YWxkTrZu0gW after"
  fd.append_text("payload", tricky)
  let (ct, body) = fd.encode_multipart()
  assert_false(ct.has_suffix("boundary=----cialloFormBoundary7MA4YWxkTrZu0gW"))
  let parsed = @http.FormData::parse_multipart(ct, body[:])
  assert_eq(parsed.get_text("payload"), Some(tricky))

  // RFC 5987 filename*=UTF-8''... decoding
  let raw_mp = b"--bnd\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"fallback.txt\"; filename*=UTF-8''%E4%B8%AD%E6%96%87.txt\r\nContent-Type: text/plain\r\n\r\nhi\r\n--bnd--\r\n"
  let parsed_ext = @http.FormData::parse_multipart(
    "multipart/form-data; boundary=bnd",
    raw_mp[:],
  )
  assert_eq(
    parsed_ext.get("doc"),
    Some(
      @http.FormEntry::File(
        filename="中文.txt",
        content_type="text/plain",
        bytes=b"hi",
      ),
    ),
  )

  // max_parts enforcement
  let many = @http.FormData::FormData()
  many.append_text("a", "1")
  many.append_text("b", "2")
  let (ct2, body2) = many.encode_multipart()
  try
    ignore(@http.FormData::parse_multipart(ct2, body2[:], max_parts=1))
  catch {
    @http.StreamError::PayloadTooLarge(1L) => ()
    other => fail("expected PayloadTooLarge(1), got \{Repr(other)}")
  } noraise {
    _ => fail("expected PayloadTooLarge for max_parts")
  }

  // Quoted semicolon in filename MUST NOT allow filename* parameter injection
  let inj_mp = b"--b\r\nContent-Disposition: form-data; name=\"f\"; filename=\"ok.txt; filename*=UTF-8''evil.sh\"\r\nContent-Type: text/plain\r\n\r\nhello\r\n--b--\r\n"
  let parsed_inj = @http.FormData::parse_multipart(
    "multipart/form-data; boundary=b",
    inj_mp[:],
  )
  assert_eq(
    parsed_inj.get("f"),
    Some(
      @http.FormEntry::File(
        filename="ok.txt; filename*=UTF-8''evil.sh",
        content_type="text/plain",
        bytes=b"hello",
      ),
    ),
  )
}
