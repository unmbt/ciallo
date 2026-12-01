///|
fn make_modern_meta(
  ver~ : String = "2026-07-28",
  caps~ : Json = Json::object(Map([])),
  log_level? : String,
) -> Json {
  let m : Map[String, Json] = Map([
    (@ciallo_mcp.meta_key_protocol_version, Json::string(ver)),
    (@ciallo_mcp.meta_key_client_capabilities, caps),
    (
      @ciallo_mcp.meta_key_client_info,
      Json::object(
        Map([
          ("name", Json::string("ts-sdk-client")),
          ("version", Json::string("2.0.0")),
        ]),
      ),
    ),
  ])
  match log_level {
    Some(lvl) => m[@ciallo_mcp.meta_key_log_level] = Json::string(lvl)
    None => ()
  }
  Json::object(m)
}

///|
fn post_mcp_http(
  app : @core.App,
  body : String,
  headers~ : Array[(String, String)] = [("content-type", "application/json")],
  exec_ctx~ : @runtime.ExecutionContext = @runtime.ExecutionContext::ExecutionContext(),
) -> async () -> @whttp.Response {
  async fn() {
    app.fetch(
      @whttp.Request::Request(
        meth=@whttp.Method::Post,
        url="http://localhost/mcp",
        headers=@whttp.Headers::Headers(entries=headers),
        body=@whttp.Body::Text(body),
      ),
      exec_ctx~,
    )
  }
}

