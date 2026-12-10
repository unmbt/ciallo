///|
pub fn api_info() -> @ciallo.OpenApiInfo {
  @ciallo.OpenApiInfo::OpenApiInfo(
    title="Ciallo Fullstack WinterTC SSR API",
    version="0.4.0",
    description="Contracted API endpoints consumed by both Native QuickJS and JS/Edge WinterTC SSR engines via http://ciallo.internal",
  )
}

///|
pub fn build_api_plugin() -> @ciallo.App raise @ciallo.AppBuildError {
  let posts : Array[PostDto] = [
    { id: 1, slug: "wintertc-ssr", title: "WinterTC Dual-Track SSR", },
    { id: 2, slug: "quickjs-rom", title: "Zero-Copy QuickJS Bytecode Pool", },
  ]
  let api = @ciallo.App::App()
  ignore(
    api.get_typed(
      "/api/posts",
      _ctx => { posts: posts.copy(), },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="listPosts",
        summary="List blog posts for SSR loopback fetch",
      ),
    ),
  )
  ignore(
    api.get_typed(
      "/api/stats",
      _ctx => { total_posts: posts.length(), runtime: "ciallo-v0.4", },
      options=@ciallo.RouteOptions::RouteOptions(
        operation_id="getSiteStats",
        summary="Get site statistics for concurrent SSR fetch",
      ),
    ),
  )
  api
}

///|
/// Builds the cross-target (`native` / `js` / `wasm`, zero `#cfg`, zero QuickJS)
/// full-stack application accepting any `&@ssr.SsrEngine` (QuickJS bytecode pool on
/// Native or `JsNativeModuleEngine` on JS/Edge).
pub fn build_fullstack_app(
  ssr_engine~ : &@ssr.SsrEngine,
  ssr_lifecycle? : &@ciallo.Lifecycle,
  ssr_health_check? : &@ciallo.HealthCheck,
  kv~ : &@ciallo.KvStore = @ciallo.MemoryKv::MemoryKv(),
) -> @ciallo.App raise @ciallo.AppBuildError {
  @ciallo.App::App()
  .use_bundle(@compress.CompressBundle::CompressBundle())
  .use_plugin(build_api_plugin())
  .use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine=ssr_engine,
      assets=embedded_public_assets(),
      kv~,
      lifecycle?=ssr_lifecycle,
      health_check?=ssr_health_check,
      options=@ssr.SsrOptions::SsrOptions(route_rules=[
        @ssr.SsrRouteRule::prerender("/about"),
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
