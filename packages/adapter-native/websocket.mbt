///|
/// Native WebSocket connection wrapping `moonbitlang/core/async/websocket::Conn`.
/// Uses a binary semaphore to serialize concurrent frame writes and enforces a
/// bounded maximum receive message size and ping timeout.
pub struct NativeWsConn {
  conn : @std_ws.Conn
  priv send_sem : @async.Semaphore
  priv mut write_poisoned : Bool
  priv max_message_bytes : Int64
  priv ping_timeout_ms : Int32
}

///|
fn NativeWsConn::wrap(
  conn : @std_ws.Conn,
  max_message_bytes~ : Int64 = 16_777_216L,
  ping_timeout_ms~ : Int32 = 5_000,
) -> NativeWsConn {
  {
    conn,
    send_sem: @async.Semaphore::Semaphore(1),
    write_poisoned: false,
    max_message_bytes,
    ping_timeout_ms,
  }
}

///|
async fn read_bounded_ws_message(
  conn : @std_ws.Conn,
  msg : @std_ws.Message,
  max_bytes : Int64,
) -> Bytes raise @http.WsError {
  let buf = @buffer.Buffer()
  let mut total : Int64 = 0L
  for ;; {
    let chunk_opt = msg.read() catch {
      err => raise @http.WsError::IoFailure("\{Repr(err)}")
    }
    match chunk_opt {
      Some(chunk) => {
        total += chunk.length().to_int64()
        if max_bytes > 0L && total > max_bytes {
          // Close the underlying connection so subsequent recv() cannot call msg.drop_all()
          // and drain an unbounded multi-GB payload from the wire.
          conn.close()
          raise @http.WsError::ProtocolFailure(
            "WebSocket message exceeds max_message_bytes (\{max_bytes})",
          )
        }
        buf.write_bytesview(chunk[:])
      }
      None => break
    }
  }
  buf.to_bytes()
}

///|
pub type NativeWsHandler = async (NativeWsConn) -> Unit

///|
fn ws_close_to_std(c : @http.WsCloseCode) -> @std_ws.CloseCode {
  match c {
    Normal => @std_ws.CloseCode::Normal
    GoingAway => @std_ws.CloseCode::GoingAway
    ProtocolError => @std_ws.CloseCode::ProtocolError
    UnsupportedData => @std_ws.CloseCode::UnsupportedData
    InvalidPayload => @std_ws.CloseCode::InvalidFramePayload
    PolicyViolation => @std_ws.CloseCode::PolicyViolation
    MessageTooBig => @std_ws.CloseCode::MessageTooBig
    InternalError => @std_ws.CloseCode::InternalError
    Custom(code) => @std_ws.CloseCode::Other(code.to_uint16())
    @http.WsCloseCode::.. => @std_ws.CloseCode::Other(c.code().to_uint16())
  }
}

///|
fn std_close_to_ws(c : @std_ws.CloseCode) -> @http.WsCloseCode {
  match c {
    Normal => @http.WsCloseCode::Normal
    GoingAway => @http.WsCloseCode::GoingAway
    ProtocolError => @http.WsCloseCode::ProtocolError
    UnsupportedData => @http.WsCloseCode::UnsupportedData
    InvalidFramePayload => @http.WsCloseCode::InvalidPayload
    PolicyViolation => @http.WsCloseCode::PolicyViolation
    MessageTooBig => @http.WsCloseCode::MessageTooBig
    InternalError => @http.WsCloseCode::InternalError
    Abnormal => @http.WsCloseCode::Custom(1006)
    MissingExtension => @http.WsCloseCode::Custom(1010)
    Other(code) => @http.WsCloseCode::Custom(code.to_int())
  }
}

///|
pub async fn NativeWsConn::recv(
  self : NativeWsConn,
) -> @http.WsMessage? raise @http.WsError {
  try self.conn.recv() catch {
    @std_ws.WebSocketError::ConnectionClosed(code, reason) =>
      Some(
        @http.WsMessage::Close(
          code=std_close_to_ws(code),
          reason=reason.unwrap_or(""),
        ),
      )
    @std_ws.WebSocketError::ProtocolError(msg) =>
      raise @http.WsError::ProtocolFailure(msg)
    err => raise @http.WsError::IoFailure("\{Repr(err)}")
  } noraise {
    msg =>
      match msg.kind {
        @std_ws.MessageKind::Text => {
          let raw = read_bounded_ws_message(
            self.conn,
            msg,
            self.max_message_bytes,
          )
          let txt = @utf8.decode(raw[:]) catch {
            _ =>
              raise @http.WsError::ProtocolFailure("invalid UTF-8 text frame")
          }
          Some(@http.WsMessage::Text(txt))
        }
        @std_ws.MessageKind::Binary => {
          let raw = read_bounded_ws_message(
            self.conn,
            msg,
            self.max_message_bytes,
          )
          Some(@http.WsMessage::Binary(raw))
        }
      }
  }
}

