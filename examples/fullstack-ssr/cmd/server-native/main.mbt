///|
pub fn build_native_engine(
  pool_size~ : Int32 = 4,
  min_idle~ : Int32 = 1,
) -> @ssr_qjs.QjsSsrEngine {
  @ssr_qjs.QjsSsrEngine::from_embedded(
    bundle=embedded_qjs_bundle(),
    options=@ssr_qjs.QjsPoolOptions::QjsPoolOptions(
      pool_size~,
      min_idle~,
      max_cpu_slice_ms=500,
    ),
  )
}

///|
async fn main {
  @async.pause()
  let engine = build_native_engine()
  let app = try! @ssr_demo.build_fullstack_app(
    ssr_engine=engine,
    ssr_lifecycle=engine,
    ssr_health_check=engine,
  )
  @ciallo_native.serve(
    app,
    options=@ciallo_native.NativeServerOptions::NativeServerOptions(port=8080),
    on_listen=port => {
      println(
        "Ciallo WinterTC QuickJS native SSR server listening on http://127.0.0.1:\{port}",
      )
    },
  )
}
