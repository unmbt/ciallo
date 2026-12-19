///|
#derive(Debug, Eq)
pub(all) struct NativeServerOptions {
  host : String
  port : Int32
  max_connections : Int32
  reuse_addr : Bool
  /// 是否注册进程全局 SIGINT/SIGTERM 信号取消钩子（默认 true；并行单测传 false 并直接通过 server_task.cancel() 触发无干扰优雅排空）
  install_signal_handlers : Bool
  request_timeout_ms : Int32?
  /// 空闲 Keep-Alive 连接等待下一次请求头的超时毫秒数（默认 65_000ms）
  keep_alive_timeout_ms : Int32
  /// 新建连接首次读取完整 HTTP 请求头的超时毫秒数（默认 15_000ms，防 Slowloris）
  header_timeout_ms : Int32
  /// 单次请求体分块读取超时毫秒数（默认 15_000ms，防 RUDY 慢速 Body 耗尽连接）
  body_read_timeout_ms : Int32
  /// 请求 URL 最大字节数（默认 8_192，超限返回 414 并断连）
  max_url_bytes : Int32
  /// 请求头总字节上限（默认 65_536，超限返回 431 并断连）
  max_header_bytes : Int32
  /// 单条 WebSocket 消息最大字节数（默认 16 MiB）
  max_ws_message_bytes : Int64
  shutdown_timeout_ms : Int32
  /// URL 补全优先级：public_origin > (proxy.enabled=true 时按 proxy.strategy 解析代理头) > 校验后的 Host 头 > http://{listen_addr}
  public_origin : String?
  /// 反向代理信任配置（与 `ciallo-js` 共享 `TrustProxyOptions`）
  proxy : TrustProxyOptions
}

///|
pub fn NativeServerOptions::NativeServerOptions(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 8080,
  max_connections~ : Int32 = 1024,
  reuse_addr~ : Bool = true,
  install_signal_handlers~ : Bool = true,
  request_timeout_ms? : Int32,
  keep_alive_timeout_ms~ : Int32 = 65_000,
  header_timeout_ms~ : Int32 = 15_000,
  body_read_timeout_ms~ : Int32 = 15_000,
  max_url_bytes~ : Int32 = 8_192,
  max_header_bytes~ : Int32 = 65_536,
  max_ws_message_bytes~ : Int64 = 16_777_216L,
  shutdown_timeout_ms~ : Int32 = 5000,
  public_origin? : String,
  proxy~ : TrustProxyOptions = TrustProxyOptions::TrustProxyOptions(),
) -> NativeServerOptions {
  {
    host,
    port,
    max_connections,
    reuse_addr,
    install_signal_handlers,
    request_timeout_ms,
    keep_alive_timeout_ms,
    header_timeout_ms,
    body_read_timeout_ms,
    max_url_bytes,
    max_header_bytes,
    max_ws_message_bytes,
    shutdown_timeout_ms,
    public_origin,
    proxy,
  }
}

///|
priv enum ConnPhase {
  Idle
  InFlight
}

///|
priv struct ConnSlot {
  mut phase : ConnPhase
  cancel_conn : () -> Unit
  force_close : () -> Unit
}

///|
priv struct ServerState {
  mut shutting_down : Bool
  mut force_cancelled : Bool
  mut in_flight : Int32
  drain_cond : @async.Cond
  shutdown_cond : @async.Cond
  connections : Map[Int32, ConnSlot]
  mut next_conn_id : Int32
}

///|
fn cancel_all_idle_conns(state : ServerState) -> Unit {
  if state.connections.is_empty() {
    return
  }
  let cancels : Array[() -> Unit] = []
  state.connections.each((_id, slot) => {
    if slot.phase is Idle {
      cancels.push(slot.cancel_conn)
    }
  })
  for cancel_fn in cancels {
    cancel_fn()
  }
}

///|
fn cancel_all_active_requests(state : ServerState) -> Unit {
  state.force_cancelled = true
  if state.connections.is_empty() {
    return
  }
  let cancels : Array[() -> Unit] = []
  state.connections.each((_id, slot) => cancels.push(slot.force_close))
  state.connections.clear()
  for cancel_fn in cancels {
    cancel_fn()
  }
}

///|
fn std_method_to_webstd(m : @std_http.RequestMethod) -> @http.Method {
  match m {
    Get => @http.Method::Get
    Head => @http.Method::Head
    Post => @http.Method::Post
    Put => @http.Method::Put
    Delete => @http.Method::Delete
    Connect => @http.Method::Connect
    Options => @http.Method::Options
    Trace => @http.Method::Trace
    Patch => @http.Method::Patch
    Extension(s) => @http.Method::Custom(s)
  }
}

///|
fn is_valid_host_header(h : String) -> Bool {
  if h.is_empty() {
    return false
  }
  for ch in h {
    let c = ch.to_int()
    if c <= 32 || c == 127 || ch == '/' || ch == '\\' || ch == '@' {
      return false
    }
  }
  true
}