///|
pub async fn NativeWsConn::send(
  self : NativeWsConn,
  msg : @http.WsMessage,
) -> Unit raise @http.WsError {
  match msg {
    @http.WsMessage::Ping(b) => {
      if b.length() > 125 {
        raise @http.WsError::ProtocolFailure(
          "WebSocket ping payload exceeds 125 bytes",
        )
      }
      // Stdlib Conn::ping synchronizes via its own write_lock without touching write_opcode,
      // so it must not hold send_sem across the pong wait (prevents starving concurrent sends).
      try {
        if self.ping_timeout_ms > 0 {
          @async.with_timeout(self.ping_timeout_ms, () => {
            self.conn.ping(msg=b[:])
          }) catch {
            @async.TimeoutError =>
              raise @http.WsError::IoFailure("websocket ping timed out")
            err => raise err
          }
        } else {
          self.conn.ping(msg=b[:])
        }
      } catch {
        @http.WsError::ProtocolFailure(m) =>
          raise @http.WsError::ProtocolFailure(m)
        @http.WsError::IoFailure(m) => raise @http.WsError::IoFailure(m)
        err => raise @http.WsError::IoFailure("\{Repr(err)}")
      }
    }
    @http.WsMessage::Pong(_) => ()
    @http.WsMessage::Close(code~, reason~) =>
      self.conn.send_close(code=ws_close_to_std(code), reason~) catch {
        err => raise @http.WsError::IoFailure("\{Repr(err)}")
      }
    @http.WsMessage::Text(t) => {
      self.send_sem.acquire()
      defer self.send_sem.release()
      if self.write_poisoned {
        raise @http.WsError::IoFailure(
          "websocket writer is poisoned after prior failure or cancellation",
        )
      }
      // Stdlib Conn::send_text sets write_opcode without defer cleanup; if a write fails
      // or is cancelled mid-message, the next send would abort() the process unless poisoned+closed.
      let mut completed = false
      defer (if !completed {
        self.write_poisoned = true
        self.conn.close()
      })
      self.conn.send_text(t) catch {
        err => raise @http.WsError::IoFailure("\{Repr(err)}")
      }
      completed = true
    }
    @http.WsMessage::Binary(b) => {
      self.send_sem.acquire()
      defer self.send_sem.release()
      if self.write_poisoned {
        raise @http.WsError::IoFailure(
          "websocket writer is poisoned after prior failure or cancellation",
        )
      }
      let mut completed = false
      defer (if !completed {
        self.write_poisoned = true
        self.conn.close()
      })
      self.conn.send_binary(b[:]) catch {
        err => raise @http.WsError::IoFailure("\{Repr(err)}")
      }
      completed = true
    }
    @http.WsMessage::.. => ()
  }
}

///|
pub fn NativeWsConn::close(self : NativeWsConn) -> Unit {
  self.conn.close()
}

///|
pub impl @runtime.WsPeer for NativeWsConn with fn recv(self) -> @http.WsMessage? raise @http.WsError {
  NativeWsConn::recv(self)
}

///|
pub impl @runtime.WsPeer for NativeWsConn with fn send(self, msg) -> Unit raise @http.WsError {
  NativeWsConn::send(self, msg)
}

///|
pub impl @runtime.WsPeer for NativeWsConn with fn close(self, code?, reason?) -> Unit {
  try {
    match code {
      Some(c) =>
        self.conn.send_close(
          code=ws_close_to_std(c),
          reason=reason.unwrap_or(""),
        )
      None => ()
    }
  } catch {
    _ => ()
  }
  self.conn.close()
}

///|
fn request_path_only(raw_path : String) -> String {
  match raw_path.find("?") {
    Some(idx) => raw_path[:idx].to_owned()
    None => raw_path
  }
}

///|
fn is_ws_upgrade_request(req_hdr : @std_http.RequestHeader) -> Bool {
  match req_hdr.headers.get(@std_http.CaseInsensitiveString("upgrade")) {
    Some(v) => v.to_lower() == "websocket"
    None => false
  }
}

///|
async fn handle_ws_upgrade(
  conn : @std_http.ServerConnection,
  req_hdr : @std_http.RequestHeader,
  handler : NativeWsHandler,
  max_message_bytes~ : Int64 = 16_777_216L,
) -> Unit {
  let ws = @std_ws.Conn::from_http_server(req_hdr, conn)
  let wrapped = NativeWsConn::wrap(ws, max_message_bytes~)
  defer wrapped.close()
  handler(wrapped)
}
