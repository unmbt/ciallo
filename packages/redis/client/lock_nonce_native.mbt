///|
/// Cryptographically secure lock-owner token entropy on Native target (OS CSPRNG).
extern "c" fn c_redis_lock_random_bytes(len : Int32) -> Bytes = "ciallo_redis_lock_random_bytes"

///|
let native_lock_fallback_seq : Ref[UInt64] = { val: 1UL, }

///|
fn generate_lock_random_hex() -> String {
  let raw = c_redis_lock_random_bytes(16)
  if raw.length() == 16 {
    return bytes_to_lower_hex(raw)
  }
  let seq = native_lock_fallback_seq.val
  native_lock_fallback_seq.val = seq + 1UL
  let t = @async.now().reinterpret_as_uint64()
  sha1_str_hex("ciallo-redis-lock:\{t}:\{seq}")
}
