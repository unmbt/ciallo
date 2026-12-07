///|
extern "js" fn js_sec_fill_random(buf : FixedArray[Byte], len : Int32) -> Bool =
  #| (buf, len) => {
  #|   if (typeof globalThis.crypto === "undefined" || typeof globalThis.crypto.getRandomValues !== "function") {
  #|     return false;
  #|   }
  #|   const tmp = new Uint8Array(len);
  #|   for (let off = 0; off < len; off += 65536) {
  #|     const end = Math.min(off + 65536, len);
  #|     globalThis.crypto.getRandomValues(tmp.subarray(off, end));
  #|   }
  #|   for (let i = 0; i < len; i++) {
  #|     buf[i] = tmp[i];
  #|   }
  #|   return true;
  #| }

///|
/// Configures an explicit host CSPRNG entropy provider (used on Wasm targets; no-op on JS).
pub fn set_wasm_entropy_source(_provider : (Int32) -> Bytes) -> Unit {
  ()
}

///|
fn security_random_bytes(len : Int32) -> Bytes raise SecurityError {
  if len < 0 {
    raise SecurityError::CryptoFailure("invalid random byte length")
  }
  let buf : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  if !js_sec_fill_random(buf, len) {
    raise SecurityError::CryptoFailure(
      "Web Crypto CSPRNG (crypto.getRandomValues) unavailable",
    )
  }
  Bytes::from_array(buf)
}
