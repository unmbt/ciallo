///|
#external
pub type JsWebSocket

///|
extern "js" fn js_is_ws_upgrade(req : JsRequest) -> Bool =
  #| (req) => {
  #|   const up = req.headers && req.headers.get ? req.headers.get("upgrade") : null;
  #|   return typeof up === "string" && up.toLowerCase() === "websocket";
  #| }

///|
extern "js" fn js_req_pathname(req : JsRequest) -> String =
  #| (req) => {
  #|   try { return new URL(req.url).pathname; } catch { return "/"; }
  #| }

///|
extern "js" fn js_create_ws_pair() -> FixedArray[JsWebSocket] =
  #| () => {
  #|   const pair = new WebSocketPair();
  #|   return [pair[0], pair[1]];
  #| }

///|
extern "js" fn js_ws_accept(ws : JsWebSocket) -> Unit =
  #| (ws) => { if (typeof ws.accept === "function") ws.accept(); }

///|
extern "js" fn js_ws_send_text(ws : JsWebSocket, text : String) -> Unit =
  #| (ws, text) => { ws.send(text); }

///|
extern "js" fn js_ws_send_bytes(ws : JsWebSocket, data : Bytes) -> Unit =
  #| (ws, data) => { ws.send(data); }

///|
extern "js" fn js_ws_send_ping(ws : JsWebSocket, data : Bytes) -> Unit =
  #| (ws, data) => { if (typeof ws.__cialloPing === "function") ws.__cialloPing(data); }

///|
extern "js" fn js_ws_send_pong(ws : JsWebSocket, data : Bytes) -> Unit =
  #| (ws, data) => { if (typeof ws.__cialloPong === "function") ws.__cialloPong(data); }

///|
extern "js" fn js_ws_close(
  ws : JsWebSocket,
  code : Int32,
  reason : String,
) -> Unit =
  #| (ws, code, reason) => { ws.close(code, reason); }

///|
extern "js" fn js_ws_on_message(
  ws : JsWebSocket,
  on_text : (String) -> Unit,
  on_binary : (Bytes) -> Unit,
) -> Unit =
  #| (ws, onText, onBinary) => {
  #|   ws.addEventListener("message", (ev) => {
  #|     if (typeof ev.data === "string") {
  #|       onText(ev.data);
  #|     } else if (ev.data instanceof Uint8Array) {
  #|       onBinary(ev.data);
  #|     } else if (ev.data instanceof ArrayBuffer) {
  #|       onBinary(new Uint8Array(ev.data));
  #|     }
  #|   });
  #| }

///|
extern "js" fn js_ws_on_close(
  ws : JsWebSocket,
  on_close : (Int32, String) -> Unit,
) -> Unit =
  #| (ws, onClose) => {
  #|   ws.addEventListener("close", (ev) => {
  #|     onClose(ev.code || 1000, ev.reason || "");
  #|   });
  #| }

///|
extern "js" fn js_make_ws_upgrade_response(
  client : JsWebSocket,
  flat_headers : FixedArray[String],
) -> JsResponse =
  #| (client, flat) => {
  #|   const headers = new Headers();
  #|   for (let i = 0; i + 1 < flat.length; i += 2) {
  #|     const kl = String(flat[i]).toLowerCase();
  #|     if (kl === "upgrade" || kl === "connection" || kl === "sec-websocket-accept" || kl === "content-length" || kl === "transfer-encoding") continue;
  #|     headers.append(flat[i], flat[i + 1]);
  #|   }
  #|   return new Response(null, { status: 101, webSocket: client, headers });
  #| }

///|
/// Async `@runtime.WsPeer` adapter wrapping any JS WebSocket object (Cloudflare `WebSocketPair`,
/// Bun `ServerWebSocket`, or Node.js RFC 6455 upgrade socket wrapper).
pub struct JsWsPeer {
  priv ws : JsWebSocket
  priv inbox : @aqueue.Queue[@http.WsMessage?]
  priv mut closed : Bool
}

///|
extern "js" fn js_ws_has_pair() -> Bool =
  #| () => typeof globalThis.WebSocketPair === "function"

