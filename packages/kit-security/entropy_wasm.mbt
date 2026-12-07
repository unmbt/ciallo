///|
let wasm_sec_entropy_provider : Ref[((Int32) -> Bytes)?] = { val: None, }

///|
/// Registers a host CSPRNG byte-generator (e.g., `wasi:random/random@0.2.0#get-random-bytes`)
/// for Wasm targets so session nonces and CSRF secrets use cryptographic entropy.
pub fn set_wasm_entropy_source(provider : (Int32) -> Bytes) -> Unit {
  wasm_sec_entropy_provider.val = Some(provider)
}

///|
fn security_random_bytes(len : Int32) -> Bytes raise SecurityError {
  if len < 0 {
    raise SecurityError::CryptoFailure("invalid random byte length")
  }
  if len == 0 {
    return Bytes::make(0, b'\x00')
  }
  match wasm_sec_entropy_provider.val {
    Some(provider) => {
      let raw = provider(len)
      if raw.length() != len {
        raise SecurityError::CryptoFailure(
          "Wasm entropy source returned \{raw.length()} bytes, expected \{len}",
        )
      }
      raw
    }
    None =>
      raise SecurityError::CryptoFailure(
        "CSPRNG is not built-in on Wasm target; call @ciallo_wasi.install_wasi_random() or set_wasm_entropy_source(...) or pass an explicit nonce_generator",
      )
  }
}
