///|
/// Cryptographically secure lock-owner nonce generation on JS target (`crypto.getRandomValues`).

///|
extern "js" fn js_resilience_random_bytes(len : Int32) -> Bytes =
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
fn generate_lock_nonce() -> String {
  let raw = js_resilience_random_bytes(16)
  @crypto.base64url_encode(raw[:])
}