///|
extern "js" fn js_ws_attach_universal(
  ws : JsWebSocket,
  on_text : (String) -> Unit,
  on_binary : (Bytes) -> Unit,
  on_close : (Int32, String) -> Unit,
) -> Unit =
  #| (ws, onText, onBinary, onClose) => {
  #|   if (typeof ws.__cialloAttach === "function") {
  #|     ws.__cialloAttach(onText, onBinary, onClose);
  #|     return;
  #|   }
  #|   if (typeof ws.addEventListener === "function") {
  #|     ws.addEventListener("message", (ev) => {
  #|       if (typeof ev.data === "string") onText(ev.data);
  #|       else if (ev.data instanceof Uint8Array) onBinary(ev.data);
  #|       else if (ev.data instanceof ArrayBuffer) onBinary(new Uint8Array(ev.data));
  #|     });
  #|     ws.addEventListener("close", (ev) => {
  #|       onClose((ev && ev.code) || 1000, (ev && ev.reason) || "");
  #|     });
  #|   }
  #| }

///|
pub fn JsWsPeer::from_js_socket(ws : JsWebSocket) -> JsWsPeer {
  let inbox : @aqueue.Queue[@http.WsMessage?] = @aqueue.Queue::Queue(
    kind=Blocking(1024),
  )
  let peer : JsWsPeer = { ws, inbox, closed: false, }
  js_ws_attach_universal(
    ws,
    txt => {
      ignore(
        peer.inbox.try_put(Some(@http.WsMessage::Text(txt))) catch {
          _ => false
        },
      )
    },
    bin => {
      ignore(
        peer.inbox.try_put(Some(@http.WsMessage::Binary(bin))) catch {
          _ => false
        },
      )
    },
    (code, reason) => {
      peer.closed = true
      ignore(
        peer.inbox.try_put(
          Some(
            @http.WsMessage::Close(
              code=@http.WsCloseCode::from_code(code),
              reason~,
            ),
          ),
        ) catch {
          _ => false
        },
      )
      ignore(peer.inbox.try_put(None) catch { _ => false })
    },
  )
  peer
}

///|
pub impl @runtime.WsPeer for JsWsPeer with fn recv(self) -> @http.WsMessage? raise @http.WsError {
  self.inbox.get() catch {
    err => raise @http.WsError::IoFailure("JS WebSocket recv failed: \{err}")
  }
}

///|
pub impl @runtime.WsPeer for JsWsPeer with fn send(self, msg) -> Unit raise @http.WsError {
  if self.closed {
    raise @http.WsError::Closed(code=@http.WsCloseCode::Normal, reason="closed")
  }
  match msg {
    @http.WsMessage::Text(t) => js_ws_send_text(self.ws, t)
    @http.WsMessage::Binary(b) => js_ws_send_bytes(self.ws, b)
    @http.WsMessage::Ping(b) => js_ws_send_ping(self.ws, b)
    @http.WsMessage::Pong(b) => js_ws_send_pong(self.ws, b)
    @http.WsMessage::Close(code~, reason~) => {
      self.closed = true
      js_ws_close(self.ws, code.code(), reason)
    }
    @http.WsMessage::.. => ()
  }
}

///|
pub impl @runtime.WsPeer for JsWsPeer with fn close(self, code?, reason?) -> Unit {
  if !self.closed {
    self.closed = true
    let c = code.unwrap_or(@http.WsCloseCode::Normal)
    js_ws_close(self.ws, c.code(), reason.unwrap_or(""))
    ignore(self.inbox.try_put(None) catch { _ => false })
  }
}

///|
pub extend JsWsPeer with @runtime.WsPeer::{recv, send, close}

///|
extern "js" fn js_make_internal_ws_handoff_response(
  on_upgrade : (JsWebSocket) -> @js_async.Promise[Unit],
  flat_headers : FixedArray[String],
) -> JsResponse =
  #| (onUpgrade, flat) => {
  #|   const headers = new Headers();
  #|   for (let i = 0; i + 1 < flat.length; i += 2) {
  #|     headers.append(flat[i], flat[i + 1]);
  #|   }
  #|   const resp = new Response(null, { status: 200, headers });
  #|   resp.__cialloWsUpgrade = onUpgrade;
  #|   return resp;
  #| }

