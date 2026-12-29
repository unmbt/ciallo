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

///|
async test "OtelBundle records non-zero Stage-1 durations for 404 and 400/422 error spans" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_000_000L,
    step_micros=500L,
  )
  let captured_otlp : Array[String] = []
  let otlp_http = @runtime.MockHttpClient::MockHttpClient(req => {
    captured_otlp.push(req.body.read_all_text() catch { _ => "" })
    @http.Response::empty(status=200)
  })
  let exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="edge-api"),
    http_client=otlp_http,
    max_batch_size=10,
    flush_interval_ms=0,
  )
  let app = @core.App::App(clock~)
    .use_bundle(@ciallo_otel.OtelBundle::OtelBundle(exporter~, clock~))
    .post("/items", ctx => {
      let _ = ctx.json()
      ctx.text_response("ok")
    })
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  // 1. 404 Not Found (never reaches Stage 4 BeforeHandle)
  let r404 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/missing-path",
      headers=@http.Headers::Headers(entries=[
        (
          "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-1111111111111111-01",
        ),
      ]),
    ),
    exec_ctx~,
  )
  assert_eq(r404.status, 404)

  // 2. 400 malformed JSON body
  let r400 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/items",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "application/json"),
        (
          "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-2222222222222222-01",
        ),
      ]),
      body=@http.Body::Text("{bad-json"),
    ),
    exec_ctx~,
  )
  assert_eq(r400.status, 400)
  exec_ctx.drain_background()
  app.stop_lifecycles()

  assert_eq(exporter.exported_count(), 2L)
  assert_eq(captured_otlp.length(), 1)
  // Verify every exported span has strictly positive duration (endTimeUnixNano > startTimeUnixNano)
  let parsed = @json.parse(captured_otlp[0])
  match parsed {
    Object(root) =>
      match root.get("resourceSpans") {
        Some(Array([Object(rs)])) =>
          match rs.get("scopeSpans") {
            Some(Array([Object(ss)])) =>
              match ss.get("spans") {
                Some(Array(spans)) => {
                  assert_eq(spans.length(), 2)
                  for sp in spans {
                    match sp {
                      Object(m) => {
                        let start_ns = match m.get("startTimeUnixNano") {
                          Some(String(s)) => @string.parse_int64(s)
                          _ => 0L
                        }
                        let end_ns = match m.get("endTimeUnixNano") {
                          Some(String(s)) => @string.parse_int64(s)
                          _ => 0L
                        }
                        assert_true(end_ns > start_ns)
                      }
                      _ => fail("expected span object")
                    }
                  }
                }
                _ => fail("missing spans array")
              }
            _ => fail("missing scopeSpans")
          }
        _ => fail("missing resourceSpans")
      }
    _ => fail("invalid OTLP JSON")
  }
}

///|
async test "OtlpBatchExporter enforces max_queue_size, preserves spans on transient failure, flushes periodically, and retries once on stop" {
  let attempts = Ref(0)
  let fail_first_n = Ref(1)
  let otlp_http = @runtime.MockHttpClient::MockHttpClient(_req => {
    attempts.val = attempts.val + 1
    if attempts.val <= fail_first_n.val {
      @http.Response::empty(status=503)
    } else {
      @http.Response::empty(status=200)
    }
  })
  let exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="retry-svc"),
    http_client=otlp_http,
    max_batch_size=32,
    max_queue_size=3,
    flush_interval_ms=25,
    retry_backoff_ms=10,
  )
  let make_span = (name : String) => @ciallo_otel.OtelSpan::{
    trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
    span_id: "00f067aa0ba902b7",
    parent_span_id: None,
    name,
    kind: @ciallo_otel.SpanKind::Server,
    start_time_unix_nano: 1000L,
    end_time_unix_nano: 2000L,
    status: @ciallo_otel.SpanStatus::Ok,
    attributes: Map([]),
  }

  // 1. Bounded queue drops oldest spans and tracks dropped_count
  for i in 0..<5 {
    exporter.enqueue(make_span("s-\{i}"))
  }
  assert_eq(exporter.pending_count(), 3)
  assert_eq(exporter.dropped_count(), 2L)

  // 2. First flush hits 503 -> spans are re-queued, NOT lost!
  exporter.flush()
  assert_eq(exporter.exported_count(), 0L)
  assert_eq(exporter.pending_count(), 3)

  // 3. Periodic background timer flushes pending spans automatically on low-QPS traffic
  let app = @core.App::App().register_lifecycle(exporter)
  @async.with_task_group(group => {
    app.start_lifecycles(group~)
    let mut waited = 0
    while exporter.exported_count() < 3L && waited < 500 {
      @async.sleep(10)
      waited += 10
    }
    assert_eq(exporter.exported_count(), 3L)
    assert_eq(exporter.pending_count(), 0)

    // 4. Transient failure on final on_stop() succeeds via single backoff retry
    fail_first_n.val = attempts.val + 1
    exporter.enqueue(make_span("final-span"))
    app.stop_lifecycles()
    assert_eq(exporter.exported_count(), 4L)
    assert_eq(exporter.pending_count(), 0)
  })
}

