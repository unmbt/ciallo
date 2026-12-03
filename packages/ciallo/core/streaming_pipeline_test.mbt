///|
struct LeakyEvent {
  public_msg : String
  secret_token : String
}

///|
impl ToJson for LeakyEvent with fn to_json(self) -> Json {
  { "public_msg": self.public_msg, "secret_token": self.secret_token }
}

///|
impl @schema.Schema for LeakyEvent with fn schema_node(_proxy) -> @schema.SchemaNode {
  @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("public_msg", @schema.SchemaNode::string()),
  ])
}

///|
impl @schema.Schema for LeakyEvent with fn contains_dynamic_or_sensitive(_proxy) -> Bool {
  true
}

///|
async test "App::fetch total function catches malformed percent encoding on sparse fields route" {
  let user_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("id", @schema.SchemaNode::integer()),
  ])
  let app = @core.App::App().get(
    "/users",
    options=@core.RouteOptions::RouteOptions(
      response_schema=user_schema,
      allow_sparse_fields=true,
    ),
    _ctx => @http.Response::json({ "id": 1 }),
  )
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/users?fields=id&bad=%ZZ",
    headers=@http.Headers::Headers(),
    body=@http.Body::Empty,
  )
  let resp = app.fetch(req)
  assert_eq(resp.status, 400)
  let body = resp.body.read_all_text()
  assert_true(body.contains("\"status\":400"))
}

///|
async test "Streaming typed routes apply Track 2 redaction and get_ndjson_typed works" {
  let app = @core.App::App()
    .get_sse_typed("/sse-secret", _ctx => {
      let sent : Ref[Bool] = { val: false, }
      () => {
        if sent.val {
          None
        } else {
          sent.val = true
          Some(
            @http.TypedSseEvent::TypedSseEvent(data={
              public_msg: "hello",
              secret_token: "TOP_SECRET",
            }),
          )
        }
      }
    })
    .get_ndjson_typed("/ndjson-secret", _ctx => {
      let sent : Ref[Bool] = { val: false, }
      () => {
        if sent.val {
          None
        } else {
          sent.val = true
          Some({ public_msg: "line1", secret_token: "TOP_SECRET", })
        }
      }
    })

  let sse_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/sse-secret",
      headers=@http.Headers::Headers(),
      body=@http.Body::Empty,
    ),
  )
  let sse_text = sse_resp.body.read_all_text()
  assert_true(sse_text.contains("hello"))
  assert_false(sse_text.contains("TOP_SECRET"))
  assert_false(sse_text.contains("secret_token"))

  let ndjson_resp = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="/ndjson-secret",
      headers=@http.Headers::Headers(),
      body=@http.Body::Empty,
    ),
  )
  let ndjson_text = ndjson_resp.body.read_all_text()
  assert_true(ndjson_text.contains("line1"))
  assert_false(ndjson_text.contains("TOP_SECRET"))
  assert_false(ndjson_text.contains("secret_token"))
}

///|
async test "Context::sse_events cancels blocked producer task immediately on client disconnect" {
  let producer_cancelled : Ref[Bool] = { val: false, }
  let app = @core.App::App(
    options=@core.AppOptions::AppOptions(default_sse_heartbeat_ms=Some(50)),
  ).get("/sse-cancel", ctx => {
    let sent : Ref[Bool] = { val: false, }
    ctx.sse_events(() => {
      if !sent.val {
        sent.val = true
        Some(@http.SseEvent::SseEvent(data="first"))
      } else {
        // Block for a very long time; must be cancelled promptly when stream cancels
        defer {
          producer_cancelled.val = true
        }
        @async.sleep(30_000)
        None
      }
    })
  })

  let finished_promptly = @async.with_timeout_opt(2_000, () => {
    @async.with_task_group(group => {
      let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=task => {
        group.spawn_bg(allow_failure=true, () => task())
      })
      let resp = app.fetch(
        @http.Request::Request(
          meth=@http.Method::Get,
          url="/sse-cancel",
          headers=@http.Headers::Headers(),
          body=@http.Body::Empty,
        ),
        exec_ctx~,
      )
      match resp.body {
        @http.Body::Stream(stream) => {
          let first = (stream.next_chunk)()
          assert_true(first is Some(_))
          // Allow producer to enter the long sleep
          @async.sleep(20)
          // Simulate client disconnect
          (stream.cancel)("client disconnected")
        }
        _ => fail("expected Body::Stream for SSE response")
      }
    })
  })
  assert_true(finished_promptly is Some(_))
  assert_true(producer_cancelled.val)
}
