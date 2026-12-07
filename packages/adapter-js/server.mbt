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
  #|   // 1. Bun runtime fast path (native Bun.serve + native ServerWebSocket upgrade)
  #|   if (typeof globalThis.Bun !== "undefined" && typeof globalThis.Bun.serve === "function") {
  #|     const srv = globalThis.Bun.serve({
  #|       hostname: host,
  #|       port,
  #|       idleTimeout: 255,
  #|       async fetch(req, server) {
  #|         try {
  #|           const ip = server && typeof server.requestIP === "function" ? server.requestIP(req) : null;
  #|           if (ip && ip.address) req.__cialloRemoteAddr = String(ip.address);
  #|         } catch (_) {}
  #|         const respPromise = handler(req, getEnv(), makeExecCtx());
  #|         trackPromise(respPromise);
  #|         const webResp = await respPromise;
  #|         if (webResp && typeof webResp.__cialloWsUpgrade === "function") {
  #|           const extraHeaders = new Headers();
  #|           if (webResp.headers) {
  #|             webResp.headers.forEach((v, k) => {
  #|               const kl = k.toLowerCase();
  #|               if (kl === "upgrade" || kl === "connection" || kl === "sec-websocket-accept" || kl === "content-length" || kl === "transfer-encoding" || kl === "set-cookie") return;
  #|               extraHeaders.append(k, v);
  #|             });
  #|             if (typeof webResp.headers.getSetCookie === "function") {
  #|               for (const c of webResp.headers.getSetCookie()) {
  #|                 extraHeaders.append("set-cookie", c);
  #|               }
  #|             } else {
  #|               const sc = webResp.headers.get("set-cookie");
  #|               if (sc) extraHeaders.append("set-cookie", sc);
  #|             }
  #|           }
  #|           const ok = server.upgrade(req, { data: { onUpgrade: webResp.__cialloWsUpgrade }, headers: extraHeaders });
  #|           if (ok) return undefined;
  #|           return new Response("WebSocket upgrade failed", { status: 400 });
  #|         }
  #|         return webResp;
  #|       },
  #|       websocket: {
  #|         open(ws) {
  #|           const q = [];
  #|           let listeners = null;
  #|           const adapter = {
  #|             send(data) { ws.send(data); },
  #|             close(code, reason) { try { ws.close(code, reason); } catch (_) {} },
  #|             __cialloAttach(onText, onBinary, onClose) {
  #|               listeners = { onText, onBinary, onClose };
  #|               while (q.length > 0) {
  #|                 const ev = q.shift();
  #|                 if (ev.t === "text") onText(ev.v);
  #|                 else if (ev.t === "bin") onBinary(ev.v);
  #|                 else onClose(ev.code, ev.reason);
  #|               }
  #|             },
  #|           };
  #|           ws.data.__adapter = adapter;
  #|           ws.data.__push = (ev) => {
  #|             if (listeners) {
  #|               if (ev.t === "text") listeners.onText(ev.v);
  #|               else if (ev.t === "bin") listeners.onBinary(ev.v);
  #|               else listeners.onClose(ev.code, ev.reason);
  #|             } else {
  #|               q.push(ev);
  #|             }
  #|           };
  #|           if (ws.data && typeof ws.data.onUpgrade === "function") {
  #|             trackPromise(ws.data.onUpgrade(adapter));
  #|           }
  #|         },
  #|         message(ws, msg) {
  #|           if (!ws.data || !ws.data.__push) return;
  #|           if (typeof msg === "string") ws.data.__push({ t: "text", v: msg });
  #|           else if (msg instanceof Uint8Array) ws.data.__push({ t: "bin", v: msg });
  #|           else ws.data.__push({ t: "bin", v: new Uint8Array(msg) });
  #|         },
  #|         close(ws, code, reason) {
  #|           if (ws.data && ws.data.__push) {
  #|             ws.data.__push({ t: "close", code: code || 1000, reason: reason || "" });
  #|           }
  #|         },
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
  #|   const cryptoMod = await import("node:crypto");
  #|   const nodeCrypto = cryptoMod.default || cryptoMod;
  #|   const streamMod = await import("node:stream");
  #|   const nodeStream = streamMod.default || streamMod;
  #|   let actualPort = port;
  #|
  #|   // Minimal RFC 6455 server WebSocket framer over Node net.Socket
  #|   const encodeWsFrame = (opcode, payloadBuf) => {
  #|     const len = payloadBuf.length;
  #|     let header;
  #|     if (len < 126) {
  #|       header = new Uint8Array(2);
  #|       header[0] = 0x80 | (opcode & 0x0f);
  #|       header[1] = len;
  #|     } else if (len < 65536) {
  #|       header = new Uint8Array(4);
  #|       header[0] = 0x80 | (opcode & 0x0f);
  #|       header[1] = 126;
  #|       header[2] = (len >> 8) & 0xff;
  #|       header[3] = len & 0xff;
  #|     } else {
  #|       header = new Uint8Array(10);
  #|       header[0] = 0x80 | (opcode & 0x0f);
  #|       header[1] = 127;
  #|       const big = BigInt(len);
  #|       for (let i = 0; i < 8; i++) header[9 - i] = Number((big >> BigInt(i * 8)) & 0xffn);
  #|     }
  #|     const out = new Uint8Array(header.length + len);
  #|     out.set(header, 0);
  #|     out.set(payloadBuf, header.length);
  #|     return out;
  #|   };
  #|   const MAX_WS_PAYLOAD = 16 * 1024 * 1024;
  #|   const attachNodeWsSocket = (socket, head, onUpgrade) => {
  #|     let listeners = null;
  #|     const pendingEvents = [];
  #|     let closed = false;
  #|     let fragOpcode = 0;
  #|     let fragChunks = [];
  #|     let fragTotalLen = 0;
  #|     const dispatchEvent = (ev) => {
  #|       if (listeners) {
  #|         if (ev.t === "text") listeners.onText(ev.v);
  #|         else if (ev.t === "bin") listeners.onBinary(ev.v);
  #|         else listeners.onClose(ev.code, ev.reason);
  #|       } else {
  #|         pendingEvents.push(ev);
  #|       }
  #|     };
  #|     const emitClose = (code, reason) => {
  #|       if (closed) return;
  #|       closed = true;
  #|       dispatchEvent({ t: "close", code, reason });
  #|     };
  #|     const concatChunks = (chunks, totalLen) => {
  #|       const merged = new Uint8Array(totalLen);
  #|       let off = 0;
  #|       for (const c of chunks) { merged.set(c, off); off += c.length; }
  #|       return merged;
  #|     };
  #|     const adapter = {
  #|       send(data) {
  #|         if (closed || socket.destroyed) return;
  #|         if (typeof data === "string") {
  #|           socket.write(encodeWsFrame(0x1, new TextEncoder().encode(data)));
  #|         } else {
  #|           const bytes = data instanceof Uint8Array ? data : new Uint8Array(data);
  #|           socket.write(encodeWsFrame(0x2, bytes));
  #|         }
  #|       },
  #|       __cialloPing(data) {
  #|         if (closed || socket.destroyed) return;
  #|         const bytes = data instanceof Uint8Array ? data : new Uint8Array(data || 0);
  #|         socket.write(encodeWsFrame(0x9, bytes));
  #|       },
  #|       __cialloPong(data) {
  #|         if (closed || socket.destroyed) return;
  #|         const bytes = data instanceof Uint8Array ? data : new Uint8Array(data || 0);
  #|         socket.write(encodeWsFrame(0xA, bytes));
  #|       },
  #|       close(code, reason) {
  #|         if (closed) return;
  #|         const reasonBytes = new TextEncoder().encode(reason || "");
  #|         const payload = new Uint8Array(2 + reasonBytes.length);
  #|         const c = code || 1000;
  #|         payload[0] = (c >> 8) & 0xff;
  #|         payload[1] = c & 0xff;
  #|         payload.set(reasonBytes, 2);
  #|         try { if (!socket.destroyed) socket.write(encodeWsFrame(0x8, payload)); } catch (_) {}
  #|         try { socket.end(); } catch (_) {}
  #|         emitClose(c, reason || "");
  #|       },
  #|       __cialloAttach(onText, onBinary, onClose) {
  #|         listeners = { onText, onBinary, onClose };
  #|         while (pendingEvents.length > 0) {
  #|           const ev = pendingEvents.shift();
  #|           if (ev.t === "text") onText(ev.v);
  #|           else if (ev.t === "bin") onBinary(ev.v);
  #|           else onClose(ev.code, ev.reason);
  #|         }
  #|       },
  #|     };
  #|     const utf8FatalDecoder = new TextDecoder("utf-8", { fatal: true });
  #|     let buf = new Uint8Array(0);
  #|     const appendBuf = (chunk) => {
  #|       const u8 = chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk);
  #|       if (u8.length === 0) return;
  #|       const merged = new Uint8Array(buf.length + u8.length);
  #|       merged.set(buf, 0);
  #|       merged.set(u8, buf.length);
  #|       buf = merged;
  #|     };
  #|     const drainFrames = () => {
  #|       while (!closed && buf.length >= 2) {
  #|         const b0 = buf[0];
  #|         const b1 = buf[1];
  #|         const fin = (b0 & 0x80) !== 0;
  #|         const opcode = b0 & 0x0f;
  #|         const masked = (b1 & 0x80) !== 0;
  #|         if (!masked) {
  #|           adapter.close(1002, "unmasked_client_frame");
  #|           return;
  #|         }
  #|         let payloadLen = b1 & 0x7f;
  #|         let pos = 2;
  #|         if (payloadLen === 126) {
  #|           if (buf.length < 4) return;
  #|           payloadLen = (buf[2] << 8) | buf[3];
  #|           pos = 4;
  #|         } else if (payloadLen === 127) {
  #|           if (buf.length < 10) return;
  #|           let n = 0n;
  #|           for (let i = 0; i < 8; i++) n = (n << 8n) | BigInt(buf[2 + i]);
  #|           if (n > BigInt(MAX_WS_PAYLOAD)) {
  #|             adapter.close(1009, "message_too_big");
  #|             return;
  #|           }
  #|           payloadLen = Number(n);
  #|           pos = 10;
  #|         }
  #|         if (payloadLen > MAX_WS_PAYLOAD) {
  #|           adapter.close(1009, "message_too_big");
  #|           return;
  #|         }
  #|         if (buf.length < pos + 4 + payloadLen) return;
  #|         const maskKey = buf.subarray(pos, pos + 4);
  #|         pos += 4;
  #|         const payload = new Uint8Array(payloadLen);
  #|         for (let i = 0; i < payloadLen; i++) {
  #|           payload[i] = buf[pos + i] ^ maskKey[i & 3];
  #|         }
  #|         buf = buf.subarray(pos + payloadLen);
  #|         if (opcode === 0x9) {
  #|           if (!socket.destroyed) socket.write(encodeWsFrame(0xA, payload));
  #|         } else if (opcode === 0xA) {
  #|           // Pong received
  #|         } else if (opcode === 0x8) {
  #|           if (payload.length === 1) {
  #|             adapter.close(1002, "invalid_close_payload");
  #|             return;
  #|           }
  #|           let code = 1000;
  #|           let reason = "";
  #|           if (payload.length >= 2) {
  #|             code = (payload[0] << 8) | payload[1];
  #|             try {
  #|               reason = utf8FatalDecoder.decode(payload.subarray(2));
  #|             } catch (_) {
  #|               adapter.close(1007, "invalid_utf8");
  #|               return;
  #|             }
  #|           }
  #|           try { if (!socket.destroyed) socket.write(encodeWsFrame(0x8, payload)); } catch (_) {}
  #|           try { socket.end(); } catch (_) {}
  #|           emitClose(code, reason);
  #|           return;
  #|         } else if (opcode === 0x1 || opcode === 0x2) {
  #|           if (fragOpcode !== 0) {
  #|             adapter.close(1002, "interleaved_data_frame");
  #|             return;
  #|           }
  #|           if (fin) {
  #|             if (opcode === 0x1) {
  #|               let txt;
  #|               try {
  #|                 txt = utf8FatalDecoder.decode(payload);
  #|               } catch (_) {
  #|                 adapter.close(1007, "invalid_utf8");
  #|                 return;
  #|               }
  #|               dispatchEvent({ t: "text", v: txt });
  #|             } else {
  #|               dispatchEvent({ t: "bin", v: payload });
  #|             }
  #|           } else {
  #|             fragOpcode = opcode;
  #|             fragChunks = [payload];
  #|             fragTotalLen = payload.length;
  #|           }
  #|         } else if (opcode === 0x0) {
  #|           if (fragOpcode === 0) {
  #|             adapter.close(1002, "unexpected_continuation");
  #|             return;
  #|           }
  #|           fragTotalLen += payload.length;
  #|           if (fragTotalLen > MAX_WS_PAYLOAD) {
  #|             adapter.close(1009, "message_too_big");
  #|             return;
  #|           }
  #|           fragChunks.push(payload);
  #|           if (fin) {
  #|             const full = concatChunks(fragChunks, fragTotalLen);
  #|             const op = fragOpcode;
  #|             fragOpcode = 0;
  #|             fragChunks = [];
  #|             fragTotalLen = 0;
  #|             if (op === 0x1) {
  #|               let txt;
  #|               try {
  #|                 txt = utf8FatalDecoder.decode(full);
  #|               } catch (_) {
  #|                 adapter.close(1007, "invalid_utf8");
  #|                 return;
  #|               }
  #|               dispatchEvent({ t: "text", v: txt });
  #|             } else {
  #|               dispatchEvent({ t: "bin", v: full });
  #|             }
  #|           }
  #|         } else {
  #|           adapter.close(1002, "unsupported_opcode");
  #|           return;
  #|         }
  #|       }
  #|     };
  #|     trackPromise(onUpgrade(adapter));
  #|     if (head && head.length > 0) { appendBuf(head); drainFrames(); }
  #|     socket.on("data", (chunk) => { appendBuf(chunk); drainFrames(); });
  #|     socket.on("close", () => emitClose(1000, ""));
  #|     socket.on("error", () => emitClose(1006, "socket_error"));
  #|   };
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
  #|         const reqAbort = new AbortController();
  #|         const onEarlyClose = () => {
  #|           if (!nodeRes.writableEnded && !reqAbort.signal.aborted) {
  #|             reqAbort.abort();
  #|           }
  #|         };
  #|         nodeRes.on("close", onEarlyClose);
  #|         let webReq;
  #|         if (method === "GET" || method === "HEAD") {
  #|           webReq = new Request(url, { method, headers, signal: reqAbort.signal });
  #|         } else {
  #|           let reqStream;
  #|           if (nodeStream && nodeStream.Readable && typeof nodeStream.Readable.toWeb === "function") {
  #|             reqStream = nodeStream.Readable.toWeb(nodeReq);
  #|           } else {
  #|             nodeReq.pause();
  #|             reqStream = new ReadableStream({
  #|               start(controller) {
  #|                 nodeReq.on("data", (chunk) => {
  #|                   nodeReq.pause();
  #|                   const bytes = chunk instanceof Uint8Array
  #|                     ? new Uint8Array(chunk.buffer, chunk.byteOffset, chunk.byteLength)
  #|                     : new TextEncoder().encode(String(chunk));
  #|                   try { controller.enqueue(bytes); } catch (_) {}
  #|                 });
  #|                 nodeReq.on("end", () => {
  #|                   try { controller.close(); } catch (_) {}
  #|                 });
  #|                 nodeReq.on("error", (err) => {
  #|                   try { controller.error(err); } catch (_) {}
  #|                 });
  #|               },
  #|               pull() {
  #|                 nodeReq.resume();
  #|               },
  #|               cancel() {
  #|                 nodeReq.destroy();
  #|               },
  #|             });
  #|           }
  #|           webReq = new Request(url, { method, headers, body: reqStream, duplex: "half", signal: reqAbort.signal });
  #|         }
  #|         const remoteAddr = nodeReq.socket && nodeReq.socket.remoteAddress ? String(nodeReq.socket.remoteAddress) : "";
  #|         if (remoteAddr) webReq.__cialloRemoteAddr = remoteAddr;
  #|         let webResp;
  #|         try {
  #|           webResp = await handler(webReq, getEnv(), makeExecCtx());
  #|         } finally {
  #|           nodeRes.off("close", onEarlyClose);
  #|         }
  #|         if (nodeRes.writableEnded || nodeRes.destroyed) return;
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
  #|         if (nodeRes.writableEnded || nodeRes.destroyed) return;
  #|         if (!nodeRes.headersSent) {
  #|           nodeRes.writeHead(500, { "content-type": "text/plain" });
  #|         }
  #|         nodeRes.end(String(err));
  #|       }
  #|     })();
  #|     trackPromise(reqTask);
  #|   });
  #|
  #|   server.on("upgrade", (nodeReq, socket, head) => {
  #|     const upTask = (async () => {
  #|       try {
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
  #|         const webReq = new Request(url, { method: "GET", headers });
  #|         const remoteAddr = nodeReq.socket && nodeReq.socket.remoteAddress ? String(nodeReq.socket.remoteAddress) : "";
  #|         if (remoteAddr) webReq.__cialloRemoteAddr = remoteAddr;
  #|         const webResp = await handler(webReq, getEnv(), makeExecCtx());
  #|         const sanitizeHdr = (s) => String(s).replace(/[\r\n]+/g, " ");
  #|         const serializeRespHeaders = (resp, skipSet) => {
  #|           let out = "";
  #|           if (!resp || !resp.headers) return out;
  #|           resp.headers.forEach((v, k) => {
  #|             const kl = String(k).toLowerCase();
  #|             if (skipSet.has(kl) || kl === "set-cookie") return;
  #|             out += `${sanitizeHdr(k)}: ${sanitizeHdr(v)}\r\n`;
  #|           });
  #|           if (typeof resp.headers.getSetCookie === "function") {
  #|             for (const c of resp.headers.getSetCookie()) {
  #|               out += `Set-Cookie: ${sanitizeHdr(c)}\r\n`;
  #|             }
  #|           } else {
  #|             const sc = resp.headers.get("set-cookie");
  #|             if (sc) out += `Set-Cookie: ${sanitizeHdr(sc)}\r\n`;
  #|           }
  #|           return out;
  #|         };
  #|         if (webResp && typeof webResp.__cialloWsUpgrade === "function") {
  #|           const key = nodeReq.headers["sec-websocket-key"];
  #|           if (!key) {
  #|             socket.write("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n");
  #|             socket.destroy();
  #|             return;
  #|           }
  #|           const accept = nodeCrypto
  #|             .createHash("sha1")
  #|             .update(String(key).trim() + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11")
  #|             .digest("base64");
  #|           const extra101 = serializeRespHeaders(
  #|             webResp,
  #|             new Set(["upgrade", "connection", "sec-websocket-accept", "content-length", "transfer-encoding"])
  #|           );
  #|           socket.write(
  #|             "HTTP/1.1 101 Switching Protocols\r\n" +
  #|             "Upgrade: websocket\r\n" +
  #|             "Connection: Upgrade\r\n" +
  #|             `Sec-WebSocket-Accept: ${accept}\r\n` +
  #|             extra101 +
  #|             "\r\n"
  #|           );
  #|           attachNodeWsSocket(socket, head, webResp.__cialloWsUpgrade);
  #|         } else {
  #|           const bodyBuf = webResp ? new Uint8Array(await webResp.arrayBuffer()) : new Uint8Array(0);
  #|           const st = webResp ? webResp.status : 404;
  #|           const reason = (webResp && webResp.statusText) ? sanitizeHdr(webResp.statusText) : "Error";
  #|           let errHdrs = serializeRespHeaders(
  #|             webResp,
  #|             new Set(["content-length", "transfer-encoding", "connection"])
  #|           );
  #|           if (!webResp || !webResp.headers || !webResp.headers.has("content-type")) {
  #|             errHdrs += "Content-Type: application/problem+json\r\n";
  #|           }
  #|           socket.write(
  #|             `HTTP/1.1 ${st} ${reason}\r\n` +
  #|             errHdrs +
  #|             `Content-Length: ${bodyBuf.length}\r\nConnection: close\r\n\r\n`
  #|           );
  #|           if (bodyBuf.length > 0) socket.write(bodyBuf);
  #|           socket.end();
  #|         }
  #|       } catch (_) {
  #|         try { socket.destroy(); } catch (_e) {}
  #|       }
  #|     })();
  #|     trackPromise(upTask);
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
  priv stop_bg : () -> Unit
  priv bg_done : @js_async.Promise[Unit]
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
  (self.stop_bg)()
  self.bg_done.wait() catch {
    _ => ()
  }
  self.app.stop_lifecycles()
}

