///|
/// Outbound WebSocket connector abstraction for `DevProxyEngine` HMR upgrade proxying
/// (Vite `/@vite/client`, Nuxt HMR, Warren HMR).
pub(open) trait DevWsConnector {
  async fn connect(Self, url : String, headers : @http.Headers) -> &@runtime.WsPeer raise @runtime.RuntimeError
}

///|
/// 开发态热重载代理引擎（三端通用，基于 @runtime.HttpClient 转发至 Vite / Nuxt / Warren 开发服，
/// 禁止自动跟随上游 3xx 重定向，自动注入 X-Forwarded-* 头，并支持 WebSocket HMR 双向升级代理）
pub struct DevProxyEngine {
  upstream_origin : String
  client : &@runtime.HttpClient
  ws_connector : &DevWsConnector?
}

///|
pub fn DevProxyEngine::DevProxyEngine(
  upstream_origin~ : String,
  client~ : &@runtime.HttpClient,
  ws_connector? : &DevWsConnector,
) -> DevProxyEngine {
  let mut origin = upstream_origin.trim().to_owned()
  while origin.length() > 1 && origin.has_suffix("/") {
    origin = origin[:origin.length() - 1].to_owned()
  }
  { upstream_origin: origin, client, ws_connector, }
}

///|
fn is_hop_by_hop_header(name : String) -> Bool {
  let low = name.to_lower()
  low == "connection" ||
  low == "keep-alive" ||
  low == "proxy-authenticate" ||
  low == "proxy-authorization" ||
  low == "proxy-connection" ||
  low == "te" ||
  low == "trailer" ||
  low == "transfer-encoding" ||
  low == "upgrade"
}

///|
fn strip_hop_by_hop_headers(
  src : @http.Headers,
  strip_host~ : Bool,
) -> @http.Headers {
  let out = @http.Headers::Headers()
  // Also honor any extra header names listed in Connection: ...
  let conn_tokens : Array[String] = []
  match src.get("connection") {
    Some(conn) =>
      for tok in conn.split(",") {
        let t = tok.trim().to_lower().to_owned()
        if !t.is_empty() {
          conn_tokens.push(t)
        }
      }
    None => ()
  }
  for pair in src.entries() {
    let low = pair.0.to_lower()
    if strip_host && low == "host" {
      continue
    }
    if is_hop_by_hop_header(low) || conn_tokens.contains(low) {
      continue
    }
    out.append(pair.0, pair.1)
  }
  out
}

///|
fn upstream_ws_url(upstream_origin : String, req : @http.Request) -> String? {
  let ws_origin = if upstream_origin.has_prefix("https://") {
    "wss://" + upstream_origin[8:].to_owned()
  } else if upstream_origin.has_prefix("http://") {
    "ws://" + upstream_origin[7:].to_owned()
  } else {
    return None
  }
  let path = if req.url.path.has_prefix("/") {
    req.url.path
  } else {
    "/\{req.url.path}"
  }
  if req.url.raw_query.is_empty() {
    Some("\{ws_origin}\{path}")
  } else {
    Some("\{ws_origin}\{path}?\{req.url.raw_query}")
  }
}

///|
fn inject_forwarded_headers(
  headers : @http.Headers,
  req : @http.Request,
  app_ctx : @core.Context,
) -> Unit {
  let client_host = match req.headers.get("host") {
    Some(h) if !h.trim().is_empty() => h.trim().to_owned()
    _ => req.url.host
  }
  if !client_host.is_empty() && !headers.has("x-forwarded-host") {
    headers.set("x-forwarded-host", client_host)
  }
  let proto = if !req.url.scheme.is_empty() { req.url.scheme } else { "http" }
  if !headers.has("x-forwarded-proto") {
    headers.set("x-forwarded-proto", proto)
  }
  match app_ctx.get(@core.remote_addr_key) {
    Some(remote_ip) if !remote_ip.trim().is_empty() => {
      let clean_ip = remote_ip.trim().to_owned()
      match headers.get("x-forwarded-for") {
        Some(prev) if !prev.trim().is_empty() =>
          headers.set("x-forwarded-for", "\{prev}, \{clean_ip}")
        _ => headers.set("x-forwarded-for", clean_ip)
      }
    }
    _ => ()
  }
}

///|
/// Pumps WebSocket frames bidirectionally between client and upstream dev server until either side closes.
pub async fn proxy_ws_peers(
  client : &@runtime.WsPeer,
  upstream : &@runtime.WsPeer,
) -> Unit {
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, () => {
      defer @async.protect_from_cancel(() => {
        upstream.close() catch {
          _ => ()
        }
        client.close() catch {
          _ => ()
        }
      })
      for ;; {
        let msg = client.recv() catch { _ => None }
        match msg {
          Some(@http.WsMessage::Close(code~, reason~)) => {
            upstream.close(code~, reason~) catch {
              _ => ()
            }
            break
          }
          Some(m) => upstream.send(m) catch { _ => break }
          None => break
        }
      }
    })
    defer @async.protect_from_cancel(() => {
      client.close() catch {
        _ => ()
      }
      upstream.close() catch {
        _ => ()
      }
    })
    for ;; {
      let msg = upstream.recv() catch { _ => None }
      match msg {
        Some(@http.WsMessage::Close(code~, reason~)) => {
          client.close(code~, reason~) catch {
            _ => ()
          }
          break
        }
        Some(m) => client.send(m) catch { _ => break }
        None => break
      }
    }
  }) catch {
    _ => ()
  }
}

