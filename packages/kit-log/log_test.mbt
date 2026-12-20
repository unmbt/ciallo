///|
async test "LogBundle propagates trace_id and redacts Secret/sensitive fields" {
  let sink = @ciallo_log.MemorySink::MemorySink()
  let clock = @runtime.FixedClock::FixedClock(start_micros=1000000L)
  let base = @ciallo_log.Logger::Logger(
    min_level=@ciallo_log.LogLevel::Debug,
    format=@ciallo_log.LogFormat::Jsonl,
    sink~,
    clock~,
  )
  let app = @core.App::App()
    .use_bundle(@ciallo_log.LogBundle::LogBundle(base))
    .get("/login", ctx => {
      let log = ctx.require(@ciallo_log.logger_key)
      let api_secret = @ciallo_config.Secret::Secret("raw-secret-token")
      log.info("user_login", fields=[
        ("user", Json::string("alice")),
        ("password", Json::string("hunter2")),
        @ciallo_log.secret_field("api_key", api_secret),
      ])
      ctx.text_response("ok")
    })
  let headers = @http.Headers::Headers(entries=[
    ("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"),
    ("x-request-id", "req-99"),
  ])
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/login",
    headers~,
  )
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let resp = app.fetch(req, exec_ctx~)
  exec_ctx.drain_background()
  assert_eq(resp.status, 200)
  let lines = sink.lines()
  assert_eq(lines.length(), 2)
  assert_true(lines[0].contains("4bf92f3577b34da6a3ce929d0e0e4736"))
  assert_true(lines[0].contains("req-99"))
  assert_false(lines[0].contains("hunter2"))
  assert_false(lines[0].contains("raw-secret-token"))
  assert_true(lines[0].contains("[REDACTED]"))
  assert_true(lines[1].contains("http_request"))
}

///|
async test "LogBundle keeps trace_id in http_request log on unmatched 404 routes" {
  let sink = @ciallo_log.MemorySink::MemorySink()
  let clock = @runtime.FixedClock::FixedClock(start_micros=3000000L)
  let base = @ciallo_log.Logger::Logger(
    min_level=@ciallo_log.LogLevel::Info,
    format=@ciallo_log.LogFormat::Jsonl,
    sink~,
    clock~,
  )
  // No before_handle user hook runs on an unmatched route, and the logger
  // provider resolves to the base logger outside request scope.
  let app = @core.App::App()
    .use_bundle(@ciallo_log.LogBundle::LogBundle(base))
    .get("/exists", ctx => ctx.text_response("ok"))
  let headers = @http.Headers::Headers(entries=[
    ("traceparent", "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01"),
  ])
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/missing",
    headers~,
  )
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let resp = app.fetch(req, exec_ctx~)
  exec_ctx.drain_background()
  assert_eq(resp.status, 404)
  let lines = sink.lines()
  assert_eq(lines.length(), 1)
  assert_true(lines[0].contains("http_request"))
  assert_true(lines[0].contains("/missing"))
  assert_true(lines[0].contains("0af7651916cd43dd8448eb211c80319c"))
}

///|
async test "LogBundle honors request-local custom logger on early-return paths" {
  let base_sink = @ciallo_log.MemorySink::MemorySink()
  let custom_sink = @ciallo_log.MemorySink::MemorySink()
  let clock = @runtime.FixedClock::FixedClock(start_micros=3500000L)
  let base = @ciallo_log.Logger::Logger(
    min_level=@ciallo_log.LogLevel::Info,
    format=@ciallo_log.LogFormat::Jsonl,
    sink=base_sink,
    clock~,
  )
  let custom = @ciallo_log.Logger::Logger(
    min_level=@ciallo_log.LogLevel::Info,
    format=@ciallo_log.LogFormat::Jsonl,
    sink=custom_sink,
    clock~,
  )
  // Stage 1 early return prevents the global before_handle hook from running;
  // the request-local logger set by the earlier hook must still be honored.
  let app = @core.App::App()
    .on_request(ctx => {
      ctx.set(@ciallo_log.logger_key, custom)
      Some(@http.Response::text("early"))
    })
    .use_bundle(@ciallo_log.LogBundle::LogBundle(base))
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="http://localhost/early",
  )
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let resp = app.fetch(req, exec_ctx~)
  exec_ctx.drain_background()
  assert_eq(resp.status, 200)
  assert_eq(base_sink.lines().length(), 0)
  let custom_lines = custom_sink.lines()
  assert_eq(custom_lines.length(), 1)
  assert_true(custom_lines[0].contains("http_request"))
  assert_true(custom_lines[0].contains("/early"))
}

///|
test "StderrSink and Logger::stderr construct and write safely across targets" {
  let sink = @ciallo_log.StderrSink::StderrSink()
  let logger = @ciallo_log.Logger::stderr(
    min_level=@ciallo_log.LogLevel::Debug,
    format=@ciallo_log.LogFormat::Jsonl,
    clock=@runtime.FixedClock::FixedClock(start_micros=2000000L),
  )
  // Exercise direct sink & Logger::stderr without throwing on native / js / wasm
  (sink : &@ciallo_log.LogSink).write("{\"msg\":\"stderr_sink_direct\"}")
  logger.debug("stderr_logger_check", fields=[("mode", Json::string("mcp"))])
  logger.trace("filtered_below_min_level")
  assert_eq(logger.min_level, @ciallo_log.LogLevel::Debug)
  assert_eq(logger.format, @ciallo_log.LogFormat::Jsonl)
}
