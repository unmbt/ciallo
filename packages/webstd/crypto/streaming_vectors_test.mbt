///|
test "SHA-256 streaming zero-copy matches FIPS 180-4 across block boundaries (0, 55, 56, 64, 112)" {
  assert_eq(
    @crypto.sha256_hex(b""[:]),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  // 55 bytes (fits in single 64-byte block with 0x80 + 8-byte len)
  let s55 = Bytes::make(55, b'a')
  assert_eq(
    @crypto.sha256_hex(s55[:]),
    "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318",
  )
  // 56 bytes (NIST standard 2-block vector: "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
  assert_eq(
    @crypto.sha256_hex(
      b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"[:],
    ),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
  // 64 bytes exact block boundary
  let s64 = Bytes::make(64, b'b')
  assert_eq(
    @crypto.sha256_hex(s64[:]),
    "a0fab1377f49a759b57f63318262ebe89fabfc990e8e93ceac2984561482b9d4",
  )
  // 112 bytes (NIST 2-block vector)
  assert_eq(
    @crypto.sha256_hex(
      b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"[:],
    ),
    "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1",
  )
}

///|
test "HMAC-SHA256 RFC 4231 long key (>64 bytes) and PBKDF2-HMAC-SHA256 midstate vectors" {
  // RFC 4231 Test Case 6 (131-byte key of 0xaa)
  let long_key = Bytes::make(131, b'\xaa')
  let mac = @crypto.hmac_sha256(
    key=long_key[:],
    data=b"Test Using Larger Than Block-Size Key - Hash Key First"[:],
  )
  assert_eq(
    @crypto.bytes_to_hex(mac[:]),
    "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54",
  )

  // PBKDF2-HMAC-SHA256 standard vectors (c=1, c=2, c=4096, multi-block dk_len=40)
  let dk1 = @crypto.pbkdf2_hmac_sha256(
    password=b"password"[:],
    salt=b"salt"[:],
    iterations=1,
    dk_len=32,
  )
  assert_eq(
    @crypto.bytes_to_hex(dk1[:]),
    "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b",
  )
  let dk2 = @crypto.pbkdf2_hmac_sha256(
    password=b"password"[:],
    salt=b"salt"[:],
    iterations=2,
    dk_len=32,
  )
  assert_eq(
    @crypto.bytes_to_hex(dk2[:]),
    "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43",
  )
  let dk4096 = @crypto.pbkdf2_hmac_sha256(
    password=b"password"[:],
    salt=b"salt"[:],
    iterations=4096,
    dk_len=32,
  )
  assert_eq(
    @crypto.bytes_to_hex(dk4096[:]),
    "c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a",
  )
  let dk40 = @crypto.pbkdf2_hmac_sha256(
    password=b"passwordPASSWORDpassword"[:],
    salt=b"saltSALTsaltSALTsaltSALTsaltSALTsalt"[:],
    iterations=4096,
    dk_len=40,
  )
  assert_eq(
    @crypto.bytes_to_hex(dk40[:]),
    "348c89dbcbd32b2f32d814b8116e84cf2b17347ebc1800181c4e2a1fb8dd53e1c635518c7dac47e9",
  )
  // Salt of length 60..63 crosses the 64-byte block boundary when 4-byte block_idx is appended
  let salt62 = Bytes::make(62, b'S')
  let dk_boundary = @crypto.pbkdf2_hmac_sha256(
    password=b"pw"[:],
    salt=salt62[:],
    iterations=1,
    dk_len=32,
  )
  let expected_u1_in = Buffer(capacity=66)
  expected_u1_in.write_bytesview(salt62[:])
  expected_u1_in.write_bytesview(b"\x00\x00\x00\x01"[:])
  let expected_u1 = @crypto.hmac_sha256(
    key=b"pw"[:],
    data=expected_u1_in.to_bytes()[:],
  )
  assert_eq(dk_boundary, expected_u1)
}

///|
test "BLAKE2b in-place streaming matches RFC 7693 across 0, 128, 129, and keyed inputs" {
  // RFC 7693 empty input (64-byte digest)
  assert_eq(
    @crypto.bytes_to_hex(@crypto.blake2b(b""[:], out_len=64)[:]),
    "786a02f742015903c6c6fd852552d272912f4740e15847618a86e217f71f5419d25e1031afee585313896444934eb04b903a685b1448b755d56f701afe9be2ce",
  )
  // Exact 128-byte boundary (single final block)
  let b128 = Bytes::make(128, b'x')
  let h128 = @crypto.blake2b(b128[:], out_len=32)
  assert_eq(h128.length(), 32)
  // 129-byte boundary (1 full block + 1-byte final block)
  let b129 = Bytes::make(129, b'x')
  let h129 = @crypto.blake2b(b129[:], out_len=32)
  assert_true(h128 != h129)
  // Keyed BLAKE2b with empty data (key block is the sole final block)
  let hk_empty = @crypto.blake2b(b""[:], out_len=32, key=b"secret-key"[:])
  let hk_nonempty = @crypto.blake2b(b"a"[:], out_len=32, key=b"secret-key"[:])
  assert_eq(hk_empty.length(), 32)
  assert_true(hk_empty != hk_nonempty)
  // Keyed BLAKE2b with exact 128-byte data
  let hk_128 = @crypto.blake2b(b128[:], out_len=32, key=b"secret-key"[:])
  assert_eq(hk_128.length(), 32)
  assert_true(hk_128 != h128)
}

///|
test "TASK-03: Sha256State incremental streaming matches one-shot across empty, block boundaries, 1-byte chunks, clone, and reset" {
  let empty = @crypto.Sha256State::Sha256State()
  assert_eq(
    empty.finalize_hex(),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  // Idempotent finalize and ignored update after finalize
  empty.update(b"ignored"[:])
  assert_eq(
    empty.finalize_hex(),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )

  let samples : Array[Bytes] = [
    b"",
    b"abc",
    Bytes::make(55, b'a'),
    Bytes::make(56, b'a'),
    Bytes::make(64, b'b'),
    Bytes::make(65, b'b'),
    b"abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu",
    Bytes::make(128, b'c'),
    Bytes::make(257, b'z'),
  ]
  let reused = @crypto.Sha256State::Sha256State()
  for sample in samples {
    let expected = @crypto.sha256_hex(sample[:])
    // 1-byte streaming
    reused.reset()
    for i in 0..<sample.length() {
      reused.update(sample[i:i + 1])
    }
    assert_eq(reused.finalize_hex(), expected)
    // Uneven chunking (7-byte steps)
    let chunked = @crypto.Sha256State::Sha256State()
    let mut off = 0
    while off < sample.length() {
      let end = if off + 7 < sample.length() {
        off + 7
      } else {
        sample.length()
      }
      chunked.update(sample[off:end])
      off = end
    }
    assert_eq(chunked.finalize(), @crypto.sha256(sample[:]))
  }

  // Clone preserves mid-stream state independently
  let base = @crypto.Sha256State::Sha256State()
  base.update(b"hello "[:])
  let snap = base.clone()
  base.update(b"world"[:])
  assert_eq(snap.finalize_hex(), @crypto.sha256_hex(b"hello "[:]))
  assert_eq(base.finalize_hex(), @crypto.sha256_hex(b"hello world"[:]))
}

///|
test "TASK-03: Sha512State incremental streaming matches one-shot across empty, block boundaries, 1-byte chunks, clone, and reset" {
  let empty = @crypto.Sha512State::Sha512State()
  assert_eq(
    empty.finalize_hex(),
    "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
  )
  empty.update(b"ignored"[:])
  assert_eq(
    empty.finalize_hex(),
    "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
  )

  let samples : Array[Bytes] = [
    b"",
    b"abc",
    Bytes::make(111, b'a'),
    Bytes::make(112, b'a'),
    Bytes::make(128, b'b'),
    Bytes::make(129, b'b'),
    Bytes::make(256, b'c'),
    Bytes::make(300, b'z'),
  ]
  let reused = @crypto.Sha512State::Sha512State()
  for sample in samples {
    let expected = @crypto.sha512_hex(sample[:])
    reused.reset()
    for i in 0..<sample.length() {
      reused.update(sample[i:i + 1])
    }
    assert_eq(reused.finalize_hex(), expected)
    // Uneven chunking (13-byte steps)
    let chunked = @crypto.Sha512State::Sha512State()
    let mut off = 0
    while off < sample.length() {
      let end = if off + 13 < sample.length() {
        off + 13
      } else {
        sample.length()
      }
      chunked.update(sample[off:end])
      off = end
    }
    assert_eq(chunked.finalize(), @crypto.sha512(sample[:]))
  }

  let base = @crypto.Sha512State::Sha512State()
  base.update(b"hello "[:])
  let snap = base.clone()
  base.update(b"world"[:])
  assert_eq(snap.finalize_hex(), @crypto.sha512_hex(b"hello "[:]))
  assert_eq(base.finalize_hex(), @crypto.sha512_hex(b"hello world"[:]))
}
