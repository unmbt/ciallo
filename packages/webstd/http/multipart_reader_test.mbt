///|
fn split_into_fixed_chunks(data : Bytes, size : Int32) -> Array[Bytes] {
  let out : Array[Bytes] = []
  let mut i = 0
  while i < data.length() {
    let end = if i + size < data.length() { i + size } else { data.length() }
    out.push(data[i:end].to_owned())
    i = end
  }
  out
}

///|
test "sanitize_filename strips traversal, control chars, and reserved characters" {
  assert_eq(@http.sanitize_filename("../../etc/passwd"), "passwd")
  assert_eq(
    @http.sanitize_filename("C:\\Users\\alice\\evil<file>.txt"),
    "evil_file_.txt",
  )
  assert_eq(@http.sanitize_filename(".."), "upload")
  assert_eq(@http.sanitize_filename("."), "upload")
  assert_eq(@http.sanitize_filename("dir/"), "upload")
  assert_eq(@http.sanitize_filename("ok-report_2026.pdf"), "ok-report_2026.pdf")
}

///|
test "FormData::parse_multipart supports quoted semicolon boundary and embedded --boundary in body" {
  let ct = "multipart/form-data; boundary=\"a;b\""
  let raw = "--a;b\r\nContent-Disposition: form-data; name=\"doc\"\r\n\r\nhello --a;b inline not a boundary\r\nsecond line\r\n--a;b--\r\n"
  let fd = @http.FormData::parse_multipart(ct, @utf8.encode(raw)[:])
  assert_eq(
    fd.get_text("doc"),
    Some("hello --a;b inline not a boundary\r\nsecond line"),
  )
}

///|
async test "MultipartReader streams parts across 1-byte chunks with RFC 5987 filename and safe_filename" {
  let payload = "preamble ignored\r\n--bnd-123\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nHello World\r\n--bnd-123\r\nContent-Disposition: form-data; name=\"upload\"; filename=\"../../evil.bin\"; filename*=UTF-8''..%2F..%2F%E6%B5%8B%E8%AF%95.txt\r\nContent-Type: text/plain\r\n\r\ninline --bnd-123 data\r\n--bnd-123-not-closing\r\nfinal line\r\n--bnd-123--\r\n"
  let bytes = @utf8.encode(payload)
  // Feed 1 byte at a time to stress boundary split detection
  let stream = @http.ByteStream::from_chunks(split_into_fixed_chunks(bytes, 1))
  let reader = @http.MultipartReader::from_stream(
    "multipart/form-data; boundary=bnd-123", stream,
  )

  guard reader.next_part() is Some(p1) else { fail("expected first part") }
  assert_eq(p1.name, "title")
  assert_eq(p1.filename, None)
  assert_eq(p1.read_all_text(), "Hello World")

  guard reader.next_part() is Some(p2) else { fail("expected second part") }
  assert_eq(p2.name, "upload")
  assert_eq(p2.content_type, "text/plain")
  assert_eq(p2.safe_filename, Some("测试.txt"))
  assert_eq(
    p2.read_all_text(),
    "inline --bnd-123 data\r\n--bnd-123-not-closing\r\nfinal line",
  )

  assert_true(reader.next_part() is None)
}

///|
async test "MultipartReader auto-drains skipped parts and enforces max_part_bytes with upstream cancel" {
  let fd = @http.FormData::FormData()
  fd.append_text("skip_me", "0123456789abcdef")
  fd.append_file(
    "big",
    filename="huge.bin",
    content_type="application/octet-stream",
    bytes=Bytes::make(128, b'X'),
  )
  let (ct, encoded) = fd.encode_multipart(boundary="test-stream-bnd")
  let cancelled : Ref[Bool] = { val: false, }
  let inner = @http.ByteStream::from_chunks(
    split_into_fixed_chunks(encoded, 13),
  )
  let tracked = @http.ByteStream::ByteStream(next_chunk=inner.next_chunk, cancel=r => {
    cancelled.val = true
    (inner.cancel)(r)
  })
  let reader = @http.MultipartReader::from_stream(
    ct,
    tracked,
    limits=@http.MultipartLimits::MultipartLimits(max_part_bytes=64L),
  )
  // Skip reading part 1 entirely; next_part must auto-drain it and yield part 2
  guard reader.next_part() is Some(p1) else { fail("expected part 1") }
  assert_eq(p1.name, "skip_me")

  guard reader.next_part() is Some(p2) else { fail("expected part 2") }
  assert_eq(p2.name, "big")
  let exceeded = try {
    ignore(p2.read_all_bytes())
    false
  } catch {
    @http.StreamError::PayloadTooLarge(limit) => limit == 64L
    _ => false
  }
  assert_true(exceeded)
  assert_true(cancelled.val)
}

