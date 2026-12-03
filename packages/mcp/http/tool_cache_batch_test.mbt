///|
async test "MCP Server caches pre-scanned x-mcp-header metadata and invalidates tools/list cache on mutations" {
  let srv = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="cache-test",
      version="1.0.0",
    ),
  )
  let header_schema = Json::object(
    Map([
      ("type", Json::string("object")),
      (
        "properties",
        Json::object(
          Map([
            (
              "tenant",
              Json::object(
                Map([
                  ("type", Json::string("string")),
                  ("x-mcp-header", Json::string("Tenant")),
                ]),
              ),
            ),
          ]),
        ),
      ),
    ]),
  )
  ignore(
    srv.register_tool(
      name="scoped_echo",
      description="Echo with x-mcp-header",
      input_schema=header_schema,
      handler=(args, _ctx) => {
        @ciallo_mcp.CallToolResult::text(
          args.get("tenant").map(v => v.stringify()).unwrap_or(""),
        )
      },
    ),
  )
  // Pre-scanned cache populated at registration time
  guard srv.tool_compiled_x_mcp_headers("scoped_echo") is Some(compiled) else {
    fail("expected compiled x-mcp-header cache for registered tool")
  }
  assert_eq(compiled.fault(), None)
  assert_eq(compiled.header_count(), 1)

  // Mount HTTP and verify tools/list cache returns fresh results after enable/disable/remove
  let app = @core.App::App()
  ignore(@mcp_http.mount_http(srv, app, path="/mcp"))

  let list_req = () => {
    let hdrs = @whttp.Headers::Headers(entries=[
      ("content-type", "application/json"),
      ("accept", "application/json, text/event-stream"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "tools/list"),
    ])
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=hdrs,
      body=@whttp.Body::Text(
        rpc_req(
          1,
          "tools/list",
          params=Json::object(Map([("_meta", modern_envelope())])),
        ).stringify(),
      ),
    )
  }

  let r1 = app.fetch(list_req())
  assert_eq(r1.status, 200)
  assert_true(r1.body.read_all_text().contains("scoped_echo"))

  // Second call hits cache and still succeeds
  let r2 = app.fetch(list_req())
  assert_eq(r2.status, 200)
  assert_true(r2.body.read_all_text().contains("scoped_echo"))

  // Disabling invalidates cache
  assert_true(srv.set_tool_enabled("scoped_echo", false))
  let r3 = app.fetch(list_req())
  assert_eq(r3.status, 200)
  assert_false(r3.body.read_all_text().contains("scoped_echo"))

  // Re-enabling invalidates cache
  assert_true(srv.set_tool_enabled("scoped_echo", true))
  let r4 = app.fetch(list_req())
  assert_eq(r4.status, 200)
  assert_true(r4.body.read_all_text().contains("scoped_echo"))

  // Gate D uses cached compiled x-mcp-headers to reject missing Mcp-Param-Tenant
  let call_hdrs = @whttp.Headers::Headers(entries=[
    ("content-type", "application/json"),
    ("accept", "application/json, text/event-stream"),
    ("mcp-protocol-version", "2026-07-28"),
    ("mcp-method", "tools/call"),
    ("mcp-name", "scoped_echo"),
  ])
  let call_body = rpc_req(
    2,
    "tools/call",
    params=Json::object(
      Map([
        ("name", Json::string("scoped_echo")),
        ("arguments", Json::object(Map([("tenant", Json::string("acme"))]))),
        ("_meta", modern_envelope()),
      ]),
    ),
  )
  let r_missing = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=call_hdrs,
      body=@whttp.Body::Text(call_body.stringify()),
    ),
  )
  assert_eq(r_missing.status, 400)

  // Providing matching Mcp-Param-Tenant passes Gate D via cache
  call_hdrs.set("mcp-param-tenant", "acme")
  let r_ok = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=call_hdrs,
      body=@whttp.Body::Text(call_body.stringify()),
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_true(r_ok.body.read_all_text().contains("acme"))
}

