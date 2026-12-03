///|
extern "js" fn js_id_random_u32() -> UInt32 =
  #| () => {
  #|   if (typeof globalThis.crypto !== "undefined" && typeof globalThis.crypto.getRandomValues === "function") {
  #|     const buf = new Uint32Array(1);
  #|     globalThis.crypto.getRandomValues(buf);
  #|     return buf[0] >>> 0;
  #|   }
  #|   return ((Math.random() * 0x100000000) ^ Date.now()) >>> 0;
  #| }

///|
fn host_random_u64() -> UInt64 {
  let hi = js_id_random_u32().to_uint64()
  let lo = js_id_random_u32().to_uint64()
  let v = (hi << 32) | lo
  if v == 0UL {
    0x9e3779b97f4a7c15UL
  } else {
    v
  }
}
