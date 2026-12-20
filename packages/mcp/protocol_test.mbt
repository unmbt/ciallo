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
test "UriTemplate RFC 6570 parse, expand, and match_uri" {
  assert_true(@ciallo_mcp.UriTemplate::is_template("file:///{+path}"))
  assert_false(@ciallo_mcp.UriTemplate::is_template("file:///static/readme.md"))

  // Simple variable
  let t1 = @ciallo_mcp.UriTemplate::parse("users://{org}/{id}")
  assert_eq(t1.variable_names(), ["org", "id"])
  assert_eq(
    t1.expand(Map([("org", "unmbt"), ("id", "42")])),
    "users://unmbt/42",
  )
  assert_eq(
    t1.match_uri("users://unmbt/42"),
    Some(Map([("org", "unmbt"), ("id", "42")])),
  )
  // Simple var must not swallow '/'
  assert_eq(t1.match_uri("users://unmbt/a/b"), None)

  // Reserved '+' operator crosses '/'
  let t2 = @ciallo_mcp.UriTemplate::parse("repo://docs/{+path}")
  assert_eq(
    t2.expand(Map([("path", "guides/mcp/stdio.md")])),
    "repo://docs/guides/mcp/stdio.md",
  )
  assert_eq(
    t2.match_uri("repo://docs/guides/mcp/stdio.md"),
    Some(Map([("path", "guides/mcp/stdio.md")])),
  )

  // Query operator '?'
  let t3 = @ciallo_mcp.UriTemplate::parse("search://items{?q,page}")
  assert_eq(
    t3.expand(Map([("q", "hello world"), ("page", "2")])),
    "search://items?q=hello%20world&page=2",
  )
  assert_eq(
    t3.match_uri("search://items?q=hello%20world&page=2"),
    Some(Map([("q", "hello world"), ("page", "2")])),
  )
  // Optional query omitted
  assert_eq(t3.match_uri("search://items"), Some(Map([])))

  // Path segment operator '/'
  let t4 = @ciallo_mcp.UriTemplate::parse("api://v1{/region,item}")
  assert_eq(
    t4.expand(Map([("region", "us"), ("item", "99")])),
    "api://v1/us/99",
  )
  assert_eq(
    t4.match_uri("api://v1/us/99"),
    Some(Map([("region", "us"), ("item", "99")])),
  )

  // SEP-986 tool name validation
  assert_eq(@ciallo_mcp.validate_tool_name("orders.create_v1-beta"), [])
  assert_false(@ciallo_mcp.validate_tool_name("bad tool name!").is_empty())
  assert_false(@ciallo_mcp.validate_tool_name(".leading_dot").is_empty())
}

