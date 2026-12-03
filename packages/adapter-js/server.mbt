///|
#external
priv type JsServerHandle

///|
extern "js" fn js_server_port(handle : JsServerHandle) -> Int32 =
  #| (h) => h.port | 0

///|
extern "js" fn js_server_close(
  handle : JsServerHandle,
  shutdown_timeout_ms : Int32,
) -> @js_async.Promise[Unit] =
  #| (h, timeoutMs) => Promise.resolve(h.close(timeoutMs))

///|
extern "js" fn js_install_signal_handlers(
  on_signal : () -> @js_async.Promise[Unit],
) -> () -> Unit =
  #| (onSignal) => {
  #|   if (typeof globalThis.process === "undefined" || typeof globalThis.process.on !== "function") {
  #|     return () => {};
  #|   }
  #|   let fired = false;
  #|   const listener = () => {
  #|     if (fired) return;
  #|     fired = true;
  #|     Promise.resolve(onSignal()).catch(() => {});
  #|   };
  #|   globalThis.process.on("SIGINT", listener);
  #|   globalThis.process.on("SIGTERM", listener);
  #|   return () => {
  #|     try { globalThis.process.off("SIGINT", listener); } catch (_) {}
  #|     try { globalThis.process.off("SIGTERM", listener); } catch (_) {}
  #|   };
  #| }

