///|
fn load_le32_u64(data : BytesView, off : Int32) -> UInt64 {
  data[off].to_uint64() |
  (data[off + 1].to_uint64() << 8) |
  (data[off + 2].to_uint64() << 16) |
  (data[off + 3].to_uint64() << 24)
}

///|
fn load_le32_fixed_u64(data : FixedArray[Byte], off : Int32) -> UInt64 {
  data[off].to_uint64() |
  (data[off + 1].to_uint64() << 8) |
  (data[off + 2].to_uint64() << 16) |
  (data[off + 3].to_uint64() << 24)
}

///|
fn store_le32(out : FixedArray[Byte], off : Int32, v : UInt64) -> Unit {
  out[off] = (v & 0xFFUL).to_byte()
  out[off + 1] = ((v >> 8) & 0xFFUL).to_byte()
  out[off + 2] = ((v >> 16) & 0xFFUL).to_byte()
  out[off + 3] = ((v >> 24) & 0xFFUL).to_byte()
}

///|
/// Constant-time, zero-allocation streaming RFC 8439 §2.5 Poly1305 MAC state
/// using 5x26-bit `UInt64` limbs (`p = 2^130 - 5`).
pub struct Poly1305State {
  priv r0 : UInt64
  priv r1 : UInt64
  priv r2 : UInt64
  priv r3 : UInt64
  priv r4 : UInt64
  priv s1 : UInt64
  priv s2 : UInt64
  priv s3 : UInt64
  priv s4 : UInt64
  priv pad0 : UInt64
  priv pad1 : UInt64
  priv pad2 : UInt64
  priv pad3 : UInt64
  priv mut h0 : UInt64
  priv mut h1 : UInt64
  priv mut h2 : UInt64
  priv mut h3 : UInt64
  priv mut h4 : UInt64
  priv buf : FixedArray[Byte]
  priv mut buf_len : Int32
  priv mut finalized : Bool
}

///|
/// Initializes a streaming Poly1305 state from a 32-byte one-time key.
pub fn Poly1305State::Poly1305State(
  key~ : BytesView,
) -> Poly1305State raise CryptoError {
  if key.length() != 32 {
    raise CryptoError::InvalidKeyLength(expected=32, actual=key.length())
  }
  let t0 = load_le32_u64(key, 0)
  let t1 = load_le32_u64(key, 4)
  let t2 = load_le32_u64(key, 8)
  let t3 = load_le32_u64(key, 12)
  // Clamped 26-bit limbs of r per RFC 8439 §2.5
  let r0 = t0 & 0x03FFFFFFUL
  let r1 = ((t0 >> 26) | (t1 << 6)) & 0x03FFFF03UL
  let r2 = ((t1 >> 20) | (t2 << 12)) & 0x03FFC0FFUL
  let r3 = ((t2 >> 14) | (t3 << 18)) & 0x03F03FFFUL
  let r4 = (t3 >> 8) & 0x000FFFFFUL
  {
    r0,
    r1,
    r2,
    r3,
    r4,
    s1: r1 * 5UL,
    s2: r2 * 5UL,
    s3: r3 * 5UL,
    s4: r4 * 5UL,
    pad0: load_le32_u64(key, 16),
    pad1: load_le32_u64(key, 20),
    pad2: load_le32_u64(key, 24),
    pad3: load_le32_u64(key, 28),
    h0: 0UL,
    h1: 0UL,
    h2: 0UL,
    h3: 0UL,
    h4: 0UL,
    buf: FixedArray::make(16, b'\x00'),
    buf_len: 0,
    finalized: false,
  }
}

