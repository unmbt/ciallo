///|
test "bench pipeline App::freeze, trace extraction, and Track 2 normalization" (
  b : @bench.T,
) {
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="https://api.ciallo.dev/v1/items",
    headers=@http.Headers::Headers(entries=[
      ("traceparent", "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"),
      ("tracestate", "vendor=ciallo"),
    ]),
  ) catch {
    _ => abort("bench request setup failed")
  }
  let clock = @runtime.FixedClock::FixedClock(start_micros=1_700_000_000_000L)

  let out_schema = @schema.SchemaNode::Object(
    schema_id=None,
    fields=[
      @schema.ObjectField::ObjectField(
        "id",
        @schema.SchemaNode::Int64String(
          min=None,
          max=None,
          meta=@schema.SchemaMeta::SchemaMeta(),
        ),
      ),
      @schema.ObjectField::ObjectField(
        "name",
        @schema.SchemaNode::String(
          min_len=None,
          max_len=None,
          meta=@schema.SchemaMeta::SchemaMeta(),
        ),
      ),
    ],
    additional_properties=false,
    meta=@schema.SchemaMeta::SchemaMeta(),
  )
  let compiled = @schema.CompiledSchema::compile(out_schema)
  let raw_resp = @http.Response::text(
    "{\"id\":\"42\",\"name\":\"ciallo\",\"password_hash\":\"leak\"}",
  )

  b.bench(name="core::App::freeze/32_routes", () => {
    let mut app = App::App()
    for i in 0..<32 {
      app = app.get("/api/v1/resource_\{i}/:id", _ctx => {
        @http.Response::text("ok")
      }) catch {
        _ => abort("bench route register failed")
      }
    }
    let frozen = app.freeze() catch { _ => abort("bench app freeze failed") }
    b.keep(frozen)
  })
  b.bench(name="core::extract_trace_context", () => {
    b.keep(extract_trace_context(req, clock))
  })
  b.bench(name="core::normalize_response_body_track2", () => {
    b.keep(
      normalize_response_body_track2(raw_resp, Some(compiled), Some(out_schema)),
    )
  })
  let not_found_err = HttpError::not_found("resource 42 not found")
  b.bench(name="core::HttpError::to_response/rfc9457", () => {
    b.keep(
      not_found_err.to_response(
        trace_id="4bf92f3577b34da6a3ce929d0e0e4736",
        instance="/api/v1/items/42",
        debug=false,
      ),
    )
  })
  let hot_app = App::App().get("/ping", _ctx => @http.Response::text("pong")) catch {
    _ => abort("bench app setup failed")
  }
  ignore(hot_app.freeze() catch { _ => abort("bench hot_app freeze failed") })
  let env = @runtime.Env::Env()
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let ok_resp = @http.Response::text("pong")
  b.bench(name="core::Context::new_and_metadata/hot_zero_cold", () => {
    let ctx = Context::new(hot_app, req, env, exec_ctx, hot_app.providers)
    let out = ctx.apply_response_metadata(ok_resp)
    ctx.run_cleanups()
    b.keep(out)
  })
}

///|
async test "PERF-06: hot-path request keeps Context.cold == None and allocates lazily on cold access" {
  let cold_was_none = Ref(false)
  let app = App::App()
    .get("/hot", ctx => {
      cold_was_none.val = ctx.cold is None
      ctx.text_response("ok")
    })
    .get("/cold", ctx => {
      ctx.set_header("x-test", "1")
      assert_true(ctx.cold is Some(_))
      ctx.text_response("cold-ok")
    })
  let r_hot = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/hot"),
  )
  assert_eq(r_hot.status, 200)
  assert_true(cold_was_none.val)
  let r_cold = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/cold"),
  )
  assert_eq(r_cold.status, 200)
  assert_eq(r_cold.headers.get("x-test"), Some("1"))
}
