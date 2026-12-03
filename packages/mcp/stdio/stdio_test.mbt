///|
struct TestLifecycle {
  name : String
  events : Array[String]
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn lifecycle_name(self) -> String {
  self.name
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn on_start(self) -> Unit {
  self.events.push("start:\{self.name}")
}

///|
impl @runtime.Lifecycle for TestLifecycle with fn on_stop(self) -> Unit {
  self.events.push("stop:\{self.name}")
}

///|
async fn read_json_line(r : @io.MemoryPipeRead) -> Json? {
  match r.read_until(b"\n") {
    Some(bytes) => {
      let s = @utf8.decode(bytes)
      Some(@json.parse(s))
    }
    None => None
  }
}

///|
async fn read_all_json_lines(r : @io.MemoryPipeRead) -> Array[Json] {
  let out : Array[Json] = []
  for ;; {
    match read_json_line(r) {
      Some(j) => out.push(j)
      None => break
    }
  }
  out
}

///|
async test "Phase 10.5 Gate 1: bounded framing, half/sticky packets, CRLF, -32700 and -32600 recovery" {
  let server = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="framing-test",
      version="1.0.0",
    ),
  )
  let (in_r, in_w) = @io.memory_pipe()
  let (out_r, out_w) = @io.memory_pipe()
  let options = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    max_message_bytes=128,
    install_signal_handlers=false,
  )

  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(server, in_r, out_w, options~)
      out_w.close()
    })

    // 1. Half-packet + CRLF + blank line
    in_w.write(b"{\"jsonrpc\":\"2.0\",\"id\":1,")
    in_w.write(b"\"method\":\"ping\"}\r\n\r\n")
    // 2. Sticky packet: malformed JSON + valid ping
    in_w.write(
      b"{not-valid-json}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}\n",
    )
    // 3. Oversized message (> 128 bytes) followed immediately by valid ping
    let big_pad = String::make(200, 'a')
    in_w.write(
      @utf8.encode(
        "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"ping\",\"pad\":\"\{big_pad}\"}\n",
      ),
    )
    in_w.write(b"{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"ping\"}\n")
    in_w.close()

    let frames = read_all_json_lines(out_r)
    assert_eq(frames.length(), 5)
    assert_true(frames[0].stringify().contains("\"id\":1"))
    assert_true(frames[1].stringify().contains("-32700"))
    assert_true(frames[2].stringify().contains("\"id\":2"))
    assert_true(frames[3].stringify().contains("-32600"))
    assert_true(frames[4].stringify().contains("\"id\":4"))
  })
}

///|
async test "Phase 10.5 Gate 2 & 3: out-of-order concurrency and notifications/cancelled" {
  let slow_cancelled = Ref(false)
  let server = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="conc-test",
        version="1.0.0",
      ),
    )
    .register_tool(name="slow_ok", description="Sleeps 80ms then returns", handler=(
      _args,
      _ctx,
    ) => {
      @async.sleep(80)
      @ciallo_mcp.CallToolResult::text("slow_done")
    })
    .register_tool(name="fast_ok", description="Returns immediately", handler=(
      _args,
      _ctx,
    ) => @ciallo_mcp.CallToolResult::text("fast_done"))
    .register_tool(
      name="very_slow_cancellable",
      description="Sleeps 5s unless cancelled",
      handler=(_args, _ctx) => {
        defer (if @async.is_being_cancelled() { slow_cancelled.val = true })
        @async.sleep(5000)
        @ciallo_mcp.CallToolResult::text("should_not_emit")
      },
    )

  let (in_r, in_w) = @io.memory_pipe()
  let (out_r, out_w) = @io.memory_pipe()
  let options = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    max_concurrency=4,
    install_signal_handlers=false,
  )

  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(server, in_r, out_w, options~)
      out_w.close()
    })

    // Fire slow_ok (id=1), fast_ok (id=2), and very_slow_cancellable (id=10)
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"slow_ok\"}}\n",
    )
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"fast_ok\"}}\n",
    )
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"tools/call\",\"params\":{\"name\":\"very_slow_cancellable\"}}\n",
    )
    // Wait briefly so id=10 starts, then cancel it
    @async.sleep(15)
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":10,\"reason\":\"user_abort\"}}\n",
    )
    in_w.close()

    let frames = read_all_json_lines(out_r)
    // Must receive id=2 BEFORE id=1, and NEVER receive id=10
    assert_eq(frames.length(), 2)
    assert_true(frames[0].stringify().contains("\"id\":2"))
    assert_true(frames[0].stringify().contains("fast_done"))
    assert_true(frames[1].stringify().contains("\"id\":1"))
    assert_true(frames[1].stringify().contains("slow_done"))
    assert_true(slow_cancelled.val)
  })
}

