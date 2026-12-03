///|
priv struct FakeProbe {
  name : String
  delay_ms : Int32
  ok : Bool
  detail : String?
}

///|
impl @runtime.HealthCheck for FakeProbe with fn check_name(self) -> String {
  self.name
}

///|
impl @runtime.HealthCheck for FakeProbe with fn check(self) -> @runtime.HealthStatus {
  if self.delay_ms > 0 {
    @async.sleep(self.delay_ms)
  }
  {
    name: self.name,
    ok: self.ok,
    detail: self.detail,
    elapsed_micros: self.delay_ms.to_int64() * 1000L,
  }
}

///|
async test "Actuator /healthz, parallel timeout-guarded /readyz 503, and OpenMetrics /metrics" {
  let reg = @ciallo_actuator.MetricsRegistry::MetricsRegistry()
  reg.register_pool_collector(() => @ciallo_actuator.PoolMetricsSnapshot::{
    name: "pg-primary",
    total: 10,
    idle: 7,
    in_use: 3,
    closed: false,
  })
  let app = @core.App::App()
    .register_health_check(FakeProbe::{
      name: "postgres",
      delay_ms: 5,
      ok: true,
      detail: None,
    })
    .register_health_check(FakeProbe::{
      name: "redis",
      delay_ms: 200,
      ok: true,
      detail: None,
    })
    .get("/hello", ctx => ctx.text_response("world"))
  ignore(
    @ciallo_actuator.mount_actuator(
      app,
      registry=reg,
      options=@ciallo_actuator.ActuatorOptions::ActuatorOptions(
        probe_timeout_ms=30,
        enable_debug_endpoints=true,
        debug_config_provider=() => {
          Json::object(Map([("api_key", Json::string("[REDACTED]"))]))
        },
      ),
    ),
  )

  // /healthz -> 200
  let hz = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/healthz",
    ),
  )
  assert_eq(hz.status, 200)

  // /readyz -> 503 because redis probe exceeds 30ms timeout
  let rz = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/readyz",
    ),
  )
  assert_eq(rz.status, 503)
  let rz_body = rz.body.read_all_text()
  assert_true(rz_body.contains("\"DOWN\""))
  assert_true(rz_body.contains("redis"))
  assert_true(rz_body.contains("timed out"))

  // Exercise /hello so trace metrics populate LifecyclePhase histograms
  assert_eq(
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/hello",
      ),
    ).status,
    200,
  )

  // /metrics -> valid OpenMetrics with LifecyclePhase buckets and pool gauge
  let m = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/metrics",
    ),
  )
  assert_eq(m.status, 200)
  let m_text = m.body.read_all_text()
  assert_true(m_text.contains("ciallo_http_requests_total"))
  assert_true(m_text.contains("ciallo_lifecycle_phase_duration_seconds_bucket"))
  assert_true(m_text.contains("phase=\"handle\""))
  assert_true(m_text.contains("ciallo_pool_connections{pool=\"pg-primary\""))
  assert_true(m_text.has_suffix("# EOF\n"))

  // Dev diagnostic endpoints
  let dbg_cfg = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/_debug/config",
    ),
  )
  assert_eq(dbg_cfg.status, 200)
  assert_true(dbg_cfg.body.read_all_text().contains("[REDACTED]"))
}

///|
async test "MetricsRegistry collapses 404 routes to <unmatched>, enforces max_series, and emits OpenMetrics TYPE" {
  let reg = @ciallo_actuator.MetricsRegistry::MetricsRegistry(max_series=3)
  let app = @core.App::App().get("/ok", ctx => ctx.text_response("ok"))
  ignore(@ciallo_actuator.mount_actuator(app, registry=reg))

  // Fire 20 distinct random 404 paths -> must collapse into a single route="<unmatched>" series
  for i in 0..<20 {
    let r = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/random-404-scan-\{i}",
      ),
    )
    assert_eq(r.status, 404)
  }

  // Test max_series cap on custom counters
  reg.inc_counter("custom_c{a=\"1\"}")
  reg.inc_counter("custom_c{a=\"2\"}")
  reg.inc_counter("custom_c{a=\"3\"}")
  reg.inc_counter("custom_c{a=\"4\"}") // should be dropped by max_series=3

  let text = reg.render_openmetrics()
  assert_true(text.contains("# TYPE ciallo_http_requests counter\n"))
  assert_true(text.contains("# TYPE custom_c counter\n"))
  assert_true(text.contains("custom_c_total{a=\"1\"} 1\n"))
  assert_true(text.contains("route=\"<unmatched>\",status=\"404\"} 20"))
  assert_false(text.contains("random-404-scan-"))
  assert_false(text.contains("custom_c{a=\"4\"}"))
  assert_false(text.contains("custom_c_total{a=\"4\"}"))
}

