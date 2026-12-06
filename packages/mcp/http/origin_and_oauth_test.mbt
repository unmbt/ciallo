///|
async test "McpHttp default fail-closed Origin DNS-rebinding defense and OAuth 401 WWW-Authenticate passthrough" {
  // 1. Mount an app route that returns 401 + WWW-Authenticate into MCP via from_app
  let backend = @core.App::App().get(
    "/secret",
    _ctx => {
      @whttp.Response::Response(
        status=401,
        headers=@whttp.Headers::Headers(entries=[
          (
            "www-authenticate", "Bearer resource_metadata=\"https://api.example.com/.well-known/oauth-protected-resource\"",
          ),
        ]),
        body=@whttp.Body::Text("missing bearer token"),
      )
    },
    options=@core.RouteOptions::RouteOptions(operation_id="get_secret"),
  )
  let mcp_server = @ciallo_mcp.McpServer::from_app(
    backend,
    info=@openapi.OpenApiInfo::OpenApiInfo(title="oauth-test", version="1.0.0"),
  )
  let app = @core.App::App()
  @mcp_http.mount_http(mcp_server, app, path="/mcp") |> ignore

  let call_body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"get_secret\",\"arguments\":{}}}"

  // 1a. Cross-origin browser request (DNS rebinding) rejected 403 by default!
  let r_evil = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://127.0.0.1:3000/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "127.0.0.1:3000"),
        ("origin", "https://evil.attacker"),
        ("content-type", "application/json"),
        ("accept", "application/json"),
      ]),
      body=@whttp.Body::Text(call_body),
    ),
  )
  assert_eq(r_evil.status, 403)

  // 1a-ii. Real DNS-rebinding attack: attacker controls BOTH Host and Origin (evil.attacker -> 127.0.0.1).
  // With allowed_hosts=None and allowed_origins=None, default defense MUST fail closed to loopback only!
  let r_rebind = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://evil.attacker:3000/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "evil.attacker:3000"),
        ("origin", "http://evil.attacker:3000"),
        ("content-type", "application/json"),
        ("accept", "application/json"),
      ]),
      body=@whttp.Body::Text(call_body),
    ),
  )
  assert_eq(r_rebind.status, 403)

  // 1a-iii. Present-but-empty Origin header MUST fail closed with 403
  let r_empty_origin = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://127.0.0.1:3000/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "127.0.0.1:3000"),
        ("origin", ""),
        ("content-type", "application/json"),
        ("accept", "application/json"),
      ]),
      body=@whttp.Body::Text(call_body),
    ),
  )
  assert_eq(r_empty_origin.status, 403)

  // 1b. Same-origin localhost request passes Origin check AND preserves HTTP 401 + WWW-Authenticate!
  let r_ok = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://127.0.0.1:3000/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "127.0.0.1:3000"),
        ("origin", "http://127.0.0.1:3000"),
        ("content-type", "application/json"),
        ("accept", "application/json"),
      ]),
      body=@whttp.Body::Text(call_body),
    ),
  )
  assert_eq(r_ok.status, 401)
  assert_true(
    r_ok.headers
    .get("www-authenticate")
    .unwrap_or("")
    .contains("Bearer resource_metadata="),
  )

  // 1b-ii. Legacy batch also propagates HTTP 401 + WWW-Authenticate
  let r_batch = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://127.0.0.1:3000/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "127.0.0.1:3000"),
        ("origin", "http://127.0.0.1:3000"),
        ("mcp-protocol-version", "2025-11-25"),
        ("content-type", "application/json"),
        ("accept", "application/json"),
      ]),
      body=@whttp.Body::Text("[\{call_body}]"),
    ),
  )
  assert_eq(r_batch.status, 401)
  assert_true(
    r_batch.headers
    .get("www-authenticate")
    .unwrap_or("")
    .contains("Bearer resource_metadata="),
  )

  // 1c. Explicit allow_any_origin=true permits cross-origin browser request
  let app_open = @core.App::App()
  @mcp_http.mount_http(
    mcp_server,
    app_open,
    path="/mcp",
    options=@mcp_protocol.McpHttpOptions::McpHttpOptions(allow_any_origin=true),
  )
  |> ignore
  let r_open = app_open.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://127.0.0.1:3000/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "127.0.0.1:3000"),
        ("origin", "https://external.client"),
        ("content-type", "application/json"),
        ("accept", "application/json"),
      ]),
      body=@whttp.Body::Text(call_body),
    ),
  )
  assert_eq(r_open.status, 401)
}