///|
fn Poly1305State::compress_words(
  self : Poly1305State,
  m0 : UInt64,
  m1 : UInt64,
  m2 : UInt64,
  m3 : UInt64,
  hibit : UInt64,
) -> Unit {
  let h0 = self.h0 + (m0 & 0x03FFFFFFUL)
  let h1 = self.h1 + (((m0 >> 26) | (m1 << 6)) & 0x03FFFFFFUL)
  let h2 = self.h2 + (((m1 >> 20) | (m2 << 12)) & 0x03FFFFFFUL)
  let h3 = self.h3 + (((m2 >> 14) | (m3 << 18)) & 0x03FFFFFFUL)
  let h4 = self.h4 + ((m3 >> 8) | hibit)

  let r0 = self.r0
  let r1 = self.r1
  let r2 = self.r2
  let r3 = self.r3
  let r4 = self.r4
  let s1 = self.s1
  let s2 = self.s2
  let s3 = self.s3
  let s4 = self.s4

  let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
  let mut d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
  let mut d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
  let mut d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
  let mut d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0

  let mut c = d0 >> 26
  let mut nh0 = d0 & 0x03FFFFFFUL
  d1 = d1 + c
  c = d1 >> 26
  let mut nh1 = d1 & 0x03FFFFFFUL
  d2 = d2 + c
  c = d2 >> 26
  let nh2 = d2 & 0x03FFFFFFUL
  d3 = d3 + c
  c = d3 >> 26
  let nh3 = d3 & 0x03FFFFFFUL
  d4 = d4 + c
  c = d4 >> 26
  let nh4 = d4 & 0x03FFFFFFUL
  nh0 = nh0 + c * 5UL
  c = nh0 >> 26
  nh0 = nh0 & 0x03FFFFFFUL
  nh1 = nh1 + c

  self.h0 = nh0
  self.h1 = nh1
  self.h2 = nh2
  self.h3 = nh3
  self.h4 = nh4
}

///|
/// Absorbs an arbitrary-length slice into the Poly1305 state without heap allocations.
pub fn Poly1305State::update(self : Poly1305State, data : BytesView) -> Unit {
  if self.finalized || data.is_empty() {
    return
  }
  let len = data.length()
  let mut off = 0
  if self.buf_len > 0 {
    let need = 16 - self.buf_len
    let take = if len < need { len } else { need }
    for i in 0..<take {
      self.buf[self.buf_len + i] = data[i]
    }
    self.buf_len = self.buf_len + take
    off = take
    if self.buf_len == 16 {
      self.compress_words(
        load_le32_fixed_u64(self.buf, 0),
        load_le32_fixed_u64(self.buf, 4),
        load_le32_fixed_u64(self.buf, 8),
        load_le32_fixed_u64(self.buf, 12),
        1UL << 24,
      )
      self.buf_len = 0
    }
  }
  while off + 16 <= len {
    self.compress_words(
      load_le32_u64(data, off),
      load_le32_u64(data, off + 4),
      load_le32_u64(data, off + 8),
      load_le32_u64(data, off + 12),
      1UL << 24,
    )
    off = off + 16
  }
  let rem = len - off
  if rem > 0 {
    for i in 0..<rem {
      self.buf[i] = data[off + i]
    }
    self.buf_len = rem
  }
}

///|
let zero_16 : Bytes = Bytes::make(16, b'\x00')

///|
fn Poly1305State::pad16(self : Poly1305State) -> Unit {
  if self.buf_len > 0 {
    self.update(zero_16[:16 - self.buf_len])
  }
}

///|
fn Poly1305State::update_le64_pair(
  self : Poly1305State,
  a : UInt64,
  b : UInt64,
) -> Unit {
  // Assumes 16-byte alignment (after pad16) in AEAD construction
  if self.buf_len == 0 {
    self.compress_words(
      a & 0xFFFFFFFFUL,
      a >> 32,
      b & 0xFFFFFFFFUL,
      b >> 32,
      1UL << 24,
    )
  } else {
    let tmp : FixedArray[Byte] = FixedArray::make(16, b'\x00')
    store_le32(tmp, 0, a & 0xFFFFFFFFUL)
    store_le32(tmp, 4, a >> 32)
    store_le32(tmp, 8, b & 0xFFFFFFFFUL)
    store_le32(tmp, 12, b >> 32)
    self.update(Bytes::from_array(tmp)[:])
  }
}