///|
async test "Phase 10.5 Gate 4: saturated max_concurrency still serves ping & cancel; max_pending rejects -32000" {
  let server = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="sat-test",
      version="1.0.0",
    ),
  ).register_tool(name="blocker", description="Blocks until cancelled", handler=(
    _args,
    _ctx,
  ) => {
    @async.sleep(5000)
    @ciallo_mcp.CallToolResult::text("done")
  })

  let (in_r, in_w) = @io.memory_pipe()
  let (out_r, out_w) = @io.memory_pipe()
  let options = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    max_concurrency=1,
    max_pending=2,
    install_signal_handlers=false,
  )

  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(server, in_r, out_w, options~)
      out_w.close()
    })

    // Fill max_pending=2 with id=1 (active in sem) and id=2 (waiting on sem)
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"blocker\"}}\n",
    )
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"blocker\"}}\n",
    )
    // 3rd request exceeds max_pending -> immediate -32000 Server overloaded
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"blocker\"}}\n",
    )
    // ping bypasses semaphore -> immediate pong
    in_w.write(b"{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"ping\"}\n")

    let f1 = read_json_line(out_r)
    let f2 = read_json_line(out_r)
    let combined = "\{f1.unwrap().stringify()}|\{f2.unwrap().stringify()}"
    assert_true(combined.contains("-32000"))
    assert_true(combined.contains("\"id\":99"))

    // Now cancel both id=1 and id=2 to verify Reader was never blocked!
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}\n",
    )
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":2}}\n",
    )
    in_w.close()

    let remaining = read_all_json_lines(out_r)
    assert_eq(remaining.length(), 0)
  })
}

///|
async test "Phase 10.5 Gate 5 & 6: Lifecycle reverse stop, wait_until drain, bearer_token_env, Stdio transport key, and McpLogSink" {
  let lifecycle_events : Array[String] = []
  let bg_flushed = Ref(false)
  let log_sink = @mcp_stdio.McpLogSink::McpLogSink(logger="ciallo-app")
  let logger = @ciallo_log.Logger::Logger(
    min_level=@ciallo_log.LogLevel::Debug,
    format=@ciallo_log.LogFormat::Jsonl,
    sink=log_sink,
  )

  let app = @core.App::App()
    .register_lifecycle(TestLifecycle::{ name: "db", events: lifecycle_events, })
    .register_lifecycle(TestLifecycle::{
      name: "otel",
      events: lifecycle_events,
    })
    .use_bundle(@ciallo_log.LogBundle::LogBundle(logger, log_requests=false))
    .get(
      "/secure-check",
      options=@core.RouteOptions::RouteOptions(
        operation_id="secure_check",
        summary="Check auth, transport key, logging, and wait_until",
      ),
      ctx => {
        let auth = ctx.header("authorization").unwrap_or("")
        let transport_ok = ctx.env().get_binding(@ciallo_mcp.mcp_transport_key) ==
          Some(@ciallo_mcp.McpTransport::Stdio)
        ctx.require(@ciallo_log.logger_key).info("secure_called")
        ctx
        .exec_ctx()
        .wait_until(() => {
          @async.sleep(10)
          bg_flushed.val = true
        })
        ctx.json_response(
          Json::object(
            Map([
              ("auth", Json::string(auth)),
              ("stdio", Json::boolean(transport_ok)),
            ]),
          ),
        )
      },
    )

  let info = @openapi.OpenApiInfo::OpenApiInfo(title="SecAPI", version="1.0.0")
  let mcp = @ciallo_mcp.McpServer::from_app(app, info~).enable_logging(
    min_level=@ciallo_mcp.McpLogLevel::Info,
  )
  log_sink.bind(mcp)

  let (in_r, in_w) = @io.memory_pipe()
  let (out_r, out_w) = @io.memory_pipe()
  let env = @runtime.Env::Env(vars=Map([("MCP_API_TOKEN", "env-secret-123")]))
  let options = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    bearer_token_env="MCP_API_TOKEN",
    install_signal_handlers=false,
  )

  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(mcp, in_r, out_w, options~, env~)
      out_w.close()
    })

    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"secure_check\"}}\n",
    )
    in_w.close()

    let frames = read_all_json_lines(out_r)
    let all_str = frames.map(f => f.stringify()).join("\n")
    // Both McpLogSink notification AND tool response are valid JSON-RPC frames on stdout
    assert_true(all_str.contains("notifications/message"))
    assert_true(all_str.contains("secure_called"))
    assert_true(all_str.contains("Bearer env-secret-123"))
    assert_true(all_str.contains("\"stdio\":true"))
  })

  // Background task drained and Lifecycles started forward / stopped in reverse order
  assert_true(bg_flushed.val)
  assert_eq(lifecycle_events, ["start:db", "start:otel", "stop:otel", "stop:db"])
}

