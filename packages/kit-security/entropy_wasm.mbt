///|
fn security_random_bytes(_len : Int32) -> Bytes raise SecurityError {
  raise SecurityError::CryptoFailure(
    "CSPRNG is not built-in on Wasm target; pass an explicit host CSPRNG nonce_generator in SessionOptions",
  )
}