///|
async test "Actuator /metrics negotiates Prometheus 0.0.4 vs OpenMetrics 1.0 and emits per-route duration histograms" {
  let reg = @ciallo_actuator.MetricsRegistry::MetricsRegistry()
  let app = @core.App::App()
    .use_bundle(@ciallo_actuator.ActuatorBundle::ActuatorBundle(registry=reg))
    .get("/users/:id", ctx => ctx.text_response("u"))
    .post("/orders", ctx => ctx.text_response("o"))

  assert_eq(
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/users/42",
      ),
    ).status,
    200,
  )
  assert_eq(
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Post,
        url="http://localhost/orders",
      ),
    ).status,
    200,
  )
  assert_eq(
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/no-such-path",
      ),
    ).status,
    404,
  )

  // 1. Prometheus Text 0.0.4 via Accept header
  let prom_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/metrics",
      headers=@http.Headers::Headers(entries=[
        ("accept", "text/plain; version=0.0.4"),
      ]),
    ),
  )
  assert_eq(prom_resp.status, 200)
  assert_eq(
    prom_resp.headers.get("content-type"),
    Some("text/plain; version=0.0.4; charset=utf-8"),
  )
  assert_eq(prom_resp.headers.get("vary"), Some("Accept"))
  let prom_text = prom_resp.body.read_all_text()
  assert_true(prom_text.contains("# HELP ciallo_http_requests_total "))
  assert_true(prom_text.contains("# TYPE ciallo_http_requests_total counter\n"))
  assert_false(prom_text.has_suffix("# EOF\n"))
  // Per-route duration histograms with low-cardinality labels
  assert_true(
    prom_text.contains(
      "ciallo_http_request_duration_seconds_count{method=\"GET\",route=\"/users/:id\"} 1",
    ),
  )
  assert_true(
    prom_text.contains(
      "ciallo_http_request_duration_seconds_count{method=\"POST\",route=\"/orders\"} 1",
    ),
  )
  assert_true(
    prom_text.contains(
      "ciallo_http_request_duration_seconds_count{method=\"GET\",route=\"<unmatched>\"} 1",
    ),
  )

  // 2. OpenMetrics 1.0 via Accept header with higher q-weight
  let om_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/metrics",
      headers=@http.Headers::Headers(entries=[
        (
          "accept", "application/openmetrics-text; version=1.0.0; q=0.9, text/plain; version=0.0.4; q=0.5",
        ),
      ]),
    ),
  )
  assert_eq(om_resp.status, 200)
  assert_eq(
    om_resp.headers.get("content-type"),
    Some("application/openmetrics-text; version=1.0.0; charset=utf-8"),
  )
  let om_text = om_resp.body.read_all_text()
  assert_true(om_text.contains("# TYPE ciallo_http_requests counter\n"))
  assert_true(om_text.has_suffix("# EOF\n"))

  // 3. Explicit OpenMetrics rejection (`q=0`) with `*/*` or `text/*` selects Prometheus 0.0.4
  let reject_om = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/metrics",
      headers=@http.Headers::Headers(entries=[
        ("accept", "application/openmetrics-text; q=0, */*; q=0.5"),
      ]),
    ),
  )
  assert_eq(
    reject_om.headers.get("content-type"),
    Some("text/plain; version=0.0.4; charset=utf-8"),
  )
  let text_wild = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/metrics",
      headers=@http.Headers::Headers(entries=[("accept", "text/*")]),
    ),
  )
  assert_eq(
    text_wild.headers.get("content-type"),
    Some("text/plain; version=0.0.4; charset=utf-8"),
  )
  // Invalid q=NaN on text/plain MUST NOT beat default OpenMetrics
  let nan_q = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/metrics",
      headers=@http.Headers::Headers(entries=[("accept", "text/plain; q=NaN")]),
    ),
  )
  assert_eq(
    nan_q.headers.get("content-type"),
    Some("application/openmetrics-text; version=1.0.0; charset=utf-8"),
  )

  // 4. Custom counter family grouping obeys OpenMetrics 1.0 vs Prometheus 0.0.4
  reg.inc_counter("orders_total")
  let om_c = reg.render_openmetrics()
  assert_true(om_c.contains("# TYPE orders counter\norders_total 1\n"))
  let prom_c = reg.render_prometheus()
  assert_true(prom_c.contains("# TYPE orders_total counter\norders_total 1\n"))
}