///|
async test "Phase 10.5 Gate 7: bidirectional server->client RPC (roots/list & sampling) over same stdio pipe" {
  let server = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="bidi-stdio",
      version="1.0.0",
    ),
  ).register_tool(
    name="inspect_workspace",
    description="Calls client roots/list over stdio",
    handler=(_args, ctx) => {
      let roots = ctx.list_roots()
      @ciallo_mcp.CallToolResult::text("root=\{roots[0].uri}")
    },
  )

  let (in_r, in_w) = @io.memory_pipe()
  let (out_r, out_w) = @io.memory_pipe()
  let options = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    install_signal_handlers=false,
  )

  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(server, in_r, out_w, options~)
      out_w.close()
    })

    // Client invokes tool
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"inspect_workspace\"}}\n",
    )

    // Server sends `roots/list` request to client over stdout
    let srv_req = read_json_line(out_r).unwrap()
    let srv_req_id = match srv_req {
      Object(m) => {
        assert_eq(m.get("method"), Some(Json::string("roots/list")))
        m.get("id").unwrap()
      }
      _ => fail("expected server->client request object")
    }

    // Client replies to server's `roots/list` on stdin
    let client_reply = Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", srv_req_id),
        (
          "result",
          Json::object(
            Map([
              (
                "roots",
                Json::array([
                  Json::object(Map([("uri", Json::string("file:///my-repo"))])),
                ]),
              ),
            ]),
          ),
        ),
      ]),
    )
    in_w.write(@mcp_stdio.encode_jsonrpc_frame(client_reply))
    in_w.close()

    // Server completes original tools/call id=7
    let final_resp = read_json_line(out_r).unwrap()
    let s = final_resp.stringify()
    assert_true(s.contains("\"id\":7"))
    assert_true(s.contains("root=file:///my-repo"))
  })
}