///|
async test "OtlpBatchExporter chunks backlog by max_batch_size and preserves in-flight batch under sticky cancellation" {
  let post_counts : Array[Int32] = []
  let slow_mode = Ref(false)
  let entered_send = @async.Cond::Cond()
  let in_send = Ref(false)
  let otlp_http = @runtime.MockHttpClient::MockHttpClient(req => {
    if slow_mode.val {
      in_send.val = true
      entered_send.broadcast()
      @async.sleep(5000)
    }
    let body = req.body.read_all_text() catch { _ => "" }
    let parsed = @json.parse(body) catch { _ => Json::null() }
    let count = match parsed {
      Object(root) =>
        match root.get("resourceSpans") {
          Some(Array([Object(rs)])) =>
            match rs.get("scopeSpans") {
              Some(Array([Object(ss)])) =>
                match ss.get("spans") {
                  Some(Array(spans)) => spans.length()
                  _ => 0
                }
              _ => 0
            }
          _ => 0
        }
      _ => 0
    }
    post_counts.push(count)
    @http.Response::empty(status=200)
  })
  let exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="chunk-svc"),
    http_client=otlp_http,
    max_batch_size=2,
    max_queue_size=10,
    flush_interval_ms=0,
  )
  let make_span = (name : String) => @ciallo_otel.OtelSpan::{
    trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
    span_id: "00f067aa0ba902b7",
    parent_span_id: None,
    name,
    kind: @ciallo_otel.SpanKind::Server,
    start_time_unix_nano: 1000L,
    end_time_unix_nano: 2000L,
    status: @ciallo_otel.SpanStatus::Ok,
    attributes: Map([]),
  }

  // 1. 5 queued spans with max_batch_size=2 -> chunked into [2, 2, 1]
  for i in 0..<5 {
    exporter.enqueue(make_span("c-\{i}"))
  }
  exporter.flush()
  assert_eq(post_counts, [2, 2, 1])
  assert_eq(exporter.exported_count(), 5L)
  assert_eq(exporter.pending_count(), 0)

  // 2. Sticky cancellation mid-flush MUST re-queue in-flight batch (zero span loss)
  slow_mode.val = true
  exporter.enqueue(make_span("cancel-1"))
  exporter.enqueue(make_span("cancel-2"))
  @async.with_task_group(group => {
    let flush_task = group.spawn(allow_failure=true, () => exporter.flush())
    while !in_send.val {
      entered_send.wait()
    }
    flush_task.cancel()
    ignore(flush_task.wait()) catch {
      _ => ()
    }
  })
  assert_eq(exporter.pending_count(), 2)
  assert_eq(exporter.exported_count(), 5L)
  slow_mode.val = false
  exporter.flush()
  assert_eq(exporter.pending_count(), 0)
  assert_eq(exporter.exported_count(), 7L)
}

///|
async test "OtlpBatchExporter::record never blocks business coroutines and enforces export_timeout_ms" {
  let slow_collector = @runtime.MockHttpClient::MockHttpClient(_req => {
    @async.sleep(300)
    @http.Response::empty(status=200)
  })
  let exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="nonblock"),
    http_client=slow_collector,
    max_batch_size=2,
    max_queue_size=16,
    flush_interval_ms=50,
    retry_backoff_ms=10,
    export_timeout_ms=40,
  )
  let make_span = (name : String) => @ciallo_otel.OtelSpan::{
    trace_id: "4bf92f3577b34da6a3ce929d0e0e4736",
    span_id: "00f067aa0ba902b7",
    parent_span_id: None,
    name,
    kind: @ciallo_otel.SpanKind::Client,
    start_time_unix_nano: 1000L,
    end_time_unix_nano: 2000L,
    status: @ciallo_otel.SpanStatus::Ok,
    attributes: Map([]),
  }
  // Recording >= max_batch_size spans MUST return immediately (< 20ms) without awaiting slow collector
  let t0 = @async.now()
  exporter.record(make_span("r1"))
  exporter.record(make_span("r2"))
  exporter.record(make_span("r3"))
  assert_true(@async.now() - t0 < 20L)
  assert_eq(exporter.pending_count(), 3)

  // Direct flush hits export_timeout_ms (40ms) promptly instead of hanging 300ms, preserving spans
  let t1 = @async.now()
  exporter.flush()
  assert_true(@async.now() - t1 < 180L)
  assert_eq(exporter.exported_count(), 0L)
  assert_eq(exporter.pending_count(), 3)

  // Background loop enforces backoff on collector failure (no double-flush or per-span retry storm)
  let fail_attempts = Ref(0)
  let down_collector = @runtime.MockHttpClient::MockHttpClient(_req => {
    fail_attempts.val += 1
    @http.Response::empty(status=503)
  })
  let bg_exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="backoff"),
    http_client=down_collector,
    max_batch_size=2,
    max_queue_size=16,
    flush_interval_ms=20,
    retry_backoff_ms=120,
  )
  @async.with_task_group(group => {
    bg_exporter.start_background(group)
    bg_exporter.record(make_span("b1"))
    bg_exporter.record(make_span("b2"))
    @async.sleep(30)
    // Additional incoming spans during backoff window must NOT re-trigger failing HTTP sends
    bg_exporter.record(make_span("b3"))
    bg_exporter.record(make_span("b4"))
    @async.sleep(30)
    assert_eq(fail_attempts.val, 1)
    @runtime.Lifecycle::on_stop(bg_exporter)
  })
}