///|
fn strip_trailing_slash(origin : String) -> String {
  let mut end = origin.length()
  while end > 0 && origin.code_unit_at(end - 1) == '/' {
    end = end - 1
  }
  origin[:end].to_owned()
}

///|
fn split_quoted_delim(raw : String, delim : UInt16) -> Array[String] {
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
fn parse_forwarded_proto_host(
  header : String,
  trusted_proxy_hops : Int32,
) -> (String?, String?) {
  let hops = split_quoted_delim(header, ',')
  if hops.is_empty() || trusted_proxy_hops <= 0 {
    return (None, None)
  }
  let idx = pick_trusted_hop_index(hops.length(), trusted_proxy_hops)
  let mut proto : String? = None
  let mut host : String? = None
  for part in split_quoted_delim(hops[idx], ';') {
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
        } else if k == "host" && is_valid_host_header(v) {
          host = Some(v)
        }
      }
      None => ()
    }
  }
  (proto, host)
}

///|
fn build_full_url(
  raw_path : String,
  headers : @http.Headers,
  options : NativeServerOptions,
  listen_addr : String,
  peer_is_trusted_proxy : Bool,
) -> String {
  if raw_path.has_prefix("http://") || raw_path.has_prefix("https://") {
    return raw_path
  }
  let path_part = if raw_path.has_prefix("/") {
    raw_path
  } else {
    "/\{raw_path}"
  }
  let origin = match options.public_origin {
    Some(o) => strip_trailing_slash(o)
    None => {
      let mut resolved : String? = None
      if options.proxy.enabled &&
        peer_is_trusted_proxy &&
        options.proxy.trusted_hops > 0 {
        let allow_forwarded = match options.proxy.strategy {
          ForwardedOnly | ForwardedThenXForwarded => true
          _ => false
        }
        let allow_x_forwarded = match options.proxy.strategy {
          XForwardedOnly | ForwardedThenXForwarded => true
          _ => false
        }
        if allow_forwarded {
          match headers.get("forwarded") {
            Some(fwd) => {
              let (p, h) = parse_forwarded_proto_host(
                fwd,
                options.proxy.trusted_hops,
              )
              match h {
                Some(host) => {
                  let scheme = p.unwrap_or("http")
                  resolved = Some("\{scheme}://\{host}")
                }
                None =>
                  match p {
                    Some(scheme) if scheme == "https" =>
                      match headers.get("host") {
                        Some(req_h) if is_valid_host_header(
                            req_h.trim().to_owned(),
                          ) =>
                          resolved = Some(
                            "\{scheme}://\{req_h.trim().to_owned()}",
                          )
                        _ => ()
                      }
                    _ => ()
                  }
              }
            }
            None => ()
          }
        }
        let blocked_by_forwarded = allow_forwarded && headers.has("forwarded")
        if resolved is None && allow_x_forwarded && !blocked_by_forwarded {
          let xfp = match headers.get("x-forwarded-proto") {
            Some(p) => {
              let proto_hops = split_proxy_hops(p)
              if proto_hops.is_empty() {
                "http"
              } else {
                let proto_idx = pick_trusted_hop_index(
                  proto_hops.length(),
                  options.proxy.trusted_hops,
                )
                if proto_hops[proto_idx].to_lower() == "https" {
                  "https"
                } else {
                  "http"
                }
              }
            }
            None => "http"
          }
          match headers.get("x-forwarded-host") {
            Some(xfh) => {
              let host_hops = split_proxy_hops(xfh)
              if !host_hops.is_empty() {
                let host_idx = pick_trusted_hop_index(
                  host_hops.length(),
                  options.proxy.trusted_hops,
                )
                let host_candidate = host_hops[host_idx]
                if is_valid_host_header(host_candidate) {
                  resolved = Some("\{xfp}://\{host_candidate}")
                }
              }
            }
            None =>
              if xfp == "https" {
                match headers.get("host") {
                  Some(h) if is_valid_host_header(h.trim().to_owned()) =>
                    resolved = Some("https://\{h.trim().to_owned()}")
                  _ => ()
                }
              }
          }
        }
      }
      match resolved {
        Some(o) => o
        None =>
          match headers.get("host") {
            Some(h) if is_valid_host_header(h.trim().to_owned()) =>
              "http://\{h.trim().to_owned()}"
            _ => "http://\{listen_addr}"
          }
      }
    }
  }
  "\{origin}\{path_part}"
}

///|
fn webstd_cookie_to_std_checked(
  cookie : @http.Cookie,
) -> @std_http.Cookie raise @http.CookieError {
  // Strictly reject any cookie containing CR/LF/NUL/; header-injection characters or invalid prefixes
  ignore(cookie.to_set_cookie_header_checked())
  let extensions : Array[String] = []
  match cookie.same_site {
    Some(@http.SameSite::Lax) => extensions.push("SameSite=Lax")
    Some(@http.SameSite::Strict) => extensions.push("SameSite=Strict")
    Some(@http.SameSite::None) => extensions.push("SameSite=None")
    None => ()
  }
  if cookie.partitioned {
    extensions.push("Partitioned")
  }
  let normalized_domain : String? = match cookie.domain {
    Some(d) if !d.is_empty() => Some(d)
    _ => None
  }
  @std_http.Cookie::Cookie(
    cookie.name,
    cookie.value,
    path?=cookie.path,
    expires_raw?=cookie.expires,
    max_age?=cookie.max_age,
    domain?=normalized_domain,
    secure=cookie.secure,
    http_only=cookie.http_only,
    extensions~,
  )
}

