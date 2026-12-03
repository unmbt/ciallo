///|
let blake2b_iv : FixedArray[UInt64] = [
  0x6a09e667f3bcc908UL, 0xbb67ae8584caa73bUL, 0x3c6ef372fe94f82bUL, 0xa54ff53a5f1d36f1UL,
  0x510e527fade682d1UL, 0x9b05688c2b3e6c1fUL, 0x1f83d9abfb41bd6bUL, 0x5be0cd19137e2179UL,
]

///|
let blake2b_sigma : FixedArray[FixedArray[Int32]] = [
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
  [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
  [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
  [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
  [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
  [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
  [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
  [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
  [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
  [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
  [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
  [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
]

///|
fn rotr64(x : UInt64, n : Int32) -> UInt64 {
  (x >> n) | (x << (64 - n))
}

///|
fn load_u64_le_fixed(buf : FixedArray[Byte], off : Int32) -> UInt64 {
  buf[off].to_uint64() |
  (buf[off + 1].to_uint64() << 8) |
  (buf[off + 2].to_uint64() << 16) |
  (buf[off + 3].to_uint64() << 24) |
  (buf[off + 4].to_uint64() << 32) |
  (buf[off + 5].to_uint64() << 40) |
  (buf[off + 6].to_uint64() << 48) |
  (buf[off + 7].to_uint64() << 56)
}

///|
fn load_u64_le_view(buf : BytesView, off : Int32) -> UInt64 {
  buf[off].to_uint64() |
  (buf[off + 1].to_uint64() << 8) |
  (buf[off + 2].to_uint64() << 16) |
  (buf[off + 3].to_uint64() << 24) |
  (buf[off + 4].to_uint64() << 32) |
  (buf[off + 5].to_uint64() << 40) |
  (buf[off + 6].to_uint64() << 48) |
  (buf[off + 7].to_uint64() << 56)
}

///|
fn blake2b_g(
  v : FixedArray[UInt64],
  a : Int32,
  b : Int32,
  c : Int32,
  d : Int32,
  x : UInt64,
  y : UInt64,
) -> Unit {
  v[a] = v[a] + v[b] + x
  v[d] = rotr64(v[d] ^ v[a], 32)
  v[c] = v[c] + v[d]
  v[b] = rotr64(v[b] ^ v[c], 24)
  v[a] = v[a] + v[b] + y
  v[d] = rotr64(v[d] ^ v[a], 16)
  v[c] = v[c] + v[d]
  v[b] = rotr64(v[b] ^ v[c], 63)
}

///|
/// In-place BLAKE2b compression using caller-provided `m[16]` and `v[16]` scratchpads (zero heap allocations).
fn blake2b_compress_words(
  h : FixedArray[UInt64],
  m : FixedArray[UInt64],
  v : FixedArray[UInt64],
  t0 : UInt64,
  t1 : UInt64,
  is_last : Bool,
) -> Unit {
  for i in 0..<8 {
    v[i] = h[i]
    v[8 + i] = blake2b_iv[i]
  }
  v[12] = v[12] ^ t0
  v[13] = v[13] ^ t1
  if is_last {
    v[14] = v[14] ^ 0xFFFFFFFFFFFFFFFFUL
  }
  for r in 0..<12 {
    let s = blake2b_sigma[r]
    blake2b_g(v, 0, 4, 8, 12, m[s[0]], m[s[1]])
    blake2b_g(v, 1, 5, 9, 13, m[s[2]], m[s[3]])
    blake2b_g(v, 2, 6, 10, 14, m[s[4]], m[s[5]])
    blake2b_g(v, 3, 7, 11, 15, m[s[6]], m[s[7]])
    blake2b_g(v, 0, 5, 10, 15, m[s[8]], m[s[9]])
    blake2b_g(v, 1, 6, 11, 12, m[s[10]], m[s[11]])
    blake2b_g(v, 2, 7, 8, 13, m[s[12]], m[s[13]])
    blake2b_g(v, 3, 4, 9, 14, m[s[14]], m[s[15]])
  }
  for i in 0..<8 {
    h[i] = h[i] ^ v[i] ^ v[8 + i]
  }
}

///|
fn blake2b_compress_fixed(
  h : FixedArray[UInt64],
  m : FixedArray[UInt64],
  v : FixedArray[UInt64],
  block : FixedArray[Byte],
  t0 : UInt64,
  t1 : UInt64,
  is_last : Bool,
) -> Unit {
  for i in 0..<16 {
    m[i] = load_u64_le_fixed(block, i * 8)
  }
  blake2b_compress_words(h, m, v, t0, t1, is_last)
}

///|
fn blake2b_compress_view(
  h : FixedArray[UInt64],
  m : FixedArray[UInt64],
  v : FixedArray[UInt64],
  data : BytesView,
  off : Int32,
  t0 : UInt64,
  t1 : UInt64,
  is_last : Bool,
) -> Unit {
  for i in 0..<16 {
    m[i] = load_u64_le_view(data, off + i * 8)
  }
  blake2b_compress_words(h, m, v, t0, t1, is_last)
}

///|
/// RFC 7693 BLAKE2b hash/keyed-MAC (1..=64 bytes output, optional 0..=64 bytes key).
/// Zero per-block allocations and zero-copy full-block streaming over input.
pub fn blake2b(
  data : BytesView,
  out_len~ : Int32 = 64,
  key? : BytesView,
) -> Bytes raise CryptoError {
  if out_len < 1 || out_len > 64 {
    raise CryptoError::InvalidOutputLength(out_len)
  }
  let key_len = match key {
    Some(k) => {
      if k.length() > 64 {
        raise CryptoError::InvalidKeyLength(expected=64, actual=k.length())
      }
      k.length()
    }
    None => 0
  }
  let h : FixedArray[UInt64] = FixedArray::make(8, 0UL)
  for i in 0..<8 {
    h[i] = blake2b_iv[i]
  }
  h[0] = h[0] ^
    (0x01010000UL ^ (key_len.to_uint64() << 8) ^ out_len.to_uint64())
  let m : FixedArray[UInt64] = FixedArray::make(16, 0UL)
  let v : FixedArray[UInt64] = FixedArray::make(16, 0UL)
  let block : FixedArray[Byte] = FixedArray::make(128, b'\x00')
  let mut t0 : UInt64 = 0UL
  let mut t1 : UInt64 = 0UL
  let data_len = data.length()

  match key {
    Some(k) if k.length() > 0 => {
      for i in 0..<k.length() {
        block[i] = k[i]
      }
      if data_len == 0 {
        t0 = 128UL
        blake2b_compress_fixed(h, m, v, block, t0, t1, true)
        let out : FixedArray[Byte] = FixedArray::make(out_len, b'\x00')
        for i in 0..<out_len {
          let word = h[i / 8]
          out[i] = ((word >> (i % 8 * 8)) & 0xFFUL).to_byte()
        }
        return Bytes::from_array(out)
      }
      t0 = 128UL
      blake2b_compress_fixed(h, m, v, block, t0, t1, false)
    }
    _ => ()
  }

  let mut pos = 0
  while pos + 128 < data_len {
    let prev = t0
    t0 = t0 + 128UL
    if t0 < prev {
      t1 = t1 + 1UL
    }
    blake2b_compress_view(h, m, v, data, pos, t0, t1, false)
    pos = pos + 128
  }
  let rem = data_len - pos
  let prev = t0
  t0 = t0 + rem.to_uint64()
  if t0 < prev {
    t1 = t1 + 1UL
  }
  if rem == 128 {
    blake2b_compress_view(h, m, v, data, pos, t0, t1, true)
  } else {
    for i in 0..<rem {
      block[i] = data[pos + i]
    }
    for i in rem..<128 {
      block[i] = b'\x00'
    }
    blake2b_compress_fixed(h, m, v, block, t0, t1, true)
  }
  let out : FixedArray[Byte] = FixedArray::make(out_len, b'\x00')
  for i in 0..<out_len {
    let word = h[i / 8]
    out[i] = ((word >> (i % 8 * 8)) & 0xFFUL).to_byte()
  }
  Bytes::from_array(out)
}
