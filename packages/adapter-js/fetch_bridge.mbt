///|
#external
pub type JsRequest

///|
#external
pub type JsResponse

///|
#external
pub type JsEnv

///|
#external
pub type JsExecutionContext

///|
extern "js" fn js_req_method(req : JsRequest) -> String =
  #| (req) => req.method || "GET"

///|
extern "js" fn js_req_url(req : JsRequest) -> String =
  #| (req) => req.url || "/"

///|
extern "js" fn js_req_remote_addr(req : JsRequest) -> String =
  #| (req) => (req && typeof req.__cialloRemoteAddr === "string") ? req.__cialloRemoteAddr : ""

///|
/// FFI boundary strictly uses FixedArray[String] (flat [k0, v0, k1, v1, ...]) — never Array[T]
extern "js" fn js_req_headers_flat(req : JsRequest) -> FixedArray[String] =
  #| (req) => {
  #|   const out = [];
  #|   if (req.headers && typeof req.headers.forEach === "function") {
  #|     req.headers.forEach((v, k) => { out.push(String(k), String(v)); });
  #|   }
  #|   return out;
  #| }

///|
extern "js" fn js_req_has_signal(req : JsRequest) -> Bool =
  #| (req) => !!(req && req.signal)

///|
extern "js" fn js_req_signal(req : JsRequest) -> @js_async.AbortSignal =
  #| (req) => req.signal

///|
extern "js" fn js_req_has_body(req : JsRequest) -> Bool =
  #| (req) => req.body != null

///|
extern "js" fn js_req_body_stream(
  req : JsRequest,
) -> @js_async.JsReadableStream =
  #| (req) => req.body

///|
extern "js" fn js_wait_until(
  ctx : JsExecutionContext,
  promise : @js_async.Promise[Unit],
) -> Unit =
  #| (ctx, p) => {
  #|   if (ctx && typeof ctx.waitUntil === "function") {
  #|     ctx.waitUntil(p);
  #|   }
  #| }

///|
extern "js" fn js_make_empty_response(
  status : Int32,
  headers_flat : FixedArray[String],
) -> JsResponse =
  #| (status, headersFlat) => {
  #|   const h = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     h.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   return new Response(null, { status, headers: h });
  #| }

///|
extern "js" fn js_make_text_response(
  status : Int32,
  headers_flat : FixedArray[String],
  text : String,
) -> JsResponse =
  #| (status, headersFlat, text) => {
  #|   const h = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     h.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   return new Response(text, { status, headers: h });
  #| }

///|
extern "js" fn js_make_bytes_response(
  status : Int32,
  headers_flat : FixedArray[String],
  bytes : Bytes,
) -> JsResponse =
  #| (status, headersFlat, bytes) => {
  #|   const h = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     h.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   const init = { status, headers: h };
  #|   if (h.has("content-encoding")) {
  #|     init.encodeBody = "manual";
  #|   }
  #|   return new Response(bytes, init);
  #| }

///|
extern "js" fn js_make_stream_response(
  status : Int32,
  headers_flat : FixedArray[String],
  stream : @js_async.JsReadableStream,
) -> JsResponse =
  #| (status, headersFlat, stream) => {
  #|   const h = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     h.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   const init = { status, headers: h };
  #|   if (h.has("content-encoding")) {
  #|     init.encodeBody = "manual";
  #|   }
  #|   return new Response(stream, init);
  #| }

///|
#external
priv type JsPullChunk

///|
extern "js" fn js_pull_done() -> JsPullChunk =
  #| () => ({ done: true, value: null })

///|
extern "js" fn js_pull_value(chunk : Bytes) -> JsPullChunk =
  #| (chunk) => ({ done: false, value: chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk) })

