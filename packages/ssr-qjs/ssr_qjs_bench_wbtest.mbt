///|
test "bench qjs worker cold start from embedded bytecode (rom_data=true)" (
  b : @bench.T,
) {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    return new Response("<h1>Hello</h1>", { headers: { "content-type": "text/html" } });
    #|  }
    #|};
  let bc = match compile_module_bytecode_standalone(entry_js, "/entry.mjs") {
    Ok(bytes) => bytes
    Err(e) => abort(e)
  }
  let als_bc = match
    compile_module_bytecode_standalone(
      node_async_hooks_esm_source, "node:async_hooks",
    ) {
    Ok(bytes) => bytes
    Err(e) => abort(e)
  }
  let source = WorkerSource::EmbeddedBytecode(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", bc)]),
    async_hooks_bytecode=als_bc,
  )
  let opts = QjsPoolOptions::QjsPoolOptions()
  b.bench(name="qjs::worker_cold_start/embedded_rom", () => {
    let w = match QjsWorker::create(source, opts) {
      Ok(worker) => worker
      Err(e) => abort(e)
    }
    w.destroy()
  })
}
