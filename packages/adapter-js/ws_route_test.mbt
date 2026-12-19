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

  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(host="127.0.0.1", port=0),
  )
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

///|
extern "js" fn js_raw_ws_probe(
  port : Int32,
  path : String,
  send_invalid_utf8 : Bool,
) -> @js_async.Promise[String] =
  #| async (port, path, sendInvalidUtf8) => {
  #|   const net = await import("node:net");
  #|   return await new Promise((resolve, reject) => {
  #|     const sock = net.createConnection({ host: "127.0.0.1", port });
  #|     const timer = setTimeout(() => {
  #|       try { sock.destroy(); } catch (_) {}
  #|       reject(new Error("raw ws probe timeout"));
  #|     }, 5000);
  #|     let raw = Buffer.alloc(0);
  #|     let upgraded = false;
  #|     let hdrText = "";
  #|     const finish = (res) => {
  #|       clearTimeout(timer);
  #|       try { sock.destroy(); } catch (_) {}
  #|       resolve(res);
  #|     };
  #|     sock.on("connect", () => {
  #|       sock.write(
  #|         `GET ${path} HTTP/1.1\r\n` +
  #|         `Host: 127.0.0.1:${port}\r\n` +
  #|         `Upgrade: websocket\r\n` +
  #|         `Connection: Upgrade\r\n` +
  #|         `Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n` +
  #|         `Sec-WebSocket-Version: 13\r\n\r\n`
  #|       );
  #|     });
  #|     sock.on("data", (chunk) => {
  #|       raw = Buffer.concat([raw, chunk]);
  #|       if (!upgraded) {
  #|         const sep = raw.indexOf("\r\n\r\n");
  #|         if (sep < 0) return;
  #|         hdrText = raw.subarray(0, sep).toString("utf8");
  #|         raw = raw.subarray(sep + 4);
  #|         if (!hdrText.startsWith("HTTP/1.1 101")) {
  #|           finish(hdrText);
  #|           return;
  #|         }
  #|         upgraded = true;
  #|         if (!sendInvalidUtf8) {
  #|           finish(hdrText);
  #|           return;
  #|         }
  #|         // Send masked RFC 6455 text frame (FIN=1, opcode=0x1, mask=1, len=2) with invalid UTF-8 [0xFF, 0xFE]
  #|         const mask = [0x11, 0x22, 0x33, 0x44];
  #|         const bad = [0xff ^ mask[0], 0xfe ^ mask[1]];
  #|         sock.write(Buffer.from([0x81, 0x82, ...mask, ...bad]));
  #|       }
  #|       if (upgraded && sendInvalidUtf8 && raw.length >= 4) {
  #|         // Parse server frames looking for Close (0x8)
  #|         let pos = 0;
  #|         while (pos + 2 <= raw.length) {
  #|           const op = raw[pos] & 0x0f;
  #|           let len = raw[pos + 1] & 0x7f;
  #|           let hlen = 2;
  #|           if (len === 126) {
  #|             if (pos + 4 > raw.length) break;
  #|             len = (raw[pos + 2] << 8) | raw[pos + 3];
  #|             hlen = 4;
  #|           }
  #|           if (pos + hlen + len > raw.length) break;
  #|           if (op === 0x8 && len >= 2) {
  #|             const closeCode = (raw[pos + hlen] << 8) | raw[pos + hlen + 1];
  #|             finish(`CLOSE:${closeCode}`);
  #|             return;
  #|           }
  #|           pos += hlen + len;
  #|         }
  #|       }
  #|     });
  #|     sock.on("error", (err) => { clearTimeout(timer); reject(err); });
  #|   });
  #| }

