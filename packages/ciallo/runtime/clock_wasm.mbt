///|
let wasm_clock_provider : Ref[(() -> Int64)?] = { val: None, }

///|
/// Monotonic fallback counter (milliseconds) used on `--target wasm` only when
/// no WASI/host wall clock has been registered via `set_wasm_clock_provider`.
/// Keeps core Wasm modules free of non-standard `moonrun`-only imports so they
/// instantiate cleanly in Wasmtime, Spin, and other WASI Preview 2 hosts.
let wasm_fallback_ms : Ref[Int64] = { val: 1_700_000_000_000L, }

///|
/// Registers a WASI Preview 2 wall-clock provider (e.g., `wasi:clocks/wall-clock@0.2.0::now`,
/// returning milliseconds since Unix epoch) so `SystemClock` reports real wall time without
/// depending on non-standard `moonbitlang/async` host imports.
pub fn set_wasm_clock_provider(provider : () -> Int64) -> Unit {
  wasm_clock_provider.val = Some(provider)
}

///|
fn system_clock_now_ms() -> Int64 {
  match wasm_clock_provider.val {
    Some(provider) => provider()
    None => {
      let cur = wasm_fallback_ms.val
      wasm_fallback_ms.val = cur + 1L
      cur
    }
  }
}

///|
fn system_clock_now_micros() -> Int64 {
  system_clock_now_ms() * 1000L
}
