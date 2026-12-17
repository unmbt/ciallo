///|
/// Lock-owner token entropy generator for standalone Wasm target.
let wasm_lock_nonce_counter : Ref[UInt64] = { val: 1UL, }

///|
fn generate_lock_random_hex() -> String {
  let seq = wasm_lock_nonce_counter.val
  wasm_lock_nonce_counter.val = seq + 1UL
  let t = @async.now().reinterpret_as_uint64()
  let mut x = (t ^ (seq * 0x9e3779b97f4a7c15UL)) + 0x9e3779b97f4a7c15UL
  let bytes : Array[Byte] = Array::make(16, b'\x00')
  for i in 0..<16 {
    x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9UL
    x = (x ^ (x >> 27)) * 0x94d049bb133111ebUL
    x = x ^ (x >> 31)
    bytes[i] = (x & 0xFFUL).to_int().to_byte()
  }
  bytes_to_lower_hex(Bytes::from_array(bytes))
}
