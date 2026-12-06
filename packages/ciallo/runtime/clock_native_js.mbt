///|
fn system_clock_now_ms() -> Int64 {
  @async.now()
}

///|
fn system_clock_now_micros() -> Int64 {
  @async.now() * 1000L
}

///|
/// Registers a custom wall-clock provider (returning milliseconds since Unix epoch) on Wasm targets.
/// No-op on Native and JS targets where the platform wall clock is used directly.
pub fn set_wasm_clock_provider(_provider : () -> Int64) -> Unit {
  ()
}
