///|
test "Static radix first-code-unit binary search handles high-fanout sibling edges and prefix splits" {
  let r : @router.Router[String] = @router.Router::Router()
  let names = [
    "zebra", "alpha", "middle", "beta", "gamma", "delta", "epsilon", "omega", "alphanumeric",
    "alphabet", "betamax", "gammas", "delta-force",
  ]
  for name in names {
    r.add(@http.Method::Get, "/api/\{name}", "h_\{name}")
  }
  r.add(@http.Method::Get, "/api/:slug/details", "h_slug_details")
  r.add(@http.Method::Post, "/api/alpha", "h_alpha_post")

  for name in names {
    let m = r.match_route(@http.Method::Get, "/api/\{name}")
    assert_eq(m.map(x => x.value), Some("h_\{name}"))
    let m_slash = r.match_route(@http.Method::Get, "/api/\{name}///")
    assert_eq(m_slash.map(x => x.value), Some("h_\{name}"))
  }

  // Misses that share prefixes or fall between sorted edges
  assert_eq(r.match_route(@http.Method::Get, "/api/alph"), None)
  assert_eq(r.match_route(@http.Method::Get, "/api/alphaz"), None)
  assert_eq(r.match_route(@http.Method::Get, "/api/000"), None)
  assert_eq(r.match_route(@http.Method::Get, "/api/zzz"), None)

  // Backtracking from static prefix to :slug
  let det = r.match_route(@http.Method::Get, "/api/alpha/details")
  guard det is Some(found) else { fail("expected param backtrack match") }
  assert_eq(found.value, "h_slug_details")
  assert_eq(found.params.get("slug"), Some("alpha"))

  // allowed_methods uses cursor matching too
  let allowed = r.allowed_methods("/api/alpha/")
  assert_true(allowed.contains(@http.Method::Get))
  assert_true(allowed.contains(@http.Method::Post))
  assert_true(allowed.contains(@http.Method::Head))
  assert_true(allowed.contains(@http.Method::Options))
}

///|
test "Zero-copy cursor router handles root, double-slash, invalid paths, and nested wildcards" {
  let r : @router.Router[String] = @router.Router::Router()
  r.add(@http.Method::Get, "/", "root")
  r.add(@http.Method::Get, "/files/*rest", "files")
  r.add(@http.Method::Get, "/orgs/:org/repos/:repo", "repo")

  assert_eq(
    r.match_route(@http.Method::Get, "/").map(x => x.value),
    Some("root"),
  )
  assert_eq(
    r.match_route(@http.Method::Get, "///").map(x => x.value),
    Some("root"),
  )
  assert_eq(r.match_route(@http.Method::Get, "no-leading-slash"), None)
  assert_eq(r.match_route(@http.Method::Get, ""), None)

  // Empty interior segment should not match :org param
  assert_eq(r.match_route(@http.Method::Get, "/orgs//repos/ciallo"), None)

  // Multi-param capture with percent encoding
  let m = r.match_route(
    @http.Method::Get,
    "/orgs/unmbt%20team/repos/ciallo%2Fv2",
  )
  guard m is Some(found) else { fail("expected repo match") }
  assert_eq(found.params.get("org"), Some("unmbt team"))
  assert_eq(found.params.get("repo"), Some("ciallo/v2"))

  // Wildcard captures unsplit tail
  let wf = r.match_route(@http.Method::Get, "/files/a/b/c%20d.txt")
  guard wf is Some(wfound) else { fail("expected wildcard match") }
  assert_eq(wfound.params.get("rest"), Some("a/b/c d.txt"))
}
