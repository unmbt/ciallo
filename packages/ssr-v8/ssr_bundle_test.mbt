///|
async test "V8-SSR: V8SsrEngine::ssr_bundle auto-registers Lifecycle (Snapshot + warm_up/close) and HealthCheck" {
  let entry_js =
    #|export default {
    #|  async fetch(req) {
    #|    return new Response("v8:" + new URL(req.url).pathname, { status: 200 });
    #|  },
    #|};
  let engine = @ssr_v8.V8SsrEngine::from_esm_sources(
    entry_specifier="/entry.mjs",
    modules=Map([("/entry.mjs", entry_js)]),
    options=@ssr_v8.V8PoolOptions::V8PoolOptions(pool_size=2, min_idle=1),
  )

  let app = @core.App::App().use_bundle(engine.ssr_bundle())

  // Before start_lifecycles, pool is not warmed yet
  assert_eq(engine.pool_stats().total, 0)

  @async.with_task_group(bg => {
    app.start_lifecycles(group=bg)
    defer @async.protect_from_cancel(() => app.stop_lifecycles())

    // Lifecycle::on_start warmed up min_idle=1 worker
    assert_true(engine.pool_stats().total >= 1)

    // HealthCheck is auto-registered and reports healthy
    let checks = app.health_checks()
    assert_eq(checks.length(), 1)
    assert_eq(checks[0].check_name(), "v8-ssr-engine")
    let st = checks[0].check()
    assert_true(st.ok)

    // SSR route works normally
    let resp = app.fetch(
      @http.Request::Request(meth=@http.Method::Get, url="/hello"),
    )
    assert_eq(resp.status, 200)
    assert_eq(resp.body.read_all_text(), "v8:/hello")
  })

  // Lifecycle::on_stop closed the pool
  assert_true(engine.pool_stats().closed)
}
