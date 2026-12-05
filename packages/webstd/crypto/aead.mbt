///|
fn bytes_le_to_bigint(data : BytesView) -> BigInt {
  let len = data.length()
  if len == 0 {
    return BigInt::from_int(0)
  }
  let be : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  for i in 0..<len {
    be[len - 1 - i] = data[i]
  }
  BigInt::from_octets(Bytes::from_array(be)[:])
}

///|
fn bigint_to_bytes_le(v : BigInt, length : Int32) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(length, b'\x00')
  let mut cur = v
  let mask = BigInt::from_int(0xFF)
  for i in 0..<length {
    out[i] = (cur & mask).to_int().to_byte()
    cur = cur >> 8
  }
  Bytes::from_array(out)
}

///|
/// RFC 8439 §2.5 Poly1305 one-time authenticator (32-byte key -> 16-byte MAC).
pub fn poly1305_mac(
  key~ : BytesView,
  data~ : BytesView,
) -> Bytes raise CryptoError {
  if key.length() != 32 {
    raise CryptoError::InvalidKeyLength(expected=32, actual=key.length())
  }
  // Clamp r (first 16 bytes) per RFC 8439 §2.5
  let r_bytes : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  for i in 0..<16 {
    r_bytes[i] = key[i]
  }
  r_bytes[3] = (r_bytes[3].to_int() & 15).to_byte()
  r_bytes[7] = (r_bytes[7].to_int() & 15).to_byte()
  r_bytes[11] = (r_bytes[11].to_int() & 15).to_byte()
  r_bytes[15] = (r_bytes[15].to_int() & 15).to_byte()
  r_bytes[4] = (r_bytes[4].to_int() & 252).to_byte()
  r_bytes[8] = (r_bytes[8].to_int() & 252).to_byte()
  r_bytes[12] = (r_bytes[12].to_int() & 252).to_byte()

  let r = bytes_le_to_bigint(Bytes::from_array(r_bytes)[:])
  let s = bytes_le_to_bigint(key[16:32])
  // p = 2^130 - 5
  let p = (BigInt::from_int(1) << 130) - BigInt::from_int(5)

  let mut acc = BigInt::from_int(0)
  let len = data.length()
  let mut offset = 0
  while offset < len {
    let chunk_len = if len - offset < 16 { len - offset } else { 16 }
    let block : FixedArray[Byte] = FixedArray::make(chunk_len + 1, b'\x00')
    for j in 0..<chunk_len {
      block[j] = data[offset + j]
    }
    block[chunk_len] = b'\x01'
    let n = bytes_le_to_bigint(Bytes::from_array(block)[:])
    acc = (acc + n) * r % p
    offset = offset + chunk_len
  }
  let tag_int = acc + s
  bigint_to_bytes_le(tag_int, 16)
}

///|
fn write_pad16(buf : Buffer, len : Int32) -> Unit {
  let rem = len % 16
  if rem != 0 {
    for _i in 0..<(16 - rem) {
      buf.write_byte(b'\x00')
    }
  }
}

///|
fn write_le64(buf : Buffer, v : UInt64) -> Unit {
  for i in 0..<8 {
    buf.write_byte(((v >> (i * 8)) & 0xFFUL).to_byte())
  }
}

///|
fn build_aead_mac_data(aad : BytesView, ciphertext : BytesView) -> Bytes {
  let buf = Buffer(capacity=aad.length() + ciphertext.length() + 48)
  buf.write_bytesview(aad)
  write_pad16(buf, aad.length())
  buf.write_bytesview(ciphertext)
  write_pad16(buf, ciphertext.length())
  write_le64(buf, aad.length().to_uint64())
  write_le64(buf, ciphertext.length().to_uint64())
  buf.to_bytes()
}

///|
let zero_32 : Bytes = Bytes::make(32, b'\x00')

///|
/// RFC 8439 §2.8 AEAD_CHACHA20_POLY1305 encryption.
/// Returns `ciphertext || 16-byte authentication tag`.
pub fn chacha20_poly1305_encrypt(
  key~ : BytesView,
  nonce~ : BytesView,
  aad~ : BytesView = b""[:],
  plaintext~ : BytesView,
) -> Bytes raise CryptoError {
  if key.length() != 32 {
    raise CryptoError::InvalidKeyLength(expected=32, actual=key.length())
  }
  if nonce.length() != 12 {
    raise CryptoError::InvalidNonceLength(expected=12, actual=nonce.length())
  }
  let poly_key = chacha20_xor(key~, nonce~, counter=0U, data=zero_32[:])
  let ciphertext = chacha20_xor(key~, nonce~, counter=1U, data=plaintext)
  let mac_data = build_aead_mac_data(aad, ciphertext[:])
  let tag = poly1305_mac(key=poly_key[:], data=mac_data[:])
  let out = Buffer(capacity=ciphertext.length() + 16)
  out.write_bytesview(ciphertext[:])
  out.write_bytesview(tag[:])
  out.to_bytes()
}

///|
/// RFC 8439 §2.8 AEAD_CHACHA20_POLY1305 decryption and constant-time tag verification.
/// Expects `ciphertext || 16-byte authentication tag`.
pub fn chacha20_poly1305_decrypt(
  key~ : BytesView,
  nonce~ : BytesView,
  aad~ : BytesView = b""[:],
  ciphertext_and_tag~ : BytesView,
) -> Bytes raise CryptoError {
  if key.length() != 32 {
    raise CryptoError::InvalidKeyLength(expected=32, actual=key.length())
  }
  if nonce.length() != 12 {
    raise CryptoError::InvalidNonceLength(expected=12, actual=nonce.length())
  }
  if ciphertext_and_tag.length() < 16 {
    raise CryptoError::AuthenticationFailed
  }
  let ct_len = ciphertext_and_tag.length() - 16
  let ciphertext = ciphertext_and_tag[:ct_len]
  let tag = ciphertext_and_tag[ct_len:]
  let poly_key = chacha20_xor(key~, nonce~, counter=0U, data=zero_32[:])
  let mac_data = build_aead_mac_data(aad, ciphertext)
  let expected_tag = poly1305_mac(key=poly_key[:], data=mac_data[:])
  if !constant_time_equal(tag, expected_tag[:]) {
    raise CryptoError::AuthenticationFailed
  }
  chacha20_xor(key~, nonce~, counter=1U, data=ciphertext)
}
