///|
/// Cryptographically secure SCRAM-SHA-256 client nonce generation on JS target (`crypto.getRandomValues`).

///|
extern "js" fn js_pg_random_bytes(len : Int32) -> Bytes =
  #| (len) => {
  #|   const buf = new Uint8Array(len);
  #|   if (globalThis.crypto && typeof globalThis.crypto.getRandomValues === "function") {
  #|     globalThis.crypto.getRandomValues(buf);
  #|     return buf;
  #|   }
  #|   return new Uint8Array(0);
  #| }

///|
fn generate_scram_nonce() -> String raise @codec.DataError {
  let raw = js_pg_random_bytes(18)
  if raw.length() != 18 {
    raise @codec.DataError::AuthFailed(
      "Web Crypto CSPRNG unavailable for SCRAM-SHA-256 client nonce",
    )
  }
  @base64.encode(raw[:])
}
