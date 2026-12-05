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