///|
async test "Standalone McpServer supports full MCP 2025-11-25 primitives and server/discover" {
  let initialized_flag = Ref(false)
  let emitted : Array[Json] = []
  let info = @ciallo_mcp.McpImplementation::McpImplementation(
    name="ciallo-standalone",
    version="2.0.0",
    title="Ciallo Full MCP",
    description="Full 2025-11-25 MCP Server",
    website_url="https://github.com/unmbt/ciallo",
    icons=[
      @ciallo_mcp.McpIcon::McpIcon(
        src="https://example.com/icon.png",
        mime_type="image/png",
        sizes=["64x64"],
        theme=@ciallo_mcp.IconTheme::Dark,
      ),
    ],
  )
  let server = @ciallo_mcp.McpServer::McpServer(
      info~,
      instructions="Use tools and resources carefully.",
      page_size=2,
    )
    .enable_logging(min_level=@ciallo_mcp.McpLogLevel::Warning)
    .enable_resource_subscriptions()
    .on_initialized(() => initialized_flag.val = true)
    .register_tool(
      name="echo_multimodal",
      title="Echo Multimodal",
      description="Returns text, binary image, and progress updates",
      annotations=@ciallo_mcp.ToolAnnotations::ToolAnnotations(
        read_only_hint=true,
        idempotent_hint=true,
      ),
      handler=(args, ctx) => {
        ctx.send_progress(1.0, total=2.0, message="halfway")
        ctx.send_log(
          @ciallo_mcp.McpLogLevel::Info,
          Json::string("filtered-below-warning"),
        )
        ctx.send_log(
          @ciallo_mcp.McpLogLevel::Error,
          Json::string("emitted-at-error"),
          logger="echo",
        )
        let msg = match args.get("msg") {
          Some(String(s)) => s
          _ => "empty"
        }
        @ciallo_mcp.CallToolResult::CallToolResult(
          [
            @ciallo_mcp.ContentBlock::text(msg),
            @ciallo_mcp.ContentBlock::image_bytes(
              b"\x89PNG",
              mime_type="image/png",
            ),
          ],
          structured_content=Json::object(Map([("echo", Json::string(msg))])),
        )
      },
    )
    .register_tool(name="tool_two", description="Second tool for pagination", handler=(
      _args,
      _ctx,
    ) => @ciallo_mcp.CallToolResult::text("two"))
    .register_tool(name="tool_three", description="Third tool for pagination", handler=(
      _args,
      _ctx,
    ) => @ciallo_mcp.CallToolResult::text("three"))
    .register_resource(
      info=@ciallo_mcp.McpResourceInfo::McpResourceInfo(
        uri="config://app.json",
        name="app-config",
        mime_type="application/json",
      ),
      handler=(uri, _ctx) => {
        @ciallo_mcp.ReadResourceResult::ReadResourceResult([
          @ciallo_mcp.ResourceContents::text(
            uri~,
            text="{\"env\":\"prod\"}",
            mime_type="application/json",
          ),
        ])
      },
    )
    .register_resource_template(
      info=@ciallo_mcp.McpResourceTemplateInfo::McpResourceTemplateInfo(
        uri_template="file:///docs/{+path}",
        name="docs",
        mime_type="text/markdown",
      ),
      list_callback=_ctx => {
        [
          @ciallo_mcp.McpResourceInfo::McpResourceInfo(
            uri="file:///docs/readme.md",
            name="readme",
            mime_type="text/markdown",
          ),
        ]
      },
      completers=Map([
        (
          "path",
          (val, _cctx) => {
            let candidates : Array[String] = []
            for i = 0; i < 120; i = i + 1 {
              candidates.push("\{val}_item_\{i}.md")
            }
            @ciallo_mcp.CompleteResult::CompleteResult(candidates)
          },
        ),
      ]),
      handler=(uri, vars, _ctx) => {
        let p = vars.get("path").unwrap_or("")
        @ciallo_mcp.ReadResourceResult::ReadResourceResult([
          @ciallo_mcp.ResourceContents::text(
            uri~,
            text="# Doc \{p}",
            mime_type="text/markdown",
          ),
        ])
      },
    )
    .register_prompt(
      name="review_code",
      title="Code Review",
      description="Review source code in a given language",
      arguments=[
        @ciallo_mcp.PromptArgument::PromptArgument(
          name="lang",
          description="Programming language",
          required=true,
        ),
      ],
      completers=Map([
        (
          "lang",
          (val, cctx) => {
            let suffix = cctx.arguments.get("style").unwrap_or("")
            let vals = ["moonbit", "rust", "typescript"].filter(item => {
              item.has_prefix(val)
            })
            let out = if suffix.is_empty() {
              vals
            } else {
              vals.map(v => "\{v}-\{suffix}")
            }
            @ciallo_mcp.CompleteResult::CompleteResult(out)
          },
        ),
      ]),
      handler=(args, _ctx) => {
        let lang = args.get("lang").unwrap_or("unknown")
        @ciallo_mcp.GetPromptResult::GetPromptResult(
          [
            @ciallo_mcp.PromptMessage::user_text(
              "Please review this \{lang} code.",
            ),
          ],
          description="Review prompt",
        )
      },
    )

  server.set_notification_sink(n => emitted.push(n))
  assert_true(server.app() is None)

  // 1. initialize version negotiation + dynamic capabilities + instructions
  let init_resp = server.handle_jsonrpc(
    rpc_req(
      1,
      "initialize",
      params=Json::object(
        Map([("protocolVersion", Json::string("2025-11-25"))]),
      ),
    ),
  )
  match init_resp {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("\"protocolVersion\":\"2025-11-25\""))
      assert_true(s.contains("\"tools\":{\"listChanged\":true}"))
      assert_true(s.contains("\"subscribe\":true"))
      assert_true(s.contains("\"prompts\":{\"listChanged\":true}"))
      assert_true(s.contains("\"completions\":{}"))
      assert_true(s.contains("\"logging\":{}"))
      assert_true(s.contains("Use tools and resources carefully."))
    }
    None => fail("expected initialize response")
  }

  // notifications/initialized invokes hook and returns None
  let notif_resp = server.handle_jsonrpc(rpc_notif("notifications/initialized"))
  assert_eq(notif_resp, None)
  assert_true(initialized_flag.val)

  // 2. server/discover (2026-07-28 stateless discovery per spec PR #3002 — does NOT mutate session era)
  let modern_meta = Json::object(
    Map([
      (@ciallo_mcp.meta_key_protocol_version, Json::string("2026-07-28")),
      (@ciallo_mcp.meta_key_client_capabilities, Json::object(Map([]))),
    ]),
  )
  let disc_resp = server.handle_jsonrpc(
    rpc_req(
      2,
      "server/discover",
      params=Json::object(Map([("_meta", modern_meta)])),
    ),
  )
  match disc_resp {
    Some(Object(m)) =>
      match m.get("result") {
        Some(Object(r)) => {
          assert_eq(r.get("resultType"), Some(Json::string("complete")))
          assert_eq(r.get("ttlMs"), Some(Json::number(0.0)))
          assert_eq(r.get("cacheScope"), Some(Json::string("private")))
          assert_eq(
            r.get("supportedVersions"),
            Some(Json::array([Json::string("2026-07-28")])),
          )
          assert_true(r.contains("capabilities"))
          assert_eq(
            r.get("instructions"),
            Some(Json::string("Use tools and resources carefully.")),
          )
          // Spec PR #3002: serverInfo lives ONLY in `_meta`, and tools/resources are NOT inlined
          assert_false(r.contains("serverInfo"))
          assert_false(r.contains("protocolVersion"))
          assert_false(r.contains("tools"))
          assert_false(r.contains("resources"))
          assert_true(
            Json::object(r)
            .stringify()
            .contains("io.modelcontextprotocol/serverInfo"),
          )
        }
        _ => fail("expected discover result object")
      }
    _ => fail("expected discover response")
  }

  // 3. Pagination on tools/list (page_size=2, 3 tools; modern 2026-07-28 cache fields stamped when modern _meta sent)
  let p1 = server.handle_jsonrpc(
    rpc_req(3, "tools/list", params=Json::object(Map([("_meta", modern_meta)]))),
  )
  let next_cursor = match p1 {
    Some(Object(m)) =>
      match m.get("result") {
        Some(Object(r)) => {
          assert_eq(r.get("resultType"), Some(Json::string("complete")))
          assert_eq(r.get("ttlMs"), Some(Json::number(0.0)))
          assert_eq(r.get("cacheScope"), Some(Json::string("private")))
          assert_true(r.contains("_meta"))
          match r.get("nextCursor") {
            Some(String(c)) => c
            _ => fail("expected nextCursor")
          }
        }
        _ => fail("expected result")
      }
    _ => fail("expected page 1")
  }
  let p2 = server.handle_jsonrpc(
    rpc_req(
      4,
      "tools/list",
      params=Json::object(Map([("cursor", Json::string(next_cursor))])),
    ),
  )
  match p2 {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("tool_three"))
      assert_false(s.contains("nextCursor"))
    }
    None => fail("expected page 2")
  }
  // Invalid cursor -> -32602
  let bad_cur = server.handle_jsonrpc(
    rpc_req(
      5,
      "tools/list",
      params=Json::object(Map([("cursor", Json::string("%%%invalid"))])),
    ),
  )
  match bad_cur {
    Some(j) => assert_true(j.stringify().contains("-32602"))
    None => fail("expected invalid cursor error")
  }

  // 4. tools/call with progressToken + log level filtering
  let call_notifs : Array[Json] = []
  let call_resp = server.handle_jsonrpc(
    rpc_req(
      6,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("echo_multimodal")),
          ("arguments", Json::object(Map([("msg", Json::string("hi"))]))),
          (
            "_meta",
            Json::object(Map([("progressToken", Json::string("tok-1"))])),
          ),
        ]),
      ),
    ),
    on_notification=n => call_notifs.push(n),
  )
  match call_resp {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("\"type\":\"image\""))
      assert_true(s.contains("\"mimeType\":\"image/png\""))
      assert_true(s.contains("\"echo\":\"hi\""))
    }
    None => fail("expected tools/call response")
  }
  // Should receive progress + Error log (Info log filtered below Warning)
  assert_eq(call_notifs.length(), 2)
  assert_true(call_notifs[0].stringify().contains("notifications/progress"))
  assert_true(call_notifs[1].stringify().contains("emitted-at-error"))

  // 5. resources/list (static + template list_callback), templates/list, resources/read
  let rlist = server.handle_jsonrpc(rpc_req(7, "resources/list"))
  match rlist {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("config://app.json"))
      assert_true(s.contains("file:///docs/readme.md"))
    }
    None => fail("expected resources/list")
  }
  let rread_static = server.handle_jsonrpc(
    rpc_req(
      8,
      "resources/read",
      params=Json::object(Map([("uri", Json::string("config://app.json"))])),
    ),
  )
  match rread_static {
    Some(j) => assert_true(j.stringify().contains("prod"))
    None => fail("expected static resource")
  }
  let rread_tmpl = server.handle_jsonrpc(
    rpc_req(
      9,
      "resources/read",
      params=Json::object(
        Map([("uri", Json::string("file:///docs/guides/intro.md"))]),
      ),
    ),
  )
  match rread_tmpl {
    Some(j) => assert_true(j.stringify().contains("# Doc guides/intro.md"))
    None => fail("expected template resource")
  }
  // Missing resource -> MCP 2025-11-25 -32602 with data.uri
  let rread_miss = server.handle_jsonrpc(
    rpc_req(
      10,
      "resources/read",
      params=Json::object(Map([("uri", Json::string("file:///missing"))])),
    ),
  )
  match rread_miss {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("-32602"))
      assert_true(s.contains("\"uri\":\"file:///missing\""))
    }
    None => fail("expected resource miss error")
  }

  // 6. resources/subscribe + notify_resource_updated + unsubscribe
  ignore(
    server.handle_jsonrpc(
      rpc_req(
        11,
        "resources/subscribe",
        params=Json::object(Map([("uri", Json::string("config://app.json"))])),
      ),
    ),
  )
  assert_true(server.is_subscribed("config://app.json"))
  server.notify_resource_updated("config://app.json")
  assert_true(
    emitted
    .iter()
    .any(n => n.stringify().contains("notifications/resources/updated")),
  )
  ignore(
    server.handle_jsonrpc(
      rpc_req(
        12,
        "resources/unsubscribe",
        params=Json::object(Map([("uri", Json::string("config://app.json"))])),
      ),
    ),
  )
  assert_false(server.is_subscribed("config://app.json"))

  // 7. prompts/get validation + rendering
  let p_miss = server.handle_jsonrpc(
    rpc_req(
      13,
      "prompts/get",
      params=Json::object(Map([("name", Json::string("review_code"))])),
    ),
  )
  match p_miss {
    Some(j) => assert_true(j.stringify().contains("-32602"))
    None => fail("expected missing arg error")
  }
  let p_ok = server.handle_jsonrpc(
    rpc_req(
      14,
      "prompts/get",
      params=Json::object(
        Map([
          ("name", Json::string("review_code")),
          ("arguments", Json::object(Map([("lang", Json::string("MoonBit"))]))),
        ]),
      ),
    ),
  )
  match p_ok {
    Some(j) => assert_true(j.stringify().contains("review this MoonBit code"))
    None => fail("expected prompt result")
  }

  // 8. completion/complete for ref/prompt (with context) & ref/resource (100-item cap)
  let c_prompt = server.handle_jsonrpc(
    rpc_req(
      15,
      "completion/complete",
      params=Json::object(
        Map([
          (
            "ref",
            Json::object(
              Map([
                ("type", Json::string("ref/prompt")),
                ("name", Json::string("review_code")),
              ]),
            ),
          ),
          (
            "argument",
            Json::object(
              Map([("name", Json::string("lang")), ("value", Json::string("m"))]),
            ),
          ),
          (
            "context",
            Json::object(
              Map([
                (
                  "arguments",
                  Json::object(Map([("style", Json::string("strict"))])),
                ),
              ]),
            ),
          ),
        ]),
      ),
    ),
  )
  match c_prompt {
    Some(j) => assert_true(j.stringify().contains("moonbit-strict"))
    None => fail("expected prompt completion")
  }
  let c_res = server.handle_jsonrpc(
    rpc_req(
      16,
      "completion/complete",
      params=Json::object(
        Map([
          (
            "ref",
            Json::object(
              Map([
                ("type", Json::string("ref/resource")),
                ("uri", Json::string("file:///docs/{+path}")),
              ]),
            ),
          ),
          (
            "argument",
            Json::object(
              Map([
                ("name", Json::string("path")),
                ("value", Json::string("doc")),
              ]),
            ),
          ),
        ]),
      ),
    ),
  )
  match c_res {
    Some(Object(m)) =>
      match m.get("result") {
        Some(Object(r)) =>
          match r.get("completion") {
            Some(Object(c)) => {
              match c.get("values") {
                Some(Array(arr)) => assert_eq(arr.length(), 100)
                _ => fail("expected values array")
              }
              assert_eq(c.get("total"), Some(Json::number(120.0)))
              assert_eq(c.get("hasMore"), Some(Json::boolean(true)))
            }
            _ => fail("expected completion object")
          }
        _ => fail("expected result")
      }
    _ => fail("expected resource completion")
  }

  // 9. logging/setLevel RFC-5424 validation
  let log_ok = server.handle_jsonrpc(
    rpc_req(
      17,
      "logging/setLevel",
      params=Json::object(Map([("level", Json::string("debug"))])),
    ),
  )
  assert_true(log_ok is Some(_))
  assert_eq(server.min_log_level(), @ciallo_mcp.McpLogLevel::Debug)
  let log_bad = server.handle_jsonrpc(
    rpc_req(
      18,
      "logging/setLevel",
      params=Json::object(Map([("level", Json::string("bogus"))])),
    ),
  )
  match log_bad {
    Some(j) => assert_true(j.stringify().contains("-32602"))
    None => fail("expected invalid log level error")
  }

  // 10. Dynamic mutation emits list_changed
  assert_true(server.set_tool_enabled("tool_three", false))
  assert_true(
    emitted
    .iter()
    .any(n => n.stringify().contains("notifications/tools/list_changed")),
  )
}

