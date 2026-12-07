///|
fn rpc_req(id : Int32, meth : String, params? : Json) -> Json {
  let m : Map[String, Json] = Map([
    ("jsonrpc", Json::string("2.0")),
    ("id", Json::number(id.to_double())),
    ("method", Json::string(meth)),
  ])
  match params {
    Some(p) => m["params"] = p
    None => ()
  }
  Json::object(m)
}

///|
fn rpc_notif(meth : String, params? : Json) -> Json {
  let m : Map[String, Json] = Map([
    ("jsonrpc", Json::string("2.0")),
    ("method", Json::string(meth)),
  ])
  match params {
    Some(p) => m["params"] = p
    None => ()
  }
  Json::object(m)
}

///|
fn modern_envelope(
  version~ : String = "2026-07-28",
  capabilities~ : Json = Json::object(Map([])),
  log_level? : String,
  progress_token? : Json,
) -> Json {
  let m : Map[String, Json] = Map([
    (@ciallo_mcp.meta_key_protocol_version, Json::string(version)),
    (@ciallo_mcp.meta_key_client_capabilities, capabilities),
  ])
  match log_level {
    Some(lvl) => m[@ciallo_mcp.meta_key_log_level] = Json::string(lvl)
    None => ()
  }
  match progress_token {
    Some(tok) => m["progressToken"] = tok
    None => ()
  }
  Json::object(m)
}

///|
fn modern_req(
  id : Int32,
  meth : String,
  extra_params~ : Map[String, Json] = Map([]),
  version~ : String = "2026-07-28",
  capabilities~ : Json = Json::object(Map([])),
  log_level? : String,
  progress_token? : Json,
) -> Json {
  let p : Map[String, Json] = Map([])
  extra_params.each((k, v) => p[k] = v)
  p["_meta"] = modern_envelope(
    version~,
    capabilities~,
    log_level?,
    progress_token?,
  )
  Json::object(
    Map([
      ("jsonrpc", Json::string("2.0")),
      ("id", Json::number(id.to_double())),
      ("method", Json::string(meth)),
      ("params", Json::object(p)),
    ]),
  )
}

///|
fn modern_http_headers(
  meth : String,
  version~ : String = "2026-07-28",
  mcp_name? : String,
  extra~ : Array[(String, String)] = [],
) -> @whttp.Headers {
  let entries : Array[(String, String)] = [
    ("content-type", "application/json"),
    ("mcp-protocol-version", version),
    ("mcp-method", meth),
  ]
  match mcp_name {
    Some(n) => entries.push(("mcp-name", n))
    None => ()
  }
  for kv in extra {
    entries.push(kv)
  }
  @whttp.Headers::Headers(entries~)
}

