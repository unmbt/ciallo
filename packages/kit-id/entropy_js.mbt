///|
extern "js" fn js_id_random_fill(buf : FixedArray[Byte], len : Int32) -> Bool =
  #| (buf, len) => {
  #|   if (typeof globalThis.crypto !== "undefined" && typeof globalThis.crypto.getRandomValues === "function") {
  #|     const tmp = new Uint8Array(len);
  #|     globalThis.crypto.getRandomValues(tmp);
  #|     for (let i = 0; i < len; i++) buf[i] = tmp[i];
  #|     return true;
  #|   }
  #|   return false;
  #| }

///|
/// Configures an explicit entropy provider (only used on Wasm/Wasm-GC targets; no-op on JS).
pub fn set_wasm_entropy_source(_provider : () -> Bytes) -> Unit {
  ()
}

///|
fn host_random_bytes_44() -> FixedArray[Byte] {
  let buf : FixedArray[Byte] = FixedArray::make(44, b'\x00')
  if !js_id_random_fill(buf, 44) {
    abort("ciallo-id: globalThis.crypto.getRandomValues is unavailable")
  }
  buf
}
