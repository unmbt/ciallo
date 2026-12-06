///|
async test "Nuxt fullstack API enforces 422 typed validation and matches OpenAPI snapshot" {
  let api = @nuxt_demo.build_api_plugin()
  let client = @ciallo_testing.TestClient::TestClient(api)

  // Missing/empty title must fail with RFC 9457 422 Unprocessable Content
  let bad = client.post_json("/api/posts", { "title": "" })
  assert_eq(bad.status, 422)

  let ok = client.post_json("/api/posts", { "title": "Typed Contract Post" })
  assert_eq(ok.status, 201)
  assert_true(ok.body.read_all_text().contains("typed-contract-post"))

  @ciallo_testing.sync_openapi(
    api,
    @nuxt_demo.api_info(),
    "openapi.json",
    check_only=true,
  )
}