///|
async test "MCP 2026-07-28 HTTP validation ladder, SEP-2243 standard & Mcp-Param-* headers, Origin/Host, and strict mode" {
  let tool_schema = Json::object(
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
                  ("x-mcp-header", Json::string("Tenant-Id")),
                ]),
              ),
            ),
            (
              "count",
              Json::object(
                Map([
                  ("type", Json::string("integer")),
                  ("x-mcp-header", Json::string("Count")),
                ]),
              ),
            ),
            (
              "opt_note",
              Json::object(
                Map([
                  ("type", Json::string("string")),
                  ("x-mcp-header", Json::string("Note")),
                ]),
              ),
            ),
          ]),
        ),
      ),
      ("required", Json::array([Json::string("tenant")])),
    ]),
  )
  assert_eq(@ciallo_mcp.validate_x_mcp_headers(tool_schema), None)
  // Static-reachability sweep rejects x-mcp-header under `items` / `oneOf` / duplicate names
  let bad_x_schema = Json::object(
    Map([
      ("type", Json::string("object")),
      (
        "properties",
        Json::object(
          Map([
            (
              "arr",
              Json::object(
                Map([
                  ("type", Json::string("array")),
                  (
                    "items",
                    Json::object(
                      Map([
                        ("type", Json::string("string")),
                        ("x-mcp-header", Json::string("Forbidden")),
                      ]),
                    ),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
    ]),
  )
  assert_true(@ciallo_mcp.validate_x_mcp_headers(bad_x_schema) is Some(_))

  let server = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="ladder-srv",
        version="2.0.0",
      ),
    )
    .set_cache_hint(
      "tools/list",
      @ciallo_mcp.CacheHint::CacheHint(
        ttl_ms=30000,
        cache_scope=@ciallo_mcp.CacheScope::Public,
      ),
    )
    .set_experimental_capability("customFeature", Json::object(Map([])))
    .set_extension_capability("io.example/ext", Json::object(Map([])))
    .register_tool(
      name="tenant_op",
      description="Uses SEP-2243 Mcp-Param headers",
      input_schema=tool_schema,
      handler=(args, ctx) => {
        let tenant = match args.get("tenant") {
          Some(String(s)) => s
          _ => ""
        }
        let bag = ctx.headers.get("baggage").unwrap_or("")
        @ciallo_mcp.CallToolResult::text("tenant=\{tenant}|bag=\{bag}")
      },
    )

  let app = @mcp_http.mount_http(
    server,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(
      max_request_body_size=512L,
      allowed_hosts=@ciallo_mcp.localhost_allowed_hostnames(),
      allowed_origins=@ciallo_mcp.localhost_allowed_origins(),
    ),
  )

  // 1. Host & Origin validation (403)
  let bad_host = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "evil.example.com"),
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text("{}"),
    ),
  )
  assert_eq(bad_host.status, 403)

  let bad_origin = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "localhost:3000"),
        ("origin", "null"),
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text("{}"),
    ),
  )
  assert_eq(bad_origin.status, 403)
  // Extension wildcard scheme works, http://* does not
  assert_eq(
    @ciallo_mcp.validate_origin_header(Some("moz-extension://abc-123"), [
      "moz-extension://*",
    ]),
    None,
  )
  assert_true(
    @ciallo_mcp.validate_origin_header(Some("http://evil.com"), ["http://*"])
    is Some(_),
  )
  assert_eq(
    @ciallo_mcp.validate_host_header(
      Some("[::1]:8080"),
      @ciallo_mcp.localhost_allowed_hostnames(),
    ),
    None,
  )

  // 2. GET / DELETE -> 405 with Allow: POST
  let get_resp = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Get,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[("host", "localhost")]),
    ),
  )
  assert_eq(get_resp.status, 405)
  assert_eq(get_resp.headers.get("allow"), Some("POST"))

  // 3. Non-JSON Content-Type -> 415
  let bad_ct = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "localhost"),
        ("content-type", "text/plain"),
      ]),
      body=@whttp.Body::Text("{}"),
    ),
  )
  assert_eq(bad_ct.status, 415)

  // 4. Oversized body -> 413
  let huge = String::make(600, 'x')
  let too_big = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "localhost"),
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text("{\"pad\":\"\{huge}\"}"),
    ),
  )
  assert_eq(too_big.status, 413)

  // 5. Batch containing modern element -> 400 -32600
  let bad_batch = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "localhost"),
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text(
        Json::array([modern_req(1, "tools/list")]).stringify(),
      ),
    ),
  )
  assert_eq(bad_batch.status, 400)
  assert_true(bad_batch.body.read_all_text().contains("-32600"))

  // 6. Modern header without envelope claim -> 400 -32602 (never falls back to legacy)
  let no_env = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "localhost"),
        ("content-type", "application/json"),
        ("mcp-protocol-version", "2026-07-28"),
        ("mcp-method", "tools/list"),
      ]),
      body=@whttp.Body::Text(rpc_req(10, "tools/list").stringify()),
    ),
  )
  assert_eq(no_env.status, 400)
  assert_true(no_env.body.read_all_text().contains("-32602"))

  // 7. Unsupported modern revision -> 400 -32022 with supported list
  let bad_ver = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=modern_http_headers("tools/list", version="2099-01-01", extra=[
        ("host", "localhost"),
      ]),
      body=@whttp.Body::Text(
        modern_req(11, "tools/list", version="2099-01-01").stringify(),
      ),
    ),
  )
  assert_eq(bad_ver.status, 400)
  let bad_ver_txt = bad_ver.body.read_all_text()
  assert_true(bad_ver_txt.contains("-32022"))
  assert_true(bad_ver_txt.contains("2026-07-28"))

  // 8. Removed method `ping` on modern era -> 404 -32601
  let modern_ping = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=modern_http_headers("ping", extra=[("host", "localhost")]),
      body=@whttp.Body::Text(modern_req(12, "ping").stringify()),
    ),
  )
  assert_eq(modern_ping.status, 404)
  assert_true(modern_ping.body.read_all_text().contains("-32601"))

  // 9. Missing Mcp-Method header -> 400 -32020
  let miss_meth = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "localhost"),
        ("content-type", "application/json"),
        ("mcp-protocol-version", "2026-07-28"),
      ]),
      body=@whttp.Body::Text(modern_req(13, "tools/list").stringify()),
    ),
  )
  assert_eq(miss_meth.status, 400)
  assert_true(miss_meth.body.read_all_text().contains("-32020"))

  // 10. Valid modern tools/list reflects CacheHint (ttlMs=30000, cacheScope="public") & serverInfo
  let ok_list = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=modern_http_headers("tools/list", extra=[("host", "localhost")]),
      body=@whttp.Body::Text(modern_req(14, "tools/list").stringify()),
    ),
  )
  assert_eq(ok_list.status, 200)
  let ok_list_txt = ok_list.body.read_all_text()
  assert_true(ok_list_txt.contains("\"ttlMs\":30000"))
  assert_true(ok_list_txt.contains("\"cacheScope\":\"public\""))
  assert_true(ok_list_txt.contains("ladder-srv"))

  // 11. SEP-2243 Mcp-Name & Mcp-Param-* (including Base64 UTF-8 sentinel & numeric 42.0 == 42)
  let utf8_tenant = "租户-α"
  let encoded_tenant = @ciallo_mcp.encode_mcp_param_value(utf8_tenant)
  assert_true(encoded_tenant.has_prefix("=?base64?"))
  assert_eq(
    @ciallo_mcp.decode_mcp_param_value(encoded_tenant),
    Some(utf8_tenant),
  )
  let call_body = modern_req(
    15,
    "tools/call",
    extra_params=Map([
      ("name", Json::string("tenant_op")),
      (
        "arguments",
        Json::object(
          Map([
            ("tenant", Json::string(utf8_tenant)),
            ("count", Json::number(42.0)),
          ]),
        ),
      ),
    ]),
  )
  // Missing Mcp-Param-Tenant-Id -> 400 -32020
  let miss_param = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=modern_http_headers("tools/call", mcp_name="tenant_op", extra=[
        ("host", "localhost"),
      ]),
      body=@whttp.Body::Text(call_body.stringify()),
    ),
  )
  assert_eq(miss_param.status, 400)
  assert_true(miss_param.body.read_all_text().contains("-32020"))

  // Matching Mcp-Param-Tenant-Id (Base64) & Mcp-Param-Count ("42.0" == 42) & baggage -> 200
  let ok_call = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=modern_http_headers("tools/call", mcp_name="tenant_op", extra=[
        ("host", "localhost"),
        ("mcp-param-tenant-id", encoded_tenant),
        ("mcp-param-count", "42.0"),
        ("baggage", "userId=alice"),
      ]),
      body=@whttp.Body::Text(call_body.stringify()),
    ),
  )
  assert_eq(ok_call.status, 200)
  let ok_call_txt = ok_call.body.read_all_text()
  assert_true(ok_call_txt.contains("tenant=租户-α|bag=userId=alice"))

  // 12. Strict mode (`LegacyHttpMode::Reject`) rejects legacy initialize with 400 -32022, accepts legacy notif with 202
  let strict_app = @mcp_http.mount_http(
    server,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(
      legacy_mode=@ciallo_mcp.LegacyHttpMode::Reject,
    ),
  )
  let strict_init = strict_app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text(
        rpc_req(
          16,
          "initialize",
          params=Json::object(
            Map([("protocolVersion", Json::string("2025-11-25"))]),
          ),
        ).stringify(),
      ),
    ),
  )
  assert_eq(strict_init.status, 400)
  let strict_init_txt = strict_init.body.read_all_text()
  assert_true(strict_init_txt.contains("-32022"))
  assert_true(strict_init_txt.contains("\"requested\":\"2025-11-25\""))

  let strict_notif = strict_app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text(rpc_notif("notifications/initialized").stringify()),
    ),
  )
  assert_eq(strict_notif.status, 202)
}