///|
async test "McpServer bidirectional client RPC (roots, sampling, elicitation)" {
  let server = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="bidi-test",
      version="1.0.0",
    ),
  ).register_tool(
    name="ask_client",
    description="Exercises roots, sampling, and elicitation",
    handler=(_args, ctx) => {
      let roots = ctx.list_roots()
      let sample = ctx.create_message(
        @ciallo_mcp.CreateMessageParams::CreateMessageParams(
          messages=[
            @ciallo_mcp.SamplingMessage::SamplingMessage(
              role=@ciallo_mcp.PromptRole::User,
              content=@ciallo_mcp.ContentBlock::text("Hello model"),
            ),
          ],
          max_tokens=64,
        ),
      )
      let form = ctx.elicit_form(
        @ciallo_mcp.ElicitFormParams::ElicitFormParams(
          message="Enter confirm",
          requested_schema=Json::object(Map([("type", Json::string("object"))])),
        ),
      )
      let summary = "\{roots[0].uri}|\{sample.model}|\{form.action.as_str()}"
      @ciallo_mcp.CallToolResult::text(summary)
    },
  )

  let resp = server.handle_jsonrpc(
    rpc_req(
      1,
      "tools/call",
      params=Json::object(Map([("name", Json::string("ask_client"))])),
    ),
    request_client=(meth, _params) => {
      match meth {
        "roots/list" =>
          Json::object(
            Map([
              (
                "roots",
                Json::array([
                  Json::object(
                    Map([
                      ("uri", Json::string("file:///workspace")),
                      ("name", Json::string("ws")),
                    ]),
                  ),
                ]),
              ),
            ]),
          )
        "sampling/createMessage" =>
          Json::object(
            Map([
              ("role", Json::string("assistant")),
              (
                "content",
                Json::object(
                  Map([
                    ("type", Json::string("text")),
                    ("text", Json::string("sampled")),
                  ]),
                ),
              ),
              ("model", Json::string("claude-4")),
              ("stopReason", Json::string("endTurn")),
            ]),
          )
        "elicitation/create" =>
          Json::object(
            Map([
              ("action", Json::string("accept")),
              ("content", Json::object(Map([("ok", Json::boolean(true))]))),
            ]),
          )
        other => raise @ciallo_mcp.McpProtocolError::method_not_found(other)
      }
    },
  )
  match resp {
    Some(j) =>
      assert_true(j.stringify().contains("file:///workspace|claude-4|accept"))
    None => fail("expected bidi response")
  }
}

