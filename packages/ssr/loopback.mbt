///|
const LOOPBACK_DEPTH_HEADER : String = "x-ciallo-ssr-depth"

///|
const LOOPBACK_HOST : String = "ciallo.internal"

///|
/// Unspoofable internal Env binding tracking authoritative loopback recursion depth.
/// External clients cannot forge this via HTTP headers; `x-ciallo-ssr-depth` is still
/// set on outbound loopback requests for downstream observability.
let loopback_depth_key : @runtime.ContextKey[Int32] = @runtime.ContextKey::new(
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
fn build_render_context(
  app_ctx : @core.Context,
  parent_req : @http.Request,
  max_loopback_depth : Int32,
  reset_depth~ : Bool = false,
) -> SsrRenderContext {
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
    let headers = sub_req.headers.clone()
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
    app_ctx
    .app()
    .fetch(internal_req, env=child_env, exec_ctx=app_ctx.exec_ctx()) catch {
      err =>
        raise SsrError::UpstreamFailure(
          "in-process loopback fetch failed: \{err}",
        )
    }
  }
  { app_ctx, loopback_fetch, }
}
