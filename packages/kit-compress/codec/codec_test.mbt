///|
test "CRC-32 and Adler-32 match standard check vectors" {
  assert_eq(@codec.crc32(b"123456789"[:]), 0xCBF43926U)
  assert_eq(@codec.adler32(b"Wikipedia"[:]), 0x11E60398U)
}

///|
test "gzip and zlib one-shot compress/decompress round-trip with significant compression ratio" {
  let sb = StringBuilder()
  for i in 0..<80 {
    sb.write_string(
      "{\"id\":\{i},\"name\":\"ciallo-compression-test\",\"ok\":true}\n",
    )
  }
  let raw = sb.to_string()
  let input = @codec.gzip_compress(b""[:])
  assert_eq(@codec.gzip_decompress(input[:]), b"")

  let raw_bytes : Array[Byte] = []
  for ch in raw {
    raw_bytes.push(ch.to_int().to_byte())
  }
  let payload = Bytes::from_array(raw_bytes)

  let gz = @codec.gzip_compress(payload[:])
  assert_true(gz.length() < payload.length() / 4)
  assert_eq(@codec.gzip_decompress(gz[:]), payload)

  let zl = @codec.zlib_compress(payload[:])
  assert_true(zl.length() < payload.length() / 4)
  assert_eq(@codec.zlib_decompress(zl[:]), payload)
}

///|
test "GzipStreamEncoder and ZlibStreamEncoder incremental chunk sync-flush round-trip" {
  let chunks : Array[Bytes] = [
    b"event: message\ndata: {\"step\":1,\"text\":\"hello world hello world\"}\n\n",
    b"event: message\ndata: {\"step\":2,\"text\":\"hello world hello world\"}\n\n",
    b"event: done\ndata: {}\n\n",
  ]
  let gz_enc = @codec.GzipStreamEncoder::GzipStreamEncoder()
  let gz_buf = Buffer()
  for c in chunks {
    let part = gz_enc.push(c[:])
    assert_true(!part.is_empty())
    gz_buf.write_bytesview(part[:])
  }
  gz_buf.write_bytesview(gz_enc.finish()[:])

  let expected_buf = Buffer()
  for c in chunks {
    expected_buf.write_bytesview(c[:])
  }
  let expected = expected_buf.to_bytes()
  assert_eq(@codec.gzip_decompress(gz_buf.to_bytes()[:]), expected)

  let zl_enc = @codec.ZlibStreamEncoder::ZlibStreamEncoder()
  let zl_buf = Buffer()
  for c in chunks {
    zl_buf.write_bytesview(zl_enc.push(c[:])[:])
  }
  zl_buf.write_bytesview(zl_enc.finish()[:])
  assert_eq(@codec.zlib_decompress(zl_buf.to_bytes()[:]), expected)
}