///|
async test "Phase 10.5 Gate 8: 2026-07-28 Stdio era pinning, subscriptions/listen routing, cancel, and legacy input_required shim" {
  let server = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="modern-stdio",
        version="2.0.0",
      ),
    )
    .enable_resource_subscriptions()
    .register_resource(
      info=@ciallo_mcp.McpResourceInfo::McpResourceInfo(
        uri="cfg://main",
        name="cfg",
      ),
      handler=(uri, _ctx) => {
        @ciallo_mcp.ReadResourceResult::ReadResourceResult([
          @ciallo_mcp.ResourceContents::text(uri~, text="ok"),
        ])
      },
    )
    .register_tool(
      name="multi_round_tool",
      description="Uses ctx.require_input across both 2026 and 2025 Stdio",
      handler=(_args, ctx) => {
        match ctx.input_response_roots("ws") {
          None =>
            ctx.require_input(
              input_requests=Map([
                ("ws", @ciallo_mcp.InputRequest::list_roots()),
              ]),
              request_state="step-1",
            )
          Some(roots) => @ciallo_mcp.CallToolResult::text("ws=\{roots[0].uri}")
        }
      },
    )

  let options = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    install_signal_handlers=false,
  )

  // Part A: Modern 2026-07-28 Stdio session (`server/discover` -> `tools/list` pins modern -> `ping` rejected -32601 -> `subscriptions/listen` ack + event + graceful EOF close)
  let (in_r1, in_w1) = @io.memory_pipe()
  let (out_r1, out_w1) = @io.memory_pipe()
  let mod_meta = Json::object(
    Map([
      (@ciallo_mcp.meta_key_protocol_version, Json::string("2026-07-28")),
      (
        @ciallo_mcp.meta_key_client_capabilities,
        Json::object(Map([("roots", Json::object(Map([])))])),
      ),
    ]),
  )

  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(server, in_r1, out_w1, options~)
      out_w1.close()
    })

    // 1. Probe `server/discover`
    in_w1.write(
      @mcp_stdio.encode_jsonrpc_frame(
        Json::object(
          Map([
            ("jsonrpc", Json::string("2.0")),
            ("id", Json::string("probe-1")),
            ("method", Json::string("server/discover")),
            ("params", Json::object(Map([("_meta", mod_meta)]))),
          ]),
        ),
      ),
    )
    let disc = read_json_line(out_r1).unwrap().stringify()
    assert_true(disc.contains("\"supportedVersions\":[\"2026-07-28\"]"))
    assert_false(disc.contains("multi_round_tool"))

    // 2. `tools/list` with modern envelope pins connection to Modern
    in_w1.write(
      @mcp_stdio.encode_jsonrpc_frame(
        Json::object(
          Map([
            ("jsonrpc", Json::string("2.0")),
            ("id", Json::number(1.0)),
            ("method", Json::string("tools/list")),
            ("params", Json::object(Map([("_meta", mod_meta)]))),
          ]),
        ),
      ),
    )
    let tlist = read_json_line(out_r1).unwrap().stringify()
    assert_true(tlist.contains("\"resultType\":\"complete\""))

    // 3. `ping` on pinned Modern Stdio must NOT take legacy fast-path; returns -32601
    in_w1.write(
      @mcp_stdio.encode_jsonrpc_frame(
        Json::object(
          Map([
            ("jsonrpc", Json::string("2.0")),
            ("id", Json::number(2.0)),
            ("method", Json::string("ping")),
            ("params", Json::object(Map([("_meta", mod_meta)]))),
          ]),
        ),
      ),
    )
    let ping_err = read_json_line(out_r1).unwrap().stringify()
    assert_true(ping_err.contains("-32601"))

    // 4. Open `subscriptions/listen` (id="sub-stdio-1")
    in_w1.write(
      @mcp_stdio.encode_jsonrpc_frame(
        Json::object(
          Map([
            ("jsonrpc", Json::string("2.0")),
            ("id", Json::string("sub-stdio-1")),
            ("method", Json::string("subscriptions/listen")),
            (
              "params",
              Json::object(
                Map([
                  (
                    "notifications",
                    Json::object(
                      Map([
                        (
                          "resourceSubscriptions",
                          Json::array([Json::string("cfg://main")]),
                        ),
                      ]),
                    ),
                  ),
                  ("_meta", mod_meta),
                ]),
              ),
            ),
          ]),
        ),
      ),
    )
    let ack = read_json_line(out_r1).unwrap().stringify()
    assert_true(ack.contains("notifications/subscriptions/acknowledged"))
    assert_true(
      ack.contains("\"io.modelcontextprotocol/subscriptionId\":\"sub-stdio-1\""),
    )

    // Publish resource update -> delivered stamped with subscriptionId (and NOT duplicated as un-stamped legacy frame)
    server.notify_resource_updated("cfg://main")
    let upd = read_json_line(out_r1).unwrap().stringify()
    assert_true(upd.contains("notifications/resources/updated"))
    assert_true(
      upd.contains("\"io.modelcontextprotocol/subscriptionId\":\"sub-stdio-1\""),
    )

    // Close stdin -> graceful `SubscriptionsListenResult` frame emitted before EOF
    in_w1.close()
    let close_frame = read_json_line(out_r1).unwrap().stringify()
    assert_true(close_frame.contains("\"id\":\"sub-stdio-1\""))
    assert_true(close_frame.contains("\"resultType\":\"complete\""))
    assert_eq(read_json_line(out_r1), None)
  })

  // Part B: Legacy 2025-11-25 Stdio session calling the EXACT SAME `multi_round_tool` -> auto-shimmed via bidirectional `roots/list`!
  let (in_r2, in_w2) = @io.memory_pipe()
  let (out_r2, out_w2) = @io.memory_pipe()
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(server, in_r2, out_w2, options~)
      out_w2.close()
    })

    in_w2.write(
      @mcp_stdio.encode_jsonrpc_frame(
        Json::object(
          Map([
            ("jsonrpc", Json::string("2.0")),
            ("id", Json::number(50.0)),
            ("method", Json::string("tools/call")),
            (
              "params",
              Json::object(Map([("name", Json::string("multi_round_tool"))])),
            ),
          ]),
        ),
      ),
    )

    // Server automatically emits `roots/list` RPC to the legacy client
    let srv_rpc = read_json_line(out_r2).unwrap()
    let srv_id = match srv_rpc {
      Object(m) => {
        assert_eq(m.get("method"), Some(Json::string("roots/list")))
        m.get("id").unwrap()
      }
      _ => fail("expected roots/list RPC")
    }
    in_w2.write(
      @mcp_stdio.encode_jsonrpc_frame(
        Json::object(
          Map([
            ("jsonrpc", Json::string("2.0")),
            ("id", srv_id),
            (
              "result",
              Json::object(
                Map([
                  (
                    "roots",
                    Json::array([
                      Json::object(
                        Map([("uri", Json::string("file:///shimmed-root"))]),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
    )
    in_w2.close()

    let final_legacy = read_json_line(out_r2).unwrap().stringify()
    assert_true(final_legacy.contains("\"id\":50"))
    assert_true(final_legacy.contains("ws=file:///shimmed-root"))
    assert_false(final_legacy.contains("resultType"))
  })
}

///|
async test "MCP 2026-07-28 Stdio: discover probe + fallback initialize, modern pinning, strict reject, and subscriptions/listen" {
  // 1. Discover probe followed by fallback `initialize` pins Legacy (2025-11-25)
  let srv1 = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="stdio-probe-fallback",
      version="2.0.0",
    ),
  )
  let (in1_r, in1_w) = @io.memory_pipe()
  let (out1_r, out1_w) = @io.memory_pipe()
  let opts_serve = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    install_signal_handlers=false,
  )
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(srv1, in1_r, out1_w, options=opts_serve)
      out1_w.close()
    })
    in1_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/discover\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    let f_disc = read_json_line(out1_r).unwrap().stringify()
    assert_true(f_disc.contains("\"supportedVersions\":[\"2026-07-28\"]"))
    // Fallback to legacy initialize on same pipe succeeds!
    in1_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\n",
    )
    let f_init = read_json_line(out1_r).unwrap().stringify()
    assert_true(f_init.contains("\"protocolVersion\":\"2025-11-25\""))
    // Legacy ping works
    in1_w.write(b"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"ping\"}\n")
    let f_ping = read_json_line(out1_r).unwrap().stringify()
    assert_true(f_ping.contains("\"id\":3"))
    in1_w.close()
  })

  // 2. Modern pinning + SEP-1865 subscriptions/listen + post-cancel hardening + graceful close
  let srv2 = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="stdio-modern",
        version="2.0.0",
      ),
    )
    .enable_resource_subscriptions()
    .register_tool(name="hello", description="Hello", handler=(_a, _c) => {
      @ciallo_mcp.CallToolResult::text("hi")
    })
  let (in2_r, in2_w) = @io.memory_pipe()
  let (out2_r, out2_w) = @io.memory_pipe()
  let opts_reject = @mcp_stdio.StdioServerOptions::StdioServerOptions(
    install_signal_handlers=false,
    legacy_mode=@mcp_stdio.LegacyStdioMode::Reject,
  )
  @async.with_task_group(g => {
    g.spawn_bg(() => {
      @mcp_stdio.serve_io(srv2, in2_r, out2_w, options=opts_reject)
      out2_w.close()
    })
    // Strict reject refuses opening legacy initialize (-32022) and keeps pipe open
    in2_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\"}}\n",
    )
    let f_rej = read_json_line(out2_r).unwrap().stringify()
    assert_true(f_rej.contains("-32022"))
    assert_true(f_rej.contains("2025-11-25"))

    // Modern tools/list pins Modern
    in2_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"tools/list\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    let f_list = read_json_line(out2_r).unwrap().stringify()
    assert_true(f_list.contains("\"resultType\":\"complete\""))

    // Modern connection rejects `ping` with -32601 (never hits legacy fast-path!)
    in2_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"ping\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    let f_mping = read_json_line(out2_r).unwrap().stringify()
    assert_true(f_mping.contains("-32601"))

    // Open two subscriptions: sub-1 (toolsListChanged) & sub-2 (resourceSubscriptions=["res://x"])
    in2_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":\"sub-1\",\"method\":\"subscriptions/listen\",\"params\":{\"notifications\":{\"toolsListChanged\":true},\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    let f_ack1 = read_json_line(out2_r).unwrap().stringify()
    assert_true(f_ack1.contains("notifications/subscriptions/acknowledged"))
    assert_true(
      f_ack1.contains("\"io.modelcontextprotocol/subscriptionId\":\"sub-1\""),
    )

    in2_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":\"sub-2\",\"method\":\"subscriptions/listen\",\"params\":{\"notifications\":{\"resourceSubscriptions\":[\"res://x\"]},\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    let f_ack2 = read_json_line(out2_r).unwrap().stringify()
    assert_true(
      f_ack2.contains("\"io.modelcontextprotocol/subscriptionId\":\"sub-2\""),
    )

    // Cancel sub-1 -> post-cancel hardening: tool mutation MUST NOT deliver anything for sub-1
    in2_w.write(
      b"{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":\"sub-1\"}}\n",
    )
    @async.sleep(15)
    ignore(srv2.set_tool_enabled("hello", false))
    srv2.notify_resource_updated("res://x")
    in2_w.close()

    let tail_frames = read_all_json_lines(out2_r)
    let tail_str = tail_frames.map(f => f.stringify()).join("\n")
    // sub-1 was cancelled so NO tools/list_changed and NO close frame for sub-1
    assert_false(tail_str.contains("notifications/tools/list_changed"))
    assert_false(tail_str.contains("\"sub-1\""))
    // sub-2 received resource updated AND graceful close frame on EOF
    assert_true(tail_str.contains("notifications/resources/updated"))
    assert_true(tail_str.contains("res://x"))
    assert_true(tail_str.contains("\"id\":\"sub-2\""))
    assert_true(tail_str.contains("\"resultType\":\"complete\""))
  })
}

