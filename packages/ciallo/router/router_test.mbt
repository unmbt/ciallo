///|
test "Radix prefix splitting, trailing slash normalization, and Static > Param > Wildcard priority" {
  let r : @router.Router[String] = @router.Router::Router()
  r.add(@http.Method::Get, "/users", "list_users")
  r.add(@http.Method::Get, "/user-groups", "list_groups")
  r.add(@http.Method::Get, "/users/me", "current_user")
  r.add(@http.Method::Get, "/users/:id", "get_user")
  r.add(@http.Method::Get, "/users/:id/posts", "user_posts")
  r.add(@http.Method::Get, "/files/*path", "serve_file")

  let m1 = r.match_route(@http.Method::Get, "/users/")
  assert_eq(m1.map(m => m.value), Some("list_users"))

  let m2 = r.match_route(@http.Method::Get, "/user-groups")
  assert_eq(m2.map(m => m.value), Some("list_groups"))

  // Static beats Param
  let m3 = r.match_route(@http.Method::Get, "/users/me")
  assert_eq(m3.map(m => m.value), Some("current_user"))

  // Backtracking from Static "me" to Param ":id" for /users/me/posts
  let m4 = r.match_route(@http.Method::Get, "/users/me/posts")
  guard m4 is Some(found4) else { fail("expected match for /users/me/posts") }
  assert_eq(found4.value, "user_posts")
  assert_eq(found4.params.get("id"), Some("me"))

  // Wildcard capture
  let m5 = r.match_route(@http.Method::Get, "/files/docs/2026/guide%20v1.md")
  guard m5 is Some(found5) else { fail("expected wildcard match") }
  assert_eq(found5.value, "serve_file")
  assert_eq(found5.params.get("path"), Some("docs/2026/guide v1.md"))
}

///|
test "Post-segment RFC 3986 decoding prevents %2F route traversal and preserves '+'" {
  let r : @router.Router[String] = @router.Router::Router()
  r.add(@http.Method::Get, "/users/:id", "single")
  r.add(@http.Method::Get, "/users/:id/b", "nested")
  let m = r.match_route(@http.Method::Get, "/users/a%2Fb+c")
  guard m is Some(found) else { fail("expected single segment match") }
  assert_eq(found.value, "single")
  assert_eq(found.params.get("id"), Some("a/b+c"))
  // %00 rejected as UrlError
  try r.match_route(@http.Method::Get, "/users/bad%00id") catch {
    @url.UrlError::NullByteForbidden => ()
    other => fail("expected NullByteForbidden, got \{Repr(other)}")
  } noraise {
    _ => fail("expected NullByteForbidden")
  }
}

///|
test "Conflict detection: DuplicateRoute, AmbiguousParam, InvalidPattern" {
  let r : @router.Router[Int32] = @router.Router::Router()
  r.add(@http.Method::Get, "/items/:id", 1)
  try r.add(@http.Method::Get, "/items/:id", 2) catch {
    @router.RouteConflict::DuplicateRoute(meth~, path~) => {
      assert_eq(meth, @http.Method::Get)
      assert_eq(path, "/items/:id")
    }
    other => fail("expected DuplicateRoute, got \{Repr(other)}")
  } noraise {
    _ => fail("expected DuplicateRoute")
  }
  try r.add(@http.Method::Post, "/items/:name", 3) catch {
    @router.RouteConflict::AmbiguousParam(existing~, incoming~, ..) => {
      assert_eq(existing, "id")
      assert_eq(incoming, "name")
    }
    other => fail("expected AmbiguousParam, got \{Repr(other)}")
  } noraise {
    _ => fail("expected AmbiguousParam")
  }
  try r.add(@http.Method::Get, "/files/*rest/extra", 4) catch {
    @router.RouteConflict::InvalidPattern(..) => ()
    other => fail("expected InvalidPattern, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidPattern")
  }
}

///|
test "allowed_methods, 404 vs 405, and HEAD fallback to GET" {
  let r : @router.Router[String] = @router.Router::Router()
  r.add(@http.Method::Get, "/items", "list")
  let head_match = r.match_route(@http.Method::Head, "/items")
  assert_eq(head_match.map(m => m.value), Some("list"))
  let post_match = r.match_route(@http.Method::Post, "/items")
  assert_eq(post_match, None)
  let allowed = r.allowed_methods("/items")
  assert_true(allowed.contains(@http.Method::Get))
  assert_true(allowed.contains(@http.Method::Head))
  assert_true(allowed.contains(@http.Method::Options))
  assert_eq(r.allowed_methods("/missing"), [])
}