///|
fn request_may_have_body(headers : @http.Headers) -> Bool {
  if headers.has("transfer-encoding") {
    return true
  }
  match headers.get("content-length") {
    Some(raw) =>
      match (Some(@string.parse_int64(raw.trim())) catch { _ => None }) {
        Some(n) => n > 0L
        None => true
      }
    None => false
  }
}

///|
fn normalize_forwarded_for_value(raw : String) -> String? {
  let mut v = raw.trim().to_owned()
  if v.length() >= 2 && v.has_prefix("\"") && v.has_suffix("\"") {
    v = v[1:v.length() - 1].to_owned()
  }
  let lower = v.to_lower()
  if v.is_empty() || lower == "unknown" || v.has_prefix("_") {
    return None
  }
  if v.has_prefix("[") {
    // [::1]:12345 or [::1] -> ::1
    match v.find("]") {
      Some(close_idx) if close_idx > 1 => {
        let inner = v[1:close_idx].to_owned()
        if is_valid_ip_literal(inner) {
          Some(inner)
        } else {
          None
        }
      }
      _ => None
    }
  } else {
    // Strip optional :port for IPv4 (only if single colon)
    let stripped = match v.find(":") {
      Some(idx) => {
        let rest = v[idx + 1:].to_owned()
        if rest.contains(":") {
          // Bare IPv6 address
          v
        } else {
          v[:idx].to_owned()
        }
      }
      None => v
    }
    if is_valid_ip_literal(stripped) {
      Some(stripped)
    } else {
      None
    }
  }
}

///|
fn split_proxy_hops(raw : String) -> Array[String] {
  split_quoted_delim(raw, ',')
}

