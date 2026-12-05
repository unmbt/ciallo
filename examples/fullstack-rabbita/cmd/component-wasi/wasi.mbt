///|
/// Builds a WASI Preview 2 `wasi:http/incoming-handler@0.2.0` handler backed by the
/// shared Rabbita + Ciallo full-stack app (zero QuickJS, compiles cleanly to `--target wasm`).
pub fn build_wasi_handler(
  env~ : @runtime.Env = @runtime.Env::Env(),
) -> @ciallo_wasi.WasiIncomingHandler {
  @ciallo_wasi.WasiIncomingHandler::WasiIncomingHandler(
    try! @rabbita_demo.build_fullstack_app(),
    env~,
  )
}
