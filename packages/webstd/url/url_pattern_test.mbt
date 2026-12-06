///|
test "UrlPattern matches named params, host wildcards, and path wildcards" {
  let pat = @url.UrlPattern::UrlPattern(
    protocol="https",
    hostname="api.example.com",
    pathname="/v1/users/:id/files/*rest",
  )
  assert_true(pat.test_url("https://api.example.com/v1/users/42/files/a/b.txt"))
  assert_false(pat.test_url("http://api.example.com/v1/users/42/files/a/b.txt"))
  match pat.exec("https://api.example.com/v1/users/42/files/a/b.txt") {
    Some(res) => {
      assert_eq(res.pathname.groups.get("id"), Some("42"))
      assert_eq(res.pathname.groups.get("rest"), Some("a/b.txt"))
      assert_eq(res.protocol.input, "https")
      assert_eq(res.hostname.input, "api.example.com")
    }
    None => fail("expected pattern match")
  }
}

///|
test "UrlPattern supports pathname-only relative URLs" {
  let pat = @url.UrlPattern::UrlPattern(pathname="/items/:slug")
  match pat.exec("https://ciallo.dev/items/hello-world?x=1") {
    Some(res) => assert_eq(res.pathname.groups.get("slug"), Some("hello-world"))
    None => fail("expected match")
  }
  assert_false(pat.test_url("https://ciallo.dev/other/hello"))
}

///|
test "UrlPattern matches hostname and port separately including IPv6 URLs" {
  let pat_host = @url.UrlPattern::UrlPattern(
    hostname="localhost",
    pathname="/api/:id",
  )
  assert_true(pat_host.test_url("http://localhost:8080/api/7"))
  assert_true(pat_host.test_url("http://localhost/api/7"))

  let pat_port = @url.UrlPattern::UrlPattern(
    hostname="localhost",
    port="8080",
    pathname="/api/:id",
  )
  assert_true(pat_port.test_url("http://localhost:8080/api/7"))
  assert_false(pat_port.test_url("http://localhost:9090/api/7"))

  let pat_v6 = @url.UrlPattern::UrlPattern(
    hostname="[::1]",
    port="8080",
    pathname="/v6",
  )
  assert_true(pat_v6.test_url("http://[::1]:8080/v6"))

  // Precompiled hostname param preserves mixed-case parameter name while matching host literals case-insensitively
  let pat_tenant = @url.UrlPattern::UrlPattern(
    hostname=":tenantId.API.Example.Com",
    pathname="/items/:itemId",
  )
  match pat_tenant.exec("https://acme.api.example.com/items/99") {
    Some(res) => {
      assert_eq(res.hostname.groups.get("tenantId"), Some("acme"))
      assert_eq(res.pathname.groups.get("itemId"), Some("99"))
    }
    None => fail("expected tenant pattern match")
  }
}