///|
fn pick_trusted_hop_index(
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
fn extract_client_ip(
  headers : @http.Headers,
  socket_addr : String,
  options : NativeServerOptions,
  peer_is_trusted_proxy : Bool,
) -> String {
  if options.proxy.enabled && peer_is_trusted_proxy {
    // 1. Highest priority: explicit edge/proxy real IP header (e.g. CF-Connecting-IP / Fly-Client-IP / X-Real-IP)
    match options.proxy.real_ip_header {
      Some(hdr_name) if !hdr_name.trim().is_empty() =>
        match headers.get(hdr_name.trim()) {
          Some(raw_ip) =>
            match normalize_forwarded_for_value(raw_ip) {
              Some(ip) => return ip
              None => ()
            }
          None => ()
        }
      _ => ()
    }
    if options.proxy.trusted_hops > 0 {
      let allow_forwarded = match options.proxy.strategy {
        ForwardedOnly | ForwardedThenXForwarded => true
        _ => false
      }
      let allow_x_forwarded = match options.proxy.strategy {
        XForwardedOnly | ForwardedThenXForwarded => true
        _ => false
      }
      if allow_forwarded {
        // 2. RFC 7239 Forwarded: for=... (quote-aware, right-to-left by trusted_proxy_hops).
        //    If Forwarded is present with hops whose selected entry is `unknown`/`_hidden`,
        //    do NOT fall through to potentially spoofed X-Forwarded-For.
        match headers.get("forwarded") {
          Some(fwd) => {
            let hops = split_proxy_hops(fwd)
            if !hops.is_empty() {
              let idx = pick_trusted_hop_index(
                hops.length(),
                options.proxy.trusted_hops,
              )
              for part in split_quoted_delim(hops[idx], ';') {
                match part.find("=") {
                  Some(eq_idx) => {
                    let k = part[:eq_idx].trim().to_lower()
                    if k == "for" {
                      match
                        normalize_forwarded_for_value(
                          part[eq_idx + 1:].to_owned(),
                        ) {
                        Some(ip) => return ip
                        None => return socket_addr
                      }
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
            let hops = split_proxy_hops(xff)
            if !hops.is_empty() {
              let idx = pick_trusted_hop_index(
                hops.length(),
                options.proxy.trusted_hops,
              )
              match normalize_forwarded_for_value(hops[idx]) {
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
fn is_valid_non_neg_int_str(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for ch in s {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return false
    }
  }
  true
}

///|
fn is_error_force_close_status(status : Int32) -> Bool {
  status == 400 ||
  status == 408 ||
  status == 413 ||
  status == 414 ||
  status == 431 ||
  status >= 500
}

///|

///|
/// ADAPT-02: Enforces URL UTF-8 byte length (`414`), total header UTF-8 byte size (`431`),
/// and RFC 9112 §6.3 `Transfer-Encoding` + `Content-Length` smuggling rejection (`400`).
/// Note: Header OOM during `conn.read_request()` itself is bounded by stdlib `core/async/http`
/// request parser; this guard rejects oversized heads and TE+CL smuggling before dispatch
/// for both HTTP and `ws_routes` WebSocket upgrades.
fn check_request_protocol_limits(
  req_hdr : @std_http.RequestHeader,
  options : NativeServerOptions,
) -> @http.Response? {
  let mut total_header_bytes = 0
  let mut has_te = false
  let mut has_cl = false
  req_hdr.headers.each((k, v) => {
    total_header_bytes = total_header_bytes +
      @utf8.encode(k.0).length() +
      @utf8.encode(v).length() +
      4
    let lower_k = k.0.to_lower()
    if lower_k == "transfer-encoding" {
      has_te = true
    } else if lower_k == "content-length" {
      has_cl = true
    }
  })
  if options.max_url_bytes > 0 &&
    @utf8.encode(req_hdr.path).length() > options.max_url_bytes {
    Some(
      @core.HttpError::Custom(
        status=414,
        code="URI_TOO_LONG",
        message="Request URI exceeds max_url_bytes",
        extensions=None,
        loc=None,
      ).to_response(),
    )
  } else if options.max_header_bytes > 0 &&
    total_header_bytes > options.max_header_bytes {
    Some(
      @core.HttpError::Custom(
        status=431,
        code="REQUEST_HEADER_FIELDS_TOO_LARGE",
        message="Request headers exceed max_header_bytes",
        extensions=None,
        loc=None,
      ).to_response(),
    )
  } else if has_te && has_cl {
    Some(
      @core.HttpError::BadRequest(
        "RFC 9112: Transfer-Encoding and Content-Length must not both be present",
        loc=None,
      ).to_response(),
    )
  } else {
    None
  }
}

///|
async fn handle_single_request(
  app : @core.App,
  conn : @std_http.ServerConnection,
  req_hdr : @std_http.RequestHeader,
  base_env : @runtime.Env,
  options : NativeServerOptions,
  listen_addr : String,
  state : ServerState,
  conn_exec_group : @async.TaskGroup,
) -> Bool {
  let req_headers = @http.Headers::Headers()
  req_hdr.headers.each((k, v) => req_headers.append(k.0, v))
  let protocol_reject_resp = check_request_protocol_limits(req_hdr, options)
  let raw_socket_addr = conn.remote_addr().to_string()
  let socket_ip = normalize_forwarded_for_value(raw_socket_addr).unwrap_or(
    raw_socket_addr,
  )
  let peer_is_trusted_proxy = is_trusted_proxy_peer(
    socket_ip,
    options.proxy.trusted_cidrs,
  )
  let full_url = build_full_url(
    req_hdr.path,
    req_headers,
    options,
    listen_addr,
    peer_is_trusted_proxy,
  )
  let remote_str = extract_client_ip(
    req_headers, socket_ip, options, peer_is_trusted_proxy,
  )
  let ws_upgrade = is_ws_upgrade_request(req_hdr)
  let ws_slot : @runtime.WsUpgradeSlot? = if ws_upgrade {
    Some(@runtime.WsUpgradeSlot::WsUpgradeSlot())
  } else {
    None
  }
  let req_env = match ws_slot {
    Some(slot) =>
      base_env
      .with_binding(@core.remote_addr_key, remote_str)
      .with_binding(@runtime.ws_upgrade_slot_key, slot)
    None => base_env.with_binding(@core.remote_addr_key, remote_str)
  }
  let has_body = request_may_have_body(req_headers)
  let body_eof : Ref[Bool] = { val: !has_body, }
  let body_aborted : Ref[Bool] = { val: false, }
  let body_timed_out : Ref[Bool] = { val: false, }
  let body_deadline_ms : Int64 = if options.body_read_timeout_ms > 0 {
    @async.now() + options.body_read_timeout_ms.to_int64()
  } else {
    0L
  }
  let req_body : @http.Body = if has_body {
    @http.Body::Stream(
      @http.ByteStream::ByteStream(
        next_chunk=() => {
          if body_eof.val || body_aborted.val {
            return None
          }
          let chunk_opt = if options.body_read_timeout_ms > 0 {
            let rem_ms = body_deadline_ms - @async.now()
            if rem_ms <= 0L {
              body_aborted.val = true
              body_timed_out.val = true
              raise @http.StreamError::StreamAborted(
                "request body read exceeded cumulative deadline",
              )
            }
            let wait_ms = if rem_ms > 2_147_483_647L {
              2_147_483_647
            } else {
              rem_ms.to_int()
            }
            @async.with_timeout(wait_ms, () => conn.read()) catch {
              @async.TimeoutError => {
                body_aborted.val = true
                body_timed_out.val = true
                raise @http.StreamError::StreamAborted(
                  "request body read timed out",
                )
              }
              err => {
                body_aborted.val = true
                raise @http.StreamError::StreamReadError("\{Repr(err)}")
              }
            }
          } else {
            conn.read() catch {
              err => {
                body_aborted.val = true
                raise @http.StreamError::StreamReadError("\{Repr(err)}")
              }
            }
          }
          match chunk_opt {
            Some(chunk) => Some(chunk)
            None => {
              body_eof.val = true
              None
            }
          }
        },
        cancel=_ => body_aborted.val = true,
      ),
    )
  } else {
    @http.Body::Empty
  }

  let web_req_opt = Some(
    @http.Request::Request(
      meth=std_method_to_webstd(req_hdr.meth),
      url=full_url,
      headers=req_headers,
      body=req_body,
    ),
  ) catch {
    _ => None
  }

  let mut force_close = state.shutting_down
  let mut bg_tasks : Array[@async.Task[Unit]]? = None
  let mut req_completed = false
  let mut timed_out = false
  defer (match bg_tasks {
    Some(tasks) =>
      if !req_completed ||
        timed_out ||
        state.force_cancelled ||
        @async.is_being_cancelled() {
        for t in tasks {
          t.cancel()
        }
      }
    None => ()
  })
  try {
    let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=task => {
      let t = conn_exec_group.spawn(allow_failure=true, task)
      match bg_tasks {
        Some(arr) => arr.push(t)
        None => bg_tasks = Some([t])
      }
    })
    let resp = match protocol_reject_resp {
      Some(rej) => {
        force_close = true
        rej
      }
      None =>
        match web_req_opt {
          None =>
            @core.HttpError::BadRequest("invalid request URL", loc=None).to_response()
          Some(web_req) =>
            match options.request_timeout_ms {
              Some(ms) =>
                @async.with_timeout(ms, () => {
                  app.fetch(web_req, env=req_env, exec_ctx~)
                }) catch {
                  @async.TimeoutError => {
                    timed_out = true
                    @core.HttpError::Custom(
                      status=408,
                      code="REQUEST_TIMEOUT",
                      message="Request timed out",
                      extensions=None,
                      loc=None,
                    ).to_response()
                  }
                  err => raise err
                }
              None => app.fetch(web_req, env=req_env, exec_ctx~)
            }
        }
    }
    let resp = if body_timed_out.val {
      match resp.body {
        @http.Body::Stream(stream) => (stream.cancel)("body_read_timeout")
        _ => ()
      }
      timed_out = true
      force_close = true
      @core.HttpError::Custom(
        status=408,
        code="REQUEST_TIMEOUT",
        message="Request body read timed out",
        extensions=None,
        loc=None,
      ).to_response()
    } else {
      resp
    }

    let drain_bg_tasks = async fn() -> Unit {
      exec_ctx.drain_background()
      if !timed_out && !state.force_cancelled {
        match bg_tasks {
          Some(tasks) => {
            let mut i = 0
            while i < tasks.length() {
              ignore(tasks[i].wait()) catch {
                _ => ()
              }
              i += 1
            }
          }
          None => ()
        }
      }
    }

    // First-class App::ws upgrade path: route passed all pipeline guards and returned 101.
    // Note: non-101 upgrade rejections fall through below with all response headers & Set-Cookie preserved;
    // on 101 success, `moonbitlang/core/async/websocket::Conn::from_http_server` currently does not accept
    // extra handshake response headers (upstream stdlib limitation tracked in docs/fix-plan.md TASK-09).
    if resp.status == 101 {
      match ws_slot {
        Some(slot) =>
          match slot.take() {
            Some(ws_cb) => {
              let ws = @std_ws.Conn::from_http_server(req_hdr, conn)
              let wrapped = NativeWsConn::wrap(
                ws,
                max_message_bytes=options.max_ws_message_bytes,
              )
              defer wrapped.close()
              ws_cb(wrapped as &@runtime.WsPeer)
              drain_bg_tasks()
              req_completed = true
              return true
            }
            None => ()
          }
        None => ()
      }
    }

    // Early-abort unread-body DoS defense + error/shutdown close policy
    let unread_body = has_body && !body_eof.val
    if state.shutting_down ||
      is_error_force_close_status(resp.status) ||
      unread_body {
      force_close = true
    }

    // Filter untrusted Content-Length / Transfer-Encoding and fold headers
    let forbid_body_and_cl = (resp.status >= 100 && resp.status < 200) ||
      resp.status == 204 ||
      resp.status == 304
    let is_head = req_hdr.meth == @std_http.RequestMethod::Head
    let mut head_preserved_cl : String? = None
    let extra_headers : Map[@std_http.CaseInsensitiveString, String] = Map([])
    let std_cookies : Array[@std_http.Cookie] = []
    let grouped : Map[String, Array[String]] = Map([])
    for pair in resp.headers.entries() {
      let k = pair.0
      let v = pair.1
      if k == "content-length" {
        if is_head && !forbid_body_and_cl {
          let trimmed = v.trim().to_owned()
          if is_valid_non_neg_int_str(trimmed) {
            head_preserved_cl = Some(trimmed)
          }
        }
        continue
      }
      if k == "transfer-encoding" {
        continue
      }
      if k == "set-cookie" {
        match @http.Cookie::parse_set_cookie(v) {
          Some(parsed_c) =>
            try webstd_cookie_to_std_checked(parsed_c) catch {
              err =>
                @stdio.stderr.write(
                  @utf8.encode(
                    "[ciallo-native] dropped invalid Set-Cookie '\{parsed_c.name}': \{Repr(err)}\n",
                  ),
                ) catch {
                  _ => ()
                }
            } noraise {
              sc => std_cookies.push(sc)
            }
          None => ()
        }
        continue
      }
      match grouped.get(k) {
        Some(arr) => arr.push(v)
        None => grouped[k] = [v]
      }
    }
    grouped.each((k, vals) => {
      extra_headers[@std_http.CaseInsensitiveString(k)] = vals.join(", ")
    })
    // 1:1 zero-reparse structured Cookie bridge
    for c in resp.cookies {
      try webstd_cookie_to_std_checked(c) catch {
        err =>
          @stdio.stderr.write(
            @utf8.encode(
              "[ciallo-native] dropped invalid Set-Cookie '\{c.name}': \{Repr(err)}\n",
            ),
          ) catch {
            _ => ()
          }
      } noraise {
        sc => std_cookies.push(sc)
      }
    }

    // RFC 9110: forbid Content-Length on 1xx/204/304; preserve Content-Length on HEAD while omitting body
    let pre_encoded_body : Bytes? = if forbid_body_and_cl {
      None
    } else if is_head {
      match resp.body {
        @http.Body::Empty =>
          match head_preserved_cl {
            Some(cl) =>
              extra_headers[@std_http.CaseInsensitiveString("content-length")] = cl
            None => ()
          }
        @http.Body::Bytes(b) =>
          extra_headers[@std_http.CaseInsensitiveString("content-length")] = b
            .length()
            .to_string()
        @http.Body::Text(s) =>
          extra_headers[@std_http.CaseInsensitiveString("content-length")] = @utf8.encode(
              s,
            )
            .length()
            .to_string()
        @http.Body::Stream(_) => ()
      }
      None
    } else {
      match resp.body {
        @http.Body::Empty => {
          extra_headers[@std_http.CaseInsensitiveString("content-length")] = "0"
          None
        }
        @http.Body::Bytes(b) => {
          extra_headers[@std_http.CaseInsensitiveString("content-length")] = b
            .length()
            .to_string()
          Some(b)
        }
        @http.Body::Text(s) => {
          let utf8_bytes = @utf8.encode(s)
          extra_headers[@std_http.CaseInsensitiveString("content-length")] = utf8_bytes
            .length()
            .to_string()
          Some(utf8_bytes)
        }
        @http.Body::Stream(_) => None
      }
    }

    if force_close {
      extra_headers[@std_http.CaseInsensitiveString("connection")] = "close"
    } else if req_headers.get("connection").map(s => s.to_lower()) ==
      Some("close") {
      force_close = true
      extra_headers[@std_http.CaseInsensitiveString("connection")] = "close"
    }

    let reason = @http.status_reason(resp.status)
    conn.send_response(resp.status, reason, extra_headers~, cookies=std_cookies)
    if !forbid_body_and_cl && !is_head {
      match resp.body {
        @http.Body::Empty => ()
        @http.Body::Bytes(_) | @http.Body::Text(_) =>
          match pre_encoded_body {
            Some(bytes) => if !bytes.is_empty() { conn.write(bytes) }
            None => ()
          }
        @http.Body::Stream(stream) => {
          defer (stream.cancel)("stream_closed")
          for ;; {
            match (stream.next_chunk)() {
              Some(chunk) =>
                if !chunk.is_empty() {
                  conn.write(chunk)
                  conn.flush_partial_data()
                }
              None => break
            }
          }
        }
      }
    }
    conn.end_response()
    // Drain any pending wait_until tasks within this request scope (zero overhead when unused)
    drain_bg_tasks()
    req_completed = true
  } catch {
    _ => force_close = true
  }
  force_close
}

///|
async fn handle_connection(
  app : @core.App,
  ws_routes : Map[String, NativeWsHandler],
  conn : @std_http.ServerConnection,
  base_env : @runtime.Env,
  options : NativeServerOptions,
  listen_addr : String,
  state : ServerState,
  conn_exec_group : @async.TaskGroup,
  slot : ConnSlot,
) -> Unit {
  let mut is_first_request = true
  for ;; {
    if state.shutting_down {
      break
    }
    // Stage A: idle Keep-Alive / initial header wait directly in unshielded `conn_task`.
    // First request is bounded by `header_timeout_ms` (Slowloris defense);
    // subsequent Keep-Alive iterations are bounded by `keep_alive_timeout_ms`.
    // Shutdown cancels `conn_task` via `slot.cancel_conn` while `slot.phase == Idle`,
    // cancelling `conn.read_request()` cleanly BEFORE `defer conn.close()`.
    slot.phase = Idle
    let read_timeout_ms = if is_first_request {
      options.header_timeout_ms
    } else {
      options.keep_alive_timeout_ms
    }
    let req_hdr_opt : @std_http.RequestHeader? = if read_timeout_ms > 0 {
      @async.with_timeout_opt(read_timeout_ms, () => conn.read_request()) catch {
        _ => None
      }
    } else {
      Some(conn.read_request()) catch {
        _ => None
      }
    }
    let req_hdr = match req_hdr_opt {
      Some(h) => h
      None => break
    }
    is_first_request = false
    if state.shutting_down || state.force_cancelled {
      break
    }
    // Check first-class WebSocket upgrade before HTTP dispatch (only if protocol limits pass)
    if is_ws_upgrade_request(req_hdr) &&
      check_request_protocol_limits(req_hdr, options) is None {
      let path_only = request_path_only(req_hdr.path)
      match ws_routes.get(path_only) {
        Some(ws_handler) => {
          slot.phase = InFlight
          state.in_flight = state.in_flight + 1
          defer {
            state.in_flight = state.in_flight - 1
            slot.phase = Idle
            if state.in_flight == 0 {
              state.drain_cond.broadcast()
            }
          }
          handle_ws_upgrade(
            conn,
            req_hdr,
            ws_handler,
            max_message_bytes=options.max_ws_message_bytes,
          ) catch {
            _ => ()
          }
          break
        }
        None => ()
      }
    }
    // Stage B: in-flight HTTP dispatch directly in `conn_task` — zero per-request
    // TaskGroup, zero per-request child coroutine spawn, and zero map insert/remove!
    // Unshielded execution preserves `request_timeout_ms` and SSE `: ping` keepalive,
    // while the outer connection-level `protect_from_cancel` + `slot.phase = InFlight`
    // shields in-flight requests during graceful shutdown drain.
    slot.phase = InFlight
    state.in_flight = state.in_flight + 1
    let should_close = {
      defer {
        state.in_flight = state.in_flight - 1
        slot.phase = Idle
        if state.in_flight == 0 {
          state.drain_cond.broadcast()
        }
      }
      handle_single_request(
        app, conn, req_hdr, base_env, options, listen_addr, state, conn_exec_group,
      )
    }
    if should_close || state.shutting_down || state.force_cancelled {
      break
    }
  }
}

///|
/// Connection-level supervisor (spawned once per accepted TCP socket):
/// wraps an unshielded `conn_task` inside a single shielded `TaskGroup` and registers
/// `ConnSlot` once in `state.connections` for the entire Keep-Alive lifetime.
async fn run_connection(
  app : @core.App,
  ws_routes : Map[String, NativeWsHandler],
  conn : @std_http.ServerConnection,
  base_env : @runtime.Env,
  options : NativeServerOptions,
  listen_addr : String,
  state : ServerState,
) -> Unit {
  let conn_id = state.next_conn_id
  state.next_conn_id = conn_id + 1
  defer {
    state.connections.remove(conn_id)
    conn.close()
  }
  if state.shutting_down {
    return
  }
  @async.protect_from_cancel(() => {
    @async.with_task_group(conn_exec_group => {
      let cancel_ref : Ref[(() -> Unit)?] = { val: None, }
      let slot : ConnSlot = {
        phase: Idle,
        cancel_conn: () => {
          match cancel_ref.val {
            Some(f) => f()
            None => ()
          }
        },
        force_close: () => {
          match cancel_ref.val {
            Some(f) => f()
            None => ()
          }
          conn.close()
        },
      }
      state.connections[conn_id] = slot
      defer state.connections.remove(conn_id)
      let conn_task = conn_exec_group.spawn(allow_failure=true, () => {
        handle_connection(
          app, ws_routes, conn, base_env, options, listen_addr, state, conn_exec_group,
          slot,
        )
      })
      cancel_ref.val = Some(() => conn_task.cancel())
      if state.shutting_down {
        conn_task.cancel()
      }
      ignore(conn_task.wait()) catch {
        _ => ()
      }
    }) catch {
      _ => ()
    }
  }) catch {
    _ => ()
  }
}

///|
pub async fn serve(
  app : @core.App,
  options~ : NativeServerOptions = NativeServerOptions::NativeServerOptions(),
  env~ : @runtime.Env = @runtime.Env::Env(),
  on_listen? : (Int32) -> Unit,
) -> Unit {
  serve_with_ws(app, ws_routes=Map([]), options~, env~, on_listen?)
}

///|
/// Serves an HTTP `@core.App` alongside first-class WebSocket upgrade routes
/// powered by `moonbitlang/core/async/websocket`.
pub async fn serve_with_ws(
  app : @core.App,
  ws_routes~ : Map[String, NativeWsHandler],
  options~ : NativeServerOptions = NativeServerOptions::NativeServerOptions(),
  env~ : @runtime.Env = @runtime.Env::Env(),
  on_listen? : (Int32) -> Unit,
) -> Unit {
  ignore(app.freeze())
  if options.install_signal_handlers {
    @signal.set_global_cancellation_signals([
      @signal.Signal::SIGINT,
      @signal.Signal::SIGTERM,
    ])
  }
  let bind_addr = @socket.Addr::parse("\{options.host}:\{options.port}")
  let server = @std_http.Server::Server(
    bind_addr,
    reuse_addr=options.reuse_addr,
  )
  let mut shutdown_defer_registered = false
  errdefer (if !shutdown_defer_registered { server.close() })
  app.start_lifecycles()
  errdefer (if !shutdown_defer_registered {
    @async.protect_from_cancel(() => {
      @async.with_task_group(stop_group => {
        let t = stop_group.spawn(allow_failure=true, () => {
          ignore(
            @async.with_timeout_opt(options.shutdown_timeout_ms, () => {
              app.stop_lifecycles()
            }),
          )
        })
        ignore(t.wait())
      }) catch {
        _ => ()
      }
    })
  })
  let actual_addr = server.local_addr()
  let listen_addr_str = actual_addr.to_string()
  match on_listen {
    Some(cb) => cb(actual_addr.port.to_int())
    None => ()
  }
  let state : ServerState = {
    shutting_down: false,
    force_cancelled: false,
    in_flight: 0,
    drain_cond: @async.Cond::Cond(),
    shutdown_cond: @async.Cond::Cond(),
    connections: Map([]),
    next_conn_id: 1,
  }
  let sem = @async.Semaphore::Semaphore(options.max_connections)

  // Top-level shutdown defer: wake idle connections in <1ms via task cancellation, then spawn NON-SHIELDED child coroutines
  // for independent bounded drain and bounded reverse stop_lifecycles (breaking protect_from_cancel shield!)
  shutdown_defer_registered = true
  defer @async.protect_from_cancel(() => {
    state.shutting_down = true
    state.shutdown_cond.broadcast()
    server.close()
    cancel_all_idle_conns(state)
    @async.with_task_group(drain_group => {
      let t = drain_group.spawn(allow_failure=true, () => {
        if options.shutdown_timeout_ms > 0 {
          ignore(
            @async.with_timeout_opt(options.shutdown_timeout_ms, () => {
              while state.in_flight > 0 {
                state.drain_cond.wait()
              }
            }),
          )
        }
      })
      ignore(t.wait())
    }) catch {
      _ => ()
    }
    cancel_all_active_requests(state)
    @async.with_task_group(stop_group => {
      let t = stop_group.spawn(allow_failure=true, () => {
        ignore(
          @async.with_timeout_opt(options.shutdown_timeout_ms, () => {
            app.stop_lifecycles()
          }),
        )
      })
      ignore(t.wait())
    }) catch {
      _ => ()
    }
  })

  @async.with_task_group(conn_group => {
    // Launch lifecycle background loops (e.g. OTLP periodic flusher) bound to server lifetime
    let default_bg_err : ((String, Error) -> Unit)? = if app.has_background_error_handlers() {
      None
    } else {
      Some((lname, err) => {
        let msg = "[ciallo-native] background lifecycle '\{lname}' failed: \{err}\n"
        conn_group.spawn_bg(no_wait=true, allow_failure=true, () => {
          @stdio.stderr.write(@utf8.encode(msg)) catch {
            _ => ()
          }
        })
      })
    }
    app.spawn_lifecycle_tasks(conn_group, on_error?=default_bg_err)
    // Single server-wide shutdown reaper (replaces per-request watcher coroutines):
    // waits for shutdown, grants `shutdown_timeout_ms` for graceful drain, then cancels
    // any remaining in-flight connections via `state.connections`.
    conn_group.spawn_bg(no_wait=true, allow_failure=true, () => {
      defer @async.protect_from_cancel(() => {
        state.shutting_down = true
        if state.in_flight > 0 {
          if options.shutdown_timeout_ms > 0 {
            @async.with_task_group(reaper_group => {
              let t = reaper_group.spawn(allow_failure=true, () => {
                ignore(
                  @async.with_timeout_opt(options.shutdown_timeout_ms, () => {
                    while state.in_flight > 0 {
                      state.drain_cond.wait()
                    }
                  }),
                )
              })
              ignore(t.wait())
            }) catch {
              _ => ()
            }
          }
          cancel_all_active_requests(state)
        }
      })
      while !state.shutting_down {
        state.shutdown_cond.wait()
      }
    })
    defer {
      state.shutting_down = true
      state.shutdown_cond.broadcast()
      cancel_all_idle_conns(state)
    }
    for ;; {
      if state.shutting_down {
        break
      }
      // Acquire semaphore BEFORE accept() so excess connections remain in kernel SOMAXCONN
      // backlog and cancellation while at max_connections never leaks an accepted socket FD.
      sem.acquire()
      let mut permit_transferred = false
      defer (if !permit_transferred { sem.release() })
      if state.shutting_down {
        break
      }
      let conn = server.accept() catch { _ => break }
      let mut conn_transferred = false
      defer (if !conn_transferred { conn.close() })
      if state.shutting_down {
        break
      }
      conn_group.spawn_bg(no_wait=true, allow_failure=true, () => {
        defer sem.release()
        run_connection(
          app, ws_routes, conn, env, options, listen_addr_str, state,
        )
      })
      conn_transferred = true
      permit_transferred = true
    }
  })
}