///|
async test "McpServer from_app bridges SSE progress, binary image, traceparent, drain_background, and Streamable HTTP" {
  let bg_done = Ref(false)
  let app = @core.App::App()
    .get(
      "/avatar",
      options=@core.RouteOptions::RouteOptions(
        operation_id="get_avatar",
        summary="Return PNG avatar",
      ),
      ctx => {
        ctx.exec_ctx().wait_until(() => bg_done.val = true)
        @http.Response::bytes(b"\x89PNG\r\n", content_type="image/png")
      },
    )
    .get_sse_typed(
      "/events",
      options=@core.RouteOptions::RouteOptions(operation_id="live_events"),
      _ctx => () => (None : @http.TypedSseEvent[String]?),
    )
    .post(
      "/stream-job",
      options=@core.RouteOptions::RouteOptions(
        operation_id="run_stream_job",
        summary="Streaming job",
      ),
      ctx => {
        let trace_hdr = ctx.header("traceparent").unwrap_or("none")
        let idx = Ref(0)
        @http.Response::sse_events(() => {
          let step = idx.val
          idx.val = step + 1
          if step == 0 {
            Some(
              @http.SseEvent::SseEvent(
                data="{\"step\":1,\"tp\":\"\{trace_hdr}\"}",
              ),
            )
          } else if step == 1 {
            Some(@http.SseEvent::SseEvent(data="{\"step\":2}"))
          } else {
            None
          }
        })
      },
    )

  let info = @openapi.OpenApiInfo::OpenApiInfo(
    title="Media API",
    version="1.0.0",
  )
  let mcp = @ciallo_mcp.McpServer::from_app(app, info~)

  // Default filter skips unbounded GET SSE `/events`
  let exported_names = mcp.tools().map(t => t.name)
  assert_true(exported_names.contains("get_avatar"))
  assert_true(exported_names.contains("run_stream_job"))
  assert_false(exported_names.contains("live_events"))

  // Auto-inferred ToolAnnotations on GET route
  let avatar_tool = mcp.tools().filter(t => t.name == "get_avatar")[0]
  match avatar_tool.annotations {
    Some(a) => {
      assert_eq(a.read_only_hint, Some(true))
      assert_eq(a.destructive_hint, Some(false))
      assert_eq(a.idempotent_hint, Some(true))
    }
    None => fail("expected inferred annotations")
  }

  // Calling binary image route converts to ContentBlock::Image & drains wait_until
  let img_resp = mcp.handle_jsonrpc(
    rpc_req(
      1,
      "tools/call",
      params=Json::object(Map([("name", Json::string("get_avatar"))])),
    ),
  )
  match img_resp {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("\"type\":\"image\""))
      assert_true(s.contains("\"mimeType\":\"image/png\""))
    }
    None => fail("expected image tool response")
  }
  assert_true(bg_done.val)
}

