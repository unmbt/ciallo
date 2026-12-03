///|
extern "js" fn js_connect_ws_and_exchange(
  url : String,
  send_msg : String,
) -> @js_async.Promise[FixedArray[String]] =
  #| (url, sendMsg) => new Promise((resolve, reject) => {
  #|   const ws = new WebSocket(url);
  #|   const received = [];
  #|   const timer = setTimeout(() => {
  #|     try { ws.close(); } catch (_) {}
  #|     reject(new Error("WebSocket client test timeout"));
  #|   }, 5000);
  #|   ws.addEventListener("open", () => { ws.send(sendMsg); });
  #|   ws.addEventListener("message", (ev) => {
  #|     received.push(String(ev.data));
  #|     if (received.length >= 2) {
  #|       clearTimeout(timer);
  #|       ws.close();
  #|       resolve(received);
  #|     }
  #|   });
  #|   ws.addEventListener("error", (err) => {
  #|     clearTimeout(timer);
  #|     reject(err);
  #|   });
  #| })

///|
async test "App::ws upgrades over Node/Bun serve() with route params and auth guard" {
  let app = @core.App::App()
    .on_before_handle(ctx => {
      if ctx.query("token") != Some("ok") {
        raise @core.HttpError::Unauthorized("denied", loc=None)
      }
      None
    })
    .ws("/chat/:room", (ctx, peer) => {
      let room = ctx.param("room").unwrap_or("none")
      peer.send(@http.WsMessage::Text("welcome:\{room}")) catch {
        _ => return
      }
      match (peer.recv() catch { _ => None }) {
        Some(@http.WsMessage::Text(txt)) =>
          peer.send(@http.WsMessage::Text("\{room}->\{txt}")) catch {
            _ => ()
          }
        _ => ()
      }
    })

  let srv = @ciallo_js.serve(app, host="127.0.0.1", port=0)
  defer @async.protect_from_cancel(() => srv.close())

  // 1. Unauthorized HTTP request blocked with 401
  let client = @ciallo_js.fetch_http_client(timeout_ms=5000)
  let r401 = @runtime.HttpClient::send(
    client,
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://127.0.0.1:\{srv.port()}/chat/general",
    ),
  )
  inspect(r401.status, content="401")

  // 2. Authorized WebSocket upgrade receives :room param and echoes messages
  let msgs = js_connect_ws_and_exchange(
    "ws://127.0.0.1:\{srv.port()}/chat/general?token=ok",
    "hello-ws",
  ).wait()
  inspect(msgs.length(), content="2")
  inspect(msgs[0], content="welcome:general")
  inspect(msgs[1], content="general->hello-ws")
}
