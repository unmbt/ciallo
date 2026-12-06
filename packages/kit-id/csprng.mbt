///|
/// Self-contained RFC 8439 ChaCha20 CSPRNG (256-bit key, 96-bit nonce, 32-bit block counter).
/// Replaces reversible `xorshift64*` across all 4 targets so observing generated UUIDv7/ULID
/// values cannot recover internal generator state or predict past/future IDs.
priv struct ChaChaCsprng {
  key : FixedArray[UInt32] // 8 x 32-bit words
  nonce : FixedArray[UInt32] // 3 x 32-bit words
  mut counter : UInt32
  block : FixedArray[Byte] // 64-byte keystream buffer
  mut pos : Int32
}

///|
fn rotl32(v : UInt32, n : Int32) -> UInt32 {
  (v << n) | (v >> (32 - n))
}

///|
fn load_le32(b : FixedArray[Byte], off : Int32) -> UInt32 {
  b[off].to_uint() |
  (b[off + 1].to_uint() << 8) |
  (b[off + 2].to_uint() << 16) |
  (b[off + 3].to_uint() << 24)
}

///|
fn store_le32(dst : FixedArray[Byte], off : Int32, v : UInt32) -> Unit {
  dst[off] = (v & 0xFFU).to_byte()
  dst[off + 1] = ((v >> 8) & 0xFFU).to_byte()
  dst[off + 2] = ((v >> 16) & 0xFFU).to_byte()
  dst[off + 3] = ((v >> 24) & 0xFFU).to_byte()
}

///|
fn qr(
  s : FixedArray[UInt32],
  a : Int32,
  b : Int32,
  c : Int32,
  d : Int32,
) -> Unit {
  s[a] = s[a] + s[b]
  s[d] = rotl32(s[d] ^ s[a], 16)
  s[c] = s[c] + s[d]
  s[b] = rotl32(s[b] ^ s[c], 12)
  s[a] = s[a] + s[b]
  s[d] = rotl32(s[d] ^ s[a], 8)
  s[c] = s[c] + s[d]
  s[b] = rotl32(s[b] ^ s[c], 7)
}

///|
fn ChaChaCsprng::refill(self : ChaChaCsprng) -> Unit {
  let init : FixedArray[UInt32] = FixedArray::make(16, 0U)
  // "expand 32-byte k"
  init[0] = 0x61707865U
  init[1] = 0x3320646eU
  init[2] = 0x79622d32U
  init[3] = 0x6b206574U
  for i in 0..<8 {
    init[4 + i] = self.key[i]
  }
  init[12] = self.counter
  init[13] = self.nonce[0]
  init[14] = self.nonce[1]
  init[15] = self.nonce[2]
  let work = init.copy()
  for _ in 0..<10 {
    qr(work, 0, 4, 8, 12)
    qr(work, 1, 5, 9, 13)
    qr(work, 2, 6, 10, 14)
    qr(work, 3, 7, 11, 15)
    qr(work, 0, 5, 10, 15)
    qr(work, 1, 6, 11, 12)
    qr(work, 2, 7, 8, 13)
    qr(work, 3, 4, 9, 14)
  }
  for i in 0..<16 {
    store_le32(self.block, i * 4, work[i] + init[i])
  }
  self.counter = self.counter + 1U
  if self.counter == 0U {
    self.nonce[2] = self.nonce[2] + 1U
    if self.nonce[2] == 0U {
      self.nonce[1] = self.nonce[1] + 1U
      if self.nonce[1] == 0U {
        self.nonce[0] = self.nonce[0] + 1U
      }
    }
  }
  self.pos = 0
}

///|
fn ChaChaCsprng::from_seed_bytes(
  seed_bytes : FixedArray[Byte],
  domain : UInt32,
) -> ChaChaCsprng {
  let key : FixedArray[UInt32] = FixedArray::make(8, 0U)
  let nonce : FixedArray[UInt32] = FixedArray::make(3, 0U)
  let buf : FixedArray[Byte] = FixedArray::make(44, b'\x00')
  let copy_len = if seed_bytes.length() < 44 { seed_bytes.length() } else { 44 }
  for i in 0..<copy_len {
    buf[i] = seed_bytes[i]
  }
  for i in 0..<8 {
    key[i] = load_le32(buf, i * 4)
  }
  nonce[0] = load_le32(buf, 32) ^ domain
  nonce[1] = load_le32(buf, 36)
  nonce[2] = load_le32(buf, 40)
  let rng : ChaChaCsprng = {
    key,
    nonce,
    counter: 1U,
    block: FixedArray::make(64, b'\x00'),
    pos: 64,
  }
  rng
}

///|
fn ChaChaCsprng::from_u64_seed(seed : UInt64, domain : UInt32) -> ChaChaCsprng {
  let buf : FixedArray[Byte] = FixedArray::make(44, b'\x00')
  // Expand deterministic seed with SplitMix64 mixing into 44-byte ChaCha20 key+nonce
  let mut z = if seed == 0UL { 0x9e3779b97f4a7c15UL } else { seed }
  for w in 0..<5 {
    z = z + 0x9e3779b97f4a7c15UL
    let mut x = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9UL
    x = (x ^ (x >> 27)) * 0x94d049bb133111ebUL
    x = x ^ (x >> 31)
    for b in 0..<8 {
      buf[w * 8 + b] = ((x >> (b * 8)) & 0xFFUL).to_byte()
    }
  }
  ChaChaCsprng::from_seed_bytes(buf, domain)
}

///|
fn ChaChaCsprng::from_host_or_seed(
  seed : UInt64?,
  domain : UInt32,
) -> ChaChaCsprng {
  match seed {
    Some(s) => ChaChaCsprng::from_u64_seed(s, domain)
    None => ChaChaCsprng::from_seed_bytes(host_random_bytes_44(), domain)
  }
}

///|
fn ChaChaCsprng::next_u64(self : ChaChaCsprng) -> UInt64 {
  if self.pos + 8 > 64 {
    self.refill()
  }
  let lo = load_le32(self.block, self.pos).to_uint64()
  let hi = load_le32(self.block, self.pos + 4).to_uint64()
  self.pos = self.pos + 8
  (hi << 32) | lo
}