///|
#derive(Debug, Eq, FromJson)
struct McpOptBodyReq {
  note : String
}

///|
impl @schema.Schema for McpOptBodyReq with fn schema_node(_ : McpOptBodyReq?) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "note",
        @schema.SchemaNode::string(min_len=1),
      ),
    ],
    schema_id="McpOptBodyReq",
  )
}

///|
async test "McpServer exports opt-body DELETE as optional wrapped body and accepts empty-body tools/call" {
  let seen : Array[String] = []
  let app = @core.App::App().delete_no_content_opt_body(
    "/notes/:id",
    options=@core.RouteOptions::RouteOptions(operation_id="delete_note_opt"),
    (_ctx, body : McpOptBodyReq?) => {
      match body {
        Some(b) => seen.push(b.note)
        None => seen.push("<empty>")
      }
    },
  )
  let info = @openapi.OpenApiInfo::OpenApiInfo(
    title="OptBody API",
    version="1.0.0",
  )
  let mcp = @ciallo_mcp.McpServer::from_app(app, info~)
  let tool = mcp.tools().filter(t => t.name == "delete_note_opt")[0]
  assert_true(tool.body_is_wrapped)
  let schema_str = tool.input_schema.stringify()
  assert_true(schema_str.contains("\"body\""))
  assert_true(schema_str.contains("\"required\":[\"id\"]"))
  assert_false(schema_str.contains("\"required\":[\"id\",\"body\"]"))

  let call_no_body = mcp.handle_jsonrpc(
    rpc_req(
      1,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delete_note_opt")),
          ("arguments", Json::object(Map([("id", Json::string("n1"))]))),
        ]),
      ),
    ),
  )
  match call_no_body {
    Some(j) => assert_false(j.stringify().contains("\"isError\":true"))
    None => fail("expected tool response")
  }
  assert_eq(seen.length(), 1)
  assert_eq(seen[0], "<empty>")

  let call_with_body = mcp.handle_jsonrpc(
    rpc_req(
      2,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delete_note_opt")),
          (
            "arguments",
            Json::object(
              Map([
                ("id", Json::string("n2")),
                ("body", Json::object(Map([("note", Json::string("keep"))]))),
              ]),
            ),
          ),
        ]),
      ),
    ),
  )
  match call_with_body {
    Some(j) => assert_false(j.stringify().contains("\"isError\":true"))
    None => fail("expected tool response")
  }
  assert_eq(seen.length(), 2)
  assert_eq(seen[1], "keep")
}

