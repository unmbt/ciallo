///|
async test "Vinext fullstack API enforces 422 typed validation and matches OpenAPI snapshot" {
  let api = @vinext_demo.build_api_plugin()
  let client = @ciallo_testing.TestClient::TestClient(api)

  // Missing/empty title must fail with RFC 9457 422 Unprocessable Content
  let bad = client.post_json("/api/posts", { "title": "" })
  assert_eq(bad.status, 422)

  // Out-of-range query delay must fail with 422
  let bad_q = client.get("/api/slow-posts?delay=99999")
  assert_eq(bad_q.status, 422)

  let ok = client.post_json("/api/posts", { "title": "React 19 Typed Post" })
  assert_eq(ok.status, 201)
  assert_true(ok.body.read_all_text().contains("react-19-typed-post"))

  @ciallo_testing.sync_openapi(
    api,
    @vinext_demo.api_info(),
    "openapi.json",
    check_only=true,
  )
}
