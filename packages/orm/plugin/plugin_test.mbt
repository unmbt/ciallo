///|
async test "ORM CapabilityBundle mounts Db, health check, and maps OptimisticLockConflict to RFC 9457 409" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let db = @query.Db::Db(
    mock,
    telemetry=@telemetry.TelemetryConfig::TelemetryConfig(sql_commenter=true),
  )
  let stopped : Ref[Bool] = { val: false, }
  let app = @core.App::App()
    .use_bundle(@orm_plugin.bundle(db, on_close=() => stopped.val = true))
    .post("/docs/1", ctx => {
      let _injected = ctx.state(@orm_plugin.db_key)
      raise @codec.DataError::OptimisticLockConflict(
        entity="docs",
        expected_version=2L,
      )
    })

  let req = @http.Request::Request(
    meth=@http.Method::Post,
    url="/docs/1",
    headers=@http.Headers::Headers(),
    body=@http.Body::Empty,
  )
  let resp = app.fetch(req)
  assert_eq(resp.status, 409)
  assert_eq(
    resp.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )
  let body = resp.body.read_all_text()
  assert_true(body.contains("OPTIMISTIC_LOCK_CONFLICT"))

  let checks = app.health_checks()
  assert_eq(checks.length(), 1)
  mock.push_query_result([])
  let status = checks[0].check()
  assert_true(status.ok)

  app.stop_lifecycles()
  assert_true(stopped.val)
}

///|
async test "ORM CapabilityBundle populates ctx.require(db_key) with automatic traceparent SQLCommenter" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let db = @query.Db::Db(
    mock,
    telemetry=@telemetry.TelemetryConfig::TelemetryConfig(sql_commenter=true),
  )
  let app = @core.App::App()
    .use_bundle(@orm_plugin.bundle(db))
    .get("/items", ctx => {
      let req_db = ctx.require(@orm_plugin.db_key)
      mock.push_query_result([])
      let _rows : Array[@orm_schema.SqlRow] = @query.raw_query(
        req_db, "SELECT 1",
      )
      @http.Response::text("ok")
    })

  let h = @http.Headers::Headers()
  h.set(
    "traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  let resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/items",
      headers=h,
      body=@http.Body::Empty,
    ),
  )
  assert_eq(resp.status, 200)
  let qs = mock.recorded_queries()
  assert_eq(qs.length(), 1)
  assert_true(qs[0].sql.contains("traceparent="))
  assert_true(qs[0].sql.contains("4bf92f3577b34da6a3ce929d0e0e4736"))
}
