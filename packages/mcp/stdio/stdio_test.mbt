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