///|
async test "Priority 1: initialize legacy-only, concurrent 2025/2026 isolation, SEP-2106 structuredContent & outputSchema, CacheHint, and schema validation" {
  let array_output_schema = Json::object(
    Map([
      ("type", Json::string("array")),
      ("items", Json::object(Map([("type", Json::string("integer"))]))),
    ]),
  )
  let app = @core.App::App().get(
    "/numbers",
    options=@core.RouteOptions::RouteOptions(
      operation_id="list_numbers",
      summary="Returns a JSON array",
    ),
    ctx => {
      ctx.json_response(Json::array([Json::number(10.0), Json::number(20.0)]))
    },
  )
  let server = @ciallo_mcp.McpServer::from_app(
      app,
      info=@openapi.OpenApiInfo::OpenApiInfo(title="DualEra", version="1.0.0"),
    )
    .set_cache_hint(
      "tools/list",
      @ciallo_mcp.CacheHint::CacheHint(
        ttl_ms=5000,
        cache_scope=@ciallo_mcp.CacheScope::Public,
      ),
    )
    .set_cache_hint(
      "resources/read",
      @ciallo_mcp.CacheHint::CacheHint(
        ttl_ms=1000,
        cache_scope=@ciallo_mcp.CacheScope::Private,
      ),
    )
    .set_resource_cache_hint(
      "mem://hot",
      @ciallo_mcp.CacheHint::CacheHint(
        ttl_ms=60000,
        cache_scope=@ciallo_mcp.CacheScope::Public,
      ),
    )
    .set_experimental_capability(
      "customFeature",
      Json::object(Map([("enabled", Json::boolean(true))])),
    )
    .set_extension_capability(
      "io.example/ext",
      Json::object(Map([("v", Json::number(1.0))])),
    )
    .register_resource(
      info=@ciallo_mcp.McpResourceInfo::McpResourceInfo(
        uri="mem://hot",
        name="hot",
      ),
      handler=(uri, _ctx) => {
        @ciallo_mcp.ReadResourceResult::ReadResourceResult([
          @ciallo_mcp.ResourceContents::text(uri~, text="cached-value"),
        ])
      },
    )
    .register_tool(
      name="typed_scores",
      description="Returns array structuredContent and validates inputSchema",
      input_schema=Json::object(
        Map([
          ("type", Json::string("object")),
          ("required", Json::array([Json::string("count")])),
          (
            "properties",
            Json::object(
              Map([
                (
                  "count",
                  Json::object(Map([("type", Json::string("integer"))])),
                ),
              ]),
            ),
          ),
          ("additionalProperties", Json::boolean(false)),
        ]),
      ),
      output_schema=array_output_schema,
      handler=(args, _ctx) => {
        let n = match args.get("count") {
          Some(Number(v, ..)) => v
          _ => 0.0
        }
        @ciallo_mcp.CallToolResult::json(
          Json::array([Json::number(1.0), Json::number(n)]),
        )
      },
    )

  // 1a. `initialize` accepts `2024-10-07` (legacy), and NEVER negotiates `2026-07-28`
  let init_2024 = server.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(1.0)),
        ("method", Json::string("initialize")),
        (
          "params",
          Json::object(Map([("protocolVersion", Json::string("2024-10-07"))])),
        ),
      ]),
    ),
  )
  assert_true(
    init_2024
    .unwrap()
    .stringify()
    .contains("\"protocolVersion\":\"2024-10-07\""),
  )

  let init_2026_attempt = server.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(2.0)),
        ("method", Json::string("initialize")),
        (
          "params",
          Json::object(Map([("protocolVersion", Json::string("2026-07-28"))])),
        ),
      ]),
    ),
  )
  let init_s = init_2026_attempt.unwrap().stringify()
  assert_true(init_s.contains("\"protocolVersion\":\"2025-11-25\""))
  assert_true(init_s.contains("\"customFeature\""))
  assert_true(init_s.contains("\"io.example/ext\""))

  // 1b. Custom tool runtime inputSchema validation -> -32602
  let bad_args = server.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(3.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("typed_scores")),
              (
                "arguments",
                Json::object(Map([("count", Json::string("not-an-int"))])),
              ),
            ]),
          ),
        ),
      ]),
    ),
  )
  assert_true(bad_args.unwrap().stringify().contains("-32602"))

  // 1c. Concurrent 2025 & 2026 requests on a single `mount_http` server + SEP-2106 projection + CacheHints
  let http_app = @mcp_http.mount_http(server, @core.App::App())

  // Modern 2026 tools/list -> public cache 5000ms + raw array outputSchema
  let mod_tlist = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(10.0)),
        ("method", Json::string("tools/list")),
        ("params", Json::object(Map([("_meta", make_modern_meta())]))),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "tools/list"),
    ],
  )()
  assert_eq(mod_tlist.status, 200)
  assert_eq(mod_tlist.headers.get("mcp-protocol-version"), Some("2026-07-28"))
  let mod_tlist_txt = mod_tlist.body.read_all_text()
  assert_true(mod_tlist_txt.contains("\"ttlMs\":5000"))
  assert_true(mod_tlist_txt.contains("\"cacheScope\":\"public\""))
  assert_true(mod_tlist_txt.contains("\"outputSchema\":{\"type\":\"array\""))

  // Immediately follow with Legacy 2025 tools/list -> NO resultType/ttlMs, and outputSchema wrapped in `{ type: "object", properties: { result: ... } }`!
  let leg_tlist = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(11.0)),
        ("method", Json::string("tools/list")),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2025-11-25"),
    ],
  )()
  assert_eq(leg_tlist.status, 200)
  assert_eq(leg_tlist.headers.get("mcp-protocol-version"), Some("2025-11-25"))
  let leg_tlist_txt = leg_tlist.body.read_all_text()
  assert_false(leg_tlist_txt.contains("resultType"))
  assert_true(
    leg_tlist_txt.contains(
      "\"properties\":{\"result\":{\"type\":\"array\",\"items\":{\"type\":\"integer\"}}}",
    ),
  )

  // Legacy 2025 tools/call on `typed_scores` -> wraps array `structuredContent` as `{"result":[1,7]}`
  let leg_call = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(12.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("typed_scores")),
              ("arguments", Json::object(Map([("count", Json::number(7.0))]))),
            ]),
          ),
        ),
      ]),
    ).stringify(),
  )()
  assert_true(
    leg_call.body
    .read_all_text()
    .contains("\"structuredContent\":{\"result\":[1,7]}"),
  )

  // Legacy 2025 tools/call on `from_app` array route `list_numbers` -> omits non-object structuredContent on 2025
  let leg_route = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(13.0)),
        ("method", Json::string("tools/call")),
        ("params", Json::object(Map([("name", Json::string("list_numbers"))]))),
      ]),
    ).stringify(),
  )()
  let leg_route_txt = leg_route.body.read_all_text()
  assert_false(leg_route_txt.contains("structuredContent"))
  assert_true(leg_route_txt.contains("[10,20]"))

  // Modern 2026 resources/read on `mem://hot` -> uses per-URI CacheHint (ttlMs=60000, public)
  let mod_rread = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(14.0)),
        ("method", Json::string("resources/read")),
        (
          "params",
          Json::object(
            Map([
              ("uri", Json::string("mem://hot")),
              ("_meta", make_modern_meta()),
            ]),
          ),
        ),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "resources/read"),
      ("mcp-name", "mem://hot"),
    ],
  )()
  let mod_rread_txt = mod_rread.body.read_all_text()
  assert_true(mod_rread_txt.contains("\"ttlMs\":60000"))
  assert_true(mod_rread_txt.contains("\"cacheScope\":\"public\""))
}

