///|
/// Pure MoonBit asymmetric signature primitives for JWT / JWKS verification & signing:
/// - EdDSA (Ed25519, RFC 8032)
/// - ES256 (ECDSA P-256 + SHA-256, FIPS 186-4 / RFC 7518)
/// - RS256 (RSASSA-PKCS1-v1_5 + SHA-256, RFC 8017)

///|
fn mod_pos(a : BigInt, m : BigInt) -> BigInt {
  let r = a % m
  if r < BigInt::from_int(0) {
    r + m
  } else {
    r
  }
}

///|
fn mod_inv_prime(a : BigInt, p : BigInt) -> BigInt {
  mod_pos(a, p).pow(p - BigInt::from_int(2), modulus=p)
}

///|
fn bytes_le_to_bigint_sec(data : BytesView) -> BigInt {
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
fn bigint_to_bytes_le_sec(v : BigInt, length : Int32) -> Bytes {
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
fn bigint_to_bytes_be_padded(v : BigInt, length : Int32) -> Bytes {
  let raw = v.to_octets(length~)
  if raw.length() == length {
    raw
  } else if raw.length() > length {
    raw[raw.length() - length:].to_owned()
  } else {
    let out : FixedArray[Byte] = FixedArray::make(length, b'\x00')
    let off = length - raw.length()
    for i in 0..<raw.length() {
      out[off + i] = raw[i]
    }
    Bytes::from_array(out)
  }
}

///|
fn hex_to_bigint(hex : String) -> BigInt {
  let bytes : Array[Byte] = []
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
    bytes.push(((hv << 4) | lv).to_byte())
    i = i + 2
  }
  BigInt::from_octets(Bytes::from_array(bytes)[:])
}

// ======================== Ed25519 (RFC 8032) ========================

///|
let ed_p : BigInt = (BigInt::from_int(1) << 255) - BigInt::from_int(19)

///|
let ed_l : BigInt = (BigInt::from_int(1) << 252) +
  hex_to_bigint("14def9dea2f79cd65812631a5cf5d3ed")

///|
let ed_d : BigInt = mod_pos(
  BigInt::from_int(-121665) * mod_inv_prime(BigInt::from_int(121666), ed_p),
  ed_p,
)

///|
let ed_sqrt_m1 : BigInt = BigInt::from_int(2).pow(
  (ed_p - BigInt::from_int(1)) / BigInt::from_int(4),
  modulus=ed_p,
)

///|
let ed_by : BigInt = mod_pos(
  BigInt::from_int(4) * mod_inv_prime(BigInt::from_int(5), ed_p),
  ed_p,
)

///|
fn ed_recover_x(y : BigInt, sign : Int32) -> BigInt? {
  if y >= ed_p {
    return None
  }
  let y2 = mod_pos(y * y, ed_p)
  let u = mod_pos(y2 - BigInt::from_int(1), ed_p)
  let v = mod_pos(ed_d * y2 + BigInt::from_int(1), ed_p)
  let x2 = mod_pos(u * mod_inv_prime(v, ed_p), ed_p)
  if x2.is_zero() {
    if sign == 1 {
      return None
    } else {
      return Some(BigInt::from_int(0))
    }
  }
  let mut x = x2.pow(
    (ed_p + BigInt::from_int(3)) / BigInt::from_int(8),
    modulus=ed_p,
  )
  if mod_pos(x * x - x2, ed_p) != BigInt::from_int(0) {
    x = mod_pos(x * ed_sqrt_m1, ed_p)
  }
  if mod_pos(x * x - x2, ed_p) != BigInt::from_int(0) {
    return None
  }
  if (x & BigInt::from_int(1)).to_int() != sign {
    x = ed_p - x
  }
  Some(x)
}

///|
priv struct EdPoint {
  x : BigInt
  y : BigInt
  z : BigInt
  t : BigInt
}

///|
fn ed_identity() -> EdPoint {
  {
    x: BigInt::from_int(0),
    y: BigInt::from_int(1),
    z: BigInt::from_int(1),
    t: BigInt::from_int(0),
  }
}

///|
let ed_base : EdPoint = {
  let bx = ed_recover_x(ed_by, 0).unwrap()
  { x: bx, y: ed_by, z: BigInt::from_int(1), t: mod_pos(bx * ed_by, ed_p), }
}

///|
fn ed_point_add(p1 : EdPoint, p2 : EdPoint) -> EdPoint {
  let a = mod_pos((p1.y - p1.x) * (p2.y - p2.x), ed_p)
  let b = mod_pos((p1.y + p1.x) * (p2.y + p2.x), ed_p)
  let c = mod_pos(BigInt::from_int(2) * p1.t * p2.t * ed_d, ed_p)
  let d = mod_pos(BigInt::from_int(2) * p1.z * p2.z, ed_p)
  let e = mod_pos(b - a, ed_p)
  let f = mod_pos(d - c, ed_p)
  let g = mod_pos(d + c, ed_p)
  let h = mod_pos(b + a, ed_p)
  {
    x: mod_pos(e * f, ed_p),
    y: mod_pos(g * h, ed_p),
    z: mod_pos(f * g, ed_p),
    t: mod_pos(e * h, ed_p),
  }
}

///|
fn ed_point_mul(pt : EdPoint, scalar : BigInt) -> EdPoint {
  let mut q = ed_identity()
  let mut p = pt
  let mut k = scalar
  let zero = BigInt::from_int(0)
  let one = BigInt::from_int(1)
  while k > zero {
    if (k & one) == one {
      q = ed_point_add(q, p)
    }
    p = ed_point_add(p, p)
    k = k >> 1
  }
  q
}

///|
fn ed_point_equal(p1 : EdPoint, p2 : EdPoint) -> Bool {
  mod_pos(p1.x * p2.z - p2.x * p1.z, ed_p).is_zero() &&
  mod_pos(p1.y * p2.z - p2.y * p1.z, ed_p).is_zero()
}

///|
fn ed_point_encode(pt : EdPoint) -> Bytes {
  let zinv = mod_inv_prime(pt.z, ed_p)
  let x = mod_pos(pt.x * zinv, ed_p)
  let y = mod_pos(pt.y * zinv, ed_p)
  let encoded = bigint_to_bytes_le_sec(y, 32)
  let out : FixedArray[Byte] = FixedArray::make(32, b'\x00')
  for i in 0..<32 {
    out[i] = encoded[i]
  }
  if (x & BigInt::from_int(1)).to_int() == 1 {
    out[31] = (out[31].to_int() | 0x80).to_byte()
  }
  Bytes::from_array(out)
}

///|
fn ed_point_decode(bytes : BytesView) -> EdPoint? {
  if bytes.length() != 32 {
    return None
  }
  let sign = (bytes[31].to_int() >> 7) & 1
  let copy : FixedArray[Byte] = FixedArray::make(32, b'\x00')
  for i in 0..<32 {
    copy[i] = bytes[i]
  }
  copy[31] = (copy[31].to_int() & 0x7F).to_byte()
  let y = bytes_le_to_bigint_sec(Bytes::from_array(copy)[:])
  match ed_recover_x(y, sign) {
    Some(x) => Some({ x, y, z: BigInt::from_int(1), t: mod_pos(x * y, ed_p), })
    None => None
  }
}

///|
fn ed_clamp_scalar(h32 : BytesView) -> BigInt {
  let b : FixedArray[Byte] = FixedArray::make(32, b'\x00')
  for i in 0..<32 {
    b[i] = h32[i]
  }
  b[0] = (b[0].to_int() & 248).to_byte()
  b[31] = ((b[31].to_int() & 127) | 64).to_byte()
  bytes_le_to_bigint_sec(Bytes::from_array(b)[:])
}

///|
/// Derives the 32-byte Ed25519 public key from a 32-byte private seed (RFC 8032 §5.1.5).
pub fn ed25519_public_key_from_seed(
  seed : BytesView,
) -> Bytes raise SecurityError {
  if seed.length() != 32 {
    raise SecurityError::CryptoFailure("Ed25519 seed must be 32 bytes")
  }
  let h = @crypto.sha512(seed)
  let a = ed_clamp_scalar(h[:32])
  ed_point_encode(ed_point_mul(ed_base, a))
}

///|
/// Signs `message` with a 32-byte Ed25519 seed, returning the 64-byte RFC 8032 signature.
pub fn ed25519_sign(
  seed~ : BytesView,
  message~ : BytesView,
) -> Bytes raise SecurityError {
  if seed.length() != 32 {
    raise SecurityError::CryptoFailure("Ed25519 seed must be 32 bytes")
  }
  let h = @crypto.sha512(seed)
  let a = ed_clamp_scalar(h[:32])
  let prefix = h[32:64]
  let pub_bytes = ed_point_encode(ed_point_mul(ed_base, a))

  let r_buf = Buffer(capacity=32 + message.length())
  r_buf.write_bytesview(prefix)
  r_buf.write_bytesview(message)
  let r_hash = @crypto.sha512(r_buf.to_bytes()[:])
  let r = bytes_le_to_bigint_sec(r_hash[:]) % ed_l
  let r_enc = ed_point_encode(ed_point_mul(ed_base, r))

  let k_buf = Buffer(capacity=64 + message.length())
  k_buf.write_bytesview(r_enc[:])
  k_buf.write_bytesview(pub_bytes[:])
  k_buf.write_bytesview(message)
  let k_hash = @crypto.sha512(k_buf.to_bytes()[:])
  let k = bytes_le_to_bigint_sec(k_hash[:]) % ed_l
  let s = (r + k * a) % ed_l
  let s_enc = bigint_to_bytes_le_sec(s, 32)

  let sig = Buffer(capacity=64)
  sig.write_bytesview(r_enc[:])
  sig.write_bytesview(s_enc[:])
  sig.to_bytes()
}

///|
fn ed_point_is_identity(pt : EdPoint) -> Bool {
  mod_pos(pt.x, ed_p).is_zero() && mod_pos(pt.y - pt.z, ed_p).is_zero()
}

///|
/// Verifies an RFC 8032 Ed25519 signature (32-byte public key, 64-byte signature).
/// Rejects small-order torsion public keys (`[8]A == identity`) to prevent universal forgery.
pub fn ed25519_verify(
  public_key~ : BytesView,
  message~ : BytesView,
  signature~ : BytesView,
) -> Bool {
  if public_key.length() != 32 || signature.length() != 64 {
    return false
  }
  let a_pt = match ed_point_decode(public_key) {
    Some(pt) => pt
    None => return false
  }
  if ed_point_is_identity(ed_point_mul(a_pt, BigInt::from_int(8))) {
    return false
  }
  let r_bytes = signature[:32]
  let r_pt = match ed_point_decode(r_bytes) {
    Some(pt) => pt
    None => return false
  }
  let s = bytes_le_to_bigint_sec(signature[32:64])
  if s >= ed_l {
    return false
  }
  let k_buf = Buffer(capacity=64 + message.length())
  k_buf.write_bytesview(r_bytes)
  k_buf.write_bytesview(public_key)
  k_buf.write_bytesview(message)
  let k_hash = @crypto.sha512(k_buf.to_bytes()[:])
  let k = bytes_le_to_bigint_sec(k_hash[:]) % ed_l
  let lhs = ed_point_mul(ed_base, s)
  let rhs = ed_point_add(r_pt, ed_point_mul(a_pt, k))
  ed_point_equal(lhs, rhs)
}

// ======================== ECDSA P-256 / ES256 (FIPS 186-4 / RFC 7518) ========================

///|
let p256_p : BigInt = hex_to_bigint(
  "ffffffff00000001000000000000000000000000ffffffffffffffffffffffff",
)

///|
let p256_a : BigInt = p256_p - BigInt::from_int(3)

///|
let p256_b : BigInt = hex_to_bigint(
  "5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b",
)

///|
let p256_n : BigInt = hex_to_bigint(
  "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551",
)

///|
let p256_gx : BigInt = hex_to_bigint(
  "6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296",
)

///|
let p256_gy : BigInt = hex_to_bigint(
  "4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5",
)

///|
priv struct P256Point {
  x : BigInt
  y : BigInt
  infinity : Bool
}

///|
fn p256_inf() -> P256Point {
  { x: BigInt::from_int(0), y: BigInt::from_int(0), infinity: true, }
}

///|
let p256_g : P256Point = { x: p256_gx, y: p256_gy, infinity: false, }

///|
fn p256_on_curve(x : BigInt, y : BigInt) -> Bool {
  let zero = BigInt::from_int(0)
  if x < zero || x >= p256_p || y < zero || y >= p256_p {
    return false
  }
  let lhs = mod_pos(y * y, p256_p)
  let rhs = mod_pos(x * x * x + p256_a * x + p256_b, p256_p)
  lhs == rhs
}

///|
fn p256_add(p1 : P256Point, p2 : P256Point) -> P256Point {
  if p1.infinity {
    return p2
  }
  if p2.infinity {
    return p1
  }
  if p1.x == p2.x {
    if mod_pos(p1.y + p2.y, p256_p).is_zero() {
      return p256_inf()
    }
    // Point doubling
    let num = mod_pos(BigInt::from_int(3) * p1.x * p1.x + p256_a, p256_p)
    let den = mod_inv_prime(BigInt::from_int(2) * p1.y, p256_p)
    let lam = mod_pos(num * den, p256_p)
    let x3 = mod_pos(lam * lam - BigInt::from_int(2) * p1.x, p256_p)
    let y3 = mod_pos(lam * (p1.x - x3) - p1.y, p256_p)
    return { x: x3, y: y3, infinity: false, }
  }
  let num = mod_pos(p2.y - p1.y, p256_p)
  let den = mod_inv_prime(p2.x - p1.x, p256_p)
  let lam = mod_pos(num * den, p256_p)
  let x3 = mod_pos(lam * lam - p1.x - p2.x, p256_p)
  let y3 = mod_pos(lam * (p1.x - x3) - p1.y, p256_p)
  { x: x3, y: y3, infinity: false, }
}

///|
fn p256_mul(pt : P256Point, scalar : BigInt) -> P256Point {
  let mut res = p256_inf()
  let mut addend = pt
  let mut k = scalar
  let zero = BigInt::from_int(0)
  let one = BigInt::from_int(1)
  while k > zero {
    if (k & one) == one {
      res = p256_add(res, addend)
    }
    addend = p256_add(addend, addend)
    k = k >> 1
  }
  res
}

///|
/// Derives the `(x, y)` 32-byte big-endian public key coordinates for a P-256 private scalar `priv_d`.
pub fn es256_public_key_from_private(
  priv_d : BytesView,
) -> (Bytes, Bytes) raise SecurityError {
  if priv_d.length() != 32 {
    raise SecurityError::CryptoFailure("P-256 private key must be 32 bytes")
  }
  let d = BigInt::from_octets(priv_d)
  let one = BigInt::from_int(1)
  if d < one || d >= p256_n {
    raise SecurityError::CryptoFailure("P-256 private key out of range")
  }
  let pt = p256_mul(p256_g, d)
  if pt.infinity {
    raise SecurityError::CryptoFailure("degenerate P-256 public key")
  }
  (bigint_to_bytes_be_padded(pt.x, 32), bigint_to_bytes_be_padded(pt.y, 32))
}

///|
/// Signs `message` with ECDSA P-256 + SHA-256 using an explicit 32-byte nonce `nonce_k`
/// (RFC 7518 JWS format: 64-byte raw `r || s`).
pub fn es256_sign(
  priv_d~ : BytesView,
  message~ : BytesView,
  nonce_k~ : BytesView,
) -> Bytes raise SecurityError {
  if priv_d.length() != 32 || nonce_k.length() != 32 {
    raise SecurityError::CryptoFailure("ES256 key and nonce must be 32 bytes")
  }
  let d = BigInt::from_octets(priv_d)
  let k = BigInt::from_octets(nonce_k) % p256_n
  let one = BigInt::from_int(1)
  if d < one || d >= p256_n || k < one {
    raise SecurityError::CryptoFailure("invalid ES256 scalar or nonce")
  }
  let z = BigInt::from_octets(@crypto.sha256(message)[:])
  let r_pt = p256_mul(p256_g, k)
  let r = r_pt.x % p256_n
  if r.is_zero() {
    raise SecurityError::CryptoFailure("ES256 nonce produced r == 0")
  }
  let k_inv = mod_inv_prime(k, p256_n)
  let s = mod_pos(k_inv * (z + r * d), p256_n)
  if s.is_zero() {
    raise SecurityError::CryptoFailure("ES256 nonce produced s == 0")
  }
  let out = Buffer(capacity=64)
  out.write_bytesview(bigint_to_bytes_be_padded(r, 32)[:])
  out.write_bytesview(bigint_to_bytes_be_padded(s, 32)[:])
  out.to_bytes()
}

///|
/// Verifies an RFC 7518 ES256 (ECDSA P-256 + SHA-256) 64-byte `r || s` signature.
pub fn es256_verify(
  pub_x~ : BytesView,
  pub_y~ : BytesView,
  message~ : BytesView,
  signature~ : BytesView,
) -> Bool {
  if pub_x.length() != 32 || pub_y.length() != 32 || signature.length() != 64 {
    return false
  }
  let qx = BigInt::from_octets(pub_x)
  let qy = BigInt::from_octets(pub_y)
  if !p256_on_curve(qx, qy) {
    return false
  }
  let r = BigInt::from_octets(signature[:32])
  let s = BigInt::from_octets(signature[32:64])
  let one = BigInt::from_int(1)
  if r < one || r >= p256_n || s < one || s >= p256_n {
    return false
  }
  let z = BigInt::from_octets(@crypto.sha256(message)[:])
  let w = mod_inv_prime(s, p256_n)
  let u1 = mod_pos(z * w, p256_n)
  let u2 = mod_pos(r * w, p256_n)
  let q_pt : P256Point = { x: qx, y: qy, infinity: false, }
  let pt = p256_add(p256_mul(p256_g, u1), p256_mul(q_pt, u2))
  if pt.infinity {
    return false
  }
  pt.x % p256_n == r
}

// ======================== RS256 (RSASSA-PKCS1-v1_5 SHA-256, RFC 8017) ========================

///|
/// DER DigestInfo prefix for SHA-256 (RFC 8017 §9.2):
/// `30 31 30 0d 06 09 60 86 48 01 65 03 04 02 01 05 00 04 20`
let sha256_digest_info_prefix : Bytes = b"\x30\x31\x30\x0d\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x01\x05\x00\x04\x20"

///|
fn emsa_pkcs1_v15_sha256(
  message : BytesView,
  em_len : Int32,
) -> Bytes raise SecurityError {
  let digest = @crypto.sha256(message)
  let t_len = sha256_digest_info_prefix.length() + digest.length() // 19 + 32 = 51
  if em_len < t_len + 11 {
    raise SecurityError::CryptoFailure("RSA modulus too short for RS256")
  }
  let ps_len = em_len - t_len - 3
  let out : FixedArray[Byte] = FixedArray::make(em_len, b'\x00')
  out[0] = b'\x00'
  out[1] = b'\x01'
  for i in 0..<ps_len {
    out[2 + i] = b'\xff'
  }
  out[2 + ps_len] = b'\x00'
  let base = 3 + ps_len
  for i in 0..<sha256_digest_info_prefix.length() {
    out[base + i] = sha256_digest_info_prefix[i]
  }
  let d_base = base + sha256_digest_info_prefix.length()
  for i in 0..<digest.length() {
    out[d_base + i] = digest[i]
  }
  Bytes::from_array(out)
}

///|
/// Signs `message` using RSASSA-PKCS1-v1_5 with SHA-256 (`RS256`).
/// Enforces RFC 7518 §3.3 minimum 2048-bit RSA modulus (max 8192 bits).
pub fn rs256_sign(
  modulus_n~ : BytesView,
  private_d~ : BytesView,
  message~ : BytesView,
) -> Bytes raise SecurityError {
  let n = BigInt::from_octets(modulus_n)
  let d = BigInt::from_octets(private_d)
  let bits = n.bit_length()
  let k = (bits + 7) / 8
  if bits < 2048 || bits > 8192 || (n & BigInt::from_int(1)).is_zero() {
    raise SecurityError::CryptoFailure(
      "RS256 requires an odd RSA modulus between 2048 and 8192 bits",
    )
  }
  let em = emsa_pkcs1_v15_sha256(message, k)
  let m = BigInt::from_octets(em[:])
  let s = m.pow(d, modulus=n)
  bigint_to_bytes_be_padded(s, k)
}

///|
/// Verifies an RSASSA-PKCS1-v1_5 SHA-256 (`RS256`) signature against RSA public key `(n, e)`.
/// Enforces RFC 7518 §3.3 minimum 2048-bit modulus, odd `n`/`e`, and bounds `e <= 64 bits` against CPU DoS.
pub fn rs256_verify(
  modulus_n~ : BytesView,
  exponent_e~ : BytesView,
  message~ : BytesView,
  signature~ : BytesView,
) -> Bool {
  if modulus_n.is_empty() || exponent_e.is_empty() || signature.is_empty() {
    return false
  }
  let n = BigInt::from_octets(modulus_n)
  let e = BigInt::from_octets(exponent_e)
  let bits = n.bit_length()
  let k = (bits + 7) / 8
  let one = BigInt::from_int(1)
  if bits < 2048 ||
    bits > 8192 ||
    (n & one).is_zero() ||
    e < BigInt::from_int(3) ||
    (e & one).is_zero() ||
    e.bit_length() > 64 ||
    signature.length() != k {
    return false
  }
  let s = BigInt::from_octets(signature)
  if s >= n {
    return false
  }
  let m = s.pow(e, modulus=n)
  let em = bigint_to_bytes_be_padded(m, k)
  let expected = emsa_pkcs1_v15_sha256(message, k) catch { _ => return false }
  @crypto.constant_time_equal(em[:], expected[:])
}
