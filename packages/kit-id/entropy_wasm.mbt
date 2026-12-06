///|
let wasm_entropy_provider : Ref[(() -> Bytes)?] = { val: None, }

///|
let wasm_entropy_counter : Ref[UInt64] = { val: 1UL, }

///|
/// Registers a host entropy callback (e.g., `wasi:random/random.get-random-bytes`)
/// for Wasm/Wasm-GC targets so default-seeded ID generators use real cryptographic entropy.
pub fn set_wasm_entropy_source(provider : () -> Bytes) -> Unit {
  wasm_entropy_provider.val = Some(provider)
}

///|
fn host_random_bytes_44() -> FixedArray[Byte] {
  match wasm_entropy_provider.val {
    Some(provider) => {
      let raw = provider()
      if raw.length() < 32 {
        abort(
          "ciallo-id: Wasm entropy source returned fewer than 32 bytes of entropy",
        )
      }
      let buf : FixedArray[Byte] = FixedArray::make(44, b'\x00')
      let n = if raw.length() < 44 { raw.length() } else { 44 }
      for i in 0..<n {
        buf[i] = raw[i]
      }
      // Mix monotonic counter into trailing nonce bytes so distinct instances never reuse a nonce
      let c = wasm_entropy_counter.val
      wasm_entropy_counter.val = c + 1UL
      for b in 0..<8 {
        buf[36 + b] = (buf[36 + b].to_int() ^ ((c >> (b * 8)) & 0xFFUL).to_int()).to_byte()
      }
      buf
    }
    None =>
      abort(
        "ciallo-id: Wasm/WASI host entropy source not configured; call set_wasm_entropy_source(...) or pass explicit seed=",
      )
  }
}
