///|
#derive(Debug, Eq, ToJson, FromJson)
struct ChatIn {
  room : String
  text : String
}

///|
impl @schema.Schema for ChatIn with fn schema_node(_proxy : ChatIn?) -> @schema.SchemaNode {
  @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "room",
      @schema.SchemaNode::string(min_len=1, max_len=32),
    ),
    @schema.ObjectField::ObjectField(
      "text",
      @schema.SchemaNode::string(min_len=1, max_len=256),
    ),
  ])
}

///|
#derive(Debug, Eq, ToJson, FromJson)
struct ChatOut {
  room : String
  text : String
  internal_secret : String
}

///|
impl @schema.Schema for ChatOut with fn schema_node(_proxy : ChatOut?) -> @schema.SchemaNode {
  // `internal_secret` is omitted from the public schema (identical to `#ciallo.sensitive`)
  // so `CompiledSchema::normalize` strips it before transmission.
  @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("room", @schema.SchemaNode::string()),
    @schema.ObjectField::ObjectField("text", @schema.SchemaNode::string()),
  ])
}

///|
struct MockPeer {
  inbox : Array[@http.WsMessage]
  mut idx : Int32
  sent : Array[@http.WsMessage]
  sent_cond : @async.Cond
  mut closed_code : @http.WsCloseCode?
  mut closed_reason : String?
  delay_send_ms : Int32
}

///|
fn MockPeer::new(
  inbox~ : Array[@http.WsMessage] = [],
  delay_send_ms~ : Int32 = 0,
) -> MockPeer {
  {
    inbox,
    idx: 0,
    sent: [],
    sent_cond: @async.Cond::Cond(),
    closed_code: None,
    closed_reason: None,
    delay_send_ms,
  }
}

///|
impl @runtime.WsPeer for MockPeer with fn recv(self) -> @http.WsMessage? raise @http.WsError {
  if self.idx < self.inbox.length() {
    let m = self.inbox[self.idx]
    self.idx = self.idx + 1
    Some(m)
  } else {
    None
  }
}

///|
impl @runtime.WsPeer for MockPeer with fn send(self, msg) -> Unit raise @http.WsError {
  if self.delay_send_ms > 0 {
    @async.sleep(self.delay_send_ms)
  }
  self.sent.push(msg)
  self.sent_cond.broadcast()
}

///|
impl @runtime.WsPeer for MockPeer with fn close(self, code?, reason?) -> Unit {
  self.closed_code = Some(code.unwrap_or(@http.WsCloseCode::Normal))
  self.closed_reason = Some(reason.unwrap_or(""))
}

///|
async test "App::ws_typed validates inbound schema, auto-pongs, redacts outbound sensitive fields, and rejects invalid payloads" {
  let received : Array[ChatIn] = []
  let invalid_err : Ref[String?] = { val: None, }
  let app = @core.App::App().ws_typed("/ws/chat", (
    _ctx,
    peer : @core.TypedWsPeer[ChatIn, ChatOut],
  ) => {
    for ;; {
      let msg_opt = peer.recv() catch {
        @http.WsError::ProtocolFailure(msg) => {
          invalid_err.val = Some(msg)
          break
        }
        _ => break
      }
      match msg_opt {
        Some(m) => {
          received.push(m)
          peer.send({
            room: m.room,
            text: "echo:\{m.text}",
            internal_secret: "TOP_SECRET_TOKEN",
          }) catch {
            _ => break
          }
        }
        None => break
      }
    }
  })

  // 1. Valid ping + valid JSON text -> auto-pong + normalized outbound JSON without sensitive field
  let slot1 = @runtime.WsUpgradeSlot::WsUpgradeSlot()
  let env1 = @runtime.EnvBuilder::EnvBuilder()
    .bind(@runtime.ws_upgrade_slot_key, slot1)
    .build()
  let hdrs = @http.Headers::Headers(entries=[
    ("upgrade", "websocket"),
    ("connection", "Upgrade"),
  ])
  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="/ws/chat", headers=hdrs),
    env=env1,
  )
  assert_eq(r1.status, 101)
  let cb1 = slot1.take().unwrap()
  let peer1 = MockPeer::new(inbox=[
    @http.WsMessage::Ping(b"hi"),
    @http.WsMessage::Text("{\"room\":\"general\",\"text\":\"hello\"}"),
  ])
  cb1(peer1)
  assert_eq(received.length(), 1)
  assert_eq(received[0], { room: "general", text: "hello", })
  assert_eq(peer1.sent.length(), 2)
  assert_eq(peer1.sent[0], @http.WsMessage::Pong(b"hi"))
  match peer1.sent[1] {
    @http.WsMessage::Text(out_txt) => {
      assert_true(out_txt.contains("\"room\":\"general\""))
      assert_true(out_txt.contains("\"text\":\"echo:hello\""))
      assert_false(out_txt.contains("TOP_SECRET_TOKEN"))
      assert_false(out_txt.contains("internal_secret"))
    }
    other => fail("expected Text frame, got \{Repr(other)}")
  }

  // 2. Schema violation (empty room violates min_len=1) -> rejected + closed with 1007 InvalidPayload (reason <= 123 UTF-8 bytes)
  let slot2 = @runtime.WsUpgradeSlot::WsUpgradeSlot()
  let env2 = @runtime.EnvBuilder::EnvBuilder()
    .bind(@runtime.ws_upgrade_slot_key, slot2)
    .build()
  ignore(
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="/ws/chat",
        headers=hdrs,
      ),
      env=env2,
    ),
  )
  let cb2 = slot2.take().unwrap()
  let peer2 = MockPeer::new(inbox=[
    @http.WsMessage::Text("{\"room\":\"\",\"text\":\"bad\"}"),
  ])
  cb2(peer2)
  assert_true(invalid_err.val is Some(_))
  assert_eq(peer2.closed_code, Some(@http.WsCloseCode::InvalidPayload))
  match peer2.closed_reason {
    Some(r) => assert_true(@utf8.encode(r).length() <= 123)
    None => fail("expected close reason")
  }
}