///|
/// Finalizes the Poly1305 tag in constant time and returns the 16-byte authenticator.
pub fn Poly1305State::finalize(self : Poly1305State) -> Bytes {
  if !self.finalized {
    self.finalized = true
    if self.buf_len > 0 {
      self.buf[self.buf_len] = b'\x01'
      for i in (self.buf_len + 1)..<16 {
        self.buf[i] = b'\x00'
      }
      self.compress_words(
        load_le32_fixed_u64(self.buf, 0),
        load_le32_fixed_u64(self.buf, 4),
        load_le32_fixed_u64(self.buf, 8),
        load_le32_fixed_u64(self.buf, 12),
        0UL,
      )
      self.buf_len = 0
    }
    // Full carry chain
    let mut h0 = self.h0
    let mut h1 = self.h1
    let mut h2 = self.h2
    let mut h3 = self.h3
    let mut h4 = self.h4

    let mut c = h1 >> 26
    h1 = h1 & 0x03FFFFFFUL
    h2 = h2 + c
    c = h2 >> 26
    h2 = h2 & 0x03FFFFFFUL
    h3 = h3 + c
    c = h3 >> 26
    h3 = h3 & 0x03FFFFFFUL
    h4 = h4 + c
    c = h4 >> 26
    h4 = h4 & 0x03FFFFFFUL
    h0 = h0 + c * 5UL
    c = h0 >> 26
    h0 = h0 & 0x03FFFFFFUL
    h1 = h1 + c

    // Constant-time conditional subtraction of p = 2^130 - 5: g = h + 5 - 2^130
    let mut g0 = h0 + 5UL
    c = g0 >> 26
    g0 = g0 & 0x03FFFFFFUL
    let mut g1 = h1 + c
    c = g1 >> 26
    g1 = g1 & 0x03FFFFFFUL
    let mut g2 = h2 + c
    c = g2 >> 26
    g2 = g2 & 0x03FFFFFFUL
    let mut g3 = h3 + c
    c = g3 >> 26
    g3 = g3 & 0x03FFFFFFUL
    let g4 = h4 + c - (1UL << 26)

    // If h >= p then g4 does not borrow (bit 63 == 0) => mask = 0xFFFFFFFFFFFFFFFFUL
    // If h < p then g4 borrows (bit 63 == 1) => mask = 0UL
    let mask = (g4 >> 63) - 1UL
    let inv_mask = mask ^ 0xFFFFFFFFFFFFFFFFUL
    self.h0 = (h0 & inv_mask) | (g0 & mask)
    self.h1 = (h1 & inv_mask) | (g1 & mask)
    self.h2 = (h2 & inv_mask) | (g2 & mask)
    self.h3 = (h3 & inv_mask) | (g3 & mask)
    self.h4 = (h4 & inv_mask) | (g4 & mask)
  }

  let h0 = self.h0
  let h1 = self.h1
  let h2 = self.h2
  let h3 = self.h3
  let h4 = self.h4

  let f0 = ((h0 | (h1 << 26)) & 0xFFFFFFFFUL) + self.pad0
  let f1 = (((h1 >> 6) | (h2 << 20)) & 0xFFFFFFFFUL) + self.pad1 + (f0 >> 32)
  let f2 = (((h2 >> 12) | (h3 << 14)) & 0xFFFFFFFFUL) + self.pad2 + (f1 >> 32)
  let f3 = (((h3 >> 18) | (h4 << 8)) & 0xFFFFFFFFUL) + self.pad3 + (f2 >> 32)

  let out : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  store_le32(out, 0, f0)
  store_le32(out, 4, f1)
  store_le32(out, 8, f2)
  store_le32(out, 12, f3)
  Bytes::from_array(out)
}

///|
/// RFC 8439 §2.5 Poly1305 one-time authenticator (32-byte key -> 16-byte MAC).
pub fn poly1305_mac(
  key~ : BytesView,
  data~ : BytesView,
) -> Bytes raise CryptoError {
  let state = Poly1305State::Poly1305State(key~)
  state.update(data)
  state.finalize()
}

///|
fn compute_aead_tag(
  poly_key : BytesView,
  aad : BytesView,
  ciphertext : BytesView,
) -> Bytes raise CryptoError {
  let state = Poly1305State::Poly1305State(key=poly_key)
  state.update(aad)
  state.pad16()
  state.update(ciphertext)
  state.pad16()
  state.update_le64_pair(
    aad.length().to_uint64(),
    ciphertext.length().to_uint64(),
  )
  state.finalize()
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
  let tag = compute_aead_tag(poly_key[:], aad, ciphertext[:])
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
  let expected_tag = compute_aead_tag(poly_key[:], aad, ciphertext)
  if !constant_time_equal(tag, expected_tag[:]) {
    raise CryptoError::AuthenticationFailed
  }
  chacha20_xor(key~, nonce~, counter=1U, data=ciphertext)
}
