///|
/// Strongly-typed WebSocket peer wrapper (`App::ws_typed`) and bounded room/topic broadcast hub (`WsHub`).

///|
/// Typed WebSocket peer that automatically validates inbound JSON text frames against `InMsg`'s
/// `CompiledSchema` and normalizes/redacts outbound `OutMsg` payloads via `CompiledSchema::normalize`.
pub struct TypedWsPeer[InMsg, OutMsg] {
  priv raw : &@runtime.WsPeer
  priv in_schema : @schema.CompiledSchema
  priv out_schema : @schema.CompiledSchema
  priv decode_in : (Json) -> InMsg raise
  priv encode_out : (OutMsg) -> Json
  priv max_message_bytes : Int32
  priv close_on_invalid : Bool
}

///|
pub fn[InMsg, OutMsg] TypedWsPeer::raw(
  self : TypedWsPeer[InMsg, OutMsg],
) -> &@runtime.WsPeer {
  self.raw
}

///|
/// Truncates a WebSocket close reason to at most `max_bytes` UTF-8 bytes (RFC 6455 §5.5 caps at 123)
/// without splitting any multi-byte UTF-8 codepoint.
fn truncate_ws_close_reason(
  reason : String,
  max_bytes~ : Int32 = 123,
) -> String {
  if max_bytes <= 0 {
    return ""
  }
  let encoded = @utf8.encode(reason)
  if encoded.length() <= max_bytes {
    return reason
  }
  let sb = StringBuilder()
  let mut used : Int32 = 0
  for ch in reason {
    let cp = ch.to_int()
    let ch_bytes : Int32 = if cp <= 0x7F {
      1
    } else if cp <= 0x7FF {
      2
    } else if cp <= 0xFFFF {
      3
    } else {
      4
    }
    if used + ch_bytes > max_bytes {
      break
    }
    sb.write_char(ch)
    used = used + ch_bytes
  }
  sb.to_string()
}

///|
pub async fn[InMsg, OutMsg] TypedWsPeer::recv(
  self : TypedWsPeer[InMsg, OutMsg],
) -> InMsg? raise @http.WsError {
  for ;; {
    let msg_opt = self.raw.recv()
    match msg_opt {
      None => return None
      Some(@http.WsMessage::Close(..)) => return None
      Some(@http.WsMessage::Ping(payload)) => {
        self.raw.send(@http.WsMessage::Pong(payload)) catch {
          _ => ()
        }
        continue
      }
      Some(@http.WsMessage::Pong(_)) => continue
      Some(@http.WsMessage::Binary(_)) => {
        let reason = "typed WebSocket expects JSON text frames"
        if self.close_on_invalid {
          self.raw.close(
            code=@http.WsCloseCode::UnsupportedData,
            reason=truncate_ws_close_reason(reason),
          ) catch {
            _ => ()
          }
        }
        raise @http.WsError::ProtocolFailure(reason)
      }
      Some(@http.WsMessage::Text(raw_text)) => {
        if self.max_message_bytes > 0 &&
          @utf8.encode(raw_text).length() > self.max_message_bytes {
          let reason = "WebSocket message exceeds max_message_bytes (\{self.max_message_bytes})"
          if self.close_on_invalid {
            self.raw.close(
              code=@http.WsCloseCode::MessageTooBig,
              reason=truncate_ws_close_reason(reason),
            ) catch {
              _ => ()
            }
          }
          raise @http.WsError::ProtocolFailure(reason)
        }
        let parsed = @json.parse(raw_text) catch {
          err => {
            let reason = "invalid JSON payload: \{err}"
            if self.close_on_invalid {
              self.raw.close(
                code=@http.WsCloseCode::InvalidPayload,
                reason=truncate_ws_close_reason(reason),
              ) catch {
                _ => ()
              }
            }
            raise @http.WsError::ProtocolFailure(reason)
          }
        }
        let issues = self.in_schema.validate(parsed)
        if !issues.is_empty() {
          let reason = "WebSocket schema validation failed: \{issues[0].path}: \{issues[0].message}"
          if self.close_on_invalid {
            self.raw.close(
              code=@http.WsCloseCode::InvalidPayload,
              reason=truncate_ws_close_reason(reason),
            ) catch {
              _ => ()
            }
          }
          raise @http.WsError::ProtocolFailure(reason)
        }
        let decoded : InMsg = (self.decode_in)(parsed) catch {
          err => {
            let reason = "WebSocket JSON decode failed: \{err}"
            if self.close_on_invalid {
              self.raw.close(
                code=@http.WsCloseCode::InvalidPayload,
                reason=truncate_ws_close_reason(reason),
              ) catch {
                _ => ()
              }
            }
            raise @http.WsError::ProtocolFailure(reason)
          }
        }
        return Some(decoded)
      }
      Some(@http.WsMessage::..) => continue
    }
  }
}

