///|
pub(open) trait PasswordHasher {
  fn hash_password(Self, password : StringView, salt~ : BytesView) -> String raise SecurityError
  fn verify_password(Self, password : StringView, encoded : StringView) -> Bool raise SecurityError
  /// Hashes `password` with a freshly generated 16-byte CSPRNG salt.
  fn hash_password_auto(Self, password : StringView) -> String raise SecurityError = _
}

///|
impl PasswordHasher with fn hash_password_auto(self, password) -> String raise SecurityError {
  let salt = security_random_bytes(16)
  self.hash_password(password, salt=salt[:])
}

///|
fn write_u32_le_buf(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
  buf.write_byte(((v >> 16) & 0xFFU).to_byte())
  buf.write_byte(((v >> 24) & 0xFFU).to_byte())
}

///|
/// RFC 9106 Argon2 H' variable-length BLAKE2b hash function.
fn argon2_h_prime(
  input : BytesView,
  out_len : Int32,
) -> Bytes raise SecurityError {
  let msg = Buffer(capacity=4 + input.length())
  write_u32_le_buf(msg, out_len.reinterpret_as_uint())
  msg.write_bytesview(input)
  if out_len <= 64 {
    return @crypto.blake2b(msg.to_bytes()[:], out_len~) catch {
      err => raise SecurityError::CryptoFailure("\{Repr(err)}")
    }
  }
  let out = Buffer(capacity=out_len)
  let mut v = @crypto.blake2b(msg.to_bytes()[:], out_len=64) catch {
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
  out.write_bytesview(v[:32])
  let mut remaining = out_len - 32
  while remaining > 64 {
    v = @crypto.blake2b(v[:], out_len=64) catch {
      err => raise SecurityError::CryptoFailure("\{Repr(err)}")
    }
    out.write_bytesview(v[:32])
    remaining = remaining - 32
  }
  let tail = @crypto.blake2b(v[:], out_len=remaining) catch {
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
  out.write_bytesview(tail[:])
  out.to_bytes()
}

///|
fn rotr64_a2(x : UInt64, n : Int32) -> UInt64 {
  (x >> n) | (x << (64 - n))
}

///|
fn mul_lo32(a : UInt64, b : UInt64) -> UInt64 {
  (a & 0xFFFFFFFFUL) * (b & 0xFFFFFFFFUL)
}

///|
fn gb_round(
  v : FixedArray[UInt64],
  a : Int32,
  b : Int32,
  c : Int32,
  d : Int32,
) -> Unit {
  v[a] = v[a] + v[b] + 2UL * mul_lo32(v[a], v[b])
  v[d] = rotr64_a2(v[d] ^ v[a], 32)
  v[c] = v[c] + v[d] + 2UL * mul_lo32(v[c], v[d])
  v[b] = rotr64_a2(v[b] ^ v[c], 24)
  v[a] = v[a] + v[b] + 2UL * mul_lo32(v[a], v[b])
  v[d] = rotr64_a2(v[d] ^ v[a], 16)
  v[c] = v[c] + v[d] + 2UL * mul_lo32(v[c], v[d])
  v[b] = rotr64_a2(v[b] ^ v[c], 63)
}

///|
fn blamka_p(
  v : FixedArray[UInt64],
  i0 : Int32,
  i1 : Int32,
  i2 : Int32,
  i3 : Int32,
  i4 : Int32,
  i5 : Int32,
  i6 : Int32,
  i7 : Int32,
  i8 : Int32,
  i9 : Int32,
  i10 : Int32,
  i11 : Int32,
  i12 : Int32,
  i13 : Int32,
  i14 : Int32,
  i15 : Int32,
) -> Unit {
  gb_round(v, i0, i4, i8, i12)
  gb_round(v, i1, i5, i9, i13)
  gb_round(v, i2, i6, i10, i14)
  gb_round(v, i3, i7, i11, i15)
  gb_round(v, i0, i5, i10, i15)
  gb_round(v, i1, i6, i11, i12)
  gb_round(v, i2, i7, i8, i13)
  gb_round(v, i3, i4, i9, i14)
}

///|
/// Zero-allocation in-place Argon2 compression using caller-owned `scratch_r` and `scratch_z`.
fn argon2_compress_block_into(
  dst : FixedArray[UInt64],
  x : FixedArray[UInt64],
  y : FixedArray[UInt64],
  xor_mode : Bool,
  scratch_r : FixedArray[UInt64],
  scratch_z : FixedArray[UInt64],
) -> Unit {
  for i in 0..<128 {
    let xr = x[i] ^ y[i]
    scratch_r[i] = xr
    scratch_z[i] = xr
  }
  for row in 0..<8 {
    let b = row * 16
    blamka_p(
      scratch_z,
      b,
      b + 1,
      b + 2,
      b + 3,
      b + 4,
      b + 5,
      b + 6,
      b + 7,
      b + 8,
      b + 9,
      b + 10,
      b + 11,
      b + 12,
      b + 13,
      b + 14,
      b + 15,
    )
  }
  for col in 0..<8 {
    let b = col * 2
    blamka_p(
      scratch_z,
      b,
      b + 1,
      b + 16,
      b + 17,
      b + 32,
      b + 33,
      b + 48,
      b + 49,
      b + 64,
      b + 65,
      b + 80,
      b + 81,
      b + 96,
      b + 97,
      b + 112,
      b + 113,
    )
  }
  if xor_mode {
    for i in 0..<128 {
      dst[i] = dst[i] ^ scratch_z[i] ^ scratch_r[i]
    }
  } else {
    for i in 0..<128 {
      dst[i] = scratch_z[i] ^ scratch_r[i]
    }
  }
}

///|
fn bytes_to_block128(b : Bytes) -> FixedArray[UInt64] {
  let blk : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  for i in 0..<128 {
    let off = i * 8
    blk[i] = b[off].to_uint64() |
      (b[off + 1].to_uint64() << 8) |
      (b[off + 2].to_uint64() << 16) |
      (b[off + 3].to_uint64() << 24) |
      (b[off + 4].to_uint64() << 32) |
      (b[off + 5].to_uint64() << 40) |
      (b[off + 6].to_uint64() << 48) |
      (b[off + 7].to_uint64() << 56)
  }
  blk
}

///|
fn block128_to_bytes(blk : FixedArray[UInt64]) -> Bytes {
  let out : FixedArray[Byte] = FixedArray::make(1024, b'\x00')
  for i in 0..<128 {
    let w = blk[i]
    let off = i * 8
    for j in 0..<8 {
      out[off + j] = ((w >> (j * 8)) & 0xFFUL).to_byte()
    }
  }
  Bytes::from_array(out)
}

///|
let phc_b64_alphabet : FixedArray[Char] = [
  'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P',
  'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', 'a', 'b', 'c', 'd', 'e', 'f',
  'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v',
  'w', 'x', 'y', 'z', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '+', '/',
]

///|
/// RFC 4648 standard Base64 without `=` padding (required by PHC string format spec).
fn phc_base64_encode(input : BytesView) -> String {
  let alphabet = phc_b64_alphabet
  let len = input.length()
  let sb = StringBuilder()
  let mut i = 0
  while i + 3 <= len {
    let n = (input[i].to_int() << 16) |
      (input[i + 1].to_int() << 8) |
      input[i + 2].to_int()
    sb.write_char(alphabet[(n >> 18) & 0x3F])
    sb.write_char(alphabet[(n >> 12) & 0x3F])
    sb.write_char(alphabet[(n >> 6) & 0x3F])
    sb.write_char(alphabet[n & 0x3F])
    i += 3
  }
  let rem = len - i
  if rem == 1 {
    let n = input[i].to_int() << 16
    sb.write_char(alphabet[(n >> 18) & 0x3F])
    sb.write_char(alphabet[(n >> 12) & 0x3F])
  } else if rem == 2 {
    let n = (input[i].to_int() << 16) | (input[i + 1].to_int() << 8)
    sb.write_char(alphabet[(n >> 18) & 0x3F])
    sb.write_char(alphabet[(n >> 12) & 0x3F])
    sb.write_char(alphabet[(n >> 6) & 0x3F])
  }
  sb.to_string()
}

///|
/// Decodes standard RFC 4648 PHC Base64 (no padding) with backward-compatible fallback for legacy base64url hashes.
fn phc_base64_decode(encoded : StringView) -> Bytes raise SecurityError {
  let s = encoded.to_owned()
  let url_sb = StringBuilder()
  for ch in s {
    if ch == '=' {
      continue
    } else if ch == '+' {
      url_sb.write_char('-')
    } else if ch == '/' {
      url_sb.write_char('_')
    } else {
      url_sb.write_char(ch)
    }
  }
  @crypto.base64url_decode(url_sb.to_string()) catch {
    _ => raise SecurityError::InvalidPasswordHash("invalid PHC base64 segment")
  }
}

///|
/// Pure MoonBit Argon2id (RFC 9106) memory-hard password hasher with DoS verification caps.
#derive(Debug, Eq)
pub struct Argon2idHasher {
  memory_kib : Int32
  iterations : Int32
  parallelism : Int32
  tag_len : Int32
  max_memory_kib : Int32
  max_iterations : Int32
  max_parallelism : Int32
}

///|
pub fn Argon2idHasher::Argon2idHasher(
  memory_kib~ : Int32 = 4096,
  iterations~ : Int32 = 3,
  parallelism~ : Int32 = 1,
  tag_len~ : Int32 = 32,
  max_memory_kib~ : Int32 = 262_144,
  max_iterations~ : Int32 = 16,
  max_parallelism~ : Int32 = 16,
) -> Argon2idHasher {
  let p = if parallelism < 1 {
    1
  } else if parallelism > 16 {
    16
  } else {
    parallelism
  }
  let min_m = 8 * p
  let m = if memory_kib < min_m {
    min_m
  } else {
    memory_kib / (4 * p) * (4 * p)
  }
  let t = if iterations < 1 { 1 } else { iterations }
  let len = if tag_len < 16 { 16 } else if tag_len > 64 { 64 } else { tag_len }
  let min_cap_m = if m > min_m { m } else { min_m }
  {
    memory_kib: m,
    iterations: t,
    parallelism: p,
    tag_len: len,
    max_memory_kib: if max_memory_kib < min_cap_m {
      min_cap_m
    } else {
      max_memory_kib
    },
    max_iterations: if max_iterations < t {
      t
    } else {
      max_iterations
    },
    max_parallelism: if max_parallelism < p {
      p
    } else {
      max_parallelism
    },
  }
}

///|
/// OWASP minimum recommended Argon2id preset (19 MiB, 2 iterations, p=1) for Native/Node servers.
pub fn Argon2idHasher::owasp() -> Argon2idHasher {
  Argon2idHasher::Argon2idHasher(memory_kib=19_456, iterations=2, parallelism=1)
}

///|
/// Fast low-memory Argon2id preset intended exclusively for unit tests.
pub fn Argon2idHasher::testing() -> Argon2idHasher {
  Argon2idHasher::Argon2idHasher(memory_kib=256, iterations=1, parallelism=1)
}

///|
fn argon2id_raw(
  password : BytesView,
  salt : BytesView,
  memory_kib : Int32,
  iterations : Int32,
  parallelism : Int32,
  tag_len : Int32,
) -> Bytes raise SecurityError {
  let lanes = if parallelism < 1 { 1 } else { parallelism }
  let min_blocks = 8 * lanes
  let m_blocks = if memory_kib < min_blocks {
    min_blocks
  } else {
    memory_kib / (4 * lanes) * (4 * lanes)
  }
  let lane_len = m_blocks / lanes
  let seg_len = lane_len / 4
  let h0_buf = Buffer()
  write_u32_le_buf(h0_buf, lanes.reinterpret_as_uint())
  write_u32_le_buf(h0_buf, tag_len.reinterpret_as_uint())
  write_u32_le_buf(h0_buf, memory_kib.reinterpret_as_uint())
  write_u32_le_buf(h0_buf, iterations.reinterpret_as_uint())
  write_u32_le_buf(h0_buf, 0x13U) // version 19
  write_u32_le_buf(h0_buf, 2U) // Argon2id
  write_u32_le_buf(h0_buf, password.length().reinterpret_as_uint())
  h0_buf.write_bytesview(password)
  write_u32_le_buf(h0_buf, salt.length().reinterpret_as_uint())
  h0_buf.write_bytesview(salt)
  write_u32_le_buf(h0_buf, 0U) // secret len
  write_u32_le_buf(h0_buf, 0U) // associated data len
  let h0 = @crypto.blake2b(h0_buf.to_bytes()[:], out_len=64) catch {
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
  let mem : Array[FixedArray[UInt64]] = []
  for _i in 0..<m_blocks {
    mem.push(FixedArray::make(128, 0UL))
  }
  // Initialize blocks 0 and 1 for every lane
  for lane in 0..<lanes {
    for idx in 0..<2 {
      let b = Buffer(capacity=72)
      b.write_bytesview(h0[:])
      write_u32_le_buf(b, idx.reinterpret_as_uint())
      write_u32_le_buf(b, lane.reinterpret_as_uint())
      mem[lane * lane_len + idx] = bytes_to_block128(
        argon2_h_prime(b.to_bytes()[:], 1024),
      )
    }
  }
  let zero_blk : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  let scratch_r : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  let scratch_z : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  let addr_in : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  let addr_tmp : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  let addr_blk : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  for pass in 0..<iterations {
    for slice in 0..<4 {
      let data_independent = pass == 0 && slice < 2
      for lane in 0..<lanes {
        let mut addr_ctr : UInt64 = 0UL
        for idx_in_seg in 0..<seg_len {
          let cur_col = slice * seg_len + idx_in_seg
          // RFC 9106 §3.4.1.2: generate address block at idx_in_seg % 128 == 0 BEFORE
          // skipping blocks 0 and 1 in pass=0, slice=0, so addr_blk[2..127] is populated!
          if data_independent && idx_in_seg % 128 == 0 {
            addr_ctr = addr_ctr + 1UL
            addr_in[0] = pass.to_uint64()
            addr_in[1] = lane.to_uint64()
            addr_in[2] = slice.to_uint64()
            addr_in[3] = m_blocks.to_uint64()
            addr_in[4] = iterations.to_uint64()
            addr_in[5] = 2UL
            addr_in[6] = addr_ctr
            argon2_compress_block_into(
              addr_tmp, zero_blk, addr_in, false, scratch_r, scratch_z,
            )
            argon2_compress_block_into(
              addr_blk, zero_blk, addr_tmp, false, scratch_r, scratch_z,
            )
          }
          if pass == 0 && slice == 0 && idx_in_seg < 2 {
            continue
          }
          let cur_pos = lane * lane_len + cur_col
          let prev_col = if cur_col == 0 { lane_len - 1 } else { cur_col - 1 }
          let prev_pos = lane * lane_len + prev_col
          let pseudo_rand : UInt64 = if data_independent {
            addr_blk[idx_in_seg % 128]
          } else {
            mem[prev_pos][0]
          }
          let j1 = pseudo_rand & 0xFFFFFFFFUL
          let j2 = pseudo_rand >> 32
          let ref_lane = if pass == 0 && slice == 0 {
            lane
          } else {
            (j2 % lanes.to_uint64()).to_int()
          }
          let same_lane = ref_lane == lane
          let ref_area = if pass == 0 {
            if slice == 0 {
              idx_in_seg - 1
            } else if same_lane {
              slice * seg_len + idx_in_seg - 1
            } else {
              slice * seg_len - (if idx_in_seg == 0 { 1 } else { 0 })
            }
          } else if same_lane {
            lane_len - seg_len + idx_in_seg - 1
          } else {
            lane_len - seg_len - (if idx_in_seg == 0 { 1 } else { 0 })
          }
          let x = (j1 * j1) >> 32
          let y = (ref_area.to_uint64() * x) >> 32
          let rel = (ref_area.to_uint64() - 1UL - y).to_int()
          let start_pos = if pass == 0 { 0 } else { (slice + 1) % 4 * seg_len }
          let ref_col = (start_pos + rel) % lane_len
          let ref_pos = ref_lane * lane_len + ref_col
          argon2_compress_block_into(
            mem[cur_pos],
            mem[prev_pos],
            mem[ref_pos],
            pass > 0,
            scratch_r,
            scratch_z,
          )
        }
      }
    }
  }
  let final_blk : FixedArray[UInt64] = FixedArray::make(128, 0UL)
  for lane in 0..<lanes {
    let last_in_lane = mem[lane * lane_len + lane_len - 1]
    for k in 0..<128 {
      final_blk[k] = final_blk[k] ^ last_in_lane[k]
    }
  }
  let final_bytes = block128_to_bytes(final_blk)
  argon2_h_prime(final_bytes[:], tag_len)
}

///|
pub impl PasswordHasher for Argon2idHasher with fn hash_password(
  self,
  password,
  salt~,
) -> String raise SecurityError {
  let tag = argon2id_raw(
    @utf8.encode(password)[:],
    salt,
    self.memory_kib,
    self.iterations,
    self.parallelism,
    self.tag_len,
  )
  let s_b64 = phc_base64_encode(salt)
  let t_b64 = phc_base64_encode(tag[:])
  "$argon2id$v=19$m=\{self.memory_kib},t=\{self.iterations},p=\{self.parallelism}$\{s_b64}$\{t_b64}"
}

///|
pub impl PasswordHasher for Argon2idHasher with fn verify_password(
  self,
  password,
  encoded,
) -> Bool raise SecurityError {
  let parts : Array[String] = []
  for p in encoded.split("$") {
    parts.push(p.to_owned())
  }
  // ["", "argon2id", "v=19", "m=...,t=...,p=...", salt, tag]
  if parts.length() != 6 ||
    parts[0] != "" ||
    parts[1] != "argon2id" ||
    parts[2] != "v=19" {
    raise SecurityError::InvalidPasswordHash("malformed argon2id PHC string")
  }
  let mut m = 0
  let mut t = 0
  let mut p = 0
  for kv in parts[3].split(",") {
    match kv.find("=") {
      Some(idx) => {
        let k = kv[:idx].to_owned()
        let v = @string.parse_int(kv[idx + 1:]) catch {
          _ =>
            raise SecurityError::InvalidPasswordHash(
              "invalid argon2id numeric param",
            )
        }
        if k == "m" {
          m = v
        } else if k == "t" {
          t = v
        } else if k == "p" {
          p = v
        }
      }
      None => ()
    }
  }
  if p < 1 ||
    p > self.max_parallelism ||
    t < 1 ||
    t > self.max_iterations ||
    m < 8 * p ||
    m > self.max_memory_kib {
    raise SecurityError::InvalidPasswordHash(
      "argon2id parameters out of allowed safety bounds (m=\{m}, t=\{t}, p=\{p})",
    )
  }
  let salt = phc_base64_decode(parts[4])
  let expected = phc_base64_decode(parts[5])
  if expected.length() < 16 || expected.length() > 64 {
    raise SecurityError::InvalidPasswordHash("invalid argon2id tag length")
  }
  let actual = argon2id_raw(
    @utf8.encode(password)[:],
    salt[:],
    m,
    t,
    p,
    expected.length(),
  )
  @crypto.constant_time_equal(actual[:], expected[:])
}

///|
pub extend Argon2idHasher with PasswordHasher::{
  hash_password,
  verify_password,
  hash_password_auto,
}

///|
/// PBKDF2-HMAC-SHA256 PasswordHasher outputting PHC `$pbkdf2-sha256$i=...$salt$hash`.
/// Prefer `Argon2idHasher` on Native/Node servers; use `Pbkdf2Hasher` when constrained by
/// edge-worker memory/CPU budgets (e.g. Cloudflare Workers).
#derive(Debug, Eq)
pub struct Pbkdf2Hasher {
  iterations : Int32
  dk_len : Int32
}

///|
pub fn Pbkdf2Hasher::Pbkdf2Hasher(
  iterations~ : Int32 = 100_000,
  dk_len~ : Int32 = 32,
) -> Pbkdf2Hasher {
  { iterations, dk_len, }
}

///|
/// OWASP-aligned PBKDF2-HMAC-SHA256 preset (600,000 iterations).
pub fn Pbkdf2Hasher::owasp() -> Pbkdf2Hasher {
  Pbkdf2Hasher::Pbkdf2Hasher(iterations=600_000)
}

///|
/// Edge-worker PBKDF2-HMAC-SHA256 preset (100,000 iterations, compatible with Cloudflare Workers CPU limits).
pub fn Pbkdf2Hasher::edge_worker() -> Pbkdf2Hasher {
  Pbkdf2Hasher::Pbkdf2Hasher(iterations=100_000)
}

///|
/// Fast PBKDF2-HMAC-SHA256 preset intended exclusively for unit tests.
pub fn Pbkdf2Hasher::testing() -> Pbkdf2Hasher {
  Pbkdf2Hasher::Pbkdf2Hasher(iterations=1_000)
}

///|
pub impl PasswordHasher for Pbkdf2Hasher with fn hash_password(
  self,
  password,
  salt~,
) -> String raise SecurityError {
  let dk = @crypto.pbkdf2_hmac_sha256(
    password=@utf8.encode(password)[:],
    salt~,
    iterations=self.iterations,
    dk_len=self.dk_len,
  ) catch {
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
  "$pbkdf2-sha256$i=\{self.iterations}$\{@crypto.base64url_encode(salt)}$\{@crypto.base64url_encode(dk[:])}"
}

///|
pub impl PasswordHasher for Pbkdf2Hasher with fn verify_password(
  _self,
  password,
  encoded,
) -> Bool raise SecurityError {
  let parts : Array[String] = []
  for p in encoded.split("$") {
    parts.push(p.to_owned())
  }
  if parts.length() != 5 ||
    parts[1] != "pbkdf2-sha256" ||
    !parts[2].has_prefix("i=") {
    raise SecurityError::InvalidPasswordHash("malformed pbkdf2 PHC string")
  }
  let iters = @string.parse_int(parts[2][2:]) catch {
    _ => raise SecurityError::InvalidPasswordHash("invalid iterations")
  }
  let salt = @crypto.base64url_decode(parts[3]) catch {
    _ => raise SecurityError::InvalidPasswordHash("invalid salt")
  }
  let expected = @crypto.base64url_decode(parts[4]) catch {
    _ => raise SecurityError::InvalidPasswordHash("invalid digest")
  }
  let actual = @crypto.pbkdf2_hmac_sha256(
    password=@utf8.encode(password)[:],
    salt=salt[:],
    iterations=iters,
    dk_len=expected.length(),
  ) catch {
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
  @crypto.constant_time_equal(actual[:], expected[:])
}

///|
pub extend Pbkdf2Hasher with PasswordHasher::{
  hash_password,
  verify_password,
  hash_password_auto,
}
