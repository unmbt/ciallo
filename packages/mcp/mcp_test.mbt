///|
#derive(Debug, Eq, ToJson, FromJson)
struct CreateOrderReq {
  sku : String
  qty : Int32
}

///|
impl @schema.Schema for CreateOrderReq with fn schema_node(_ : CreateOrderReq?) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField(
        "sku",
        @schema.SchemaNode::string(min_len=1),
      ),
      @schema.ObjectField::ObjectField(
        "qty",
        @schema.SchemaNode::integer(min=1L),
      ),
    ],
    schema_id="CreateOrderReq",
  )
}

///|
#derive(Debug, Eq, ToJson, FromJson)
struct OrderResp {
  order_id : String
  sku : String
  qty : Int32
}

///|
impl @schema.Schema for OrderResp with fn schema_node(_ : OrderResp?) -> @schema.SchemaNode {
  @schema.SchemaNode::object(
    [
      @schema.ObjectField::ObjectField("order_id", @schema.SchemaNode::string()),
      @schema.ObjectField::ObjectField("sku", @schema.SchemaNode::string()),
      @schema.ObjectField::ObjectField("qty", @schema.SchemaNode::integer()),
    ],
    schema_id="OrderResp",
  )
}

///|
async test "McpServer exposes ciallo App routes as MCP tools and reuses 9-stage validation & guards" {
  let app = @core.App::App()
    .get(
      "/users/:id",
      options=@core.RouteOptions::RouteOptions(
        operation_id="get_user",
        summary="Fetch user by id",
      ),
      ctx => {
        let id = ctx.param("id").unwrap_or("")
        ctx.json_response(Json::object(Map([("id", Json::string(id))])))
      },
    )
    .post_typed(
      "/orders",
      status=201,
      options=@core.RouteOptions::RouteOptions(
        operation_id="create_order",
        summary="Create a new order",
        before_handle=[
          ctx => {
            if ctx.header("authorization") != Some("Bearer secret") {
              Some(
                @core.HttpError::forbidden("missing admin token").to_response(),
              )
            } else {
              None
            }
          },
        ],
      ),
      (_ctx, body : CreateOrderReq) => OrderResp::{
        order_id: "ord-1",
        sku: body.sku,
        qty: body.qty,
      },
    )

  let info = @openapi.OpenApiInfo::OpenApiInfo(
    title="Shop API",
    version="1.0.0",
  )
  let mcp = @ciallo_mcp.McpServer::from_app(app, info~)

  // 1. tools/list discovers both routes with JSON Schema
  let list_resp = mcp.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(1.0)),
        ("method", Json::string("tools/list")),
      ]),
    ),
  )
  match list_resp {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("get_user"))
      assert_true(s.contains("create_order"))
      assert_true(s.contains("Fetch user by id"))
    }
    None => fail("expected tools/list response")
  }

  // 2. tools/call on GET /users/:id interpolates path param
  let call_user = mcp.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(2.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("get_user")),
              ("arguments", Json::object(Map([("id", Json::string("42"))]))),
            ]),
          ),
        ),
      ]),
    ),
  )
  match call_user {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("\"isError\":false"))
      assert_true(s.contains("\"id\":\"42\""))
    }
    None => fail("expected tools/call response")
  }

  // 3. tools/call on POST /orders without auth -> RBAC guard rejects with isError:true
  let call_unauth = mcp.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(3.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("create_order")),
              (
                "arguments",
                Json::object(
                  Map([
                    ("sku", Json::string("book")),
                    ("qty", Json::number(2.0)),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ]),
    ),
  )
  match call_unauth {
    Some(j) => assert_true(j.stringify().contains("\"isError\":true"))
    None => fail("expected error response")
  }

  // 4. tools/call with valid auth & schema -> 201 structuredContent
  let auth_headers = @http.Headers::Headers(entries=[
    ("authorization", "Bearer secret"),
  ])
  let call_ok = mcp.handle_jsonrpc(
    Json::object(
      Map([
        ("jsonrpc", Json::string("2.0")),
        ("id", Json::number(4.0)),
        ("method", Json::string("tools/call")),
        (
          "params",
          Json::object(
            Map([
              ("name", Json::string("create_order")),
              (
                "arguments",
                Json::object(
                  Map([
                    ("sku", Json::string("book")),
                    ("qty", Json::number(2.0)),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ]),
    ),
    headers=auth_headers,
  )
  match call_ok {
    Some(j) => {
      let s = j.stringify()
      assert_true(s.contains("\"isError\":false"))
      assert_true(s.contains("ord-1"))
    }
    None => fail("expected ok response")
  }

  // 5. OpenAI & Anthropic tool exports
  let doc = app.openapi_document(info)
  assert_true(
    @ciallo_mcp.export_openai_tools(doc)
    .stringify()
    .contains("\"type\":\"function\""),
  )
  assert_true(
    @ciallo_mcp.export_anthropic_tools(doc)
    .stringify()
    .contains("\"input_schema\""),
  )
}

///|
async test "McpSessionState isolates concurrent sessions, export resolves SchemaRef & non-object outputSchema, and exclude_path works" {
  // 1. Concurrent McpSessionState isolation (min_log_level, subscribed_uris, notification_sink)
  let srv = @ciallo_mcp.McpServer::McpServer(
      info=@ciallo_mcp.McpImplementation::McpImplementation(
        name="iso-srv",
        version="1.0.0",
      ),
    )
    .enable_logging(min_level=@ciallo_mcp.McpLogLevel::Info)
    .enable_resource_subscriptions()

  let s1 = srv.new_session()
  let s2 = srv.new_session()
  let s1_notifs : Array[String] = []
  let s2_notifs : Array[String] = []
  s1.set_notification_sink(j => s1_notifs.push(j.stringify()))
  s2.set_notification_sink(j => s2_notifs.push(j.stringify()))
  let t1 = srv.register_session(s1)
  let t2 = srv.register_session(s2)

  // Session 1 raises log level to Error and subscribes to res://a
  ignore(
    srv.handle_jsonrpc(
      Json::object(
        Map([
          ("jsonrpc", Json::string("2.0")),
          ("id", Json::number(1.0)),
          ("method", Json::string("logging/setLevel")),
          ("params", Json::object(Map([("level", Json::string("error"))]))),
        ]),
      ),
      session=s1,
    ),
  )
  ignore(
    srv.handle_jsonrpc(
      Json::object(
        Map([
          ("jsonrpc", Json::string("2.0")),
          ("id", Json::number(2.0)),
          ("method", Json::string("resources/subscribe")),
          ("params", Json::object(Map([("uri", Json::string("res://a"))]))),
        ]),
      ),
      session=s1,
    ),
  )

  // Session 2 keeps Info log level and subscribes to res://b
  ignore(
    srv.handle_jsonrpc(
      Json::object(
        Map([
          ("jsonrpc", Json::string("2.0")),
          ("id", Json::number(3.0)),
          ("method", Json::string("resources/subscribe")),
          ("params", Json::object(Map([("uri", Json::string("res://b"))]))),
        ]),
      ),
      session=s2,
    ),
  )

  assert_eq(s1.min_log_level(), @ciallo_mcp.McpLogLevel::Error)
  assert_eq(s2.min_log_level(), @ciallo_mcp.McpLogLevel::Info)
  assert_true(s1.is_subscribed("res://a"))
  assert_false(s1.is_subscribed("res://b"))
  assert_true(s2.is_subscribed("res://b"))
  assert_false(s2.is_subscribed("res://a"))

  srv.send_log(@ciallo_mcp.McpLogLevel::Info, Json::string("hello-info"))
  srv.notify_resource_updated("res://a")
  // s1 missed Info log (needs Error) but received res://a update
  assert_eq(s1_notifs.length(), 1)
  assert_true(s1_notifs[0].contains("res://a"))
  // s2 received Info log but did NOT receive res://a update
  assert_eq(s2_notifs.length(), 1)
  assert_true(s2_notifs[0].contains("hello-info"))

  // Dynamic tool registration broadcasts notifications/tools/list_changed to ALL registered sessions
  ignore(
    srv.register_tool(name="dyn_tool", description="dynamic", handler=(_a, _c) => {
      @ciallo_mcp.CallToolResult::text("ok")
    }),
  )
  assert_eq(s1_notifs.length(), 2)
  assert_true(s1_notifs[1].contains("notifications/tools/list_changed"))
  assert_eq(s2_notifs.length(), 2)
  assert_true(s2_notifs[1].contains("notifications/tools/list_changed"))

  srv.unregister_session(t1)
  srv.unregister_session(t2)

  // 2. Non-object outputSchema (top-level Array), nested non-recursive & recursive SchemaRef self-contained export
  let tag_ref = @schema.SchemaRef::SchemaRef(id="Tag", build=() => {
    @schema.SchemaNode::object([
      @schema.ObjectField::ObjectField("label", @schema.SchemaNode::string()),
    ])
  })
  fn make_tree_node() -> @schema.SchemaNode {
    @schema.SchemaNode::Ref(
      @schema.SchemaRef::SchemaRef(id="TreeNode", build=() => {
        @schema.SchemaNode::object([
          @schema.ObjectField::ObjectField("name", @schema.SchemaNode::string()),
          @schema.ObjectField::ObjectField(
            "children",
            @schema.SchemaNode::array(make_tree_node()),
          ),
        ])
      }),
    )
  }
  let op_list = @openapi.OperationSpec::OperationSpec(
    meth=@http.Method::Post,
    path="/items",
    operation_id="list_items",
    body_schema=@schema.SchemaNode::object([
      @schema.ObjectField::ObjectField("tag", @schema.SchemaNode::Ref(tag_ref)),
      @schema.ObjectField::ObjectField("tree", make_tree_node()),
    ]),
    responses=[
      @openapi.ResponseSpec::ResponseSpec(
        status=200,
        description="ok",
        kind=@openapi.ResponseKind::Json(
          @schema.SchemaNode::array(@schema.SchemaNode::Ref(tag_ref)),
        ),
      ),
    ],
  )
  let doc = @openapi.build_document(
    @openapi.OpenApiInfo::OpenApiInfo(title="t", version="1.0.0"),
    [op_list],
  )
  let exported = @ciallo_mcp.export_mcp_tools(doc)
  assert_eq(exported.length(), 1)
  let t0 = exported[0]
  // Non-recursive Tag ref is inlined; recursive TreeNode ref is hoisted into local $defs; ZERO #/components/schemas/
  let in_str = t0.input_schema.stringify()
  assert_false(in_str.contains("#/components/schemas/"))
  assert_true(in_str.contains("\"label\""))
  assert_true(in_str.contains("\"$defs\""))
  assert_true(in_str.contains("#/$defs/TreeNode"))
  // Top-level Array outputSchema is preserved and self-contained!
  guard t0.output_schema is Some(out_schema) else {
    fail("expected top-level array outputSchema to be preserved")
  }
  let out_str = out_schema.stringify()
  assert_true(out_str.contains("\"type\":\"array\""))
  assert_true(out_str.contains("\"label\""))
  assert_false(out_str.contains("#/components/schemas/"))

  // 3. exclude_path prevents self-recursive MCP endpoint export
  let app = @core.App::App()
    .get("/ping", ctx => ctx.text_response("pong"))
    .post("/api/mcp", ctx => ctx.text_response("self"))
  let app_srv = @ciallo_mcp.McpServer::from_app(
    app,
    info=@openapi.OpenApiInfo::OpenApiInfo(title="self", version="1.0.0"),
  ).exclude_path("/api/mcp")
  assert_eq(app_srv.tools().length(), 1)
  assert_eq(app_srv.tools()[0].path, "/ping")
}
