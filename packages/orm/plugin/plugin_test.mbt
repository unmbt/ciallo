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

///|
async test "TASK-03: OrmBundle singleton mode propagates actor_id alongside traceparent/route and health/lifecycle" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  let db = @query.Db::Db(
    mock,
    telemetry=@telemetry.TelemetryConfig::TelemetryConfig(sql_commenter=true),
  )
  let seen_actor : Ref[String?] = { val: None, }
  let seen_route : Ref[String?] = { val: None, }
  let app = @core.App::App()
    .use_bundle(
      @orm_plugin.OrmBundle::OrmBundle(db~, actor_id_extractor=ctx => {
        ctx.header("x-actor-id")
      }),
    )
    .get("/boards/:id", ctx => {
      let req_db = ctx.require(@orm_plugin.db_key)
      seen_actor.val = req_db.default_context().actor_id
      seen_route.val = req_db.default_context().route
      @http.Response::text("ok")
    })

  assert_eq(app.health_checks().length(), 1)
  let h = @http.Headers::Headers()
  h.set("x-actor-id", "user-42")
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/boards/99", headers=h),
  )
  assert_eq(resp.status, 200)
  assert_eq(seen_actor.val, Some("user-42"))
  assert_eq(seen_route.val, Some("/boards/:id"))
}

///|
async test "TASK-03: OrmBundle per-request Env mode (Cloudflare D1) enriches ctx.require(db_key) and maps missing Env/DataError to RFC 9457" {
  let seen_actor : Ref[String?] = { val: None, }
  let seen_route : Ref[String?] = { val: None, }
  let app = @core.App::App()
    .use_bundle(
      @orm_plugin.bundle_per_request(actor_id_extractor=ctx => {
        ctx.header("x-actor-id")
      }),
    )
    .get("/cards/:id", ctx => {
      let req_db = ctx.require(@orm_plugin.db_key)
      seen_actor.val = req_db.default_context().actor_id
      seen_route.val = req_db.default_context().route
      let _rows : Array[@orm_schema.SqlRow] = @query.raw_query(
        req_db, "SELECT 1",
      )
      @http.Response::text("ok")
    })
    .post("/cards/conflict", _ctx => {
      raise @codec.DataError::UniqueViolation(
        constraint="uq_card_slug",
        detail="duplicate slug",
      )
    })

  // Per-request mode registers no singleton HealthCheck
  assert_eq(app.health_checks().length(), 0)

  // 1. With per-request Env binding: receives traceparent, route, and actor_id
  let req_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  req_mock.push_query_result([])
  let req_db = @query.Db::Db(
    req_mock,
    telemetry=@telemetry.TelemetryConfig::TelemetryConfig(sql_commenter=true),
  )
  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(@orm_plugin.db_key, req_db)
    .build()
  let h = @http.Headers::Headers()
  h.set("x-actor-id", "d1-actor-7")
  h.set(
    "traceparent", "00-11112222333344445555666677778888-00f067aa0ba902b7-01",
  )
  let r_ok = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/cards/abc", headers=h),
    env~,
  )
  assert_eq(r_ok.status, 200)
  assert_eq(seen_actor.val, Some("d1-actor-7"))
  assert_eq(seen_route.val, Some("/cards/:id"))
  let qs = req_mock.recorded_queries()
  assert_eq(qs.length(), 1)
  assert_true(qs[0].sql.contains("11112222333344445555666677778888"))

  // 2. Without per-request Env binding: ctx.require(db_key) fails with HTTP 500 RFC 9457
  let r_missing = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/cards/abc"),
  )
  assert_eq(r_missing.status, 500)
  assert_eq(
    r_missing.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )

  // 3. DataError is still mapped globally by data_error_mapper in per-request mode
  let r_conflict = app.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="/cards/conflict"),
  )
  assert_eq(r_conflict.status, 409)
  assert_eq(
    r_conflict.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )

  // 4. OrmBundle(db=None, on_close=Some(...)) still registers shutdown lifecycle hook
  let closed : Ref[Bool] = { val: false, }
  let close_app = @core.App::App().use_bundle(
    @orm_plugin.OrmBundle::OrmBundle(on_close=() => closed.val = true),
  )
  assert_eq(close_app.health_checks().length(), 0)
  close_app.stop_lifecycles()
  assert_true(closed.val)
}

///|
async test "TASK-02: SqlHealthCheck executes SELECT 1 and records dialect on success and failure" {
  let ok_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::MySql,
  )
  ok_mock.push_query_result([])
  let ok_db = @query.Db::Db(ok_mock)
  let ok_probe : &@runtime.HealthCheck = @orm_plugin.SqlHealthCheck::SqlHealthCheck(
    ok_db,
    name="primary-db",
  )
  assert_eq(ok_probe.check_name(), "primary-db")
  let ok_status = ok_probe.check()
  assert_true(ok_status.ok)
  assert_true(ok_status.detail.unwrap_or("").contains("mysql"))
  assert_true(ok_status.elapsed_micros >= 0L)
  assert_eq(ok_mock.recorded_queries()[0].sql, "SELECT 1")

  let err_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  err_mock.set_query_handler((_, _, _) => {
    raise @codec.DataError::ConnectionFailed("disk locked")
  })
  let err_db = @query.Db::Db(err_mock)
  let err_probe : &@runtime.HealthCheck = @orm_plugin.SqlHealthCheck::SqlHealthCheck(
    err_db,
  )
  assert_eq(err_probe.check_name(), "ciallo-orm")
  let err_status = err_probe.check()
  assert_false(err_status.ok)
  assert_true(err_status.detail.unwrap_or("").contains("sqlite"))
  assert_true(err_status.detail.unwrap_or("").contains("disk locked"))
}

