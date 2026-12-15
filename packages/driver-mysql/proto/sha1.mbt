///|
/// Pure MoonBit FIPS 180-4 SHA-1 and MySQL authentication scramble algorithms
/// (`mysql_native_password` for MySQL 5.7+ and `caching_sha2_password` for MySQL 8.0+).

///|
fn rotl32(x : UInt32, n : Int32) -> UInt32 {
  (x << n) | (x >> (32 - n))
}

///|
/// Computes the 20-byte SHA-1 digest (used exclusively for MySQL `mysql_native_password` wire auth).
pub fn sha1(data : BytesView) -> Bytes {
  let msg_len = data.length()
  let bit_len : UInt64 = msg_len.to_uint64() * 8UL
  // Padded length: msg_len + 1 (0x80) + zeros + 8 (64-bit big-endian bit length), multiple of 64
  let rem = (msg_len + 9) % 64
  let pad_zeros = if rem == 0 { 0 } else { 64 - rem }
  let total_len = msg_len + 1 + pad_zeros + 8
  let padded : FixedArray[Byte] = FixedArray::make(total_len, b'\x00')
  for i in 0..<msg_len {
    padded[i] = data[i]
  }
  padded[msg_len] = b'\x80'
  for i in 0..<8 {
    let shift = (7 - i) * 8
    padded[total_len - 8 + i] = ((bit_len >> shift) & 0xFFUL).to_byte()
  }

  let mut h0 : UInt32 = 0x67452301U
  let mut h1 : UInt32 = 0xEFCDAB89U
  let mut h2 : UInt32 = 0x98BADCFEU
  let mut h3 : UInt32 = 0x10325476U
  let mut h4 : UInt32 = 0xC3D2E1F0U

  let w : FixedArray[UInt32] = FixedArray::make(80, 0U)
  let mut offset = 0
  while offset < total_len {
    for i in 0..<16 {
      let b0 = padded[offset + i * 4].to_uint()
      let b1 = padded[offset + i * 4 + 1].to_uint()
      let b2 = padded[offset + i * 4 + 2].to_uint()
      let b3 = padded[offset + i * 4 + 3].to_uint()
      w[i] = (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }
    for i in 16..<80 {
      w[i] = rotl32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)
    }
    let mut a = h0
    let mut b = h1
    let mut c = h2
    let mut d = h3
    let mut e = h4
    for i in 0..<80 {
      let (f, k) : (UInt32, UInt32) = if i < 20 {
        ((b & c) | (b.lnot() & d), 0x5A827999U)
      } else if i < 40 {
        (b ^ c ^ d, 0x6ED9EBA1U)
      } else if i < 60 {
        ((b & c) | (b & d) | (c & d), 0x8F1BBCDCU)
      } else {
        (b ^ c ^ d, 0xCA62C1D6U)
      }
      let temp = rotl32(a, 5) + f + e + k + w[i]
      e = d
      d = c
      c = rotl32(b, 30)
      b = a
      a = temp
    }
    h0 = h0 + a
    h1 = h1 + b
    h2 = h2 + c
    h3 = h3 + d
    h4 = h4 + e
    offset += 64
  }

  let out = Buffer(capacity=20)
  for h in [h0, h1, h2, h3, h4] {
    out.write_byte(((h >> 24) & 0xFFU).to_byte())
    out.write_byte(((h >> 16) & 0xFFU).to_byte())
    out.write_byte(((h >> 8) & 0xFFU).to_byte())
    out.write_byte((h & 0xFFU).to_byte())
  }
  out.to_bytes()
}

///|
/// Computes `mysql_native_password` auth response:
/// `SHA1(password) XOR SHA1(scramble || SHA1(SHA1(password)))` (or empty bytes if password is empty).
pub fn mysql_native_password(password : String, scramble : BytesView) -> Bytes {
  if password.is_empty() {
    return b""
  }
  let pw_bytes = @utf8.encode(password)
  let stage1 = sha1(pw_bytes[:])
  let stage2 = sha1(stage1[:])
  let seed_len = if scramble.length() > 20 { 20 } else { scramble.length() }
  let combined = Buffer(capacity=seed_len + 20)
  combined.write_bytesview(scramble[:seed_len])
  combined.write_bytesview(stage2[:])
  let mask = sha1(combined.to_bytes()[:])
  Bytes::makei(20, i => (stage1[i].to_int() ^ mask[i].to_int()).to_byte())
}

///|
/// Computes MySQL 8.0 `caching_sha2_password` fast-auth scramble:
/// `XOR(SHA256(password), SHA256(SHA256(SHA256(password)) || scramble))` (or empty bytes if password is empty).
pub fn caching_sha2_password(password : String, scramble : BytesView) -> Bytes {
  if password.is_empty() {
    return b""
  }
  let pw_bytes = @utf8.encode(password)
  let stage1 = @crypto.sha256(pw_bytes[:])
  let stage2 = @crypto.sha256(stage1[:])
  let seed_len = if scramble.length() > 20 { 20 } else { scramble.length() }
  let combined = Buffer(capacity=32 + seed_len)
  combined.write_bytesview(stage2[:])
  combined.write_bytesview(scramble[:seed_len])
  let mask = @crypto.sha256(combined.to_bytes()[:])
  Bytes::makei(32, i => (stage1[i].to_int() ^ mask[i].to_int()).to_byte())
}