///|
async test "MultipartReader enforces LWS cap, single-chunk preamble limit, LF/empty headers, and upstream cleanup" {
  // 1. Single-chunk preamble exceeding max_preamble_bytes must raise PayloadTooLarge
  let big_preamble = "012345678901234567890123456789\r\n--bnd\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nhi\r\n--bnd--\r\n"
  let r_pre = @http.MultipartReader::from_body(
    "multipart/form-data; boundary=bnd",
    @http.Body::Text(big_preamble),
    limits=@http.MultipartLimits::MultipartLimits(max_preamble_bytes=10),
  )
  let pre_rejected = try {
    ignore(r_pre.next_part())
    false
  } catch {
    @http.StreamError::PayloadTooLarge(_) => true
    _ => false
  }
  assert_true(pre_rejected)

  // 2. Excessive LWS padding after --bnd inside part body is treated as data (bounded by max_part_bytes)
  let spaces = String::make(200, ' ')
  let lws_body = "--bnd\r\nContent-Disposition: form-data; name=\"x\"\r\n\r\n\r\n--bnd\{spaces}\r\n--bnd--\r\n"
  let r_lws = @http.MultipartReader::from_body(
    "multipart/form-data; boundary=bnd",
    @http.Body::Text(lws_body),
    limits=@http.MultipartLimits::MultipartLimits(max_part_bytes=64L),
  )
  guard r_lws.next_part() is Some(lws_part) else { fail("expected lws part") }
  let lws_rejected = try {
    ignore(lws_part.read_all_bytes())
    false
  } catch {
    @http.StreamError::PayloadTooLarge(_) => true
    _ => false
  }
  assert_true(lws_rejected)

  // 3. LF-only headers and empty headers parse cleanly, and upstream cleanup runs on Finished
  let cleaned : Ref[Bool] = { val: false, }
  let lf_payload = "--bnd\nContent-Disposition: form-data; name=\"lf\"\n\nhello-lf\n--bnd\r\n\r\nempty-hdr-body\r\n--bnd--\r\nTRAILING"
  let stream = @http.ByteStream::from_chunks([@utf8.encode(lf_payload)]).with_cleanup(() => {
      cleaned.val = true
    },
  )
  let r_lf = @http.MultipartReader::from_stream(
    "multipart/form-data; boundary=bnd", stream,
  )
  guard r_lf.next_part() is Some(p1) else { fail("expected lf part") }
  assert_eq(p1.name, "lf")
  assert_eq(p1.read_all_text(), "hello-lf")
  guard r_lf.next_part() is Some(p2) else { fail("expected empty-header part") }
  assert_eq(p2.name, "")
  assert_eq(p2.read_all_text(), "empty-hdr-body")
  assert_true(r_lf.next_part() is None)
  assert_true(cleaned.val)
}

///|
async test "MultipartReader Preamble compact does not treat mid-line --boundary as opening boundary" {
  // c1 length = 17, dlen = 5 ("--bnd"), keep = dlen + 2 = 7 -> "--bnd\r\n" is the exact last 7 bytes.
  // Iteration 1 skips mid-line "--bnd" at idx 10 (prev byte '0' != '\n'), then drops "1234567890"
  // and compacts "--bnd\r\n" to idx 0; reader must not treat it as an opening boundary.
  let c1 = @utf8.encode("1234567890--bnd\r\n")
  let c2 = @utf8.encode(
    "Content-Disposition: form-data; name=\"fake\"\r\n\r\nFAKE\r\n--bnd\r\nContent-Disposition: form-data; name=\"real\"\r\n\r\nREAL\r\n--bnd--\r\n",
  )
  let stream = @http.ByteStream::from_chunks([c1, c2])
  let reader = @http.MultipartReader::from_stream(
    "multipart/form-data; boundary=bnd", stream,
  )
  guard reader.next_part() is Some(part) else { fail("expected real part") }
  assert_eq(part.name, "real")
  assert_eq(part.read_all_text(), "REAL")
  assert_true(reader.next_part() is None)
}