///|
extern "js" fn js_make_pull_stream(
  pull_next : () -> @js_async.Promise[JsPullChunk],
  on_cancel : () -> Unit,
) -> @js_async.JsReadableStream =
  #| (pullNext, onCancel) => {
  #|   let closed = false;
  #|   const finish = () => {
  #|     if (!closed) {
  #|       closed = true;
  #|       try { onCancel(); } catch (_) {}
  #|     }
  #|   };
  #|   return new ReadableStream({
  #|     async pull(controller) {
  #|       if (closed) return;
  #|       try {
  #|         const res = await pullNext();
  #|         if (closed) return;
  #|         if (!res || res.done) {
  #|           finish();
  #|           try { controller.close(); } catch (_) {}
  #|         } else {
  #|           controller.enqueue(res.value);
  #|         }
  #|       } catch (err) {
  #|         finish();
  #|         try { controller.error(err); } catch (_) {}
  #|       }
  #|     },
  #|     cancel() {
  #|       finish();
  #|     },
  #|   });
  #| }

///|
extern "js" fn js_warn_dropped_cookie(name : String, reason : String) -> Unit =
  #| (name, reason) => { try { console.warn(`[ciallo-js] dropped invalid Set-Cookie '${name}': ${reason}`); } catch (_) {} }

///|
fn flatten_response_headers(resp : @http.Response) -> FixedArray[String] {
  let pairs : Array[String] = []
  for pair in resp.headers.entries() {
    pairs.push(pair.0)
    pairs.push(pair.1)
  }
  for c in resp.cookies {
    try c.to_set_cookie_header_checked() catch {
      err => js_warn_dropped_cookie(c.name, "\{Repr(err)}")
    } noraise {
      line => {
        pairs.push("set-cookie")
        pairs.push(line)
      }
    }
  }
  FixedArray::from_array(pairs)
}

///|
fn js_request_to_webstd(
  js_req : JsRequest,
  reader_ref : Ref[@js_async.ReadableStream?],
) -> @http.Request raise {
  let meth = @http.Method::parse(js_req_method(js_req))
  let url = js_req_url(js_req)
  let flat = js_req_headers_flat(js_req)
  let headers = @http.Headers::Headers()
  let mut i = 0
  while i + 1 < flat.length() {
    headers.append(flat[i], flat[i + 1])
    i = i + 2
  }
  let body : @http.Body = if js_req_has_body(js_req) {
    // Lazily acquire ReadableStream reader on first chunk read so early-aborted
    // requests (e.g. 401/429) never leak background stream readers.
    let closed_ref : Ref[Bool] = { val: false, }
    @http.Body::Stream(
      @http.ByteStream::ByteStream(
        next_chunk=() => {
          if closed_ref.val {
            return None
          }
          let reader = match reader_ref.val {
            Some(r) => r
            None => {
              let r = @js_async.ReadableStream::from_js(
                js_req_body_stream(js_req),
              )
              reader_ref.val = Some(r)
              r
            }
          }
          reader.read()
        },
        cancel=_ => {
          closed_ref.val = true
          match reader_ref.val {
            Some(r) => {
              reader_ref.val = None
              r.close()
            }
            None => ()
          }
        },
      ),
    )
  } else {
    @http.Body::Empty
  }
  @http.Request::Request(meth~, url~, headers~, body~)
}

///|
fn normalize_forwarded_ip_js(raw : String) -> String? {
  let mut v = raw.trim().to_owned()
  if v.length() >= 2 && v.has_prefix("\"") && v.has_suffix("\"") {
    v = v[1:v.length() - 1].to_owned()
  }
  let lower = v.to_lower()
  if v.is_empty() || lower == "unknown" || v.has_prefix("_") {
    return None
  }
  if v.has_prefix("[") {
    match v.find("]") {
      Some(close_idx) if close_idx > 1 => {
        let inner = v[1:close_idx].to_owned()
        if is_valid_ip_literal_js(inner) {
          Some(inner)
        } else {
          None
        }
      }
      _ => None
    }
  } else {
    let stripped = match v.find(":") {
      Some(idx) => {
        let rest = v[idx + 1:].to_owned()
        if rest.contains(":") {
          v
        } else {
          v[:idx].to_owned()
        }
      }
      None => v
    }
    if is_valid_ip_literal_js(stripped) {
      Some(stripped)
    } else {
      None
    }
  }
}