///|
async test "McpServer disambiguates wrapped body when a path parameter is named body" {
  let seen : Array[String] = []
  let app = @core.App::App().delete_no_content_opt_body(
    "/notes/:body",
    options=@core.RouteOptions::RouteOptions(
      operation_id="delete_note_body_param",
    ),
    (ctx, payload : McpOptBodyReq?) => {
      let path_id = ctx.param("body").unwrap_or("")
      match payload {
        Some(b) => seen.push("\{path_id}:\{b.note}")
        None => seen.push("\{path_id}:<empty>")
      }
    },
  )
  let info = @openapi.OpenApiInfo::OpenApiInfo(
    title="Body Collision API",
    version="1.0.0",
  )
  let mcp = @ciallo_mcp.McpServer::from_app(app, info~)
  let tool = mcp.tools().filter(t => t.name == "delete_note_body_param")[0]
  assert_true(tool.body_is_wrapped)
  assert_eq(tool.body_wrapper_key, "request_body")
  let schema_str = tool.input_schema.stringify()
  assert_true(schema_str.contains("\"body\""))
  assert_true(schema_str.contains("\"request_body\""))
  assert_true(schema_str.contains("\"required\":[\"body\"]"))
  assert_false(schema_str.contains("\"required\":[\"body\",\"request_body\"]"))

  let call_both = mcp.handle_jsonrpc(
    rpc_req(
      1,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delete_note_body_param")),
          (
            "arguments",
            Json::object(
              Map([
                ("body", Json::string("note-7")),
                (
                  "request_body",
                  Json::object(Map([("note", Json::string("keep"))])),
                ),
              ]),
            ),
          ),
        ]),
      ),
    ),
  )
  match call_both {
    Some(j) => assert_false(j.stringify().contains("\"isError\":true"))
    None => fail("expected tool response")
  }
  let call_path_only = mcp.handle_jsonrpc(
    rpc_req(
      2,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delete_note_body_param")),
          ("arguments", Json::object(Map([("body", Json::string("note-8"))]))),
        ]),
      ),
    ),
  )
  match call_path_only {
    Some(j) => assert_false(j.stringify().contains("\"isError\":true"))
    None => fail("expected tool response")
  }
  assert_eq(seen.length(), 2)
  assert_eq(seen[0], "note-7:keep")
  assert_eq(seen[1], "note-8:<empty>")
}

