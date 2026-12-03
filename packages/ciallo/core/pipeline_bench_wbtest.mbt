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
    let frozen = app.freeze()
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
}
