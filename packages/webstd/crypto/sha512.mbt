///|
let sha512_k : FixedArray[UInt64] = [
  0x428a2f98d728ae22UL, 0x7137449123ef65cdUL, 0xb5c0fbcfec4d3b2fUL, 0xe9b5dba58189dbbcUL,
  0x3956c25bf348b538UL, 0x59f111f1b605d019UL, 0x923f82a4af194f9bUL, 0xab1c5ed5da6d8118UL,
  0xd807aa98a3030242UL, 0x12835b0145706fbeUL, 0x243185be4ee4b28cUL, 0x550c7dc3d5ffb4e2UL,
  0x72be5d74f27b896fUL, 0x80deb1fe3b1696b1UL, 0x9bdc06a725c71235UL, 0xc19bf174cf692694UL,
  0xe49b69c19ef14ad2UL, 0xefbe4786384f25e3UL, 0x0fc19dc68b8cd5b5UL, 0x240ca1cc77ac9c65UL,
  0x2de92c6f592b0275UL, 0x4a7484aa6ea6e483UL, 0x5cb0a9dcbd41fbd4UL, 0x76f988da831153b5UL,
  0x983e5152ee66dfabUL, 0xa831c66d2db43210UL, 0xb00327c898fb213fUL, 0xbf597fc7beef0ee4UL,
  0xc6e00bf33da88fc2UL, 0xd5a79147930aa725UL, 0x06ca6351e003826fUL, 0x142929670a0e6e70UL,
  0x27b70a8546d22ffcUL, 0x2e1b21385c26c926UL, 0x4d2c6dfc5ac42aedUL, 0x53380d139d95b3dfUL,
  0x650a73548baf63deUL, 0x766a0abb3c77b2a8UL, 0x81c2c92e47edaee6UL, 0x92722c851482353bUL,
  0xa2bfe8a14cf10364UL, 0xa81a664bbc423001UL, 0xc24b8b70d0f89791UL, 0xc76c51a30654be30UL,
  0xd192e819d6ef5218UL, 0xd69906245565a910UL, 0xf40e35855771202aUL, 0x106aa07032bbd1b8UL,
  0x19a4c116b8d2d0c8UL, 0x1e376c085141ab53UL, 0x2748774cdf8eeb99UL, 0x34b0bcb5e19b48a8UL,
  0x391c0cb3c5c95a63UL, 0x4ed8aa4ae3418acbUL, 0x5b9cca4f7763e373UL, 0x682e6ff3d6b2b8a3UL,
  0x748f82ee5defb2fcUL, 0x78a5636f43172f60UL, 0x84c87814a1f0ab72UL, 0x8cc702081a6439ecUL,
  0x90befffa23631e28UL, 0xa4506cebde82bde9UL, 0xbef9a3f7b2c67915UL, 0xc67178f2e372532bUL,
  0xca273eceea26619cUL, 0xd186b8c721c0c207UL, 0xeada7dd6cde0eb1eUL, 0xf57d4f7fee6ed178UL,
  0x06f067aa72176fbaUL, 0x0a637dc5a2c898a6UL, 0x113f9804bef90daeUL, 0x1b710b35131c471bUL,
  0x28db77f523047d84UL, 0x32caab7b40c72493UL, 0x3c9ebe0a15c9bebcUL, 0x431d67c49c100d4cUL,
  0x4cc5d4becb3e42b6UL, 0x597f299cfc657e2aUL, 0x5fcb6fab3ad6faecUL, 0x6c44198c4a475817UL,
]