///|
async test "Priority 2 & 3: HTTP 405/415/413/403/400 envelopes, SEP-2243 validation ladder (-32020/-32022/404), and LegacyHttpMode::Reject" {
  let server = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="ladder-srv",
      version="1.0.0",
    ),
  ).register_tool(
    name="deploy_service",
    description="Tool with SEP-2243 x-mcp-header annotations",
    input_schema=Json::object(
      Map([
        ("type", Json::string("object")),
        (
          "properties",
          Json::object(
            Map([
              (
                "region",
                Json::object(
                  Map([
                    ("type", Json::string("string")),
                    ("x-mcp-header", Json::string("Region")),
                  ]),
                ),
              ),
              (
                "replicas",
                Json::object(
                  Map([
                    ("type", Json::string("integer")),
                    ("x-mcp-header", Json::string("Replicas")),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ]),
    ),
    handler=(args, _ctx) => {
      let reg = match args.get("region") {
        Some(String(s)) => s
        _ => ""
      }
      @ciallo_mcp.CallToolResult::text("deployed:\{reg}")
    },
  )

  let http_app = @mcp_http.mount_http(
    server,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(
      max_request_body_size=512L,
      allowed_hosts=@ciallo_mcp.localhost_allowed_hostnames(),
      allowed_origins=@ciallo_mcp.localhost_allowed_origins(),
    ),
  )

  // 1. GET & DELETE -> 405 with Allow: POST and JSON-RPC -32000
  let get_resp = http_app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Get,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[("host", "localhost:8080")]),
    ),
  )
  assert_eq(get_resp.status, 405)
  assert_eq(get_resp.headers.get("allow"), Some("POST"))
  assert_true(get_resp.body.read_all_text().contains("-32000"))

  // 2. Disallowed Host / Origin -> 403
  let bad_host = http_app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://evil.example/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "evil.example"),
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text("{}"),
    ),
  )
  assert_eq(bad_host.status, 403)

  let bad_origin = http_app.fetch(
    @whttp.Request::Request(
      meth=@whttp.Method::Post,
      url="http://localhost/mcp",
      headers=@whttp.Headers::Headers(entries=[
        ("host", "localhost"),
        ("origin", "https://attacker.example"),
        ("content-type", "application/json"),
      ]),
      body=@whttp.Body::Text("{}"),
    ),
  )
  assert_eq(bad_origin.status, 403)

  // 3. Wrong Content-Type -> 415
  let bad_ct = post_mcp_http(http_app, "{}", headers=[
    ("host", "localhost"),
    ("content-type", "text/plain"),
  ])()
  assert_eq(bad_ct.status, 415)

  // 4. Oversized body (> 512 bytes) -> 413
  let huge = String::make(600, 'x')
  let too_big = post_mcp_http(http_app, "{\"pad\":\"\{huge}\"}", headers=[
    ("host", "localhost"),
    ("content-type", "application/json"),
  ])()
  assert_eq(too_big.status, 413)

  // 5. Malformed JSON -> 400 -32700
  let bad_json = post_mcp_http(http_app, "{broken", headers=[
    ("host", "localhost"),
    ("content-type", "application/json"),
  ])()
  assert_eq(bad_json.status, 400)
  assert_true(bad_json.body.read_all_text().contains("-32700"))

  // 6. Legacy `initialize` with modern `MCP-Protocol-Version: 2026-07-28` header -> 400 -32020
  let init_mismatch = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(1.0)),
        ("method", Json::string("initialize")),
        (
          "params",
          Json::object(Map([("protocolVersion", Json::string("2025-11-25"))])),
        ),
      ]),
    ).stringify(),
    headers=[
      ("host", "localhost"),
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
    ],
  )()
  assert_eq(init_mismatch.status, 400)
  assert_true(init_mismatch.body.read_all_text().contains("-32020"))

  // 7. Unsupported modern revision `2099-01-01` -> 400 -32022 with `supported: ["2026-07-28"]`
  let future_probe = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::string("probe-1")),
        ("method", Json::string("server/discover")),
        (
          "params",
          Json::object(Map([("_meta", make_modern_meta(ver="2099-01-01"))])),
        ),
      ]),
    ).stringify(),
    headers=[
      ("host", "localhost"),
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2099-01-01"),
      ("mcp-method", "server/discover"),
    ],
  )()
  assert_eq(future_probe.status, 400)
  let fp_txt = future_probe.body.read_all_text()
  assert_true(fp_txt.contains("-32022"))
  assert_true(fp_txt.contains("\"supported\":[\"2026-07-28\"]"))

  // 8. Legacy-only method `ping` on 2026 -> 404 -32601
  let mod_ping = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(2.0)),
        ("method", Json::string("ping")),
        ("params", Json::object(Map([("_meta", make_modern_meta())]))),
      ]),
    ).stringify(),
    headers=[
      ("host", "localhost"),
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "ping"),
    ],
  )()
  assert_eq(mod_ping.status, 404)
  assert_true(mod_ping.body.read_all_text().contains("-32601"))

  // 9. SEP-2243 `Mcp-Param-*` with `=?base64?...?=` Unicode sentinel succeeds; mismatch -> 400 -32020
  let unicode_region = "东京-ap1"
  let b64_sentinel = "=?base64?\{@base64.encode(@utf8.encode(unicode_region))}?="
  let call_body = Json::object(
    Map([
      ("jsonrpc", Json::string("2.0")),
      ("id", Json::number(3.0)),
      ("method", Json::string("tools/call")),
      (
        "params",
        Json::object(
          Map([
            ("name", Json::string("deploy_service")),
            (
              "arguments",
              Json::object(
                Map([
                  ("region", Json::string(unicode_region)),
                  ("replicas", Json::number(3.0)),
                ]),
              ),
            ),
            ("_meta", make_modern_meta()),
          ]),
        ),
      ),
    ]),
  ).stringify()

  // Missing Mcp-Param-Replicas -> 400 -32020
  let missing_param_hdr = post_mcp_http(http_app, call_body, headers=[
    ("host", "localhost"),
    ("content-type", "application/json"),
    ("mcp-protocol-version", "2026-07-28"),
    ("mcp-method", "tools/call"),
    ("mcp-name", "deploy_service"),
    ("mcp-param-region", b64_sentinel),
  ])()
  assert_eq(missing_param_hdr.status, 400)
  assert_true(missing_param_hdr.body.read_all_text().contains("-32020"))

  // Matching Base64 + canonical integer headers -> 200 OK
  let valid_param_hdr = post_mcp_http(http_app, call_body, headers=[
    ("host", "localhost"),
    ("content-type", "application/json"),
    ("mcp-protocol-version", "2026-07-28"),
    ("mcp-method", "tools/call"),
    ("mcp-name", "deploy_service"),
    ("mcp-param-region", b64_sentinel),
    ("mcp-param-replicas", "3"),
  ])()
  assert_eq(valid_param_hdr.status, 200)
  assert_true(
    valid_param_hdr.body.read_all_text().contains("deployed:东京-ap1"),
  )

  // 10. `LegacyHttpMode::Reject` rejects legacy requests with 400 -32022, accepts legacy notifications with 202
  let reject_app = @mcp_http.mount_http(
    server,
    @core.App::App(),
    options=@ciallo_mcp.McpHttpOptions::McpHttpOptions(
      legacy_mode=@ciallo_mcp.LegacyHttpMode::Reject,
    ),
  )
  let rej_req = post_mcp_http(
    reject_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(1.0)),
        ("method", Json::string("tools/list")),
      ]),
    ).stringify(),
  )()
  assert_eq(rej_req.status, 400)
  assert_true(rej_req.body.read_all_text().contains("-32022"))

  let rej_notif = post_mcp_http(
    reject_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("method", Json::string("notifications/initialized")),
      ]),
    ).stringify(),
  )()
  assert_eq(rej_notif.status, 202)
}