///|
/// Options for `@ciallo_js.serve(...)` on Node.js 18+ or Bun 1.x.
#derive(Debug, Eq)
pub(all) struct JsServeOptions {
  host : String
  port : Int32
  trust_proxy : Bool
  proxy_header_strategy : ProxyHeaderStrategy
  trusted_proxy_cidrs : Array[String]
  trusted_proxy_hops : Int32
  real_ip_header : String?
  install_signal_handlers : Bool
  shutdown_timeout_ms : Int32
}

///|
pub fn JsServeOptions::JsServeOptions(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 8080,
  trust_proxy~ : Bool = false,
  proxy_header_strategy~ : ProxyHeaderStrategy = ProxyHeaderStrategy::XForwardedOnly,
  trusted_proxy_cidrs~ : Array[String] = [],
  trusted_proxy_hops~ : Int32 = 1,
  real_ip_header? : String,
  install_signal_handlers~ : Bool = false,
  shutdown_timeout_ms~ : Int32 = 5000,
) -> JsServeOptions {
  {
    host,
    port,
    trust_proxy,
    proxy_header_strategy,
    trusted_proxy_cidrs,
    trusted_proxy_hops,
    real_ip_header,
    install_signal_handlers,
    shutdown_timeout_ms,
  }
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
  proxy_header_strategy~ : ProxyHeaderStrategy = ProxyHeaderStrategy::XForwardedOnly,
  trusted_proxy_cidrs~ : Array[String] = [],
  trusted_proxy_hops~ : Int32 = 1,
  real_ip_header? : String,
  install_signal_handlers~ : Bool = false,
  shutdown_timeout_ms~ : Int32 = 5000,
  options? : JsServeOptions,
) -> JsHttpServer {
  let eff_host = match options {
    Some(o) => o.host
    None => host
  }
  let eff_port = match options {
    Some(o) => o.port
    None => port
  }
  let eff_trust_proxy = match options {
    Some(o) => o.trust_proxy
    None => trust_proxy
  }
  let eff_proxy_strategy = match options {
    Some(o) => o.proxy_header_strategy
    None => proxy_header_strategy
  }
  let eff_trusted_cidrs = match options {
    Some(o) => o.trusted_proxy_cidrs
    None => trusted_proxy_cidrs
  }
  let eff_trusted_hops = match options {
    Some(o) => o.trusted_proxy_hops
    None => trusted_proxy_hops
  }
  let eff_real_ip_header = match options {
    Some(o) => o.real_ip_header
    None => real_ip_header
  }
  let eff_signals = match options {
    Some(o) => o.install_signal_handlers
    None => install_signal_handlers
  }
  let eff_shutdown_ms = match options {
    Some(o) => o.shutdown_timeout_ms
    None => shutdown_timeout_ms
  }
  ignore(app.freeze())
  app.start_lifecycles()
  let bg_stopped = Ref(false)
  let bg_cond = @async.Cond::Cond()
  let stop_bg = () => {
    if !bg_stopped.val {
      bg_stopped.val = true
      bg_cond.broadcast()
    }
  }
  let bg_done = @js_async.Promise::from_async(() => {
    @async.with_task_group(bg_group => {
      app.spawn_lifecycle_tasks(bg_group)
      while !bg_stopped.val {
        bg_cond.wait()
      }
    }) catch {
      _ => ()
    }
  })
  errdefer {
    stop_bg()
    @async.protect_from_cancel(() => {
      bg_done.wait() catch {
        _ => ()
      }
      app.stop_lifecycles()
    })
  }
  let handler = to_fetch_handler(
    app,
    env_mapper?,
    trust_proxy=eff_trust_proxy,
    proxy_header_strategy=eff_proxy_strategy,
    trusted_proxy_cidrs=eff_trusted_cidrs,
    trusted_proxy_hops=eff_trusted_hops,
    real_ip_header?=eff_real_ip_header,
  )
  let handle = js_start_http_server(eff_host, eff_port, handler).wait()
  let actual_port = js_server_port(handle)
  let srv : JsHttpServer = {
    handle,
    app,
    bound_port: actual_port,
    closed: false,
    unregister_signals: () => (),
    stop_bg,
    bg_done,
  }
  if eff_signals {
    srv.unregister_signals = js_install_signal_handlers(() => {
      @js_async.Promise::from_async(() => {
        srv.close(shutdown_timeout_ms=eff_shutdown_ms)
      })
    })
  }
  match on_listen {
    Some(cb) => cb(actual_port)
    None => ()
  }
  srv
}