///|
async test "WsHub manages rooms, broadcasts typed redacted payloads, and evicts slow consumers on queue overflow or send timeout" {
  let hub = @core.WsHub::WsHub(max_queue_size=2, send_timeout_ms=60)
  let fast_peer = MockPeer::new()
  let slow_queue_peer = MockPeer::new()
  let conn_fast = hub.register(fast_peer)
  let conn_slow = hub.register(slow_queue_peer)
  hub.join(conn_fast, "lobby")
  hub.join(conn_slow, "lobby")
  assert_eq(hub.room_size("lobby"), 2)
  assert_eq(hub.connection_count(), 2)

  // Fill bounded queues (capacity 2) without draining slow_queue_peer:
  // Run fast writer concurrently so fast_peer stays drained while slow_queue_peer overflows.
  @async.with_task_group(group => {
    group.spawn_bg(() => conn_fast.run_writer())
    assert_eq(hub.broadcast_text("lobby", "m1"), 2)
    assert_eq(hub.broadcast_text("lobby", "m2"), 2)
    // Deterministically wait for fast writer to drain its queue while slow_queue_peer remains full
    while fast_peer.sent.length() < 2 {
      fast_peer.sent_cond.wait()
    }
    // 3rd broadcast overflows slow_queue_peer (evicted immediately), succeeds for fast_peer
    let delivered = hub.broadcast_typed(
      "lobby",
      (
        { room: "lobby", text: "m3", internal_secret: "MUST_BE_REDACTED", } :
        ChatOut),
    )
    assert_eq(delivered, 1)
    assert_true(conn_slow.is_closed())
    assert_eq(hub.room_size("lobby"), 1)
    assert_eq(hub.connection_count(), 1)
    while fast_peer.sent.length() < 3 {
      fast_peer.sent_cond.wait()
    }
    conn_fast.unregister()
  })
  assert_eq(fast_peer.sent.length(), 3)
  match fast_peer.sent[2] {
    @http.WsMessage::Text(txt) => {
      assert_true(txt.contains("\"text\":\"m3\""))
      assert_false(txt.contains("MUST_BE_REDACTED"))
    }
    other => fail("expected Text frame, got \{Repr(other)}")
  }

  // Cross-hub isolation: passing conn_fast to an unrelated hub must be a no-op
  let other_hub = @core.WsHub::WsHub()
  other_hub.join(conn_fast, "foreign")
  assert_eq(other_hub.room_size("foreign"), 0)

  // Test send_timeout_ms eviction: stalled peer.send() exceeding 60ms gets evicted & closed with 1008
  let stalled_peer = MockPeer::new(delay_send_ms=300)
  let conn_stalled = hub.register(stalled_peer)
  conn_stalled.join("alerts")
  assert_eq(hub.room_size("alerts"), 1)
  @async.with_task_group(group => {
    group.spawn_bg(() => conn_stalled.run_writer())
    assert_eq(hub.broadcast_text("alerts", "ping"), 1)
  })
  assert_true(conn_stalled.is_closed())
  assert_eq(hub.room_size("alerts"), 0)
  assert_eq(stalled_peer.closed_code, Some(@http.WsCloseCode::PolicyViolation))
  assert_eq(stalled_peer.closed_reason, Some("slow_consumer_timeout"))
}