///|
async test "Phase 10.5 Gate 5 & Audit: Stdio cancel drains in-flight + flushes close frames, enforces shutdown_timeout_ms, and validates jsonrpc 2.0" {
  // Part A: `task.cancel()` (simulating Native SIGINT/SIGTERM) drains in-flight request,
  // emits `SubscriptionsListenResult` close frame, and flushes outbox!
  let entered_slow = Ref(false)
  let finished_slow = Ref(false)
  let entered_cond = @async.Cond::Cond()
  let srv = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="cancel-drain-srv",
        version="1.0.0",
      ),
    )
    .enable_resource_subscriptions()
    .register_tool(name="slow_ok", description="Finishes in 40ms", handler=(
      _a,
      ctx,
    ) => {
      entered_slow.val = true
      entered_cond.broadcast()
      // Modern Stdio must gate out unsolicited change notifications emitted via ctx.notify
      ctx.notify("notifications/tools/list_changed")
      @async.sleep(40)
      finished_slow.val = true
      @ciallo_mcp.CallToolResult::text("drained-ok")
    })
  let (in_r, in_w) = @io.memory_pipe()
  let (out_r, out_w) = @io.memory_pipe()
  @async.with_task_group(group => {
    let srv_task = group.spawn(() => {
      defer out_w.close()
      @mcp_stdio.serve_io(
        srv,
        in_r,
        out_w,
        options=@mcp_stdio.StdioServerOptions::StdioServerOptions(
          shutdown_timeout_ms=500,
        ),
      )
    })
    // Invalid jsonrpc version rejected
    in_w.write(b"{\"jsonrpc\":\"1.0\",\"id\":99,\"method\":\"tools/list\"}\n")
    let bad_ver = read_json_line(out_r).unwrap().stringify()
    assert_true(bad_ver.contains("-32600"))

    // Open 2026 subscription (pins connection to Modern)
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":\"sub-cancel\",\"method\":\"subscriptions/listen\",\"params\":{\"notifications\":{\"resourceSubscriptions\":[\"res://a\"]},\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    let ack = read_json_line(out_r).unwrap().stringify()
    assert_true(ack.contains("notifications/subscriptions/acknowledged"))

    // Start in-flight 40ms tool call, wait until handler is active, then cancel server task (simulating SIGTERM)
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"tools/call\",\"params\":{\"name\":\"slow_ok\",\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    while !entered_slow.val {
      entered_cond.wait()
    }
    // Cancel server task (simulating SIGTERM); read unbuffered out_r concurrently while serve_io drains!
    srv_task.cancel()
    let frames = read_all_json_lines(out_r)
    ignore(srv_task.wait() catch { _ => () })
    in_w.close()

    assert_true(finished_slow.val)
    let all_str = frames.map(f => f.stringify()).join("\n")
    assert_true(all_str.contains("drained-ok"))
    assert_true(all_str.contains("\"id\":\"sub-cancel\""))
    assert_true(all_str.contains("\"resultType\":\"complete\""))
    assert_false(all_str.contains("notifications/tools/list_changed"))
  })

  // Part B: `shutdown_timeout_ms` cancels straggler worker cleanly without hanging
  let stuck_srv = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="timeout-srv",
      version="1.0.0",
    ),
  ).register_tool(name="stuck", description="Sleeps 5s", handler=(_a, _c) => {
    @async.sleep(5000)
    @ciallo_mcp.CallToolResult::text("never")
  })
  let (in2_r, in2_w) = @io.memory_pipe()
  let (out2_r, out2_w) = @io.memory_pipe()
  @async.with_task_group(group => {
    let srv_task = group.spawn(() => {
      defer out2_w.close()
      @mcp_stdio.serve_io(
        stuck_srv,
        in2_r,
        out2_w,
        options=@mcp_stdio.StdioServerOptions::StdioServerOptions(
          shutdown_timeout_ms=60,
        ),
      )
    })
    in2_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"stuck\",\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}}}\n",
    )
    @async.sleep(15)
    in2_w.close()
    let finished_in_time = @async.with_timeout_opt(1000, () => srv_task.wait())
    assert_true(finished_in_time is Some(_))
    let frames = read_all_json_lines(out2_r)
    assert_eq(frames.length(), 0)
  })
}

