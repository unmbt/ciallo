///|
/// Node.js / Bun TCP & TLS RESP transport using dynamic `import("node:net")` / `import("node:tls")`
/// so Cloudflare Workers bundles remain free of static Node built-in imports.

///|
#external
priv type JsRedisSocket

///|
extern "js" fn js_redis_connect(
  host : String,
  port : Int32,
  use_tls : Bool,
  timeout_ms : Int32,
) -> @js_async.Promise[JsRedisSocket] =
  #| async (host, port, useTls, timeoutMs) => {
  #|   const modName = useTls ? "node:tls" : "node:net";
  #|   const mod = await import(modName);
  #|   const netOrTls = mod.default || mod;
  #|   const chunks = [];
  #|   const waiters = [];
  #|   let closed = false;
  #|   let lastErr = null;
  #|   const wake = () => {
  #|     while (waiters.length > 0 && (chunks.length > 0 || closed || lastErr)) {
  #|       const w = waiters.shift();
  #|       if (chunks.length > 0) w.resolve(chunks.shift());
  #|       else if (lastErr) w.reject(lastErr);
  #|       else w.resolve(null);
  #|     }
  #|   };
  #|   const sock = await new Promise((resolve, reject) => {
  #|     let settled = false;
  #|     const s = useTls
  #|       ? netOrTls.connect({ host, port, servername: host })
  #|       : netOrTls.createConnection({ host, port });
  #|     let timer = null;
  #|     if (timeoutMs > 0) {
  #|       timer = setTimeout(() => {
  #|         if (!settled) {
  #|           settled = true;
  #|           try { s.destroy(); } catch (_) {}
  #|           reject(new Error(`Redis TCP connect timed out after ${timeoutMs}ms`));
  #|         }
  #|       }, timeoutMs);
  #|     }
  #|     const clearT = () => { if (timer !== null) { clearTimeout(timer); timer = null; } };
  #|     const readyEvent = useTls ? "secureConnect" : "connect";
  #|     s.once(readyEvent, () => {
  #|       if (!settled) { settled = true; clearT(); resolve(s); }
  #|     });
  #|     s.on("error", (err) => {
  #|       if (!settled) { settled = true; clearT(); reject(err); }
  #|       else { lastErr = err; wake(); }
  #|     });
  #|     s.on("data", (buf) => {
  #|       const u8 = buf instanceof Uint8Array
  #|         ? new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength)
  #|         : new TextEncoder().encode(String(buf));
  #|       chunks.push(u8);
  #|       wake();
  #|     });
  #|     s.on("close", () => { closed = true; wake(); });
  #|     s.on("end", () => { closed = true; wake(); });
  #|   });
  #|   return {
  #|     write(bytes) {
  #|       return new Promise((resolve, reject) => {
  #|         if (closed) { reject(new Error("Redis JS socket closed")); return; }
  #|         sock.write(bytes, (err) => (err ? reject(err) : resolve()));
  #|       });
  #|     },
  #|     read() {
  #|       if (chunks.length > 0) return Promise.resolve(chunks.shift());
  #|       if (lastErr) return Promise.reject(lastErr);
  #|       if (closed) return Promise.resolve(null);
  #|       return new Promise((resolve, reject) => waiters.push({ resolve, reject }));
  #|     },
  #|     close() {
  #|       closed = true;
  #|       try { sock.destroy(); } catch (_) {}
  #|       wake();
  #|     },
  #|   };
  #| }

///|
extern "js" fn js_redis_write(
  sock : JsRedisSocket,
  payload : Bytes,
) -> @js_async.Promise[Unit] =
  #| (sock, payload) => sock.write(payload)

///|
extern "js" fn js_redis_read(sock : JsRedisSocket) -> @js_async.Promise[Bytes?] =
  #| (sock) => sock.read()

///|
extern "js" fn js_redis_close(sock : JsRedisSocket) -> Unit =
  #| (sock) => sock.close()

///|
priv struct JsTcpRedisTransport {
  sock : JsRedisSocket
  decoder : @resp.RespDecoder
}

///|
impl RedisTransport for JsTcpRedisTransport with fn send_raw(self, payload) -> Unit raise @codec.DataError {
  js_redis_write(self.sock, payload).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "JS Redis TCP write failed: \{err}",
      )
  }
}

///|
impl RedisTransport for JsTcpRedisTransport with fn recv_resp(self) -> @resp.RespValue raise @codec.DataError {
  for ;; {
    match self.decoder.next_frame() {
      Some(frame) => return frame
      None => {
        let chunk = js_redis_read(self.sock).wait() catch {
          err =>
            raise @codec.DataError::ConnectionFailed(
              "JS Redis TCP read failed: \{err}",
            )
        }
        match chunk {
          Some(bytes) => self.decoder.feed(bytes[:])
          None =>
            raise @codec.DataError::ConnectionFailed(
              "Redis server closed connection unexpectedly",
            )
        }
      }
    }
  }
}

///|
impl RedisTransport for JsTcpRedisTransport with fn close(self) -> Unit {
  @async.pause()
  js_redis_close(self.sock)
}

///|
async fn open_tcp_transport(
  config : RedisConfig,
) -> &RedisTransport raise @codec.DataError {
  let sock = js_redis_connect(
    config.host,
    config.port,
    config.tls,
    config.connect_timeout_ms,
  ).wait() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "failed to connect JS Redis \{config.host}:\{config.port}: \{err}",
      )
  }
  let t : JsTcpRedisTransport = {
    sock,
    decoder: @resp.RespDecoder::RespDecoder(),
  }
  t as &RedisTransport
}
