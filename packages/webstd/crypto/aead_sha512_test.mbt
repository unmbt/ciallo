///|
fn hex_to_bytes_test(hex : String) -> Bytes {
  let out : Array[Byte] = []
  let len = hex.length()
  let mut i = 0
  while i + 1 < len {
    let hi = hex.code_unit_at(i).to_int()
    let lo = hex.code_unit_at(i + 1).to_int()
    let hv = if hi >= 48 && hi <= 57 {
      hi - 48
    } else if hi >= 97 && hi <= 102 {
      hi - 87
    } else {
      hi - 55
    }
    let lv = if lo >= 48 && lo <= 57 {
      lo - 48
    } else if lo >= 97 && lo <= 102 {
      lo - 87
    } else {
      lo - 55
    }
    out.push(((hv << 4) | lv).to_byte())
    i = i + 2
  }
  Bytes::from_array(out)
}

///|
test "RFC 8439 Poly1305 section 2.5.2 vector" {
  let key = hex_to_bytes_test(
    "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b",
  )
  let msg = b"Cryptographic Forum Research Group"
  let mac = @crypto.poly1305_mac(key=key[:], data=msg[:])
  assert_eq(@crypto.bytes_to_hex(mac[:]), "a8061dc1305136c6c22b8baf0c0127a9")
}

///|
test "RFC 8439 ChaCha20-Poly1305 section 2.8.2 AEAD vector and tamper rejection" {
  let key = hex_to_bytes_test(
    "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f",
  )
  let nonce = hex_to_bytes_test("070000004041424344454647")
  let aad = hex_to_bytes_test("50515253c0c1c2c3c4c5c6c7")
  let plaintext = b"Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
  let encrypted = @crypto.chacha20_poly1305_encrypt(
    key=key[:],
    nonce=nonce[:],
    aad=aad[:],
    plaintext=plaintext[:],
  )
  let expected_ct = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116"
  let expected_tag = "1ae10b594f09e26a7e902ecbd0600691"
  assert_eq(@crypto.bytes_to_hex(encrypted[:]), expected_ct + expected_tag)

  let opened = @crypto.chacha20_poly1305_decrypt(
    key=key[:],
    nonce=nonce[:],
    aad=aad[:],
    ciphertext_and_tag=encrypted[:],
  )
  assert_eq(opened, plaintext)

  // Tampered AAD must raise AuthenticationFailed
  let mut failed = false
  ignore(
    @crypto.chacha20_poly1305_decrypt(
      key=key[:],
      nonce=nonce[:],
      aad=b"wrong-aad"[:],
      ciphertext_and_tag=encrypted[:],
    ),
  ) catch {
    @crypto.CryptoError::AuthenticationFailed => failed = true
    _ => ()
  }
  assert_true(failed)
}

///|
test "FIPS 180-4 SHA-512 official test vectors" {
  assert_eq(
    @crypto.sha512_hex(b""[:]),
    "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e",
  )
  assert_eq(
    @crypto.sha512_hex(b"abc"[:]),
    "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f",
  )
}

///|
test "Poly1305State streaming matches one-shot across chunk boundaries and modular reduction edges" {
  let key = hex_to_bytes_test(
    "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b",
  )
  let msg = b"Cryptographic Forum Research Group"
  let expected = "a8061dc1305136c6c22b8baf0c0127a9"

  // Feed 1 byte at a time
  let s1 = @crypto.Poly1305State::Poly1305State(key=key[:])
  for i in 0..<msg.length() {
    s1.update(msg[i:i + 1])
  }
  let tag1 = s1.finalize()
  assert_eq(@crypto.bytes_to_hex(tag1[:]), expected)
  // Post-finalize update() is a no-op and finalize() is idempotent
  s1.update(b"ignored-after-finalize"[:])
  assert_eq(s1.finalize(), tag1)

  // Feed odd chunk sizes (3, 13, 17, remainder)
  let s2 = @crypto.Poly1305State::Poly1305State(key=key[:])
  s2.update(msg[:3])
  s2.update(msg[3:16])
  s2.update(msg[16:33])
  s2.update(msg[33:])
  assert_eq(@crypto.bytes_to_hex(s2.finalize()[:]), expected)

  // Empty message => tag equals s (second 16 bytes of key)
  let empty_tag = @crypto.poly1305_mac(key=key[:], data=b""[:])
  assert_eq(
    @crypto.bytes_to_hex(empty_tag[:]),
    "0103808afb0db2fd4abff6af4149f51b",
  )

  // Edge case: r = 1, s = 0, block with all 0xFF bytes exercises carry + conditional mod (2^130 - 5) reduction
  let edge_key = hex_to_bytes_test(
    "0100000000000000000000000000000000000000000000000000000000000000",
  )
  let ff_16 = Bytes::make(16, b'\xFF')
  // n = 2^128 + (2^128 - 1) = 2^129 - 1; (2^129 - 1) * 1 mod (2^130 - 5) = 2^129 - 1; low 128 bits = 0xFF * 16
  let edge_tag = @crypto.poly1305_mac(key=edge_key[:], data=ff_16[:])
  assert_eq(edge_tag, ff_16)

  // Two 16-byte all-0xFF blocks with r=1: ((2^129 - 1) + (2^129 - 1)) = 2^130 - 2 = (2^130 - 5) + 3 => 3 mod p
  let ff_32 = Bytes::make(32, b'\xFF')
  let wrap_tag = @crypto.poly1305_mac(key=edge_key[:], data=ff_32[:])
  assert_eq(
    @crypto.bytes_to_hex(wrap_tag[:]),
    "03000000000000000000000000000000",
  )

  // Multi-block ChaCha20-Poly1305 roundtrip (4 KiB payload + unaligned AAD)
  let big_key = Bytes::make(32, b'\x42')
  let big_nonce = Bytes::make(12, b'\x09')
  let big_aad = b"unaligned-aad-header-19"
  let big_pt = Bytes::make(4111, b'\xAB')
  let encrypted_payload = @crypto.chacha20_poly1305_encrypt(
    key=big_key[:],
    nonce=big_nonce[:],
    aad=big_aad[:],
    plaintext=big_pt[:],
  )
  let opened = @crypto.chacha20_poly1305_decrypt(
    key=big_key[:],
    nonce=big_nonce[:],
    aad=big_aad[:],
    ciphertext_and_tag=encrypted_payload[:],
  )
  assert_eq(opened, big_pt)
}