///|
extern "js" fn js_start_http_server(
  host : String,
  port : Int32,
  handler : (JsRequest, JsEnv, JsExecutionContext) -> @js_async.Promise[
    JsResponse,
  ],
) -> @js_async.Promise[JsServerHandle] =
  #| async (host, port, handler) => {
  #|   const getEnv = () => (globalThis.process && globalThis.process.env) || {};
  #|   const inFlight = new Set();
  #|   const trackPromise = (p) => {
  #|     const tracked = Promise.resolve(p).catch(() => {});
  #|     inFlight.add(tracked);
  #|     tracked.finally(() => { inFlight.delete(tracked); });
  #|     return tracked;
  #|   };
  #|   const drainInFlight = async (timeoutMs) => {
  #|     if (inFlight.size === 0) return;
  #|     const waitAll = (async () => {
  #|       while (inFlight.size > 0) {
  #|         await Promise.allSettled([...inFlight]);
  #|       }
  #|     })();
  #|     if (timeoutMs > 0) {
  #|       let timer;
  #|       await Promise.race([
  #|         waitAll,
  #|         new Promise((r) => { timer = setTimeout(r, timeoutMs); }),
  #|       ]);
  #|       if (timer !== undefined) clearTimeout(timer);
  #|     } else {
  #|       await waitAll;
  #|     }
  #|   };
  #|   const makeExecCtx = () => ({
  #|     waitUntil(p) {
  #|       trackPromise(p);
  #|     },
  #|   });
  #|
  #|   // 1. Bun runtime fast path (native Bun.serve; idleTimeout=255 prevents 10s default from killing SSE streams)
  #|   if (typeof globalThis.Bun !== "undefined" && typeof globalThis.Bun.serve === "function") {
  #|     const srv = globalThis.Bun.serve({
  #|       hostname: host,
  #|       port,
  #|       idleTimeout: 255,
  #|       fetch(req, server) {
  #|         try {
  #|           const ip = server && typeof server.requestIP === "function" ? server.requestIP(req) : null;
  #|           if (ip && ip.address) req.__cialloRemoteAddr = String(ip.address);
  #|         } catch (_) {}
  #|         const respPromise = handler(req, getEnv(), makeExecCtx());
  #|         trackPromise(respPromise);
  #|         return respPromise;
  #|       },
  #|     });
  #|     return {
  #|       port: srv.port,
  #|       close: async (timeoutMs) => {
  #|         try { srv.stop(false); } catch (_) {}
  #|         await drainInFlight(timeoutMs);
  #|         try { await srv.stop(true); } catch (_) {}
  #|       },
  #|     };
  #|   }
  #|
  #|   // 2. Node.js 18+ runtime path (dynamic import keeps Cloudflare Workers bundle clean)
  #|   const httpMod = await import("node:http");
  #|   const http = httpMod.default || httpMod;
  #|   let actualPort = port;
  #|
  #|   const server = http.createServer((nodeReq, nodeRes) => {
  #|     const reqTask = (async () => {
  #|       try {
  #|         const method = (nodeReq.method || "GET").toUpperCase();
  #|         const formattedHost = host.includes(":") && !host.startsWith("[") ? `[${host}]` : host;
  #|         const reqHost = nodeReq.headers.host || `${formattedHost}:${actualPort}`;
  #|         const url = `http://${reqHost}${nodeReq.url || "/"}`;
  #|         const headers = new Headers();
  #|         for (const [k, v] of Object.entries(nodeReq.headers)) {
  #|           if (v === undefined) continue;
  #|           if (Array.isArray(v)) {
  #|             for (const item of v) headers.append(k, String(item));
  #|           } else {
  #|             headers.append(k, String(v));
  #|           }
  #|         }
  #|         let webReq;
  #|         if (method === "GET" || method === "HEAD") {
  #|           webReq = new Request(url, { method, headers });
  #|         } else {
  #|           const reqStream = new ReadableStream({
  #|             start(controller) {
  #|               nodeReq.on("data", (chunk) => {
  #|                 const bytes = chunk instanceof Uint8Array
  #|                   ? new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength)
  #|                   : new TextEncoder().encode(String(chunk));
  #|                 try { controller.enqueue(bytes); } catch (_) {}
  #|               });
  #|               nodeReq.on("end", () => {
  #|                 try { controller.close(); } catch (_) {}
  #|               });
  #|               nodeReq.on("error", (err) => {
  #|                 try { controller.error(err); } catch (_) {}
  #|               });
  #|             },
  #|           });
  #|           webReq = new Request(url, { method, headers, body: reqStream, duplex: "half" });
  #|         }
  #|         const remoteAddr = nodeReq.socket && nodeReq.socket.remoteAddress ? String(nodeReq.socket.remoteAddress) : "";
  #|         if (remoteAddr) webReq.__cialloRemoteAddr = remoteAddr;
  #|         const webResp = await handler(webReq, getEnv(), makeExecCtx());
  #|         const outHeaders = {};
  #|         webResp.headers.forEach((v, k) => {
  #|           if (k.toLowerCase() !== "set-cookie") {
  #|             outHeaders[k] = v;
  #|           }
  #|         });
  #|         if (typeof webResp.headers.getSetCookie === "function") {
  #|           const cookies = webResp.headers.getSetCookie();
  #|           if (cookies.length > 0) outHeaders["set-cookie"] = cookies;
  #|         }
  #|         nodeRes.writeHead(webResp.status, outHeaders);
  #|         if (webResp.body) {
  #|           const reader = webResp.body.getReader();
  #|           let clientClosed = false;
  #|           let resolveDrain = null;
  #|           const onClose = () => {
  #|             if (!nodeRes.writableEnded && !clientClosed) {
  #|               clientClosed = true;
  #|               reader.cancel("client_disconnected").catch(() => {});
  #|               if (resolveDrain) {
  #|                 const fn = resolveDrain;
  #|                 resolveDrain = null;
  #|                 fn();
  #|               }
  #|             }
  #|           };
  #|           nodeReq.on("close", onClose);
  #|           nodeRes.on("close", onClose);
  #|           try {
  #|             while (!clientClosed) {
  #|               const { done, value } = await reader.read();
  #|               if (done || clientClosed) break;
  #|               if (value && value.byteLength > 0) {
  #|                 if (!nodeRes.write(value)) {
  #|                   await new Promise((r) => {
  #|                     if (clientClosed) { r(); return; }
  #|                     resolveDrain = r;
  #|                     nodeRes.once("drain", () => {
  #|                       if (resolveDrain === r) resolveDrain = null;
  #|                       r();
  #|                     });
  #|                   });
  #|                 }
  #|               }
  #|             }
  #|           } finally {
  #|             nodeReq.off("close", onClose);
  #|             nodeRes.off("close", onClose);
  #|             try { reader.releaseLock(); } catch (_) {}
  #|           }
  #|         }
  #|         if (!nodeRes.writableEnded) nodeRes.end();
  #|       } catch (err) {
  #|         if (!nodeRes.headersSent) {
  #|           nodeRes.writeHead(500, { "content-type": "text/plain" });
  #|         }
  #|         nodeRes.end(String(err));
  #|       }
  #|     })();
  #|     trackPromise(reqTask);
  #|   });
  #|
  #|   await new Promise((resolve, reject) => {
  #|     server.once("error", reject);
  #|     server.listen(port, host, () => {
  #|       const addr = server.address();
  #|       if (addr && typeof addr === "object") actualPort = addr.port;
  #|       resolve();
  #|     });
  #|   });
  #|
  #|   return {
  #|     port: actualPort,
  #|     close: async (timeoutMs) => {
  #|       const serverClosed = new Promise((resolve) => {
  #|         server.close(() => resolve());
  #|       });
  #|       await drainInFlight(timeoutMs);
  #|       if (typeof server.closeAllConnections === "function") {
  #|         server.closeAllConnections();
  #|       }
  #|       await serverClosed;
  #|     },
  #|   };
  #| }

