///|
fn build_bench_router() -> Router[Int32] {
  let r : Router[Int32] = Router::Router()
  let paths = [
    "/health", "/readyz", "/metrics", "/api/v1/users", "/api/v1/users/me", "/api/v1/users/:id",
    "/api/v1/users/:id/posts", "/api/v1/orgs/:org/repos/:repo/issues/:num", "/api/v1/orders",
    "/api/v1/orders/:id", "/api/v1/products", "/api/v1/products/:sku", "/api/v1/sessions",
    "/api/v1/tokens", "/api/v1/webhooks/:provider", "/static/*filepath",
  ]
  for i in 0..<paths.length() {
    r.add(@http.Method::Get, paths[i], i) catch {
      _ => abort("bench router setup failed")
    }
  }
  r
}

///|
test "bench router static dispatch" (b : @bench.T) {
  let r = build_bench_router()
  b.bench(name="router::match_route/static", () => {
    let matched = r.match_route(@http.Method::Get, "/api/v1/users/me") catch {
      _ => None
    }
    b.keep(matched)
  })
}

///|
test "bench router parameterized capture" (b : @bench.T) {
  let r = build_bench_router()
  b.bench(name="router::match_route/params", () => {
    let matched = r.match_route(
      @http.Method::Get,
      "/api/v1/orgs/unmbt/repos/ciallo/issues/42",
    ) catch {
      _ => None
    }
    b.keep(matched)
  })
}

///|
test "bench router wildcard and allowed_methods" (b : @bench.T) {
  let r = build_bench_router()
  b.bench(name="router::match_route/wildcard", () => {
    let matched = r.match_route(
      @http.Method::Get,
      "/static/assets/js/app.bundle.mjs",
    ) catch {
      _ => None
    }
    b.keep(matched)
  })
  b.bench(name="router::allowed_methods", () => {
    b.keep(r.allowed_methods("/api/v1/users/42"))
  })
}