///|
async test "MCP 2026-07-28 MRTR input_required, -32021 capability gate, legacy shim, and HMAC RequestStateCodec" {
  let codec = @ciallo_mcp.RequestStateCodec::from_secret(
    secret="0123456789abcdef0123456789abcdef",
    ttl_seconds=60L,
    has_bind=true,
  )
  let token = codec.mint(
    Json::object(Map([("step", Json::number(1.0))])),
    now_seconds=1000L,
    bind_value="deploy:alice",
  )
  assert_true(token.has_prefix("v1."))
  let decoded = codec.verify(
    token,
    now_seconds=1030L,
    bind_value="deploy:alice",
  )
  assert_eq(decoded.stringify(), "{\"step\":1}")
  // Expired rejected
  try codec.verify(token, now_seconds=2000L, bind_value="deploy:alice") catch {
    @ciallo_mcp.RequestStateError::Expired => ()
    other => fail("expected Expired, got \{Repr(other)}")
  } noraise {
    _ => fail("expected Expired")
  }
  // Bind mismatch rejected
  try codec.verify(token, now_seconds=1030L, bind_value="deploy:bob") catch {
    @ciallo_mcp.RequestStateError::BindMismatch => ()
    other => fail("expected BindMismatch, got \{Repr(other)}")
  } noraise {
    _ => fail("expected BindMismatch")
  }
  // Tampered MAC rejected
  try
    codec.verify("\{token}x", now_seconds=1030L, bind_value="deploy:alice")
  catch {
    @ciallo_mcp.RequestStateError::InvalidMac
    | @ciallo_mcp.RequestStateError::Malformed => ()
    other => fail("expected InvalidMac/Malformed, got \{Repr(other)}")
  } noraise {
    _ => fail("expected InvalidMac")
  }

  let server = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="mrtr-srv",
        version="2.0.0",
      ),
    )
    .set_request_state_verifier((st, _ctx) => {
      try {
        ignore(codec.verify(st, now_seconds=1030L, bind_value="deploy:alice"))
        true
      } catch {
        _ => false
      }
    })
    .register_tool(
      name="deploy",
      description="Multi-round-trip confirmation tool",
      handler=(_args, ctx) => {
        match ctx.input_response_elicit("confirm") {
          Some(res) if res.action == @ciallo_mcp.ElicitAction::Accept => {
            let st = ctx.request_state.unwrap_or("none")
            @ciallo_mcp.CallToolResult::text("deployed|state=\{st}")
          }
          _ =>
            ctx.require_input(
              input_requests=Map([
                (
                  "confirm",
                  @ciallo_mcp.InputRequest::elicit_form(
                    @ciallo_mcp.ElicitFormParams::ElicitFormParams(
                      message="Confirm deploy?",
                      requested_schema=Json::object(
                        Map([("type", Json::string("object"))]),
                      ),
                    ),
                  ),
                ),
              ]),
              request_state=token,
            )
        }
      },
    )

  // 1. Modern call WITHOUT elicitation capability -> HTTP 400, -32021 MissingRequiredClientCapability
  let missing_cap = server.handle_jsonrpc_detailed(
    modern_req(
      1,
      "tools/call",
      extra_params=Map([("name", Json::string("deploy"))]),
    ),
  )
  assert_eq(missing_cap.http_status, 400)
  let mc_str = missing_cap.response.unwrap().stringify()
  assert_true(mc_str.contains("-32021"))
  assert_true(mc_str.contains("requiredCapabilities"))
  assert_true(mc_str.contains("elicitation"))

  // 2. Modern call WITH bare `elicitation: {}` (implies form) -> resultType: "input_required" + serverInfo
  let pause_res = server.handle_jsonrpc_detailed(
    modern_req(
      2,
      "tools/call",
      extra_params=Map([("name", Json::string("deploy"))]),
      capabilities=Json::object(Map([("elicitation", Json::object(Map([])))])),
    ),
  )
  assert_eq(pause_res.http_status, 200)
  let pause_str = pause_res.response.unwrap().stringify()
  assert_true(pause_str.contains("\"resultType\":\"input_required\""))
  assert_true(pause_str.contains("\"inputRequests\""))
  assert_true(pause_str.contains("\"requestState\""))
  assert_true(pause_str.contains("io.modelcontextprotocol/serverInfo"))
  assert_false(pause_str.contains("ttlMs"))

  // 3. Tampered requestState rejected with -32602
  let tampered = server.handle_jsonrpc_detailed(
    modern_req(
      3,
      "tools/call",
      extra_params=Map([
        ("name", Json::string("deploy")),
        ("requestState", Json::string("v1.tampered.bad")),
      ]),
      capabilities=Json::object(Map([("elicitation", Json::object(Map([])))])),
    ),
  )
  assert_true(tampered.response.unwrap().stringify().contains("-32602"))

  // 4. Retry with verified requestState + inputResponses -> completes!
  let done_res = server.handle_jsonrpc_detailed(
    modern_req(
      4,
      "tools/call",
      extra_params=Map([
        ("name", Json::string("deploy")),
        ("requestState", Json::string(token)),
        (
          "inputResponses",
          Json::object(
            Map([
              (
                "confirm",
                Json::object(
                  Map([
                    ("action", Json::string("accept")),
                    (
                      "content",
                      Json::object(Map([("ok", Json::boolean(true))])),
                    ),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ]),
      capabilities=Json::object(Map([("elicitation", Json::object(Map([])))])),
    ),
  )
  assert_eq(done_res.http_status, 200)
  let done_str = done_res.response.unwrap().stringify()
  assert_true(done_str.contains("\"resultType\":\"complete\""))
  assert_true(done_str.contains("deployed|state=v1."))

  // 5. Same tool automatically shims over 2025-11-25 bidirectional request_client!
  let legacy_res = server.handle_jsonrpc(
    rpc_req(
      5,
      "tools/call",
      params=Json::object(Map([("name", Json::string("deploy"))])),
    ),
    request_client=(meth, _params) => {
      if meth != "elicitation/create" {
        raise @ciallo_mcp.McpProtocolError::method_not_found(meth)
      }
      Json::object(
        Map([
          ("action", Json::string("accept")),
          ("content", Json::object(Map([("ok", Json::boolean(true))]))),
        ]),
      )
    },
  )
  assert_true(legacy_res.unwrap().stringify().contains("deployed|state=v1."))
}

///|
async test "MCP SEP-2106 non-object outputSchema/structuredContent, output validation, and -32042 propagation" {
  let array_output_schema = Json::object(
    Map([
      ("type", Json::string("array")),
      ("items", Json::object(Map([("$ref", Json::string("#/$defs/item"))]))),
      (
        "$defs",
        Json::object(
          Map([("item", Json::object(Map([("type", Json::string("string"))])))]),
        ),
      ),
    ]),
  )
  let server = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="sep2106-srv",
        version="2.0.0",
      ),
    )
    .register_tool(
      name="list_tags",
      description="Returns non-object array structuredContent with empty content blocks",
      output_schema=array_output_schema,
      handler=(_args, _ctx) => {
        @ciallo_mcp.CallToolResult::CallToolResult(
          [],
          structured_content=Json::array([
            Json::string("alpha"),
            Json::string("beta"),
          ]),
        )
      },
    )
    .register_tool(
      name="bad_output",
      description="Fails output schema validation",
      output_schema=Json::object(Map([("type", Json::string("integer"))])),
      handler=(_args, _ctx) => {
        @ciallo_mcp.CallToolResult::CallToolResult(
          [],
          structured_content=Json::string("not-an-int"),
        )
      },
    )
    .register_tool(
      name="needs_oauth_url",
      description="Raises -32042 UrlElicitationRequired",
      handler=(_args, _ctx) => {
        raise @ciallo_mcp.McpProtocolError::url_elicitation_required(
          "Please authorize",
          [
            @ciallo_mcp.ElicitUrlParams::ElicitUrlParams(
              message="Open OAuth",
              elicitation_id="el-1",
              url="https://auth.example.com/start",
            ),
          ],
        )
      },
    )

  // Legacy tools/list wraps non-object outputSchema and rewrites `#/$defs/item` -> `#/properties/result/$defs/item`
  let leg_list = server
    .handle_jsonrpc(rpc_req(1, "tools/list"))
    .unwrap()
    .stringify()
  assert_true(leg_list.contains("#/properties/result/$defs/item"))
  assert_true(leg_list.contains("\"required\":[\"result\"]"))

  // Modern tools/list preserves natural array outputSchema verbatim
  let mod_list = server
    .handle_jsonrpc(modern_req(2, "tools/list"))
    .unwrap()
    .stringify()
  assert_true(mod_list.contains("\"$ref\":\"#/$defs/item\""))

  // Legacy tools/call wraps non-object structuredContent as `{ "result": [...] }` AND auto-appends TextContent
  let leg_call = server.handle_jsonrpc(
    rpc_req(
      3,
      "tools/call",
      params=Json::object(Map([("name", Json::string("list_tags"))])),
    ),
  )
  let leg_call_str = leg_call.unwrap().stringify()
  assert_true(
    leg_call_str.contains(
      "\"structuredContent\":{\"result\":[\"alpha\",\"beta\"]}",
    ),
  )
  assert_true(leg_call_str.contains("\"type\":\"text\""))

  // Modern tools/call preserves array structuredContent verbatim AND auto-appends TextContent
  let mod_call = server.handle_jsonrpc(
    modern_req(
      4,
      "tools/call",
      extra_params=Map([("name", Json::string("list_tags"))]),
    ),
  )
  let mod_call_str = mod_call.unwrap().stringify()
  assert_true(
    mod_call_str.contains("\"structuredContent\":[\"alpha\",\"beta\"]"),
  )
  assert_true(mod_call_str.contains("\"type\":\"text\""))

  // Output schema validation error becomes isError: true
  let bad_out = server.handle_jsonrpc(
    modern_req(
      5,
      "tools/call",
      extra_params=Map([("name", Json::string("bad_output"))]),
    ),
  )
  let bad_out_str = bad_out.unwrap().stringify()
  assert_true(bad_out_str.contains("\"isError\":true"))
  assert_true(bad_out_str.contains("Output validation error"))

  // -32042 UrlElicitationRequired propagates as protocol error (NOT wrapped in CallToolResult)
  let url_err = server.handle_jsonrpc(
    rpc_req(
      6,
      "tools/call",
      params=Json::object(Map([("name", Json::string("needs_oauth_url"))])),
    ),
  )
  let url_err_str = url_err.unwrap().stringify()
  assert_true(url_err_str.contains("-32042"))
  assert_true(url_err_str.contains("https://auth.example.com/start"))
  assert_false(url_err_str.contains("\"isError\""))
}

///|
async test "MCP 2026-07-28 SEP-1865 HTTP subscriptions/listen ack-first, filtered delivery, capacity guard, and graceful close" {
  let server = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="sub-srv",
        version="2.0.0",
      ),
    )
    .enable_resource_subscriptions()
    .set_max_subscriptions(1)
    .register_tool(name="t1", description="Tool 1", handler=(_a, _c) => {
      @ciallo_mcp.CallToolResult::text("ok")
    })

  let app = @mcp_http.mount_http(
    server,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(keep_alive_ms=0),
  )

  // Open subscription listening for toolsListChanged & resourceSubscriptions=["doc://a"]
  let sub_req = modern_req(
    101,
    "subscriptions/listen",
    extra_params=Map([
      (
        "notifications",
        Json::object(
          Map([
            ("toolsListChanged", Json::boolean(true)),
            ("promptsListChanged", Json::boolean(true)),
            ("resourceSubscriptions", Json::array([Json::string("doc://a")])),
          ]),
        ),
      ),
    ]),
  )
  let sse_resp = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=modern_http_headers("subscriptions/listen"),
      body=@whttp.Body::Text(sub_req.stringify()),
    ),
  )
  assert_eq(sse_resp.status, 200)
  assert_eq(server.open_subscription_count(), 1)

  // Second subscription hits capacity guard (HTTP 200, -32603)
  let over_cap = app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=modern_http_headers("subscriptions/listen"),
      body=@whttp.Body::Text(sub_req.stringify()),
    ),
  )
  assert_eq(over_cap.status, 200)
  assert_true(
    over_cap.body.read_all_text().contains("Subscription limit reached"),
  )

  // Publish opted-in events and one non-opted event (`doc://other`)
  server.notify_resource_updated("doc://other")
  server.notify_resource_updated("doc://a")
  ignore(server.set_tool_enabled("t1", false))
  server.close_subscriptions()
  assert_eq(server.open_subscription_count(), 0)

  let stream_txt = sse_resp.body.read_all_text()
  // Ack-first (promptsListChanged narrowed out since server has no prompts capability!)
  assert_true(stream_txt.contains("notifications/subscriptions/acknowledged"))
  assert_false(stream_txt.contains("promptsListChanged"))
  assert_true(stream_txt.contains("io.modelcontextprotocol/subscriptionId"))
  // Opted-in notifications delivered, non-opted filtered out
  assert_true(stream_txt.contains("doc://a"))
  assert_false(stream_txt.contains("doc://other"))
  assert_true(stream_txt.contains("notifications/tools/list_changed"))
  // Graceful close terminal frame
  assert_true(stream_txt.contains("\"resultType\":\"complete\""))
  assert_true(stream_txt.contains("sub-srv"))
}

