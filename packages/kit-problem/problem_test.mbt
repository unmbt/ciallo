///|
test "ProblemBuilder strips debug chain in production and exposes it in debug mode" {
  let builder = @ciallo_problem.conflict("order version mismatch")
    .with_type("https://errors.ciallo.dev/conflict")
    .with_trace_id("4bf92f3577b34da6a3ce929d0e0e4736")
    .with_extension("expected_version", Json::number(3.0))
    .with_cause(code="DB_LOCK", message="row modified concurrently")

  let prod = builder.build(debug=false)
  assert_eq(prod.status, 409)
  assert_eq(prod.source_loc, None)
  assert_eq(prod.extensions.get("chain"), None)
  assert_eq(prod.extensions.get("expected_version"), Some(Json::number(3.0)))

  let dev = builder.build(debug=true)
  assert_true(dev.source_loc is Some(_))
  assert_true(dev.extensions.get("chain") is Some(_))

  let resp = builder.to_response(debug=false)
  assert_eq(resp.status, 409)
  assert_eq(
    resp.headers.get("content-type"),
    Some("application/problem+json; charset=utf-8"),
  )
}

///|
test "TASK-04: standard HTTP status constructors populate status, default code, detail, and callsite loc" {
  let cases : Array[(Int32, String, @ciallo_problem.ProblemBuilder)] = [
    (400, "BAD_REQUEST", @ciallo_problem.bad_request("bad")),
    (401, "UNAUTHORIZED", @ciallo_problem.unauthorized("unauth")),
    (403, "FORBIDDEN", @ciallo_problem.forbidden("forbid")),
    (404, "NOT_FOUND", @ciallo_problem.not_found("missing")),
    (409, "CONFLICT", @ciallo_problem.conflict("dup")),
    (
      422,
      "UNPROCESSABLE_ENTITY",
      @ciallo_problem.unprocessable_entity("invalid"),
    ),
    (429, "TOO_MANY_REQUESTS", @ciallo_problem.too_many_requests("slow down")),
    (500, "INTERNAL_ERROR", @ciallo_problem.internal("boom")),
    (503, "SERVICE_UNAVAILABLE", @ciallo_problem.service_unavailable("down")),
    (504, "GATEWAY_TIMEOUT", @ciallo_problem.gateway_timeout("timeout")),
  ]
  for item in cases {
    let (expected_status, expected_code, builder) = item
    let prod = builder.build(debug=false)
    assert_eq(prod.status, expected_status)
    assert_eq(prod.code, expected_code)
    assert_eq(prod.source_loc, None)
    let dev = builder.build(debug=true)
    assert_true(dev.source_loc is Some(_))
  }
  let custom = @ciallo_problem.not_found("user missing", code="USER_NOT_FOUND").build()
  assert_eq(custom.status, 404)
  assert_eq(custom.code, "USER_NOT_FOUND")
  assert_eq(custom.detail, "user missing")
}
