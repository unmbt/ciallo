///|
/// In-memory duplex WebSocket endpoint used by `TestClient::ws` for zero-socket
/// integration testing of `App::ws` routes, auth guards, and deferred cleanups.
pub struct TestWsSession {
  priv tx : @aqueue.Queue[@http.WsMessage?]
  priv rx : @aqueue.Queue[@http.WsMessage?]
  priv self_closed : Ref[Bool]
  priv peer_closed : Ref[Bool]
}

///|
fn make_memory_ws_pair() -> (TestWsSession, TestWsSession) {
  let c2s : @aqueue.Queue[@http.WsMessage?] = @aqueue.Queue::Queue(
    kind=Unbounded,
  )
  let s2c : @aqueue.Queue[@http.WsMessage?] = @aqueue.Queue::Queue(
    kind=Unbounded,
  )
  let client_closed : Ref[Bool] = { val: false, }
  let server_closed : Ref[Bool] = { val: false, }
  (
    {
      tx: c2s,
      rx: s2c,
      self_closed: client_closed,
      peer_closed: server_closed,
    },
    {
      tx: s2c,
      rx: c2s,
      self_closed: server_closed,
      peer_closed: client_closed,
    },
  )
}

///|
fn TestWsSession::close_sync(self : TestWsSession) -> Unit {
  if !self.self_closed.val {
    self.self_closed.val = true
    ignore(self.tx.try_put(None) catch { _ => false })
  }
}

///|
pub impl @runtime.WsPeer for TestWsSession with fn recv(self) -> @http.WsMessage? raise @http.WsError {
  if self.self_closed.val {
    return None
  }
  let item = self.rx.get() catch {
    err => raise @http.WsError::IoFailure(err.to_string())
  }
  match item {
    Some(msg) => Some(msg)
    None => {
      self.self_closed.val = true
      None
    }
  }
}

///|
pub impl @runtime.WsPeer for TestWsSession with fn send(self, msg) -> Unit raise @http.WsError {
  if self.self_closed.val || self.peer_closed.val {
    raise @http.WsError::Closed(code=@http.WsCloseCode::Normal, reason="closed")
  }
  self.tx.put(Some(msg)) catch {
    err => raise @http.WsError::IoFailure(err.to_string())
  }
}

///|
pub impl @runtime.WsPeer for TestWsSession with fn close(self, code?, reason?) -> Unit {
  ignore(code)
  ignore(reason)
  self.close_sync()
}

///|
pub async fn TestWsSession::send_text(
  self : TestWsSession,
  text : String,
) -> Unit raise @http.WsError {
  @runtime.WsPeer::send(self, @http.WsMessage::Text(text))
}

///|
pub async fn TestWsSession::send_binary(
  self : TestWsSession,
  data : Bytes,
) -> Unit raise @http.WsError {
  @runtime.WsPeer::send(self, @http.WsMessage::Binary(data))
}

///|
pub async fn TestWsSession::recv(
  self : TestWsSession,
) -> @http.WsMessage? raise @http.WsError {
  @runtime.WsPeer::recv(self)
}

///|
pub async fn TestWsSession::close(
  self : TestWsSession,
  code? : @http.WsCloseCode,
  reason? : String,
) -> Unit {
  @runtime.WsPeer::close(self, code?, reason?)
}

///|
/// Connects to an `App::ws` route over an in-memory duplex `WsPeer` channel.
/// Runs the full HTTP pipeline (including auth/CORS/rate-limit guards, cookies, and bearer token).
/// If the handshake succeeds (`101 Switching Protocols`), runs the server `WsHandler` and
/// `on_open(session)` concurrently inside a structured task group and returns the `101` response.
/// If a guard rejects the upgrade (e.g. `401`/`403`/`426`), `on_open` is not invoked and the
/// rejection response is returned directly.
pub async fn TestClient::ws(
  self : TestClient,
  path : StringView,
  headers~ : @http.Headers = @http.Headers::Headers(),
  on_open : async (TestWsSession) -> Unit,
) -> @http.Response {
  let h = headers.clone()
  if !h.has("upgrade") {
    h.set("upgrade", "websocket")
  }
  if !h.has("connection") {
    h.set("connection", "Upgrade")
  }
  let raw_req = @http.Request::Request(
    meth=@http.Method::Get,
    url=path,
    headers=h,
  ) catch {
    _ => abort("TestClient::ws invalid path: \{path}")
  }
  let enriched = self.prepare_request(raw_req)
  let slot = @runtime.WsUpgradeSlot::WsUpgradeSlot()
  let ws_env = self.env.with_binding(@runtime.ws_upgrade_slot_key, slot)
  let exec_ctx = @runtime.ExecutionContext::ExecutionContext()
  let resp = self.app.fetch(enriched, env=ws_env, exec_ctx~)
  self.capture_response_cookies(resp, req_host=enriched.url.host)
  if resp.status == 101 {
    match slot.take() {
      Some(server_cb) => {
        let (client_peer, server_peer) = make_memory_ws_pair()
        @async.with_task_group(group => {
          group.spawn_bg(() => {
            defer server_peer.close_sync()
            server_cb(server_peer)
          })
          defer client_peer.close_sync()
          on_open(client_peer)
        })
      }
      None => ()
    }
  }
  exec_ctx.drain_background()
  resp
}