///|
test "inflate rejects invalid zlib CINFO/FDICT and gzip reserved flags or bad FHCRC" {
  // zlib CINFO = 8 (>7): cmf = 0x88, flg chosen so (0x88 << 8 | flg) % 31 == 0 -> flg = 0x1E (34846 % 31 == 0)
  let bad_cinfo = Some(
    @codec.zlib_decompress(b"\x88\x1e\x03\x00\x00\x00\x00\x01"[:]),
  ) catch {
    _ => None
  }
  assert_true(bad_cinfo is None)

  // zlib FDICT = 1 (0x20): cmf = 0x78, flg = 0xBB ((0x78BB) % 31 == 0)
  let bad_fdict = Some(
    @codec.zlib_decompress(
      b"\x78\xbb\x00\x00\x00\x00\x03\x00\x00\x00\x00\x01"[:],
    ),
  ) catch {
    _ => None
  }
  assert_true(bad_fdict is None)

  // gzip with reserved flag bit (0x20)
  let valid_gz = @codec.gzip_compress(b"hello"[:])
  let bad_flg_arr = valid_gz.to_array()
  bad_flg_arr[3] = b'\x20'
  let bad_flg = Some(@codec.gzip_decompress(Bytes::from_array(bad_flg_arr)[:])) catch {
    _ => None
  }
  assert_true(bad_flg is None)

  // gzip with FHCRC flag (0x02) and wrong 2-byte header CRC
  let fhcrc_buf = Buffer()
  fhcrc_buf.write_bytesview(valid_gz[:3])
  fhcrc_buf.write_byte(b'\x02')
  fhcrc_buf.write_bytesview(valid_gz[4:10])
  fhcrc_buf.write_byte(b'\x00')
  fhcrc_buf.write_byte(b'\x00')
  fhcrc_buf.write_bytesview(valid_gz[10:])
  let bad_fhcrc = Some(@codec.gzip_decompress(fhcrc_buf.to_bytes()[:])) catch {
    _ => None
  }
  assert_true(bad_fhcrc is None)

  // gzip with valid FHCRC succeeds
  let h_prefix = Buffer()
  h_prefix.write_bytesview(valid_gz[:3])
  h_prefix.write_byte(b'\x02')
  h_prefix.write_bytesview(valid_gz[4:10])
  let hcrc = @codec.crc32(h_prefix.to_bytes()[:]) & 0xFFFFU
  let ok_fhcrc = Buffer()
  ok_fhcrc.write_bytesview(h_prefix.to_bytes()[:])
  ok_fhcrc.write_byte((hcrc & 0xFFU).to_byte())
  ok_fhcrc.write_byte(((hcrc >> 8) & 0xFFU).to_byte())
  ok_fhcrc.write_bytesview(valid_gz[10:])
  assert_eq(@codec.gzip_decompress(ok_fhcrc.to_bytes()[:]), b"hello")
}

///|
test "GzipStreamEncoder and ZlibStreamEncoder reuse LZ77 sliding window across chunks and >64KiB slide boundaries" {
  let gz_enc = @codec.GzipStreamEncoder::GzipStreamEncoder()
  let zl_enc = @codec.ZlibStreamEncoder::ZlibStreamEncoder()
  let gz_out = Buffer()
  let zl_out = Buffer()
  let expected = Buffer()

  // Push 40 chunks of 2 KiB each (= 80 KiB total > 64 KiB window buffer, forcing window slide)
  // with repeated JSON lines so cross-chunk LZ77 dictionary achieves high compression ratio.
  let line = b"{\"event\":\"metric\",\"service\":\"ciallo-gateway\",\"status\":200,\"latency_us\":142}\n"
  let chunk_buf = Buffer()
  for _ in 0..<28 {
    chunk_buf.write_bytesview(line[:])
  }
  let chunk = chunk_buf.to_bytes()
  let mut first_chunk_compressed_len = 0
  let mut later_chunk_compressed_len = 0
  for i in 0..<40 {
    expected.write_bytesview(chunk[:])
    let g_frag = gz_enc.push(chunk[:])
    if i == 0 {
      first_chunk_compressed_len = g_frag.length()
    } else if i == 10 {
      later_chunk_compressed_len = g_frag.length()
    }
    gz_out.write_bytesview(g_frag[:])
    let z_frag = zl_enc.push(chunk[:])
    zl_out.write_bytesview(z_frag[:])
  }
  gz_out.write_bytesview(gz_enc.finish()[:])
  zl_out.write_bytesview(zl_enc.finish()[:])

  let full_expected = expected.to_bytes()
  assert_true(full_expected.length() > 70000)
  // Cross-chunk dictionary compression should compress repeated chunks heavily
  assert_true(later_chunk_compressed_len < chunk.length() / 10)
  assert_true(first_chunk_compressed_len < chunk.length() / 5)

  assert_eq(@codec.gzip_decompress(gz_out.to_bytes()[:]), full_expected)
  assert_eq(@codec.zlib_decompress(zl_out.to_bytes()[:]), full_expected)
}