///|
async test "Legacy JSON-RPC batch executes sub-requests concurrently while preserving exact response order" {
  let in_flight : Ref[Int32] = { val: 0, }
  let peak_in_flight : Ref[Int32] = { val: 0, }
  let srv = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="batch-test",
      version="1.0.0",
    ),
  )
  ignore(
    srv.register_tool(
      name="delayed_echo",
      description="Sleeps based on delay_ms and returns id tag",
      input_schema=Json::object(
        Map([
          ("type", Json::string("object")),
          (
            "properties",
            Json::object(
              Map([
                ("tag", Json::object(Map([("type", Json::string("string"))]))),
                (
                  "delay_ms",
                  Json::object(Map([("type", Json::string("integer"))])),
                ),
              ]),
            ),
          ),
        ]),
      ),
      handler=(args, _ctx) => {
        in_flight.val = in_flight.val + 1
        if in_flight.val > peak_in_flight.val {
          peak_in_flight.val = in_flight.val
        }
        defer {
          in_flight.val = in_flight.val - 1
        }
        let delay = match args.get("delay_ms") {
          Some(Number(n, ..)) => n.to_int()
          _ => 10
        }
        @async.sleep(delay)
        let tag = match args.get("tag") {
          Some(String(s)) => s
          _ => ""
        }
        @ciallo_mcp.CallToolResult::text("done:\{tag}")
      },
    ),
  )

  let app = @core.App::App()
  ignore(
    @mcp_http.mount_http(
      srv,
      app,
      path="/mcp",
      options=@mcp_http.McpHttpOptions::McpHttpOptions(
        legacy_mode=@mcp_http.LegacyHttpMode::Stateless,
      ),
    ),
  )

  // Earlier items sleep longer than later items to verify ordering is preserved despite out-of-order completion
  let batch = Json::array([
    rpc_req(
      10,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delayed_echo")),
          (
            "arguments",
            Json::object(
              Map([
                ("tag", Json::string("first")),
                ("delay_ms", Json::number(60.0)),
              ]),
            ),
          ),
        ]),
      ),
    ),
    rpc_notif("notifications/initialized"),
    rpc_req(
      20,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delayed_echo")),
          (
            "arguments",
            Json::object(
              Map([
                ("tag", Json::string("second")),
                ("delay_ms", Json::number(30.0)),
              ]),
            ),
          ),
        ]),
      ),
    ),
    rpc_req(
      30,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delayed_echo")),
          (
            "arguments",
            Json::object(
              Map([
                ("tag", Json::string("third")),
                ("delay_ms", Json::number(10.0)),
              ]),
            ),
          ),
        ]),
      ),
    ),
  ])
  let hdrs = @whttp.Headers::Headers(entries=[
    ("content-type", "application/json"),
    ("accept", "application/json, text/event-stream"),
    ("mcp-protocol-version", "2025-11-25"),
  ])
  let resp = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=hdrs,
      body=@whttp.Body::Text(batch.stringify()),
    ),
  )
  assert_eq(resp.status, 200)
  // Proves requests overlapped concurrently rather than running sequentially
  assert_true(peak_in_flight.val >= 2)
  let parsed = @json.parse(resp.body.read_all_text())
  guard parsed is Array(arr) else { fail("expected JSON array batch response") }
  assert_eq(arr.length(), 3)
  // Verify strict original request order (10, 20, 30)
  guard arr[0] is Object(m0) else { fail("expected object 0") }
  guard arr[1] is Object(m1) else { fail("expected object 1") }
  guard arr[2] is Object(m2) else { fail("expected object 2") }
  assert_eq(m0.get("id"), Some(Json::number(10.0)))
  assert_eq(m1.get("id"), Some(Json::number(20.0)))
  assert_eq(m2.get("id"), Some(Json::number(30.0)))
}
