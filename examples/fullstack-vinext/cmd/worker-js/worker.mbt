///|
#export_name("create_fetch")
pub fn create_worker_fetch(
  ssr_entry : @ssr.JsFetchHandler,
) -> (@ciallo_js.JsRequest, @ciallo_js.JsEnv, @ciallo_js.JsExecutionContext) -> @js_async.Promise[
  @ciallo_js.JsResponse,
] {
  let engine = @ssr.JsNativeModuleEngine::from_esm_handler(ssr_entry)
  let app = try! @vinext_demo.build_fullstack_app(ssr_engine=engine)
  @ciallo_js.to_fetch_handler(app)
}