///|
test "CORE-04: wildcard rejects encoded %2F within segment and matches empty suffix" {
  let r : @router.Router[String] = @router.Router::Router()
  r.add(@http.Method::Get, "/files/*path", "files")
  r.add(@http.Method::Get, "/*root", "root_wild")

  // Empty suffix for /files/*path matches /files with ""
  let m_files = r.match_route(@http.Method::Get, "/files")
  guard m_files is Some(found_files) else {
    fail("expected /files to match /files/*path")
  }
  assert_eq(found_files.value, "files")
  assert_eq(found_files.params.get("path"), Some(""))
  assert_true(r.allowed_methods("/files").contains(@http.Method::Get))

  // Empty suffix for /*root matches / with ""
  let m_root = r.match_route(@http.Method::Get, "/")
  guard m_root is Some(found_root) else { fail("expected / to match /*root") }
  assert_eq(found_root.value, "root_wild")
  assert_eq(found_root.params.get("root"), Some(""))

  // Encoded %2F inside wildcard segment is rejected to preserve segment boundaries
  try r.match_route(@http.Method::Get, "/files/safe%2F..%2Fsecret") catch {
    @url.UrlError::InvalidPercentEncoding(_) => ()
    other => fail("expected InvalidPercentEncoding, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidPercentEncoding for %2F in wildcard")
  }
}

///|
test "PERF-06: Router bitmask fixed slots handle all 9 standard methods, HEAD fallback/override, and Custom methods" {
  let r : @router.Router[String] = @router.Router::Router()
  let stds : Array[(@http.Method, String)] = [
    (@http.Method::Get, "get"),
    (@http.Method::Post, "post"),
    (@http.Method::Put, "put"),
    (@http.Method::Delete, "del"),
    (@http.Method::Patch, "patch"),
    (@http.Method::Options, "opt"),
    (@http.Method::Connect, "conn"),
    (@http.Method::Trace, "trace"),
  ]
  for pair in stds {
    r.add(pair.0, "/res", pair.1)
  }
  r.add(@http.Method::Custom("PURGE"), "/res", "purge")
  r.add(@http.Method::Custom("PROPFIND"), "/res", "propfind")

  for pair in stds {
    assert_eq(r.match_route(pair.0, "/res").map(m => m.value), Some(pair.1))
  }
  // HEAD falls back to GET when explicit HEAD is not registered
  assert_eq(
    r.match_route(@http.Method::Head, "/res").map(m => m.value),
    Some("get"),
  )
  // Registering explicit HEAD overrides fallback
  r.add(@http.Method::Head, "/res", "head_explicit")
  assert_eq(
    r.match_route(@http.Method::Head, "/res").map(m => m.value),
    Some("head_explicit"),
  )
  // Custom methods match and reject duplicates
  assert_eq(
    r.match_route(@http.Method::Custom("PURGE"), "/res").map(m => m.value),
    Some("purge"),
  )
  assert_eq(
    r.match_route(@http.Method::Custom("PROPFIND"), "/res").map(m => m.value),
    Some("propfind"),
  )
  assert_eq(r.match_route(@http.Method::Custom("LOCK"), "/res"), None)

  try r.add(@http.Method::Post, "/res", "dup_post") catch {
    @router.RouteConflict::DuplicateRoute(..) => ()
    other => fail("expected DuplicateRoute for POST, got \{Repr(other)}")
  } noraise {
    _ => fail("expected DuplicateRoute for POST")
  }
  try r.add(@http.Method::Custom("PURGE"), "/res", "dup_purge") catch {
    @router.RouteConflict::DuplicateRoute(..) => ()
    other => fail("expected DuplicateRoute for PURGE, got \{Repr(other)}")
  } noraise {
    _ => fail("expected DuplicateRoute for PURGE")
  }

  // allowed_methods merges static + param + wildcard bitmasks and custom methods
  r.add(@http.Method::Put, "/items/:id", "put_param")
  r.add(@http.Method::Custom("MKCOL"), "/items/*rest", "mkcol_wild")
  let allowed = r.allowed_methods("/items/42")
  assert_true(allowed.contains(@http.Method::Put))
  assert_true(allowed.contains(@http.Method::Options))
  assert_true(allowed.contains(@http.Method::Custom("MKCOL")))
  assert_false(allowed.contains(@http.Method::Head))
}