///|
pub async fn[InMsg, OutMsg] TypedWsPeer::send(
  self : TypedWsPeer[InMsg, OutMsg],
  msg : OutMsg,
) -> Unit raise @http.WsError {
  let raw_json = (self.encode_out)(msg)
  let sanitized = self.out_schema.normalize(raw_json)
  self.raw.send(@http.WsMessage::Text(sanitized.stringify()))
}

///|
pub async fn[InMsg, OutMsg] TypedWsPeer::close(
  self : TypedWsPeer[InMsg, OutMsg],
  code~ : @http.WsCloseCode = @http.WsCloseCode::Normal,
  reason~ : String = "",
) -> Unit {
  self.raw.close(code~, reason~)
}

///|
/// Registers a strongly-typed WebSocket route on `path`.
/// Precompiles `InMsg` and `OutMsg` schemas once at registration time, validates inbound JSON text
/// messages against `InMsg`, and strips sensitive/undeclared fields on outbound `OutMsg` frames.
pub fn[
  InMsg : @schema.Schema + @json.FromJson,
  OutMsg : @schema.Schema + ToJson,
] App::ws_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  max_message_bytes~ : Int32 = 1_048_576,
  close_on_invalid~ : Bool = true,
  handler : async (Context, TypedWsPeer[InMsg, OutMsg]) -> Unit,
) -> App raise AppBuildError {
  let in_schema = @schema.CompiledSchema::compile(
    @schema.schema_of((None : InMsg?)),
  )
  let out_schema = @schema.CompiledSchema::compile(
    @schema.schema_of((None : OutMsg?)),
  )
  let decode_in : (Json) -> InMsg raise = j => @json.from_json(j)
  let encode_out : (OutMsg) -> Json = m => @json.ToJson::to_json(m)
  let eff_max = if max_message_bytes < 0 { 0 } else { max_message_bytes }
  self.ws(path, options~, (ctx, raw) => {
    let typed : TypedWsPeer[InMsg, OutMsg] = {
      raw,
      in_schema,
      out_schema,
      decode_in,
      encode_out,
      max_message_bytes: eff_max,
      close_on_invalid,
    }
    handler(ctx, typed)
  })
}

///|
priv struct WsHubClient {
  id : Int64
  peer : &@runtime.WsPeer
  queue : @aqueue.Queue[@http.WsMessage]
  rooms : Map[String, Bool]
  mut closed : Bool
  mut evict_reason : String?
}

///|
/// Room/topic WebSocket broadcast hub with per-connection bounded outbound queues
/// and automatic slow-consumer eviction on queue overflow or send timeout (anti-OOM).
pub struct WsHub {
  max_queue_size : Int32
  send_timeout_ms : Int32
  priv mut next_conn_id : Int64
  priv conns : Map[Int64, WsHubClient]
  priv rooms : Map[String, Map[Int64, Bool]]
}

///|
/// Handle for a WebSocket connection registered in a `WsHub`.
pub struct WsHubConn {
  id : Int64
  priv hub : WsHub
  priv client : WsHubClient
}

///|
pub fn WsHub::WsHub(
  max_queue_size~ : Int32 = 64,
  send_timeout_ms~ : Int32 = 5000,
) -> WsHub {
  {
    max_queue_size: if max_queue_size <= 0 {
      1
    } else {
      max_queue_size
    },
    send_timeout_ms: if send_timeout_ms < 0 {
      0
    } else {
      send_timeout_ms
    },
    next_conn_id: 1L,
    conns: Map([]),
    rooms: Map([]),
  }
}

///|
/// Registers a peer with its own bounded outbound send queue.
/// Pair with `conn.run_writer()` in a background task to pump queued frames to `peer.send`.
pub fn WsHub::register(self : WsHub, peer : &@runtime.WsPeer) -> WsHubConn {
  let id = self.next_conn_id
  self.next_conn_id = id + 1L
  let queue : @aqueue.Queue[@http.WsMessage] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Blocking(self.max_queue_size),
  )
  let client : WsHubClient = {
    id,
    peer,
    queue,
    rooms: Map([]),
    closed: false,
    evict_reason: None,
  }
  self.conns[id] = client
  { id, hub: self, client, }
}

