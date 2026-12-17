///|
/// Cryptographically secure lock-owner token entropy on JS target (`crypto.getRandomValues`).
extern "js" fn js_redis_lock_random_bytes(len : Int32) -> Bytes =
  #| (len) => {
  #|   const buf = new Uint8Array(len);
  #|   if (globalThis.crypto && typeof globalThis.crypto.getRandomValues === "function") {
  #|     globalThis.crypto.getRandomValues(buf);
  #|     return buf;
  #|   }
  #|   for (let i = 0; i < len; i++) {
  #|     buf[i] = (Math.random() * 256) | 0;
  #|   }
  #|   return buf;
  #| }

///|
fn generate_lock_random_hex() -> String {
  bytes_to_lower_hex(js_redis_lock_random_bytes(16))
}
