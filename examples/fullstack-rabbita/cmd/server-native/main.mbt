///|
async fn main {
  @async.pause()
  let app = try! @rabbita_demo.build_fullstack_app()
  @ciallo_native.serve(
    app,
    options=@ciallo_native.NativeServerOptions::NativeServerOptions(port=8080),
    on_listen=port => {
      println(
        "Ciallo + Rabbita native SSR server listening on http://127.0.0.1:\{port}",
      )
    },
  )
}