///|
/// Running Node.js or Bun HTTP server handle returned by `@ciallo_js.serve(...)`.
pub struct JsHttpServer {
  priv handle : JsServerHandle
  priv app : @core.App
  priv bound_port : Int32
  priv mut closed : Bool
  priv mut unregister_signals : () -> Unit
}

///|
/// Returns the actual bound TCP port (useful when passing `port=0`).
pub fn JsHttpServer::port(self : JsHttpServer) -> Int32 {
  self.bound_port
}

///|
/// Stops accepting connections, drains in-flight requests and `waitUntil` promises up to `shutdown_timeout_ms`,
/// closes remaining sockets, and invokes `app.stop_lifecycles()` in reverse order.
pub async fn JsHttpServer::close(
  self : JsHttpServer,
  shutdown_timeout_ms~ : Int32 = 5000,
) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  (self.unregister_signals)()
  js_server_close(self.handle, shutdown_timeout_ms).wait()
  self.app.stop_lifecycles()
}

///|
/// Starts an HTTP/SSE server for Node.js 18+ or Bun 1.x with zero glue JS.
/// Automatically uses `Bun.serve` on Bun and dynamically imports `node:http` on Node.js,
/// keeping Cloudflare Workers bundles completely free of static `node:*` imports.
pub async fn serve(
  app : @core.App,
  host~ : String = "127.0.0.1",
  port~ : Int32 = 8080,
  env_mapper? : (JsEnv) -> @runtime.Env,
  on_listen? : (Int32) -> Unit,
  trust_proxy~ : Bool = false,
  install_signal_handlers~ : Bool = false,
  shutdown_timeout_ms~ : Int32 = 5000,
) -> JsHttpServer {
  ignore(app.freeze())
  app.start_lifecycles()
  errdefer @async.protect_from_cancel(() => app.stop_lifecycles())
  let handler = to_fetch_handler(app, env_mapper?, trust_proxy~)
  let handle = js_start_http_server(host, port, handler).wait()
  let actual_port = js_server_port(handle)
  let srv : JsHttpServer = {
    handle,
    app,
    bound_port: actual_port,
    closed: false,
    unregister_signals: () => (),
  }
  if install_signal_handlers {
    srv.unregister_signals = js_install_signal_handlers(() => {
      @js_async.Promise::from_async(() => srv.close(shutdown_timeout_ms~))
    })
  }
  match on_listen {
    Some(cb) => cb(actual_port)
    None => ()
  }
  srv
}