///|
async test "Priority 2 & 3: Real-time concurrent SSE upgrade, HTTP subscriptions/listen, and input_required + RequestStateCodec" {
  let codec = @ciallo_mcp.RequestStateCodec::from_secret(
    secret="0123456789abcdef0123456789abcdef-hmac-key",
    ttl_seconds=300L,
  )
  let finish_gate : @aqueue.Queue[Unit] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  let server = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="stream-srv",
        version="1.0.0",
      ),
    )
    .enable_resource_subscriptions()
    .set_request_state_verifier((state, _ctx) => {
      let ok : Bool = try {
        ignore(codec.verify(state, now_seconds=100L))
        true
      } catch {
        _ => false
      }
      ok
    })
    .register_resource(
      info=@ciallo_mcp.McpResourceInfo::McpResourceInfo(
        uri="doc://live",
        name="doc",
      ),
      handler=(uri, _ctx) => {
        @ciallo_mcp.ReadResourceResult::ReadResourceResult([
          @ciallo_mcp.ResourceContents::text(uri~, text="v1"),
        ])
      },
    )
    .register_tool(
      name="live_job",
      description="Emits progress before waiting on gate",
      handler=(_args, ctx) => {
        ctx.send_progress(1.0, total=2.0, message="halfway")
        ignore(finish_gate.get())
        @ciallo_mcp.CallToolResult::text("job-complete")
      },
    )
    .register_tool(
      name="confirm_delete",
      description="Multi-round-trip input_required tool with signed requestState",
      handler=(args, ctx) => {
        match ctx.input_response_elicit("confirm") {
          None => {
            let signed = codec.mint(
              Json::object(
                Map([("target", args.get("target").unwrap_or(Json::null()))]),
              ),
              now_seconds=100L,
            )
            let reqs : Map[String, @ciallo_mcp.InputRequest] = Map([
              (
                "confirm",
                @ciallo_mcp.InputRequest::elicit_form(
                  @ciallo_mcp.ElicitFormParams::ElicitFormParams(
                    message="Confirm deletion?",
                    requested_schema=Json::object(
                      Map([
                        ("type", Json::string("object")),
                        (
                          "properties",
                          Json::object(
                            Map([
                              (
                                "ok",
                                Json::object(
                                  Map([("type", Json::string("boolean"))]),
                                ),
                              ),
                            ]),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ])
            ctx.require_input(input_requests=reqs, request_state=signed)
          }
          Some(elicit_res) => {
            let state_payload = codec.verify(
              ctx.request_state.unwrap_or(""),
              now_seconds=100L,
            )
            @ciallo_mcp.CallToolResult::text(
              "action=\{elicit_res.action.as_str()}|state=\{state_payload.stringify()}",
            )
          }
        }
      },
    )

  let http_app = @mcp_http.mount_http(server, @core.App::App())

  // 1. Real-time concurrent SSE upgrade: receive `notifications/progress` chunk BEFORE `finish_gate` releases!
  @async.with_task_group(g => {
    let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=bg => {
      g.spawn_bg(allow_failure=true, bg)
    })
    let sse_resp = post_mcp_http(
      http_app,
      Json::object(
        Map([
          ("jsonrpc", Json::string("2.0")),
          ("id", Json::number(1.0)),
          ("method", Json::string("tools/call")),
          (
            "params",
            Json::object(
              Map([
                ("name", Json::string("live_job")),
                (
                  "_meta",
                  Json::object(
                    Map([
                      (
                        @ciallo_mcp.meta_key_protocol_version,
                        Json::string("2026-07-28"),
                      ),
                      (
                        @ciallo_mcp.meta_key_client_capabilities,
                        Json::object(Map([])),
                      ),
                      ("progressToken", Json::string("live-p1")),
                    ]),
                  ),
                ),
              ]),
            ),
          ),
        ]),
      ).stringify(),
      headers=[
        ("content-type", "application/json"),
        ("accept", "application/json, text/event-stream"),
        ("mcp-protocol-version", "2026-07-28"),
        ("mcp-method", "tools/call"),
        ("mcp-name", "live_job"),
      ],
      exec_ctx~,
    )()
    assert_eq(sse_resp.status, 200)
    assert_true(
      sse_resp.headers
      .get("content-type")
      .unwrap_or("")
      .contains("text/event-stream"),
    )
    match sse_resp.body {
      @whttp.Body::Stream(stream) => {
        // First chunk arrives while `live_job` is STILL blocked on `finish_gate`!
        let chunk1 = (stream.next_chunk)().unwrap()
        let text1 = @utf8.decode(chunk1)
        assert_true(text1.contains("notifications/progress"))
        assert_true(text1.contains("halfway"))
        // Now unblock `live_job` and read terminal result chunk
        ignore(finish_gate.try_put(()))
        let chunk2 = (stream.next_chunk)().unwrap()
        let text2 = @utf8.decode(chunk2)
        assert_true(text2.contains("job-complete"))
        assert_eq((stream.next_chunk)(), None)
      }
      _ => fail("expected live Body::Stream")
    }
  })

  // 2. HTTP `subscriptions/listen` SSE: ack -> live `resources/updated` -> graceful `close_subscriptions()`
  let sub_resp = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::string("sub-42")),
        ("method", Json::string("subscriptions/listen")),
        (
          "params",
          Json::object(
            Map([
              (
                "notifications",
                Json::object(
                  Map([
                    ("toolsListChanged", Json::boolean(true)),
                    (
                      "resourceSubscriptions",
                      Json::array([Json::string("doc://live")]),
                    ),
                  ]),
                ),
              ),
              ("_meta", make_modern_meta()),
            ]),
          ),
        ),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("accept", "text/event-stream"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "subscriptions/listen"),
    ],
  )()
  assert_eq(sub_resp.status, 200)
  assert_eq(server.open_subscription_count(), 1)
  match sub_resp.body {
    @whttp.Body::Stream(stream) => {
      // Frame 1: notifications/subscriptions/acknowledged
      let c1 = @utf8.decode((stream.next_chunk)().unwrap())
      assert_true(c1.contains("notifications/subscriptions/acknowledged"))
      assert_true(
        c1.contains("\"io.modelcontextprotocol/subscriptionId\":\"sub-42\""),
      )

      // Trigger resource update -> Frame 2 stamped with subscriptionId
      server.notify_resource_updated("doc://live")
      let c2 = @utf8.decode((stream.next_chunk)().unwrap())
      assert_true(c2.contains("notifications/resources/updated"))
      assert_true(c2.contains("doc://live"))
      assert_true(
        c2.contains("\"io.modelcontextprotocol/subscriptionId\":\"sub-42\""),
      )

      // Graceful shutdown -> Frame 3 terminal `SubscriptionsListenResult`
      server.close_subscriptions()
      let c3 = @utf8.decode((stream.next_chunk)().unwrap())
      assert_true(c3.contains("\"id\":\"sub-42\""))
      assert_true(c3.contains("\"resultType\":\"complete\""))
      assert_eq((stream.next_chunk)(), None)
      assert_eq(server.open_subscription_count(), 0)
    }
    _ => fail("expected SSE subscription stream")
  }

  // 3. `input_required` capability gate (-32021 HTTP 400) + Round 1 pause + Round 2 completion + tamper rejection
  let no_caps_resp = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(20.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("confirm_delete")),
              (
                "arguments",
                Json::object(Map([("target", Json::string("db1"))])),
              ),
              ("_meta", make_modern_meta(caps=Json::object(Map([])))),
            ]),
          ),
        ),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "tools/call"),
      ("mcp-name", "confirm_delete"),
    ],
  )()
  assert_eq(no_caps_resp.status, 400)
  assert_true(no_caps_resp.body.read_all_text().contains("-32021"))

  // Round 1 with bare `elicitation: {}` (satisfies form capability per spec)
  let elicit_caps = Json::object(Map([("elicitation", Json::object(Map([])))]))
  let r1_resp = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(21.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("confirm_delete")),
              (
                "arguments",
                Json::object(Map([("target", Json::string("db1"))])),
              ),
              ("_meta", make_modern_meta(caps=elicit_caps)),
            ]),
          ),
        ),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "tools/call"),
      ("mcp-name", "confirm_delete"),
    ],
  )()
  assert_eq(r1_resp.status, 200)
  let r1_json = @json.parse(r1_resp.body.read_all_text())
  let echoed_state = match r1_json {
    Object(root) =>
      match root.get("result") {
        Some(Object(res)) => {
          assert_eq(res.get("resultType"), Some(Json::string("input_required")))
          assert_false(res.contains("ttlMs"))
          assert_false(res.contains("cacheScope"))
          assert_true(res.contains("inputRequests"))
          match res.get("requestState") {
            Some(String(st)) => st
            _ => fail("expected requestState")
          }
        }
        _ => fail("expected result")
      }
    _ => fail("expected object")
  }

  // Tampered requestState -> -32602
  let tampered_resp = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(22.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("confirm_delete")),
              ("requestState", Json::string("\{echoed_state}tamper")),
              ("_meta", make_modern_meta(caps=elicit_caps)),
            ]),
          ),
        ),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "tools/call"),
      ("mcp-name", "confirm_delete"),
    ],
  )()
  assert_true(tampered_resp.body.read_all_text().contains("-32602"))

  // Round 2 with authentic requestState + inputResponses -> resultType: "complete"
  let r2_resp = post_mcp_http(
    http_app,
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(23.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("confirm_delete")),
              ("requestState", Json::string(echoed_state)),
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
              ("_meta", make_modern_meta(caps=elicit_caps)),
            ]),
          ),
        ),
      ]),
    ).stringify(),
    headers=[
      ("content-type", "application/json"),
      ("mcp-protocol-version", "2026-07-28"),
      ("mcp-method", "tools/call"),
      ("mcp-name", "confirm_delete"),
    ],
  )()
  let r2_txt = r2_resp.body.read_all_text()
  assert_true(r2_txt.contains("\"resultType\":\"complete\""))
  assert_true(r2_txt.contains("db1"))
}