///|
async test "OrmBundle Env binding overrides singleton for route hooks and handler, explicit locals win" {
  let singleton_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  let singleton_db = @query.Db::Db(singleton_mock)
  let env_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  let env_db = @query.Db::Db(env_mock)
  let local_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::MySql,
  )
  let local_db = @query.Db::Db(local_mock)
  let local_route : Ref[String?] = { val: None, }
  let local_trace : Ref[String?] = { val: None, }
  let app = @core.App::App()
    .use_bundle(@orm_plugin.bundle(singleton_db))
    .get(
      "/hook",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        ctx => {
          let hook_db = ctx.require(@orm_plugin.db_key)
          env_mock.push_query_result([])
          singleton_mock.push_query_result([])
          let _rows : Array[@orm_schema.SqlRow] = @query.raw_query(
            hook_db, "SELECT 'hook'",
          )
          None
        },
      ]),
      ctx => {
        let req_db = ctx.require(@orm_plugin.db_key)
        env_mock.push_query_result([])
        singleton_mock.push_query_result([])
        let _rows : Array[@orm_schema.SqlRow] = @query.raw_query(
          req_db, "SELECT 'handler'",
        )
        @http.Response::text("ok")
      },
    )
    .get(
      "/local",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        ctx => {
          ctx.set(@orm_plugin.db_key, local_db)
          None
        },
      ]),
      ctx => {
        let req_db = ctx.require(@orm_plugin.db_key)
        let dctx = req_db.default_context()
        local_route.val = dctx.route
        local_trace.val = dctx.traceparent
        local_mock.push_query_result([])
        singleton_mock.push_query_result([])
        let _rows : Array[@orm_schema.SqlRow] = @query.raw_query(
          req_db, "SELECT 'local'",
        )
        @http.Response::text("ok")
      },
    )
  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(@orm_plugin.db_key, env_db)
    .build()

  let r_hook = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/hook"),
    env~,
  )
  assert_eq(r_hook.status, 200)
  let env_qs = env_mock.recorded_queries()
  assert_eq(env_qs.length(), 2)
  assert_true(env_qs[0].sql.contains("hook"))
  assert_true(env_qs[1].sql.contains("handler"))
  assert_eq(singleton_mock.recorded_queries().length(), 0)

  // A route hook setting a request-local Db overrides the seeded Env binding; the
  // global around hook enriches that local Db before the handler runs.
  let local_headers = @http.Headers::Headers()
  local_headers.set(
    "traceparent", "00-22223333444455556666777788889999-00f067aa0ba902b7-01",
  )
  let r_local = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/local",
      headers=local_headers,
    ),
    env~,
  )
  assert_eq(r_local.status, 200)
  assert_eq(local_mock.recorded_queries().length(), 1)
  assert_true(local_mock.recorded_queries()[0].sql.contains("local"))
  assert_eq(env_mock.recorded_queries().length(), 2)
  assert_eq(singleton_mock.recorded_queries().length(), 0)
  assert_eq(local_route.val, Some("/local"))
  assert_true(
    local_trace.val.unwrap_or("").contains("22223333444455556666777788889999"),
  )
}

///|
async test "OrmBundle Env binding survives prefixless guard_group and enriches handler" {
  let req_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  let req_db = @query.Db::Db(
    req_mock,
    telemetry=@telemetry.TelemetryConfig::TelemetryConfig(sql_commenter=true),
  )
  let seen_route : Ref[String?] = { val: None, }
  let seen_trace : Ref[String?] = { val: None, }
  let app = @core.App::App().guard_group(sub => {
    ignore(
      sub
      .use_bundle(@orm_plugin.bundle_per_request())
      .get("/grouped/:id", ctx => {
        let req_db = ctx.require(@orm_plugin.db_key)
        let dctx = req_db.default_context()
        seen_route.val = dctx.route
        seen_trace.val = dctx.traceparent
        req_mock.push_query_result([])
        let _rows : Array[@orm_schema.SqlRow] = @query.raw_query(
          req_db, "SELECT 'grouped'",
        )
        @http.Response::text("ok")
      }),
    )
  })
  let env = @runtime.EnvBuilder::EnvBuilder()
    .bind(@orm_plugin.db_key, req_db)
    .build()
  let h = @http.Headers::Headers()
  h.set(
    "traceparent", "00-aaaaaaaabbbbbbbbccccccccdddddddd-00f067aa0ba902b7-01",
  )
  let resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/grouped/42", headers=h),
    env~,
  )
  assert_eq(resp.status, 200)
  assert_eq(seen_route.val, Some("/grouped/:id"))
  assert_true(
    seen_trace.val.unwrap_or("").contains("aaaaaaaabbbbbbbbccccccccdddddddd"),
  )
  let qs = req_mock.recorded_queries()
  assert_eq(qs.length(), 1)
  assert_true(qs[0].sql.contains("grouped"))
  assert_true(qs[0].sql.contains("traceparent="))
}
