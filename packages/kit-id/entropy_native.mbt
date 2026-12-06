///|
#borrow(buf)
extern "c" fn c_id_random_fill(buf : FixedArray[Byte], len : Int32) -> Int32 = "ciallo_id_random_fill"

///|
/// Configures an explicit entropy provider (only used on Wasm/Wasm-GC targets; no-op on Native).
pub fn set_wasm_entropy_source(_provider : () -> Bytes) -> Unit {
  ()
}

///|
fn host_random_bytes_44() -> FixedArray[Byte] {
  let buf : FixedArray[Byte] = FixedArray::make(44, b'\x00')
  let ok = c_id_random_fill(buf, 44)
  if ok == 0 {
    abort("ciallo-id: OS CSPRNG (/dev/urandom or rand_s) unavailable")
  }
  buf
}