///|
fn split_quoted_delim_js(raw : String, delim : UInt16) -> Array[String] {
  let out : Array[String] = []
  let len = raw.length()
  let mut start = 0
  let mut in_quotes = false
  let mut escaped = false
  for i in 0..<len {
    let cu = raw.code_unit_at(i)
    if in_quotes {
      if escaped {
        escaped = false
      } else if cu == '\\' {
        escaped = true
      } else if cu == '"' {
        in_quotes = false
      }
    } else if cu == '"' {
      in_quotes = true
    } else if cu == delim {
      let piece = raw[start:i].trim().to_owned()
      if !piece.is_empty() {
        out.push(piece)
      }
      start = i + 1
    }
  }
  if start < len {
    let tail = raw[start:].trim().to_owned()
    if !tail.is_empty() {
      out.push(tail)
    }
  }
  out
}

///|
fn split_proxy_hops_js(raw : String) -> Array[String] {
  split_quoted_delim_js(raw, ',')
}

///|
fn pick_trusted_hop_index_js(
  hop_count : Int32,
  trusted_proxy_hops : Int32,
) -> Int32 {
  if hop_count > trusted_proxy_hops {
    hop_count - trusted_proxy_hops
  } else {
    0
  }
}

///|
fn is_valid_js_proxy_host(host : String) -> Bool {
  if host.is_empty() || host.length() > 255 {
    return false
  }
  for ch in host {
    let c = ch.to_int()
    let ok = (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      ch == '.' ||
      ch == '-' ||
      ch == ':' ||
      ch == '[' ||
      ch == ']'
    if !ok {
      return false
    }
  }
  true
}

///|
fn parse_forwarded_proto_host_js(
  header : String,
  trusted_proxy_hops : Int32,
) -> (String?, String?) {
  let hops = split_quoted_delim_js(header, ',')
  if hops.is_empty() || trusted_proxy_hops <= 0 {
    return (None, None)
  }
  let idx = pick_trusted_hop_index_js(hops.length(), trusted_proxy_hops)
  let mut proto : String? = None
  let mut host : String? = None
  for part in split_quoted_delim_js(hops[idx], ';') {
    match part.find("=") {
      Some(eq_idx) => {
        let k = part[:eq_idx].trim().to_lower().to_owned()
        let mut v = part[eq_idx + 1:].trim().to_owned()
        if v.length() >= 2 && v.has_prefix("\"") && v.has_suffix("\"") {
          v = v[1:v.length() - 1].to_owned()
        }
        if k == "proto" {
          let low_p = v.to_lower()
          if low_p == "http" || low_p == "https" {
            proto = Some(low_p)
          }
        } else if k == "host" && is_valid_js_proxy_host(v) {
          host = Some(v)
        }
      }
      None => ()
    }
  }
  (proto, host)
}

///|
fn apply_js_trusted_proxy_url(
  req : @http.Request,
  socket_addr : String,
  trust_proxy : Bool,
  proxy_header_strategy : ProxyHeaderStrategy,
  trusted_proxy_cidrs : Array[String],
  trusted_proxy_hops : Int32,
) -> @http.Request {
  if !trust_proxy ||
    trusted_proxy_hops <= 0 ||
    !is_trusted_proxy_peer_js(socket_addr, trusted_proxy_cidrs) {
    return req
  }
  let allow_forwarded = match proxy_header_strategy {
    ForwardedOnly | ForwardedThenXForwarded => true
    _ => false
  }
  let allow_x_forwarded = match proxy_header_strategy {
    XForwardedOnly | ForwardedThenXForwarded => true
    _ => false
  }
  let mut next_scheme = req.url.scheme
  let mut next_host = req.url.host
  let mut changed = false
  if allow_forwarded {
    match req.headers.get("forwarded") {
      Some(fwd) => {
        let (p, h) = parse_forwarded_proto_host_js(fwd, trusted_proxy_hops)
        match p {
          Some(proto) if proto != next_scheme => {
            next_scheme = proto
            changed = true
          }
          _ => ()
        }
        match h {
          Some(host) if host != next_host => {
            next_host = host
            changed = true
          }
          _ => ()
        }
      }
      None => ()
    }
  }
  let blocked_by_forwarded = allow_forwarded && req.headers.has("forwarded")
  if allow_x_forwarded && !blocked_by_forwarded {
    match req.headers.get("x-forwarded-proto") {
      Some(p) => {
        let hops = split_proxy_hops_js(p)
        if !hops.is_empty() {
          let idx = pick_trusted_hop_index_js(hops.length(), trusted_proxy_hops)
          let proto = hops[idx].to_lower()
          if (proto == "https" || proto == "http") && proto != next_scheme {
            next_scheme = proto
            changed = true
          }
        }
      }
      None => ()
    }
    match req.headers.get("x-forwarded-host") {
      Some(h) => {
        let hops = split_proxy_hops_js(h)
        if !hops.is_empty() {
          let idx = pick_trusted_hop_index_js(hops.length(), trusted_proxy_hops)
          let cand = hops[idx]
          if is_valid_js_proxy_host(cand) && cand != next_host {
            next_host = cand
            changed = true
          }
        }
      }
      None => ()
    }
  }
  if !changed {
    return req
  }
  let next_url_str = if req.url.raw_query.is_empty() {
    "\{next_scheme}://\{next_host}\{req.url.path}"
  } else {
    "\{next_scheme}://\{next_host}\{req.url.path}?\{req.url.raw_query}"
  }
  @http.Request::Request(
    meth=req.meth,
    url=next_url_str,
    headers=req.headers,
    body=req.body,
  ) catch {
    _ => req
  }
}

///|
fn extract_js_client_ip(
  headers : @http.Headers,
  socket_addr : String,
  trust_proxy : Bool,
  proxy_header_strategy : ProxyHeaderStrategy,
  trusted_proxy_cidrs : Array[String],
  trusted_proxy_hops : Int32,
  real_ip_header : String?,
) -> String {
  if trust_proxy && is_trusted_proxy_peer_js(socket_addr, trusted_proxy_cidrs) {
    // 1. Highest priority: explicit edge/proxy real IP header (e.g. CF-Connecting-IP / Fly-Client-IP / X-Real-IP)
    match real_ip_header {
      Some(hdr_name) if !hdr_name.trim().is_empty() =>
        match headers.get(hdr_name.trim()) {
          Some(raw_ip) =>
            match normalize_forwarded_ip_js(raw_ip) {
              Some(ip) => return ip
              None => ()
            }
          None => ()
        }
      _ => ()
    }
    if trusted_proxy_hops > 0 {
      let allow_forwarded = match proxy_header_strategy {
        ForwardedOnly | ForwardedThenXForwarded => true
        _ => false
      }
      let allow_x_forwarded = match proxy_header_strategy {
        XForwardedOnly | ForwardedThenXForwarded => true
        _ => false
      }
      if allow_forwarded {
        // 2. RFC 7239 Forwarded: for=... (quote-aware, right-to-left by trusted_proxy_hops).
        //    Never fall through to X-Forwarded-For when Forwarded is present with unknown/_hidden.
        match headers.get("forwarded") {
          Some(fwd) => {
            let hops = split_proxy_hops_js(fwd)
            if !hops.is_empty() {
              let idx = pick_trusted_hop_index_js(
                hops.length(),
                trusted_proxy_hops,
              )
              for part in split_quoted_delim_js(hops[idx], ';') {
                match part.find("=") {
                  Some(eq_idx) =>
                    if part[:eq_idx].trim().to_lower() == "for" {
                      match
                        normalize_forwarded_ip_js(part[eq_idx + 1:].to_owned()) {
                        Some(ip) => return ip
                        None => return socket_addr
                      }
                    }
                  None => ()
                }
              }
              return socket_addr
            }
          }
          None => ()
        }
      }
      if allow_x_forwarded {
        // 3. X-Forwarded-For (right-to-left by trusted_proxy_hops, immune to spoofed leftmost hops)
        match headers.get("x-forwarded-for") {
          Some(xff) => {
            let hops = split_proxy_hops_js(xff)
            if !hops.is_empty() {
              let idx = pick_trusted_hop_index_js(
                hops.length(),
                trusted_proxy_hops,
              )
              match normalize_forwarded_ip_js(hops[idx]) {
                Some(ip) => return ip
                None => ()
              }
            }
          }
          None => ()
        }
      }
    }
  }
  socket_addr
}

///|
fn apply_js_public_origin(
  req : @http.Request,
  public_origin : String?,
) -> @http.Request {
  match public_origin {
    None => req
    Some(raw) => {
      let trimmed = raw.trim().to_owned()
      if trimmed.is_empty() {
        return req
      }
      let mut base = trimmed
      while base.length() > 1 && base.has_suffix("/") {
        base = base[:base.length() - 1].to_owned()
      }
      let path_part = if req.url.path.has_prefix("/") {
        req.url.path
      } else {
        "/\{req.url.path}"
      }
      let full = if req.url.raw_query.is_empty() {
        "\{base}\{path_part}"
      } else {
        "\{base}\{path_part}?\{req.url.raw_query}"
      }
      let parsed = @url.Url::parse(full) catch { _ => return req }
      { ..req, url: parsed, }
    }
  }
}

///|
pub fn to_fetch_handler(
  app : @core.App,
  env_mapper? : (JsEnv) -> @runtime.Env,
  proxy~ : TrustProxyOptions = TrustProxyOptions::TrustProxyOptions(),
  public_origin? : String,
) -> (JsRequest, JsEnv, JsExecutionContext) -> @js_async.Promise[JsResponse] {
  ignore(app.freeze()) catch {
    _ => ()
  }
  (js_req, js_env, js_ctx) => {
    let abort_signal : @js_async.AbortSignal? = if js_req_has_signal(js_req) {
      Some(js_req_signal(js_req))
    } else {
      None
    }
    @js_async.Promise::from_async(abort_signal?, () => {
      let base_env = match env_mapper {
        Some(mapper) => mapper(js_env)
        None => @runtime.Env::Env()
      }
      let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=task => {
        let p = @js_async.Promise::from_async(() => task())
        js_wait_until(js_ctx, p)
      })
      let reader_ref : Ref[@js_async.ReadableStream?] = { val: None, }
      defer (match reader_ref.val {
        Some(r) => {
          reader_ref.val = None
          r.close()
        }
        None => ()
      })
      let web_req = js_request_to_webstd(js_req, reader_ref) catch {
        _ => {
          let err_resp = @core.HttpError::BadRequest(
            "invalid request URL",
            loc=None,
          ).to_response()
          let flat = flatten_response_headers(err_resp)
          return js_make_text_response(
            err_resp.status,
            flat,
            err_resp.body.read_all_text(),
          )
        }
      }
      let raw_socket_ip = js_req_remote_addr(js_req)
      let socket_ip = normalize_forwarded_ip_js(raw_socket_ip).unwrap_or(
        raw_socket_ip,
      )
      let client_ip = extract_js_client_ip(
        web_req.headers,
        socket_ip,
        proxy.enabled,
        proxy.strategy,
        proxy.trusted_cidrs,
        proxy.trusted_hops,
        proxy.real_ip_header,
      )
      let has_public_origin = match public_origin {
        Some(raw) => !raw.trim().is_empty()
        None => false
      }
      let web_req = if has_public_origin {
        apply_js_public_origin(web_req, public_origin)
      } else {
        apply_js_trusted_proxy_url(
          web_req,
          socket_ip,
          proxy.enabled,
          proxy.strategy,
          proxy.trusted_cidrs,
          proxy.trusted_hops,
        )
      }
      let ws_slot = @runtime.WsUpgradeSlot::WsUpgradeSlot()
      let env_with_ws = base_env.with_binding(
        @runtime.ws_upgrade_slot_key, ws_slot,
      )
      let env = if client_ip.is_empty() {
        env_with_ws
      } else {
        env_with_ws.with_binding(@core.remote_addr_key, client_ip)
      }
      let resp = app.fetch(web_req, env~, exec_ctx~)
      if resp.status == 101 {
        match ws_slot.take() {
          Some(ws_cb) => {
            let ws_flat = flatten_response_headers(resp)
            if js_ws_has_pair() {
              let pair = js_create_ws_pair()
              let client = pair[0]
              let server = pair[1]
              let peer = JsWsPeer::from_js_socket(server)
              js_ws_accept(server)
              let ws_promise = @js_async.Promise::from_async(() => {
                defer @async.protect_from_cancel(() => peer.close())
                ws_cb(peer as &@runtime.WsPeer)
              })
              js_wait_until(js_ctx, ws_promise)
              return js_make_ws_upgrade_response(client, ws_flat)
            } else {
              return js_make_internal_ws_handoff_response(
                js_ws => {
                  @js_async.Promise::from_async(() => {
                    let peer = JsWsPeer::from_js_socket(js_ws)
                    defer @async.protect_from_cancel(() => peer.close())
                    ws_cb(peer as &@runtime.WsPeer)
                  })
                },
                ws_flat,
              )
            }
          }
          None => ()
        }
      }
      let flat = flatten_response_headers(resp)
      // ADAPT-04: Fetch API strictly forbids non-null body for 1xx/204/205/304 and HEAD
      let is_null_body_status = (resp.status >= 100 && resp.status < 200) ||
        resp.status == 204 ||
        resp.status == 205 ||
        resp.status == 304
      if is_null_body_status || web_req.meth == @http.Method::Head {
        match resp.body {
          @http.Body::Stream(stream) => (stream.cancel)("null_body_status")
          _ => ()
        }
        return js_make_empty_response(resp.status, flat)
      }
      match resp.body {
        @http.Body::Empty => js_make_empty_response(resp.status, flat)
        @http.Body::Text(s) => js_make_text_response(resp.status, flat, s)
        @http.Body::Bytes(b) => js_make_bytes_response(resp.status, flat, b)
        @http.Body::Stream(stream) => {
          let cancelled = Ref(false)
          // Transfer request-body reader cleanup ownership to the streaming response so
          // pass-through streaming responses are not prematurely closed on handler return.
          let pump_reader = reader_ref.val
          reader_ref.val = None
          let cleanup_once = () => {
            if !cancelled.val {
              cancelled.val = true
              (stream.cancel)("stream_closed")
              match pump_reader {
                Some(r) => r.close()
                None => ()
              }
            }
          }
          let pull_next = () => {
            @js_async.Promise::from_async(() => {
              let mut result = js_pull_done()
              while !cancelled.val {
                let next = (stream.next_chunk)() catch {
                  _ => {
                    cleanup_once()
                    break
                  }
                }
                match next {
                  Some(chunk) =>
                    if !chunk.is_empty() {
                      if !cancelled.val {
                        result = js_pull_value(chunk)
                      }
                      break
                    }
                  None => {
                    cleanup_once()
                    break
                  }
                }
              }
              result
            })
          }
          let pull_stream = js_make_pull_stream(pull_next, cleanup_once)
          js_make_stream_response(resp.status, flat, pull_stream)
        }
      }
    })
  }
}