///|
async test "Stdio serve_io bounds reverse client RPC with client_request_timeout_ms without leaking worker" {
  let srv = @ciallo_mcp.McpServer::McpServer(
    info=@ciallo_mcp.McpImplementation::McpImplementation(
      name="rpc-timeout-srv",
      version="1.0.0",
    ),
  ).register_tool(name="ask_client", description="Calls client roots/list", handler=(
    _args,
    ctx,
  ) => {
    let _ = ctx.list_roots()
    @ciallo_mcp.CallToolResult::text("got-roots")
  })
  let (in_r, in_w) = @io.memory_pipe()
  let (out_r, out_w) = @io.memory_pipe()
  @async.with_task_group(group => {
    let srv_task = group.spawn(() => {
      defer out_w.close()
      @mcp_stdio.serve_io(
        srv,
        in_r,
        out_w,
        options=@mcp_stdio.StdioServerOptions::StdioServerOptions(
          client_request_timeout_ms=50,
          shutdown_timeout_ms=200,
        ),
      )
    })
    // Initialize legacy session
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{},\"clientInfo\":{\"name\":\"c\",\"version\":\"1\"}}}\n",
    )
    let _init = read_json_line(out_r).unwrap()
    // Invoke tool that triggers reverse client RPC (`roots/list`), then NEVER answer from client!
    in_w.write(
      b"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"ask_client\",\"arguments\":{}}}\n",
    )
    // First outbound frame is the server->client `roots/list` request
    let req_to_client = read_json_line(out_r).unwrap().stringify()
    assert_true(req_to_client.contains("roots/list"))
    // Within ~50ms the reverse RPC times out cleanly and returns a JSON-RPC error/tool error for id=2
    let resp = @async.with_timeout_opt(1000, () => read_json_line(out_r))
    guard resp is Some(Some(r)) else {
      fail("expected reverse client RPC timeout response")
    }
    assert_true(r.stringify().contains("timed out"))
    in_w.close()
    ignore(srv_task.wait())
  })
}
