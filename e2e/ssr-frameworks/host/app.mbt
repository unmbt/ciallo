///|
fn json_resp(body : String) -> @http.Response {
  let headers = @http.Headers::Headers()
  headers.set("content-type", "application/json; charset=utf-8")
  @http.Response::Response(status=200, headers~, body=@http.Body::Text(body))
}

///|
pub fn build_api_plugin() -> @ciallo.App raise @ciallo.AppBuildError {
  let api = @ciallo.App::App()
  ignore(
    api.get("/api/posts", _ctx => {
      let body =
        #|{"posts":[{"id":1,"slug":"wintertc-ssr","title":"WinterTC Dual-Track SSR"},{"id":2,"slug":"quickjs-rom","title":"Zero-Copy QuickJS Bytecode Pool"}]}
      json_resp(body)
    }),
  )
  ignore(
    api.get("/api/stats", _ctx => {
      let body =
        #|{"total_posts":2,"runtime":"ciallo-v0.4"}
      json_resp(body)
    }),
  )
  ignore(
    api.get("/api/slow-posts", ctx => {
      let delay_ms = match ctx.query("delay") {
        Some(raw) => @string.parse_int(raw) catch { _ => 25 }
        None => 25
      }
      if delay_ms > 0 {
        @async.sleep(delay_ms)
      }
      let body =
        #|{"posts":[{"id":1,"slug":"wintertc-ssr","title":"WinterTC Dual-Track SSR"},{"id":2,"slug":"quickjs-rom","title":"Zero-Copy QuickJS Bytecode Pool"}]}
      json_resp(body)
    }),
  )
  api
}

///|
/// Cross-target (`native` + `js`, zero `#cfg`, zero QuickJS) Ciallo fullstack app
/// shared by both Native `QjsSsrEngine::from_embedded` and JS/Bun `JsNativeModuleEngine`.
pub fn build_e2e_app(
  ssr_engine~ : &@ssr.SsrEngine,
  assets? : &@static.AssetSource,
  kv~ : &@ciallo.KvStore = @ciallo.MemoryKv::MemoryKv(),
  debug~ : Bool = false,
) -> @ciallo.App raise @ciallo.AppBuildError {
  let app = @ciallo.App::App().use_bundle(
    @compress.CompressBundle::CompressBundle(),
  )
  if debug {
    ignore(
      app.on_error((_ctx, err) => {
        match err {
          @ciallo.HttpError::InternalError(msg, ..) =>
            println("E2E_INTERNAL_ERROR: \{msg}")
          _ => println("E2E_APP_ERROR: \{@debug.to_string(err)}")
        }
        None
      }),
    )
  }
  app
  .use_plugin(build_api_plugin())
  .use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=ssr_engine,
      assets?,
      kv~,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::swr(
          "/",
          ttl_secs=60,
          stale_while_revalidate_secs=300,
        ),
        @ssr.SsrRouteRule::dynamic("/stream"),
      ]),
    ),
  )
}