///|
fn sha512_compress(state : FixedArray[UInt64], w : FixedArray[UInt64]) -> Unit {
  for i in 16..<80 {
    let w15 = w[i - 15]
    let w2 = w[i - 2]
    let s0 = rotr64(w15, 1) ^ rotr64(w15, 8) ^ (w15 >> 7)
    let s1 = rotr64(w2, 19) ^ rotr64(w2, 61) ^ (w2 >> 6)
    w[i] = w[i - 16] + s0 + w[i - 7] + s1
  }
  let mut a = state[0]
  let mut b = state[1]
  let mut c = state[2]
  let mut d = state[3]
  let mut e = state[4]
  let mut f = state[5]
  let mut g = state[6]
  let mut h = state[7]
  for i in 0..<80 {
    let s1 = rotr64(e, 14) ^ rotr64(e, 18) ^ rotr64(e, 41)
    let ch = (e & f) ^ ((e ^ 0xFFFFFFFFFFFFFFFFUL) & g)
    let temp1 = h + s1 + ch + sha512_k[i] + w[i]
    let s0 = rotr64(a, 28) ^ rotr64(a, 34) ^ rotr64(a, 39)
    let maj = (a & b) ^ (a & c) ^ (b & c)
    let temp2 = s0 + maj
    h = g
    g = f
    f = e
    e = d + temp1
    d = c
    c = b
    b = a
    a = temp1 + temp2
  }
  state[0] = state[0] + a
  state[1] = state[1] + b
  state[2] = state[2] + c
  state[3] = state[3] + d
  state[4] = state[4] + e
  state[5] = state[5] + f
  state[6] = state[6] + g
  state[7] = state[7] + h
}

///|
fn sha512_load_be64_view(data : BytesView, off : Int32) -> UInt64 {
  (data[off].to_uint64() << 56) |
  (data[off + 1].to_uint64() << 48) |
  (data[off + 2].to_uint64() << 40) |
  (data[off + 3].to_uint64() << 32) |
  (data[off + 4].to_uint64() << 24) |
  (data[off + 5].to_uint64() << 16) |
  (data[off + 6].to_uint64() << 8) |
  data[off + 7].to_uint64()
}

///|
fn sha512_load_be64_fixed(block : FixedArray[Byte], off : Int32) -> UInt64 {
  (block[off].to_uint64() << 56) |
  (block[off + 1].to_uint64() << 48) |
  (block[off + 2].to_uint64() << 40) |
  (block[off + 3].to_uint64() << 32) |
  (block[off + 4].to_uint64() << 24) |
  (block[off + 5].to_uint64() << 16) |
  (block[off + 6].to_uint64() << 8) |
  block[off + 7].to_uint64()
}

///|
fn sha512_init_state(state : FixedArray[UInt64]) -> Unit {
  state[0] = 0x6a09e667f3bcc908UL
  state[1] = 0xbb67ae8584caa73bUL
  state[2] = 0x3c6ef372fe94f82bUL
  state[3] = 0xa54ff53a5f1d36f1UL
  state[4] = 0x510e527fade682d1UL
  state[5] = 0x9b05688c2b3e6c1fUL
  state[6] = 0x1f83d9abfb41bd6bUL
  state[7] = 0x5be0cd19137e2179UL
}

///|
fn sha512_compress_fixed(
  state : FixedArray[UInt64],
  w : FixedArray[UInt64],
  block : FixedArray[Byte],
) -> Unit {
  for i in 0..<16 {
    w[i] = sha512_load_be64_fixed(block, i * 8)
  }
  sha512_compress(state, w)
}

///|
fn sha512_compress_view(
  state : FixedArray[UInt64],
  w : FixedArray[UInt64],
  data : BytesView,
  offset : Int32,
) -> Unit {
  for i in 0..<16 {
    w[i] = sha512_load_be64_view(data, offset + i * 8)
  }
  sha512_compress(state, w)
}

///|
fn sha512_state_to_bytes(state : FixedArray[UInt64]) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  for i in 0..<8 {
    let v = state[i]
    for j in 0..<8 {
      let shift = (7 - j) * 8
      out[i * 8 + j] = ((v >> shift) & 0xFFUL).to_byte()
    }
  }
  Bytes::from_array(out)
}

///|
/// Streaming FIPS 180-4 SHA-512 hash state supporting incremental `update`
/// across arbitrary chunk boundaries (aligned with `Poly1305State`).
/// Calling `finalize` is idempotent; subsequent `update` calls are ignored
/// until `reset` is invoked.
pub struct Sha512State {
  priv state : FixedArray[UInt64]
  priv w : FixedArray[UInt64]
  priv buf : FixedArray[Byte]
  priv mut buf_len : Int32
  priv mut total_bytes : UInt64
  priv mut finalized : Bool
}

