///|
async test "App::ws enforces BeforeHandle auth guard and passes route params on native server" {
  let app = @core.App::App()
    .on_before_handle(ctx => {
      if ctx.query("token") != Some("secret") {
        raise @core.HttpError::Unauthorized("missing ws token", loc=None)
      }
      None
    })
    .ws("/rooms/:room_id", (ctx, peer) => {
      let room = ctx.param("room_id").unwrap_or("unknown")
      peer.send(@http.WsMessage::Text("joined:\{room}")) catch {
        _ => return
      }
      match (peer.recv() catch { _ => None }) {
        Some(@http.WsMessage::Text(msg)) =>
          peer.send(@http.WsMessage::Text("\{room}:\{msg}")) catch {
            _ => ()
          }
        _ => ()
      }
    })

  let ready_port : Ref[Int32] = { val: 0, }
  let ready_cond = @async.Cond::Cond()

  @async.with_task_group(group => {
    let server_task = group.spawn(() => {
      @ciallo_native.serve(
        app,
        options=@ciallo_native.NativeServerOptions::NativeServerOptions(
          host="127.0.0.1",
          port=0,
          install_signal_handlers=false,
          shutdown_timeout_ms=1000,
        ),
        on_listen=p => {
          ready_port.val = p
          ready_cond.broadcast()
        },
      )
    })
    while ready_port.val == 0 {
      ready_cond.wait()
    }
    let base = "http://127.0.0.1:\{ready_port.val}"
    let client = @ciallo_native.native_http_client(timeout_ms=5000)

    // 1. Unauthorized HTTP/WS handshake is rejected with RFC 9457 401 before upgrade
    let unauth_headers = @http.Headers::Headers()
    unauth_headers.set("upgrade", "websocket")
    let r_unauth = @runtime.HttpClient::send(
      client,
      @http.Request::Request(
        meth=@http.Method::Get,
        url="\{base}/rooms/lobby",
        headers=unauth_headers,
      ),
    )
    inspect(r_unauth.status, content="401")

    // 2. Authorized non-upgrade request gets 426 Upgrade Required
    let r_426 = @runtime.HttpClient::send(
      client,
      @http.Request::Request(
        meth=@http.Method::Get,
        url="\{base}/rooms/lobby?token=secret",
      ),
    )
    inspect(r_426.status, content="426")

    // 3. Authorized real WebSocket upgrade succeeds and receives :room_id param
    let ws = @std_ws.Conn::connect(
      "ws://127.0.0.1:\{ready_port.val}/rooms/alpha?token=secret",
    )
    defer ws.close()
    let m1 = ws.recv()
    inspect(@utf8.decode(m1.read_all()[:]), content="joined:alpha")
    ws.send_text("ping")
    let m2 = ws.recv()
    inspect(@utf8.decode(m2.read_all()[:]), content="alpha:ping")

    server_task.cancel()
  })
}