///|
fn WsHub::remove_client_internal(
  self : WsHub,
  client : WsHubClient,
  evict_reason~ : String? = None,
) -> Unit {
  if !client.closed {
    client.closed = true
    match evict_reason {
      Some(r) => client.evict_reason = Some(r)
      None => ()
    }
  }
  let joined : Array[String] = []
  client.rooms.each((room, _) => joined.push(room))
  for room in joined {
    client.rooms.remove(room)
    match self.rooms.get(room) {
      Some(members) => {
        members.remove(client.id)
        if members.is_empty() {
          self.rooms.remove(room)
        }
      }
      None => ()
    }
  }
  self.conns.remove(client.id)
  client.queue.close(clear=true)
}

///|
/// Adds `conn` to `room` (no-op if `conn` does not belong to `self` or is already closed/evicted).
pub fn WsHub::join(self : WsHub, conn : WsHubConn, room : StringView) -> Unit {
  if !physical_equal(self, conn.hub) ||
    conn.client.closed ||
    !self.conns.contains(conn.id) {
    return
  }
  let r = room.to_owned()
  match self.rooms.get(r) {
    Some(members) => members[conn.id] = true
    None => self.rooms[r] = Map([(conn.id, true)])
  }
  conn.client.rooms[r] = true
}

///|
/// Removes `conn` from `room` and prunes empty rooms.
pub fn WsHub::leave(self : WsHub, conn : WsHubConn, room : StringView) -> Unit {
  if !physical_equal(self, conn.hub) {
    return
  }
  let r = room.to_owned()
  conn.client.rooms.remove(r)
  match self.rooms.get(r) {
    Some(members) => {
      members.remove(conn.id)
      if members.is_empty() {
        self.rooms.remove(r)
      }
    }
    None => ()
  }
}

///|
/// Unregisters `conn` from the hub and all joined rooms and closes its outbound queue.
pub fn WsHub::unregister(self : WsHub, conn : WsHubConn) -> Unit {
  if !physical_equal(self, conn.hub) {
    return
  }
  self.remove_client_internal(conn.client)
}

///|
pub fn WsHubConn::join(self : WsHubConn, room : StringView) -> Unit {
  self.hub.join(self, room)
}

///|
pub fn WsHubConn::leave(self : WsHubConn, room : StringView) -> Unit {
  self.hub.leave(self, room)
}

///|
pub fn WsHubConn::unregister(self : WsHubConn) -> Unit {
  self.hub.unregister(self)
}

///|
pub fn WsHubConn::is_closed(self : WsHubConn) -> Bool {
  self.client.closed
}

///|
pub fn WsHub::room_size(self : WsHub, room : StringView) -> Int32 {
  match self.rooms.get(room.to_owned()) {
    Some(members) => members.length()
    None => 0
  }
}

///|
pub fn WsHub::connection_count(self : WsHub) -> Int32 {
  self.conns.length()
}

///|
fn WsHub::enqueue_or_evict(
  self : WsHub,
  client : WsHubClient,
  msg : @http.WsMessage,
) -> Bool {
  if client.closed {
    self.remove_client_internal(client)
    return false
  }
  let ok = client.queue.try_put(msg) catch { _ => false }
  if ok {
    true
  } else {
    self.remove_client_internal(
      client,
      evict_reason=Some("slow_consumer_backpressure"),
    )
    false
  }
}

///|
/// Enqueues `msg` to a single connection by `conn_id`; evicts the connection if its queue is full.
pub fn WsHub::send_to(
  self : WsHub,
  conn_id : Int64,
  msg : @http.WsMessage,
) -> Bool {
  match self.conns.get(conn_id) {
    Some(client) => self.enqueue_or_evict(client, msg)
    None => false
  }
}