///|
/// Cloudflare Workers / Edge WebSocket session wrapping the server end of `WebSocketPair`.
pub struct JsWsSession {
  ws : JsWebSocket
}

///|
pub fn JsWsSession::send(self : JsWsSession, msg : @http.WsMessage) -> Unit {
  match msg {
    @http.WsMessage::Text(t) => js_ws_send_text(self.ws, t)
    @http.WsMessage::Binary(b) => js_ws_send_bytes(self.ws, b)
    @http.WsMessage::Ping(b) => js_ws_send_ping(self.ws, b)
    @http.WsMessage::Pong(b) => js_ws_send_pong(self.ws, b)
    @http.WsMessage::Close(code~, reason~) =>
      js_ws_close(self.ws, code.code(), reason)
    @http.WsMessage::.. => ()
  }
}

///|
pub fn JsWsSession::close(
  self : JsWsSession,
  code~ : @http.WsCloseCode = @http.WsCloseCode::Normal,
  reason~ : String = "",
) -> Unit {
  js_ws_close(self.ws, code.code(), reason)
}

///|
pub(all) struct JsWsHandler {
  on_open : (JsWsSession) -> Unit
  on_message : (JsWsSession, @http.WsMessage) -> Unit
  on_close : (JsWsSession, @http.WsCloseCode, String) -> Unit
}

///|
pub fn JsWsHandler::JsWsHandler(
  on_open~ : (JsWsSession) -> Unit = _ => (),
  on_message~ : (JsWsSession, @http.WsMessage) -> Unit,
  on_close~ : (JsWsSession, @http.WsCloseCode, String) -> Unit = (_, _, _) => (),
) -> JsWsHandler {
  { on_open, on_message, on_close, }
}

///|
/// Creates a Fetch handler supporting both HTTP routes on `app` and first-class
/// Cloudflare Workers `WebSocketPair` upgrades for paths registered in `ws_routes`.
pub fn to_fetch_handler_with_ws(
  app : @core.App,
  ws_routes~ : Map[String, JsWsHandler],
  env_mapper? : (JsEnv) -> @runtime.Env,
  trust_proxy~ : Bool = false,
  proxy_header_strategy~ : ProxyHeaderStrategy = ProxyHeaderStrategy::XForwardedOnly,
  trusted_proxy_cidrs~ : Array[String] = [],
  trusted_proxy_hops~ : Int32 = 1,
  real_ip_header? : String,
) -> (JsRequest, JsEnv, JsExecutionContext) -> @js_async.Promise[JsResponse] {
  let http_handler = to_fetch_handler(
    app,
    env_mapper?,
    trust_proxy~,
    proxy_header_strategy~,
    trusted_proxy_cidrs~,
    trusted_proxy_hops~,
    real_ip_header?,
  )
  (js_req, js_env, js_ctx) => {
    if js_is_ws_upgrade(js_req) {
      let path = js_req_pathname(js_req)
      match ws_routes.get(path) {
        Some(ws_handler) =>
          return @js_async.Promise::from_async(() => {
            let pair = js_create_ws_pair()
            let client = pair[0]
            let server = pair[1]
            js_ws_accept(server)
            let session : JsWsSession = { ws: server, }
            js_ws_on_message(
              server,
              txt => {
                (ws_handler.on_message)(session, @http.WsMessage::Text(txt))
              },
              bin => {
                (ws_handler.on_message)(session, @http.WsMessage::Binary(bin))
              },
            )
            js_ws_on_close(server, (code, reason) => {
              (ws_handler.on_close)(
                session,
                @http.WsCloseCode::from_code(code),
                reason,
              )
            })
            (ws_handler.on_open)(session)
            js_make_ws_upgrade_response(client, FixedArray::make(0, ""))
          })
        None => ()
      }
    }
    http_handler(js_req, js_env, js_ctx)
  }
}
