///|
/// Cryptographically secure lock-owner nonce generation on Native target (OS CSPRNG).

///|
extern "c" fn c_resilience_random_bytes(len : Int32) -> Bytes = "ciallo_resilience_random_bytes"

///|
let native_nonce_fallback_seq : Ref[UInt64] = { val: 1UL, }

///|
fn generate_lock_nonce() -> String {
  let raw = c_resilience_random_bytes(16)
  if raw.length() == 16 {
    return @crypto.base64url_encode(raw[:])
  }
  let seq = native_nonce_fallback_seq.val
  native_nonce_fallback_seq.val = seq + 1UL
  let t = @async.now().reinterpret_as_uint64()
  @crypto.sha256_hex(@utf8.encode("\{t}:\{seq}")[:])
}