///|
async test "McpServer disambiguates wrapped body when query parameters occupy body and request_body" {
  let seen : Array[String] = []
  let query_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("body", @schema.SchemaNode::string()),
    @schema.ObjectField::ObjectField(
      "request_body",
      @schema.SchemaNode::string(),
    ),
  ])
  let app = @core.App::App().delete_no_content_opt_body(
    "/notes/:id",
    options=@core.RouteOptions::RouteOptions(
      operation_id="delete_note_query_collision",
      query_schema~,
    ),
    (ctx, payload : McpOptBodyReq?) => {
      let q_body = match (ctx.query("body") catch { _ => None }) {
        Some(v) => v
        None => ""
      }
      let q_req_body = match (ctx.query("request_body") catch { _ => None }) {
        Some(v) => v
        None => ""
      }
      match payload {
        Some(b) => seen.push("\{q_body}:\{q_req_body}:\{b.note}")
        None => seen.push("\{q_body}:\{q_req_body}:<empty>")
      }
    },
  )
  let info = @openapi.OpenApiInfo::OpenApiInfo(
    title="Query Collision API",
    version="1.0.0",
  )
  let mcp = @ciallo_mcp.McpServer::from_app(app, info~)
  let tool = mcp.tools().filter(t => t.name == "delete_note_query_collision")[0]
  assert_true(tool.body_is_wrapped)
  assert_eq(tool.body_wrapper_key, "__body1")
  let schema_str = tool.input_schema.stringify()
  assert_true(schema_str.contains("\"__body1\""))
  assert_true(
    schema_str.contains("\"required\":[\"id\",\"body\",\"request_body\"]"),
  )
  assert_false(
    schema_str.contains(
      "\"required\":[\"id\",\"body\",\"request_body\",\"__body1\"]",
    ),
  )

  let call_with_body = mcp.handle_jsonrpc(
    rpc_req(
      1,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delete_note_query_collision")),
          (
            "arguments",
            Json::object(
              Map([
                ("id", Json::string("n1")),
                ("body", Json::string("q1")),
                ("request_body", Json::string("q2")),
                ("__body1", Json::object(Map([("note", Json::string("keep"))]))),
              ]),
            ),
          ),
        ]),
      ),
    ),
  )
  match call_with_body {
    Some(j) => assert_false(j.stringify().contains("\"isError\":true"))
    None => fail("expected tool response")
  }
  let call_without_body = mcp.handle_jsonrpc(
    rpc_req(
      2,
      "tools/call",
      params=Json::object(
        Map([
          ("name", Json::string("delete_note_query_collision")),
          (
            "arguments",
            Json::object(
              Map([
                ("id", Json::string("n2")),
                ("body", Json::string("q3")),
                ("request_body", Json::string("q4")),
              ]),
            ),
          ),
        ]),
      ),
    ),
  )
  match call_without_body {
    Some(j) => assert_false(j.stringify().contains("\"isError\":true"))
    None => fail("expected tool response")
  }
  assert_eq(seen.length(), 2)
  assert_eq(seen[0], "q1:q2:keep")
  assert_eq(seen[1], "q3:q4:<empty>")
}
