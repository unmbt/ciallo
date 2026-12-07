///|
async test "enterprise fullstack integrates SQLite ORM, with_rollback_db, sensitive redaction, Session, Actuator, WS, MCP, and SSR" {
  let drv = @sqlite.SqliteDriver::open_memory()
  let db = @orm_query.Db::Db(drv)
  @enterprise.init_schema(db)

  // All HTTP writes inside with_rollback_db run over SAVEPOINT and roll back cleanly at test exit
  @orm_testing.with_rollback_db(db, scoped_db => {
    let app = @enterprise.build_enterprise_app(scoped_db)
    let client = @ciallo_testing.TestClient::TestClient(app)

    // 1. Actuator health & metrics
    let health = client.get("/healthz")
    assert_eq(health.status, 200)

    // 2. Typed 422 validation on empty project name
    let bad = client.post_json("/api/v1/projects", {
      "name": "",
      "owner": "alice",
    })
    assert_eq(bad.status, 422)

    // 3. Typed 201 insert_returning + AroundHook header + Track 2 sensitive stripping
    let created = client.post_json("/api/v1/projects", {
      "name": "Ciallo Core",
      "owner": "alice",
    })
    assert_eq(created.status, 201)
    assert_eq(created.headers.get("x-around-pipeline"), Some("active"))
    let created_body = created.body.read_all_text()
    assert_true(created_body.contains("\"name\":\"Ciallo Core\""))
    assert_false(created_body.contains("internal_audit_token"))
    assert_false(created_body.contains("secret-audit-token"))

    // 4. Subsequent GET sees the SAVEPOINT-committed row and strips sensitive field
    let list = client.get("/api/v1/projects")
    assert_eq(list.status, 200)
    let list_body = list.body.read_all_text()
    assert_true(list_body.contains("\"Ciallo Core\""))
    assert_false(list_body.contains("internal_audit_token"))

    // 5. Encrypted session cookie issuance
    let login = client.post_json("/auth/login", Json::empty_object())
    assert_eq(login.status, 200)
    assert_true(login.body.read_all_text().contains("\"authenticated\":true"))

    // 6. WebSocket route via TestClient::ws
    let replies : Array[String] = []
    let ws_resp = client.ws("/ws/events", session => {
      session.send_text("deploy-ready")
      match session.recv() {
        Some(@http.WsMessage::Text(msg)) => replies.push(msg)
        _ => fail("expected ws echo")
      }
      session.close()
    })
    assert_eq(ws_resp.status, 101)
    assert_eq(replies, ["event:deploy-ready"])

    // 7. MCP Streamable HTTP tools/list discovery
    let mcp_hdrs = @http.Headers::Headers()
    mcp_hdrs.set("accept", "application/json, text/event-stream")
    let mcp_resp = client.post_json(
      "/mcp",
      { "jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {} },
      headers=mcp_hdrs,
    )
    assert_eq(mcp_resp.status, 200)
    let mcp_body = mcp_resp.body.read_all_text()
    assert_true(mcp_body.contains("listProjects"))

    // 8. SSR HTML shell fallback
    let page = client.get("/")
    assert_eq(page.status, 200)
    assert_true(
      page.body.read_all_text().contains("Ciallo Enterprise Fullstack"),
    )
  })

  // Verify outer with_rollback_db rolled back everything from the real SQLite table!
  let after : Array[@enterprise.ProjectRecord] = db.find_all(
    @orm_ast.SelectAst::SelectAst(from_table="projects"),
  )
  assert_eq(after.length(), 0)
  drv.close()
}

///|
async test "PERF-05: CsrfBundle + IdempotencyBundle combined preserve zero-buffer streaming multipart_reader" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let csrf_secret = b"combined-csrf-idem-stream-secret"
  let tok = @security.issue_csrf_token(secret=csrf_secret[:], nonce="combo1")
  let stream_reads = Ref(0)
  let reads_on_enter = Ref(-1)
  let app = @core.App::App()
    .use_bundle(
      @security.CsrfBundle::CsrfBundle(
        options=@security.CsrfOptions::CsrfOptions(
          cookie_name="__Host-csrf",
          secret=csrf_secret,
        ),
      ),
    )
    .use_bundle(@resilience.IdempotencyBundle::IdempotencyBundle(kv~))
    .post("/upload", ctx => {
      reads_on_enter.val = stream_reads.val
      let reader = ctx.multipart_reader()
      let mut total = 0
      while true {
        match reader.next_part() {
          None => break
          Some(part) => total += part.read_all_bytes().length()
        }
      }
      ctx.text_response("streamed:\{total}", status=201)
    })
  let chunks : Array[Bytes] = [
    b"--combo\r\nContent-Disposition: form-data; name=\"asset\"; filename=\"vid.bin\"\r\n\r\n",
    b"chunk-1-", b"chunk-2!", b"\r\n--combo--\r\n",
  ]
  let idx = Ref(0)
  let body = @http.Body::Stream(
    @http.ByteStream::ByteStream(next_chunk=() => {
      if idx.val >= chunks.length() {
        None
      } else {
        let c = chunks[idx.val]
        idx.val += 1
        stream_reads.val += 1
        Some(c)
      }
    }),
  )
  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/upload",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "multipart/form-data; boundary=combo"),
        ("cookie", "__Host-csrf=\{tok}"),
        ("x-csrf-token", tok),
        ("idempotency-key", "combo-upload-1"),
      ]),
      body~,
    ),
  )
  assert_eq(r1.status, 201)
  assert_eq(reads_on_enter.val, 0)
  assert_eq(stream_reads.val, 4)
  assert_eq(r1.body.read_all_text(), "streamed:16")
}
