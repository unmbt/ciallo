///|
/// Wasm target (`moonrun` / standalone Wasm without WASI preview1 fd_write):
/// intentionally a safe no-op that NEVER falls back to stdout (`println`).
fn write_stderr_line(_line : String) -> Unit {
  ()
}