///|
async test "MCP audit security & protocol regressions: cursor overflow, origin scheme/path, era isolation, -32042 guard, SEP-2106 union wrap, HTTP SSE gates" {
  // 1. `is_modern_protocol_version` rejects arbitrary non-date garbage strings
  assert_true(@ciallo_mcp.is_modern_protocol_version("2026-07-28"))
  assert_false(@ciallo_mcp.is_modern_protocol_version("2025-11-25"))
  assert_false(@ciallo_mcp.is_modern_protocol_version("foo"))
  assert_false(@ciallo_mcp.is_modern_protocol_version("invalid"))
  assert_false(@ciallo_mcp.is_modern_protocol_version("9"))
  assert_false(@ciallo_mcp.is_modern_protocol_version("2026-13-01"))

  // 2. `validate_origin_header` blocks non-HTTP(S) scheme fallthrough, RFC 6454 paths/queries/fragments, and whitespace-only Origin
  let localhost_origins = @ciallo_mcp.localhost_allowed_origins()
  assert_eq(
    @ciallo_mcp.validate_origin_header(
      Some("http://localhost:3000"),
      localhost_origins,
    ),
    None,
  )
  assert_true(
    @ciallo_mcp.validate_origin_header(
      Some("file://localhost"),
      localhost_origins,
    )
    is Some(_),
  )
  assert_true(
    @ciallo_mcp.validate_origin_header(
      Some("javascript://localhost"),
      localhost_origins,
    )
    is Some(_),
  )
  assert_true(
    @ciallo_mcp.validate_origin_header(
      Some("http://localhost/evil?x=1#y"),
      localhost_origins,
    )
    is Some(_),
  )
  assert_true(
    @ciallo_mcp.validate_origin_header(Some("   "), localhost_origins)
    is Some(_),
  )

  // 3. `parse_cursor` Int32 overflow returns -32602 instead of panicking
  let srv = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="audit-srv",
        version="1.0.0",
      ),
    )
    .register_tool(
      name="union_out",
      description="Tool with typeless/union output schema",
      output_schema=Json::object(
        Map([
          (
            "anyOf",
            Json::array([
              Json::object(Map([("type", Json::string("object"))])),
              Json::object(Map([("type", Json::string("string"))])),
            ]),
          ),
        ]),
      ),
      handler=(_a, ctx) => {
        // Verify legacy clients cannot spoof inputResponses/requestState
        let saw_spoof = ctx.input_responses is Some(_) ||
          ctx.request_state is Some(_)
        @ciallo_mcp.CallToolResult::CallToolResult(
          [@ciallo_mcp.ContentBlock::text("ok")],
          structured_content=Json::object(
            Map([("spoofed", Json::boolean(saw_spoof))]),
          ),
        )
      },
    )
    .register_tool(name="bad_32042", description="Raises legacy -32042", handler=(
      _a,
      _c,
    ) => {
      raise @ciallo_mcp.McpProtocolError::url_elicitation_required(
        "Need OAuth",
        [
          @ciallo_mcp.ElicitUrlParams::ElicitUrlParams(
            message="Authenticate",
            elicitation_id="el-1",
            url="https://auth.example.com/start",
          ),
        ],
      )
    })
    .register_tool(
      name="noisy_tool",
      description="Emits progress notification before returning",
      handler=(_a, ctx) => {
        ctx.send_progress(1.0, total=2.0, message="working")
        @ciallo_mcp.CallToolResult::text("done")
      },
    )

  // Base64("2147483648") = "MjE0NzQ4MzY0OA=="
  let overflow_res = srv.handle_jsonrpc(
    modern_req(
      1,
      "tools/list",
      extra_params=Map([("cursor", Json::string("MjE0NzQ4MzY0OA=="))]),
    ),
  )
  assert_true(overflow_res.unwrap().stringify().contains("-32602"))

  // 4. Legacy era rejects `server/discover` & `subscriptions/listen` and strips forged inputResponses/requestState
  let leg_disc = srv.handle_jsonrpc_detailed(
    rpc_req(2, "server/discover"),
    era_override=(@ciallo_mcp.McpEra::Legacy, "2025-11-25"),
  )
  assert_true(leg_disc.response.unwrap().stringify().contains("-32601"))
  let leg_sub = srv.handle_jsonrpc_detailed(
    rpc_req(3, "subscriptions/listen"),
    era_override=(@ciallo_mcp.McpEra::Legacy, "2025-11-25"),
  )
  assert_true(leg_sub.response.unwrap().stringify().contains("-32601"))

  // SEP-2106 union schema wraps JSON object structuredContent as `{ "result": ... }` on Legacy,
  // AND forged legacy `inputResponses`/`requestState` are ignored (`spoofed: false`)
  let leg_call = srv.handle_jsonrpc_detailed(
    rpc_req(
      4,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("union_out")),
          (
            "inputResponses",
            Json::object(
              Map([("k", Json::object(Map([("x", Json::number(1.0))])))]),
            ),
          ),
          ("requestState", Json::string("forged-state")),
        ]),
      ),
    ),
    era_override=(@ciallo_mcp.McpEra::Legacy, "2025-11-25"),
  )
  let leg_call_str = leg_call.response.unwrap().stringify()
  assert_true(leg_call_str.contains("\"result\":{\"spoofed\":false}"))

  // 5. Modern era rejects non-object `inputResponses`, non-string `requestState`, non-object `params`, and `-32042`
  let bad_ir = srv.handle_jsonrpc(
    modern_req(
      5,
      "tools/call",
      extra_params=Map([
        ("name", Json::string("union_out")),
        ("inputResponses", Json::number(123.0)),
      ]),
    ),
  )
  assert_true(bad_ir.unwrap().stringify().contains("-32602"))

  let bad_rs = srv.handle_jsonrpc(
    modern_req(
      6,
      "tools/call",
      extra_params=Map([
        ("name", Json::string("union_out")),
        ("requestState", Json::number(99.0)),
      ]),
    ),
  )
  assert_true(bad_rs.unwrap().stringify().contains("invalid_request_state"))

  let bad_params = srv.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(7.0)),
        ("method", Json::string("tools/list")),
        ("params", Json::array([Json::number(1.0)])),
      ]),
    ),
  )
  assert_true(bad_params.unwrap().stringify().contains("-32602"))

  let mod_32042 = srv.handle_jsonrpc_detailed(
    modern_req(
      8,
      "tools/call",
      extra_params=Map([("name", Json::string("bad_32042"))]),
    ),
  )
  assert_eq(mod_32042.http_status, 500)
  assert_true(
    mod_32042.response.unwrap().stringify().contains("\"code\":-32603"),
  )
  assert_false(
    mod_32042.response.unwrap().stringify().contains("\"code\":-32042"),
  )

  // 6. Real async scheduler: `HttpResponseMode::Sse` still returns HTTP 404 JSON on `ping` (not premature 200 SSE),
  //    and `HttpResponseMode::Auto` without `Accept: text/event-stream` upgrades on mid-call notification!
  let app_sse = @mcp_http.mount_http(
    srv,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(
      response_mode=@ciallo_mcp.HttpResponseMode::Sse,
    ),
  )
  let app_auto = @mcp_http.mount_http(
    srv,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(
      response_mode=@ciallo_mcp.HttpResponseMode::Auto,
    ),
  )
  @async.with_task_group(tg => {
    let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=task => {
      tg.spawn_bg(allow_failure=true, task)
    })
    let ping_sse = app_sse.fetch(
      @whttp.Request::Request(
        meth=@whttp.Method::Post,
        url="http://localhost/mcp",
        headers=modern_http_headers("ping"),
        body=@whttp.Body::Text(modern_req(9, "ping").stringify()),
      ),
      exec_ctx~,
    )
    assert_eq(ping_sse.status, 404)
    assert_true(
      ping_sse.headers
      .get("content-type")
      .unwrap_or("")
      .contains("application/json"),
    )

    // Auto mode with NO `Accept: text/event-stream` still upgrades when handler emits progress!
    let auto_headers = @whttp.Headers::Headers(entries=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "tools/call"),
      ("mcp-name", "noisy_tool"),
    ])
    let auto_resp = app_auto.fetch(
      @whttp.Request::Request(
        meth=@whttp.Method::Post,
        url="http://localhost/mcp",
        headers=auto_headers,
        body=@whttp.Body::Text(
          modern_req(
            10,
            "tools/call",
            extra_params=Map([("name", Json::string("noisy_tool"))]),
            progress_token=Json::string("pt-1"),
          ).stringify(),
        ),
      ),
      exec_ctx~,
    )
    assert_eq(auto_resp.status, 200)
    assert_true(
      auto_resp.headers
      .get("content-type")
      .unwrap_or("")
      .contains("text/event-stream"),
    )
    let auto_body = auto_resp.body.read_all_text()
    assert_true(auto_body.contains("notifications/progress"))
    assert_true(auto_body.contains("done"))

    // 7. PUT / PATCH / HEAD return 405 with Allow: POST; +json Content-Type rejected with 415
    let put_resp = app_auto.fetch(
      @whttp.Request::Request(
        meth=@whttp.Method::Put,
        url="http://localhost/mcp",
      ),
      exec_ctx~,
    )
    assert_eq(put_resp.status, 405)
    assert_eq(put_resp.headers.get("allow"), Some("POST"))

    let vnd_resp = app_auto.fetch(
      @whttp.Request::Request(
        meth=@whttp.Method::Post,
        url="http://localhost/mcp",
        headers=@whttp.Headers::Headers(entries=[
          ("content-type", "application/vnd.api+json"),
        ]),
        body=@whttp.Body::Text("{}"),
      ),
      exec_ctx~,
    )
    assert_eq(vnd_resp.status, 415)
  })

  // 8. `remove_tool` compacts registry and clears tools capability when empty
  assert_true(srv.remove_tool("union_out"))
  assert_true(srv.remove_tool("bad_32042"))
  assert_true(srv.remove_tool("noisy_tool"))
  let disc_after = srv.handle_jsonrpc(modern_req(11, "server/discover"))
  assert_false(disc_after.unwrap().stringify().contains("\"tools\""))
}

