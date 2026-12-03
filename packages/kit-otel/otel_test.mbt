///|
async test "OtelBundle and TracingHttpClient propagate W3C traceparent and flush OTLP JSON" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=5000000L,
    step_micros=1000L,
  )
  let captured_otlp : Array[String] = []
  let otlp_http = @runtime.MockHttpClient::MockHttpClient(req => {
    let body = req.body.read_all_text() catch { _ => "" }
    captured_otlp.push(body)
    @http.Response::empty(status=200)
  })
  let exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="orders-api"),
    http_client=otlp_http,
    max_batch_size=10,
  )
  let downstream_traceparents : Array[String] = []
  let downstream_mock = @runtime.MockHttpClient::MockHttpClient(req => {
    match req.header("traceparent") {
      Some(tp) => downstream_traceparents.push(tp)
      None => ()
    }
    @http.Response::text("ok")
  })
  let app = @core.App::App(clock~)
    .use_bundle(@ciallo_otel.OtelBundle::OtelBundle(exporter~, clock~))
    .get("/checkout", ctx => {
      let traced_client = @ciallo_otel.TracingHttpClient::TracingHttpClient(
        downstream_mock,
        parent_trace=ctx.trace_ctx(),
        clock~,
        exporter~,
      )
      let _ = @runtime.HttpClient::send(
        traced_client,
        @http.Request::Request(
          meth=@http.Method::Get,
          url="https://payments.local/charge",
        ),
      )
      ctx.text_response("charged")
    })
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/checkout",
    headers=@http.Headers::Headers(entries=[
      ("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"),
    ]),
  )
  let resp = app.fetch(req, exec_ctx~)
  exec_ctx.drain_background()
  assert_eq(resp.status, 200)
  assert_eq(downstream_traceparents.length(), 1)
  assert_true(
    downstream_traceparents[0].contains("4bf92f3577b34da6a3ce929d0e0e4736"),
  )
  // Stop lifecycles -> flushes remaining 2 spans (Client + Server) to OTLP endpoint
  app.stop_lifecycles()
  assert_eq(exporter.exported_count(), 2L)
  assert_eq(captured_otlp.length(), 1)
  assert_true(captured_otlp[0].contains("orders-api"))
  assert_true(captured_otlp[0].contains("4bf92f3577b34da6a3ce929d0e0e4736"))
}

///|
async test "OtelBundle spawns child server span, honors sampled=00, and uses low-cardinality route pattern" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=9000000L,
    step_micros=1000L,
  )
  let captured_otlp : Array[String] = []
  let otlp_http = @runtime.MockHttpClient::MockHttpClient(req => {
    captured_otlp.push(req.body.read_all_text() catch { _ => "" })
    @http.Response::empty(status=200)
  })
  let exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="users-api"),
    http_client=otlp_http,
    max_batch_size=10,
  )
  let seen_span_id = Ref("")
  let seen_parent_id : Ref[String?] = Ref(None)
  let app = @core.App::App(clock~)
    .use_bundle(@ciallo_otel.OtelBundle::OtelBundle(exporter~, clock~))
    .get("/users/:id", ctx => {
      let tc = ctx.trace_ctx()
      seen_span_id.val = tc.span_id
      seen_parent_id.val = tc.parent_span_id
      ctx.text_response("ok")
    })

  // 1. Sampled request -> spawns fresh child span with parent_span_id == incoming, exports route pattern
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let incoming_parent = "00f067aa0ba902b7"
  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/users/99999",
      headers=@http.Headers::Headers(entries=[
        (
          "traceparent",
          "00-4bf92f3577b34da6a3ce929d0e0e4736-\{incoming_parent}-01",
        ),
      ]),
    ),
    exec_ctx~,
  )
  assert_eq(r1.status, 200)
  assert_eq(seen_parent_id.val, Some(incoming_parent))
  assert_not_eq(seen_span_id.val, incoming_parent)

  // 2. Unsampled request (flags = 00) -> NOT exported
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/users/12345",
      headers=@http.Headers::Headers(entries=[
        (
          "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-1111111111111111-00",
        ),
      ]),
    ),
    exec_ctx~,
  )
  assert_eq(r2.status, 200)
  exec_ctx.drain_background()

  app.stop_lifecycles()
  assert_eq(exporter.exported_count(), 1L)
  assert_eq(captured_otlp.length(), 1)
  // Low-cardinality route template as span name & http.route attribute
  assert_true(captured_otlp[0].contains("\"name\":\"GET /users/:id\""))
  assert_true(captured_otlp[0].contains("\"key\":\"http.route\""))
  assert_true(
    captured_otlp[0].contains("\"parentSpanId\":\"\{incoming_parent}\""),
  )
}
