///|
const LOOPBACK_DEPTH_HEADER : String = "x-ciallo-ssr-depth"

///|
const LOOPBACK_HOST : String = "ciallo.internal"

///|
/// Unspoofable internal Env binding tracking authoritative loopback recursion depth.
/// External clients cannot forge this via HTTP headers; `x-ciallo-ssr-depth` is still
/// set on outbound loopback requests for downstream observability.
let loopback_depth_key : @runtime.ContextKey[Int32] = @runtime.ContextKey::ContextKey(
  "ciallo.ssr.loopback_depth",
)

///|
fn is_internal_loopback_url(url : @url.Url) -> Bool {
  if url.host.is_empty() {
    return url.scheme.is_empty() &&
      url.path.has_prefix("/") &&
      !url.path.has_prefix("//")
  }
  (url.scheme == "http" || url.scheme == "https") &&
  url.host.to_lower() == LOOPBACK_HOST
}

///|

///|
fn is_hop_by_hop_or_unsafe_loopback_header(name : String) -> Bool {
  match name.to_lower() {
    "accept-encoding"
    | "host"
    | "content-length"
    | "transfer-encoding"
    | "connection"
    | "keep-alive"
    | "upgrade"
    | "te"
    | "proxy-connection"
    | "proxy-authorization" => true
    _ => false
  }
}

///|
fn merge_loopback_cookies(
  resp : @http.Response,
  collected : Array[@http.Cookie],
) -> @http.Response {
  if collected.is_empty() {
    return resp
  }
  let merged = resp.cookies.copy()
  for c in collected {
    if !merged.contains(c) {
      merged.push(c)
    }
  }
  { ..resp, cookies: merged, }
}

///|
fn build_render_context(
  app_ctx : @core.Context,
  parent_req : @http.Request,
  max_loopback_depth : Int32,
  reset_depth~ : Bool = false,
) -> (SsrRenderContext, Array[@http.Cookie]) {
  let depth = if reset_depth {
    0
  } else {
    let d = app_ctx.env().get_binding(loopback_depth_key).unwrap_or(0)
    if d < 0 {
      0
    } else {
      d
    }
  }
  let base_env = if reset_depth {
    app_ctx.env().with_binding(loopback_depth_key, 0)
  } else {
    app_ctx.env()
  }
  let collected_cookies : Array[@http.Cookie] = []
  let loopback_fetch : async (@http.Request) -> @http.Response raise SsrError = sub_req => {
    if !is_internal_loopback_url(sub_req.url) {
      raise SsrError::UpstreamFailure(
        "loopback_fetch only accepts relative paths or http(s)://\{LOOPBACK_HOST} URLs, got '\{sub_req.url.to_string()}'",
      )
    }
    if depth >= max_loopback_depth {
      raise SsrError::LoopbackDepthExceeded(max_depth=max_loopback_depth)
    }
    let next_depth = depth + 1
    // SSR-01: Strip accept-encoding & hop-by-hop/framing headers so internal routes never
    // return compressed bytes or mismatched Content-Length/Host to in-process SSR engines.
    let headers = @http.Headers::Headers()
    for pair in sub_req.headers.entries() {
      if !is_hop_by_hop_or_unsafe_loopback_header(pair.0) {
        headers.append(pair.0, pair.1)
      }
    }
    headers.set(LOOPBACK_DEPTH_HEADER, next_depth.to_string())
    if !headers.has("cookie") {
      let all_cookies = parent_req.headers.get_all("cookie")
      if !all_cookies.is_empty() {
        headers.set("cookie", all_cookies.join("; "))
      }
    }
    if !headers.has("authorization") {
      match parent_req.headers.get("authorization") {
        Some(auth) => headers.set("authorization", auth)
        None => ()
      }
    }
    let child_trace = app_ctx.trace_ctx().child_span(app_ctx.clock())
    headers.set("traceparent", child_trace.to_traceparent())
    if !headers.has("tracestate") {
      match child_trace.tracestate {
        Some(ts) => headers.set("tracestate", ts)
        None => ()
      }
    }
    let target_url : @url.Url = if sub_req.url.host.is_empty() {
      {
        scheme: "http",
        host: LOOPBACK_HOST,
        path: sub_req.url.path,
        raw_query: sub_req.url.raw_query,
      }
    } else {
      sub_req.url
    }
    let internal_req : @http.Request = {
      meth: sub_req.meth,
      url: target_url,
      headers,
      body: sub_req.body,
    }
    let child_env = base_env.with_binding(loopback_depth_key, next_depth)
    let sub_resp = app_ctx
      .app()
      .fetch(internal_req, env=child_env, exec_ctx=app_ctx.exec_ctx()) catch {
        err =>
          raise SsrError::UpstreamFailure(
            "in-process loopback fetch failed: \{err}",
          )
      }
    // SSR-01: Propagate Set-Cookie headers / structured cookies emitted by internal API calls
    // (e.g., single-use refresh token rotation) back to the outer SSR HTML response.
    for c in sub_resp.cookies {
      collected_cookies.push(c)
    }
    for raw_sc in sub_resp.headers.get_all("set-cookie") {
      match @http.Cookie::parse_set_cookie(raw_sc) {
        Some(c) => collected_cookies.push(c)
        None => ()
      }
    }
    sub_resp
  }
  ({ app_ctx, loopback_fetch, }, collected_cookies)
}