///|
async test "Node/Bun WS upgrade preserves 101 & rejection headers/Set-Cookie and rejects invalid UTF-8 with 1007" {
  let app = @core.App::App()
    .on_before_handle(ctx => {
      if ctx.query("auth") != Some("ok") {
        let rej = @core.HttpError::Unauthorized("missing token", loc=None).to_response(
          trace_id=ctx.trace_id(),
        )
        rej.headers.set("www-authenticate", "Bearer realm=\"ws\"")
        rej.headers.set("retry-after", "30")
        return Some(rej)
      }
      ctx.set_header("x-ws-guard", "passed")
      ctx.set_cookie(
        @http.Cookie::Cookie(
          "ws_sid",
          "abc123",
          options=@http.CookieOptions::CookieOptions(http_only=true),
        ),
      )
      None
    })
    .ws("/secure", (_ctx, peer) => ignore(peer.recv() catch { _ => None }))

  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(host="127.0.0.1", port=0),
  )
  defer @async.protect_from_cancel(() => srv.close())

  // 1. Rejected upgrade preserves WWW-Authenticate and Retry-After headers
  let rej_hdrs = js_raw_ws_probe(srv.port(), "/secure", false).wait().to_lower()
  assert_true(rej_hdrs.contains("401"))
  assert_true(rej_hdrs.contains("www-authenticate: bearer realm=\"ws\""))
  assert_true(rej_hdrs.contains("retry-after: 30"))

  // 2. Successful 101 upgrade preserves custom pipeline header and Set-Cookie
  let ok_hdrs = js_raw_ws_probe(srv.port(), "/secure?auth=ok", false)
    .wait()
    .to_lower()
  assert_true(ok_hdrs.contains("101"))
  assert_true(ok_hdrs.contains("x-ws-guard: passed"))
  assert_true(ok_hdrs.contains("set-cookie: ws_sid=abc123"))

  // 3. Invalid UTF-8 text frame closes with RFC 6455 status 1007
  let close_res = js_raw_ws_probe(srv.port(), "/secure?auth=ok", true).wait()
  assert_eq(close_res, "CLOSE:1007")
}

///|
extern "js" fn js_open_idle_ws(url : String) -> @js_async.Promise[Unit] =
  #| (url) => new Promise((resolve, reject) => {
  #|   const ws = new WebSocket(url);
  #|   const timer = setTimeout(() => {
  #|     try { ws.close(); } catch (_) {}
  #|     reject(new Error("open idle ws timeout"));
  #|   }, 3000);
  #|   ws.addEventListener("open", () => {
  #|     clearTimeout(timer);
  #|     resolve();
  #|   });
  #|   ws.addEventListener("error", (err) => {
  #|     clearTimeout(timer);
  #|     reject(err);
  #|   });
  #| })

///|
extern "js" fn js_now_ms() -> Double =
  #| () => Date.now()

///|
async test "R5 TASK-04: JsHttpServer closes promptly with idle WS open and honors public_origin" {
  let app = @core.App::App()
    .get("/origin", ctx => @http.Response::text(ctx.request().url.to_string()))
    .ws("/idle", (_ctx, peer) => {
      while true {
        match (peer.recv() catch { _ => None }) {
          Some(_) => ()
          None => break
        }
      }
    })
  let srv = @ciallo_js.serve(
    app,
    options=@ciallo_js.JsServeOptions::JsServeOptions(
      host="127.0.0.1",
      port=0,
      public_origin="https://api.example.com",
      shutdown_timeout_ms=4000,
    ),
  )

  // Verify public_origin overrides incoming URL origin
  let client = @ciallo_js.fetch_http_client(timeout_ms=5000)
  let resp = @runtime.HttpClient::send(
    client,
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://127.0.0.1:\{srv.port()}/origin?a=1",
    ),
  )
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "https://api.example.com/origin?a=1")

  // Open an idle WS connection and verify srv.close() finishes rapidly instead of stalling 4000ms
  js_open_idle_ws("ws://127.0.0.1:\{srv.port()}/idle").wait()
  let t0 = js_now_ms()
  srv.close()
  let elapsed = js_now_ms() - t0
  assert_true(elapsed < 2000.0)
}
