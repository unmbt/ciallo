///|
/// 开发态热重载代理引擎（三端通用，基于 @runtime.HttpClient 转发至 Vite / Nuxt / Warren 开发服）
pub struct DevProxyEngine {
  upstream_origin : String
  client : &@runtime.HttpClient
}

///|
pub fn DevProxyEngine::DevProxyEngine(
  upstream_origin~ : String,
  client~ : &@runtime.HttpClient,
) -> DevProxyEngine {
  let mut origin = upstream_origin.trim().to_owned()
  while origin.length() > 1 && origin.has_suffix("/") {
    origin = origin[:origin.length() - 1].to_owned()
  }
  { upstream_origin: origin, client, }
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
  let resp = self.client.send(upstream_req) catch {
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
  { ..resp, headers: clean_headers, }
}