///|
priv struct TraceOptionsCaptureClient {
  mut last_traceparent : String?
  mut no_redirect_calls : Int32
  mut with_options_calls : Int32
  mut last_options : @runtime.HttpSendOptions?
}

///|
impl @runtime.HttpClient for TraceOptionsCaptureClient with fn send(self, req) -> @http.Response raise @runtime.RuntimeError {
  self.last_traceparent = req.header("traceparent")
  @http.Response::text("plain", status=200)
}

///|
impl @runtime.HttpClient for TraceOptionsCaptureClient with fn send_no_redirect(
  self,
  req,
) -> @http.Response raise @runtime.RuntimeError {
  self.last_traceparent = req.header("traceparent")
  self.no_redirect_calls += 1
  @http.Response::text("redir", status=302)
}

///|
impl @runtime.HttpClient for TraceOptionsCaptureClient with fn send_with_options(
  self,
  req,
  options,
) -> @http.Response raise @runtime.RuntimeError {
  self.last_traceparent = req.header("traceparent")
  self.with_options_calls += 1
  self.last_options = Some(options)
  @http.Response::text("opts-ok", status=200)
}

///|
async test "TracingHttpClient forwards send_with_options and send_no_redirect while propagating traceparent and recording spans" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=2_000_000L,
    step_micros=500L,
  )
  let otlp_http = @runtime.MockHttpClient::MockHttpClient(_req => {
    @http.Response::empty(status=200)
  })
  let exporter = @ciallo_otel.OtlpBatchExporter::OtlpBatchExporter(
    endpoint="http://otel.local:4318/v1/traces",
    resource=@ciallo_otel.ResourceInfo::ResourceInfo(service_name="trace-opts"),
    http_client=otlp_http,
    max_batch_size=10,
  )
  let parent = match
    @runtime.parse_traceparent(
      "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    ) {
    Some(tc) => tc
    None => fail("invalid traceparent")
  }
  let inner : TraceOptionsCaptureClient = {
    last_traceparent: None,
    no_redirect_calls: 0,
    with_options_calls: 0,
    last_options: None,
  }
  let traced = @ciallo_otel.TracingHttpClient::TracingHttpClient(
    inner,
    parent_trace=parent,
    clock~,
    exporter~,
  )
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="https://api.example.com/proxy",
  )
  let opts = @runtime.HttpSendOptions::HttpSendOptions(
    follow_redirects=false,
    stream_response=true,
    total_timeout_ms=3000,
    idle_read_timeout_ms=900,
    max_response_bytes=4096L,
    decompress=false,
    on_redirect=(_h, _c, _t) => @runtime.RedirectDecision::Reject("blocked"),
  )
  let r1 = @runtime.HttpClient::send_with_options(traced, req, opts)
  assert_eq(r1.status, 200)
  assert_eq(inner.with_options_calls, 1)
  match inner.last_traceparent {
    Some(tp) => assert_true(tp.contains("4bf92f3577b34da6a3ce929d0e0e4736"))
    None => fail("expected traceparent header on send_with_options")
  }
  match inner.last_options {
    Some(got) => {
      assert_false(got.follow_redirects)
      assert_true(got.stream_response)
      assert_eq(got.total_timeout_ms, Some(3000))
      assert_eq(got.idle_read_timeout_ms, Some(900))
      assert_eq(got.max_response_bytes, Some(4096L))
      assert_false(got.decompress)
      match got.on_redirect {
        Some(f) =>
          assert_eq(
            f(1, "a", "b"),
            @runtime.RedirectDecision::Reject("blocked"),
          )
        None => fail("expected on_redirect hook")
      }
    }
    None => fail("expected forwarded HttpSendOptions")
  }

  let r2 = @runtime.HttpClient::send_no_redirect(traced, req)
  assert_eq(r2.status, 302)
  assert_eq(inner.no_redirect_calls, 1)
  match inner.last_traceparent {
    Some(tp) => assert_true(tp.contains("4bf92f3577b34da6a3ce929d0e0e4736"))
    None => fail("expected traceparent header on send_no_redirect")
  }
  exporter.flush()
  assert_eq(exporter.exported_count(), 2L)
}