///|
/// Registers a WebSocket HMR proxy route on `app` (e.g. `/__vite_hmr` or `/*hmr`) that upgrades
/// incoming dev-client WebSocket connections and bridges them to `upstream_origin` via `ws_connector`.
pub fn DevProxyEngine::install_hmr_ws(
  self : DevProxyEngine,
  app : @core.App,
  path~ : String = "/__hmr",
) -> Unit raise @core.AppBuildError {
  ignore(
    app.ws(path, (ctx, client_peer) => {
      match self.ws_connector {
        None =>
          client_peer.close(
            code=@http.WsCloseCode::from_code(1011),
            reason="dev proxy ws_connector not configured",
          ) catch {
            _ => ()
          }
        Some(connector) => {
          let req = ctx.request()
          match upstream_ws_url(self.upstream_origin, req) {
            None =>
              client_peer.close(
                code=@http.WsCloseCode::from_code(1011),
                reason="invalid upstream_origin",
              ) catch {
                _ => ()
              }
            Some(ws_url) => {
              let fwd_headers = strip_hop_by_hop_headers(
                req.headers,
                strip_host=true,
              )
              fwd_headers.remove("sec-websocket-key")
              fwd_headers.remove("sec-websocket-version")
              fwd_headers.remove("sec-websocket-extensions")
              match req.headers.get("sec-websocket-protocol") {
                Some(proto) => fwd_headers.set("sec-websocket-protocol", proto)
                None => ()
              }
              inject_forwarded_headers(fwd_headers, req, ctx)
              let upstream_res : &@runtime.WsPeer? = Some(
                connector.connect(ws_url, fwd_headers),
              ) catch {
                _ => None
              }
              match upstream_res {
                Some(upstream_peer) => {
                  defer @async.protect_from_cancel(() => {
                    upstream_peer.close() catch {
                      _ => ()
                    }
                  })
                  proxy_ws_peers(client_peer, upstream_peer)
                }
                None =>
                  client_peer.close(
                    code=@http.WsCloseCode::from_code(1011),
                    reason="upstream ws connect failed",
                  ) catch {
                    _ => ()
                  }
              }
            }
          }
        }
      }
    }),
  )
}

///|
pub impl SsrEngine for DevProxyEngine with fn engine_name(_self) -> String {
  "dev-proxy"
}

///|
pub impl SsrEngine for DevProxyEngine with fn render(self, req, ctx) -> @http.Response raise SsrError {
  if !self.upstream_origin.has_prefix("http://") &&
    !self.upstream_origin.has_prefix("https://") {
    raise SsrError::UpstreamFailure(
      "invalid DevProxyEngine upstream_origin: '\{self.upstream_origin}' (expected http:// or https://)",
    )
  }
  let path = if req.url.path.has_prefix("/") {
    req.url.path
  } else {
    "/\{req.url.path}"
  }
  let target_url = if req.url.raw_query.is_empty() {
    "\{self.upstream_origin}\{path}"
  } else {
    "\{self.upstream_origin}\{path}?\{req.url.raw_query}"
  }
  let headers = strip_hop_by_hop_headers(req.headers, strip_host=true)
  inject_forwarded_headers(headers, req, ctx.app_ctx)
  let child_trace = ctx.app_ctx.trace_ctx().child_span(ctx.app_ctx.clock())
  headers.set("traceparent", child_trace.to_traceparent())
  match child_trace.tracestate {
    Some(ts) => if !headers.has("tracestate") { headers.set("tracestate", ts) }
    None => ()
  }
  let upstream_req = @http.Request::Request(
    meth=req.meth,
    url=target_url,
    headers~,
    body=req.body,
  ) catch {
    err =>
      raise SsrError::UpstreamFailure(
        "failed to build dev proxy URL '\{target_url}': \{Repr(err)}",
      )
  }
  // Never auto-follow upstream 3xx redirects; pass them through to the browser
  let resp = self.client.send_no_redirect(upstream_req) catch {
    @runtime.RuntimeError::Timeout(msg) =>
      raise SsrError::UpstreamFailure("dev proxy upstream timeout: \{msg}")
    @runtime.RuntimeError::Unavailable(msg) =>
      raise SsrError::EngineUnavailable(
        "dev proxy upstream unavailable: \{msg}",
      )
    @runtime.RuntimeError::IoFailure(msg) =>
      raise SsrError::UpstreamFailure("dev proxy upstream I/O failure: \{msg}")
    @runtime.RuntimeError::.. as err =>
      raise SsrError::UpstreamFailure("dev proxy upstream error: \{Repr(err)}")
  }
  let clean_headers = strip_hop_by_hop_headers(resp.headers, strip_host=false)
  // Rewrite absolute upstream-origin Location header back to client-facing origin
  if resp.status >= 300 && resp.status < 400 {
    match clean_headers.get("location") {
      Some(loc) if loc.has_prefix(self.upstream_origin) => {
        let tail = loc[self.upstream_origin.length():].to_owned()
        if tail.is_empty() || tail.has_prefix("/") {
          let client_host = match req.headers.get("host") {
            Some(h) if !h.trim().is_empty() => h.trim().to_owned()
            _ => req.url.host
          }
          if !client_host.is_empty() {
            let proto = if !req.url.scheme.is_empty() {
              req.url.scheme
            } else {
              "http"
            }
            let norm_tail = if tail.is_empty() { "/" } else { tail }
            clean_headers.set(
              "location",
              "\{proto}://\{client_host}\{norm_tail}",
            )
          }
        }
      }
      _ => ()
    }
  }
  { ..resp, headers: clean_headers, }
}