///|
/// Non-blocking broadcast of `msg` to all connections in `room` (optionally excluding `exclude_id`).
/// Any connection whose bounded outbound queue is full is evicted immediately to prevent OOM.
/// Returns the number of connections to which `msg` was successfully queued.
pub fn WsHub::broadcast(
  self : WsHub,
  room : StringView,
  msg : @http.WsMessage,
  exclude_id? : Int64,
) -> Int32 {
  let members = match self.rooms.get(room.to_owned()) {
    Some(m) => m
    None => return 0
  }
  let snapshot : Array[Int64] = []
  members.each((id, _) => snapshot.push(id))
  let mut delivered : Int32 = 0
  for id in snapshot {
    match exclude_id {
      Some(ex) if ex == id => continue
      _ => ()
    }
    match self.conns.get(id) {
      Some(client) =>
        if self.enqueue_or_evict(client, msg) {
          delivered = delivered + 1
        }
      None => ()
    }
  }
  delivered
}

///|
pub fn WsHub::broadcast_text(
  self : WsHub,
  room : StringView,
  text : StringView,
  exclude_id? : Int64,
) -> Int32 {
  self.broadcast(room, @http.WsMessage::Text(text.to_owned()), exclude_id?)
}

///|
/// Normalizes/redacts `msg` via cached `CompiledSchema::normalize` once and broadcasts the resulting
/// JSON text frame to all connections in `room`. Skips serialization if `room` has no recipients.
pub fn[T : @schema.Schema + ToJson] WsHub::broadcast_typed(
  self : WsHub,
  room : StringView,
  msg : T,
  exclude_id? : Int64,
) -> Int32 {
  let members = match self.rooms.get(room.to_owned()) {
    Some(m) if !m.is_empty() => m
    _ => return 0
  }
  let mut has_recipient = false
  members.each((id, _) => {
    match exclude_id {
      Some(ex) if ex == id => ()
      _ => has_recipient = true
    }
  })
  if !has_recipient {
    return 0
  }
  let compiled = @schema.CompiledSchema::compile_cached(
    @schema.schema_of((None : T?)),
  )
  let sanitized = compiled.normalize(@json.ToJson::to_json(msg))
  self.broadcast(
    room,
    @http.WsMessage::Text(sanitized.stringify()),
    exclude_id?,
  )
}

///|
/// Pumps queued outbound messages for `self` onto its underlying `WsPeer`.
/// Automatically evicts and closes the peer with `1008 PolicyViolation` (under a bounded
/// unshielded child-task timeout so stalled sockets cannot hang shutdown) if a send times out
/// (`send_timeout_ms`) or if the connection was evicted due to outbound queue backpressure.
pub async fn WsHubConn::run_writer(self : WsHubConn) -> Unit {
  let client = self.client
  let timeout_ms = self.hub.send_timeout_ms
  defer self.hub.remove_client_internal(client)
  for ;; {
    let msg = client.queue.get() catch { _ => break }
    let send_ok = if timeout_ms > 0 {
      let res = @async.with_timeout_opt(timeout_ms, () => client.peer.send(msg)) catch {
        @http.WsError::Closed(..)
        | @http.WsError::ProtocolFailure(_)
        | @http.WsError::IoFailure(_) => {
          client.evict_reason = Some("send_failed")
          break
        }
        _ => break
      }
      match res {
        Some(_) => true
        None => {
          client.evict_reason = Some("slow_consumer_timeout")
          false
        }
      }
    } else {
      client.peer.send(msg) catch {
        @http.WsError::Closed(..)
        | @http.WsError::ProtocolFailure(_)
        | @http.WsError::IoFailure(_)
        | @http.WsError::.. => {
          client.evict_reason = Some("send_failed")
          break
        }
      }
      true
    }
    if !send_ok {
      self.hub.remove_client_internal(
        client,
        evict_reason=Some("slow_consumer_timeout"),
      )
      break
    }
  }
  match client.evict_reason {
    Some(reason) => {
      let safe_reason = truncate_ws_close_reason(reason)
      let close_budget = if timeout_ms > 0 { timeout_ms } else { 1000 }
      // Per AGENTS.md iron rule #3: spawn a fresh unshielded child coroutine inside
      // `protect_from_cancel` so `with_timeout_opt` is not shielded and stalled sockets cannot hang.
      @async.protect_from_cancel(() => {
        @async.with_task_group(g => {
          g.spawn_bg(() => {
            ignore(
              @async.with_timeout_opt(close_budget, () => {
                client.peer.close(
                  code=@http.WsCloseCode::PolicyViolation,
                  reason=safe_reason,
                )
              }) catch {
                _ => None
              },
            )
          })
        })
      }) catch {
        _ => ()
      }
    }
    None => ()
  }
}
