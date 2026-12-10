///|
struct SpyLifecycle {
  started : Ref[Bool]
  stopped : Ref[Bool]
}

///|
impl @runtime.Lifecycle for SpyLifecycle with fn lifecycle_name(_self) -> String {
  "spy-ssr-lifecycle"
}

///|
impl @runtime.Lifecycle for SpyLifecycle with fn on_start(self) -> Unit {
  self.started.val = true
}

///|
impl @runtime.Lifecycle for SpyLifecycle with fn on_stop(self) -> Unit {
  self.stopped.val = true
}

///|
struct SpyHealthCheck {
  checked : Ref[Bool]
}

///|
impl @runtime.HealthCheck for SpyHealthCheck with fn check_name(_self) -> String {
  "spy-ssr-health"
}

///|
impl @runtime.HealthCheck for SpyHealthCheck with fn check(self) -> @runtime.HealthStatus {
  self.checked.val = true
  {
    name: "spy-ssr-health",
    ok: true,
    detail: Some("ready"),
    elapsed_micros: 0L,
  }
}

///|
async test "TASK-05: SsrBundle auto-registers optional Lifecycle, HealthCheck, and supports per-request asset_source_key" {
  let started : Ref[Bool] = { val: false, }
  let stopped : Ref[Bool] = { val: false, }
  let checked : Ref[Bool] = { val: false, }
  let lc : SpyLifecycle = { started, stopped, }
  let hc : SpyHealthCheck = { checked, }
  let engine : FnSsrEngine = {
    name: "lc-ssr",
    render_fn: (req, _ctx) => @http.Response::text("ssr:\{req.url.path}"),
  }

  let app = @core.App::App().use_bundle(
    @ssr.SsrBundle::SsrBundle(
      engine~,
      lifecycle=lc as &@runtime.Lifecycle,
      health_check=hc as &@runtime.HealthCheck,
    ),
  )

  app.start_lifecycles()
  assert_true(started.val)
  let checks = app.health_checks()
  assert_eq(checks.length(), 1)
  assert_eq(checks[0].check_name(), "spy-ssr-health")
  assert_true(checks[0].check().ok)
  assert_true(checked.val)

  // Per-request asset_source_key serves matching static asset and falls through to SSR on miss
  let req_assets = @static.MemoryAssetSource::MemoryAssetSource(assets=[
    @static.EmbeddedAsset::from_text(
      path="/assets/app.js",
      text="console.log(1)",
    ),
  ])
  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(@ssr.asset_source_key, req_assets as &@static.AssetSource)
    .build()

  let r_asset = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/assets/app.js"),
    env~,
  )
  assert_eq(r_asset.status, 200)
  assert_eq(r_asset.body.read_all_text(), "console.log(1)")

  let r_miss = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/dashboard"),
    env~,
  )
  assert_eq(r_miss.status, 200)
  assert_eq(r_miss.body.read_all_text(), "ssr:/dashboard")

  app.stop_lifecycles()
  assert_true(stopped.val)
}