///|
async test "MCP auto-SSE handler cancels background tool when client aborts before first_signal" {
  let tool_started = Ref(false)
  let tool_started_cond = @async.Cond::Cond()
  let tool_cancelled = Ref(false)
  let tool_done_cond = @async.Cond::Cond()

  let srv = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="cancel-guard-srv",
      version="1.0.0",
    ),
  ).register_tool(name="slow_tool", description="Blocks until cancelled", handler=(
    _a,
    _c,
  ) => {
    tool_started.val = true
    tool_started_cond.broadcast()
    defer {
      tool_cancelled.val = true
      tool_done_cond.broadcast()
    }
    @async.sleep(30_000)
    @ciallo_mcp.CallToolResult::text("should-not-finish")
  })

  let app = @mcp_http.mount_http(
    srv,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(
      allow_any_origin=true,
      response_mode=@ciallo_mcp.HttpResponseMode::Auto,
    ),
  )

  @async.with_task_group(group => {
    let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=task => {
      group.spawn_bg(allow_failure=true, task)
    })
    let req = @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("content-type", "application/json"),
        ("accept", "application/json, text/event-stream"),
        ("mcp-protocol-version", "2026-07-28"),
        ("mcp-method", "tools/call"),
        ("mcp-name", "slow_tool"),
      ]),
      body=@whttp.Body::Text(
        modern_req(
          99,
          "tools/call",
          extra_params=Map([
            ("name", Json::string("slow_tool")),
            ("arguments", Json::object(Map([]))),
          ]),
        ).stringify(),
      ),
    )
    let fetch_task = group.spawn(allow_failure=true, () => {
      ignore(app.fetch(req, exec_ctx~))
    })
    while !tool_started.val {
      tool_started_cond.wait()
    }
    // Simulate client disconnect/timeout while waiting on first_signal.get()
    fetch_task.cancel()
    let exited_opt = @async.with_timeout_opt(2_000, () => {
      while !tool_cancelled.val {
        tool_done_cond.wait()
      }
    })
    assert_true(exited_opt is Some(_))
    assert_true(tool_cancelled.val)
  })
}