///|
/// Initializes a new streaming SHA-512 state.
pub fn Sha512State::Sha512State() -> Sha512State {
  let state : FixedArray[UInt64] = FixedArray::make(8, 0UL)
  sha512_init_state(state)
  {
    state,
    w: FixedArray::make(80, 0UL),
    buf: FixedArray::make(128, b'\x00'),
    buf_len: 0,
    total_bytes: 0UL,
    finalized: false,
  }
}

///|
/// Absorbs `data` into the SHA-512 state without allocating intermediate buffers.
pub fn Sha512State::update(self : Sha512State, data : BytesView) -> Unit {
  if self.finalized || data.is_empty() {
    return
  }
  let len = data.length()
  self.total_bytes = self.total_bytes + len.to_uint64()
  let mut off = 0
  if self.buf_len > 0 {
    let need = 128 - self.buf_len
    let take = if len < need { len } else { need }
    for i in 0..<take {
      self.buf[self.buf_len + i] = data[i]
    }
    self.buf_len = self.buf_len + take
    off = take
    if self.buf_len == 128 {
      sha512_compress_fixed(self.state, self.w, self.buf)
      self.buf_len = 0
    }
  }
  while off + 128 <= len {
    sha512_compress_view(self.state, self.w, data, off)
    off = off + 128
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
/// Finalizes the SHA-512 digest and returns the 64-byte result.
/// Idempotent across repeated calls.
pub fn Sha512State::finalize(self : Sha512State) -> Bytes {
  if !self.finalized {
    self.finalized = true
    let mut rem = self.buf_len
    self.buf[rem] = b'\x80'
    rem = rem + 1
    if rem > 112 {
      for i in rem..<128 {
        self.buf[i] = b'\x00'
      }
      sha512_compress_fixed(self.state, self.w, self.buf)
      rem = 0
    }
    for i in rem..<112 {
      self.buf[i] = b'\x00'
    }
    let total_bits_hi = self.total_bytes >> 61
    let total_bits_lo = self.total_bytes << 3
    for i in 0..<8 {
      let shift = (7 - i) * 8
      self.buf[112 + i] = ((total_bits_hi >> shift) & 0xFFUL).to_byte()
      self.buf[120 + i] = ((total_bits_lo >> shift) & 0xFFUL).to_byte()
    }
    sha512_compress_fixed(self.state, self.w, self.buf)
    self.buf_len = 0
  }
  sha512_state_to_bytes(self.state)
}

///|
/// Finalizes the SHA-512 digest and returns the lowercase 128-char hex string.
pub fn Sha512State::finalize_hex(self : Sha512State) -> String {
  bytes_to_hex(self.finalize()[:])
}

///|
/// Resets the state back to its initial empty SHA-512 digest state.
pub fn Sha512State::reset(self : Sha512State) -> Unit {
  sha512_init_state(self.state)
  self.buf_len = 0
  self.total_bytes = 0UL
  self.finalized = false
}

///|
/// Returns an independent copy of the current SHA-512 state (useful for mid-stream snapshots).
pub fn Sha512State::clone(self : Sha512State) -> Sha512State {
  let state : FixedArray[UInt64] = FixedArray::make(8, 0UL)
  for i in 0..<8 {
    state[i] = self.state[i]
  }
  let buf : FixedArray[Byte] = FixedArray::make(128, b'\x00')
  for i in 0..<self.buf_len {
    buf[i] = self.buf[i]
  }
  {
    state,
    w: FixedArray::make(80, 0UL),
    buf,
    buf_len: self.buf_len,
    total_bytes: self.total_bytes,
    finalized: self.finalized,
  }
}

///|
/// FIPS 180-4 SHA-512 returning 64-byte digest (used by Ed25519 / RFC 8032).
pub fn sha512(data : BytesView) -> Bytes {
  let state = Sha512State::Sha512State()
  state.update(data)
  state.finalize()
}

///|
pub fn sha512_hex(data : BytesView) -> String {
  bytes_to_hex(sha512(data)[:])
}
