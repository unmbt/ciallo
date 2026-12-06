///|
/// Native + Wasm (`#cfg(not(target="js"))`) Rabbita TEA application SSR engine.
///
/// Wraps `@rabbita.App::render(url~, head~, timeout~)` with Transcript hydration
/// (`<script id="__rabbita_transcript">`) while isolating Rabbita's experimental
/// alert inside this package so downstream consumers compile warning-free under `--deny-warn`.
///
/// **Precondition (upstream `rabbita@0.18.0`)**: the `@rabbita.App` returned by `factory`
/// MUST render a full document root `@html.html([@html.head([...]), @html.body([...])])`,
/// as upstream `SSRHost::render_to_string` asserts that structure.
///
/// **Security posture**: by default (`trust_host=false`, `trust_proxy=false`), the render
/// URL's origin is strictly anchored to `default_origin` so untrusted client `Host` or
/// `X-Forwarded-Proto` headers cannot cause SSRF (via `create_resource` relative HTTP
/// requests) or poison shared SWR/Prerender caches. If opting into `trust_host=true`,
/// always supply an explicit `allowed_hosts` allowlist.
pub struct RabbitaAppEngine {
  priv factory : async (@http.Request, @ssr.SsrRenderContext) -> @rabbita.App raise Error
  priv head : Array[@html.Html]
  priv timeout_ms : Int32
  priv default_origin : String
  priv trust_host : Bool
  priv allowed_hosts : Array[String]
  priv trust_proxy : Bool
  priv inject_warren_client : Bool
}

///|
pub fn RabbitaAppEngine::RabbitaAppEngine(
  factory~ : async (@http.Request, @ssr.SsrRenderContext) -> @rabbita.App raise Error,
  head~ : Array[@html.Html] = [],
  timeout_ms~ : Int32 = 5000,
  default_origin~ : String = "http://localhost",
  trust_host~ : Bool = false,
  allowed_hosts~ : Array[String] = [],
  trust_proxy~ : Bool = false,
  inject_warren_client~ : Bool = true,
) -> RabbitaAppEngine {
  let normalized_timeout = if timeout_ms < 1 { 1 } else { timeout_ms }
  let norm_allowed : Array[String] = []
  for h in allowed_hosts {
    let trimmed = h.trim().to_lower().to_owned()
    if !trimmed.is_empty() {
      norm_allowed.push(trimmed)
    }
  }
  {
    factory,
    head: head.copy(),
    timeout_ms: normalized_timeout,
    default_origin,
    trust_host,
    allowed_hosts: norm_allowed,
    trust_proxy,
    inject_warren_client,
  }
}

///|
/// Convenience constructor for a stateless or URL-routed `@rabbita.App` builder.
pub fn RabbitaAppEngine::from_app(
  builder : () -> @rabbita.App,
  head~ : Array[@html.Html] = [],
  timeout_ms~ : Int32 = 5000,
  default_origin~ : String = "http://localhost",
  trust_host~ : Bool = false,
  allowed_hosts~ : Array[String] = [],
  trust_proxy~ : Bool = false,
  inject_warren_client~ : Bool = true,
) -> RabbitaAppEngine {
  RabbitaAppEngine::RabbitaAppEngine(
    factory=(_req, _ctx) => builder(),
    head~,
    timeout_ms~,
    default_origin~,
    trust_host~,
    allowed_hosts~,
    trust_proxy~,
    inject_warren_client~,
  )
}

///|
/// Validates an ASCII `host[:port]` compatible with `rabbita@0.18.0`'s URL parser
/// (which only accepts `[host]` or `[host, port]` without IPv6 brackets or extra colons).
fn is_valid_rabbita_host(raw : String) -> Bool {
  if raw.is_empty() {
    return false
  }
  let mut colon_idx = -1
  let len = raw.length()
  for i in 0..<len {
    let code = raw.code_unit_at(i).to_int()
    if code == 58 {
      // ':'
      if colon_idx >= 0 {
        // Multiple colons (IPv6 or malformed) are rejected by rabbita/url.parse
        return false
      }
      colon_idx = i
    }
  }
  let (hostname, port_str) = if colon_idx >= 0 {
    (raw[:colon_idx].to_owned(), raw[colon_idx + 1:].to_owned())
  } else {
    (raw, "")
  }
  if hostname.is_empty() || hostname.has_prefix(".") || hostname.has_suffix(".") {
    return false
  }
  let mut prev_dot = false
  for i in 0..<hostname.length() {
    let code = hostname.code_unit_at(i).to_int()
    let is_alpha = (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
    let is_digit = code >= 48 && code <= 57
    let is_hyphen = code == 45
    let is_dot = code == 46
    if !(is_alpha || is_digit || is_hyphen || is_dot) {
      return false
    }
    if is_dot {
      if prev_dot {
        return false
      }
      prev_dot = true
    } else {
      prev_dot = false
    }
  }
  if colon_idx >= 0 {
    if port_str.is_empty() || port_str.length() > 5 {
      return false
    }
    let mut port_val = 0
    for i in 0..<port_str.length() {
      let code = port_str.code_unit_at(i).to_int()
      if code < 48 || code > 57 {
        return false
      }
      port_val = port_val * 10 + (code - 48)
    }
    if port_val < 1 || port_val > 65535 {
      return false
    }
  }
  true
}

///|
fn split_origin(origin : String) -> (String, String) {
  let trimmed = origin.trim().trim_end(chars="/").to_owned()
  match trimmed.find("://") {
    Some(idx) => {
      let scheme = trimmed[:idx].to_lower()
      let rest = trimmed[idx + 3:].to_owned()
      let host = match rest.find("/") {
        Some(slash) => rest[:slash].to_owned()
        None => rest
      }
      let safe_scheme = if scheme == "https" { "https" } else { "http" }
      let safe_host = if is_valid_rabbita_host(host) {
        host
      } else {
        "localhost"
      }
      (safe_scheme, safe_host)
    }
    None =>
      if is_valid_rabbita_host(trimmed) {
        ("http", trimmed)
      } else {
        ("http", "localhost")
      }
  }
}

///|
/// Percent-encodes delimiters (`://`, `?`, `#`) inside path/query segments so
/// `rabbita@0.18.0`'s URL parser (which splits the whole URL on `://`, `?`, `#`)
/// never rejects legitimate requests like `/login?next=https://example.com` or
/// `/search?q=why?`.
fn sanitize_for_rabbita_url(raw : String) -> String {
  let len = raw.length()
  let mut needs_escape = false
  for i in 0..<len {
    let cu = raw.code_unit_at(i)
    if cu == '?' || cu == '#' {
      needs_escape = true
      break
    }
    if cu == ':' &&
      i + 2 < len &&
      raw.code_unit_at(i + 1) == '/' &&
      raw.code_unit_at(i + 2) == '/' {
      needs_escape = true
      break
    }
  }
  if !needs_escape {
    return raw
  }
  let buf = StringBuilder(capacity=len + 12)
  let mut segment_start = 0
  let mut i = 0
  while i < len {
    let cu = raw.code_unit_at(i)
    if cu == '?' {
      if i > segment_start {
        buf.write_view(raw[segment_start:i])
      }
      buf.write_string("%3F")
      i = i + 1
      segment_start = i
    } else if cu == '#' {
      if i > segment_start {
        buf.write_view(raw[segment_start:i])
      }
      buf.write_string("%23")
      i = i + 1
      segment_start = i
    } else if cu == ':' &&
      i + 2 < len &&
      raw.code_unit_at(i + 1) == '/' &&
      raw.code_unit_at(i + 2) == '/' {
      if i > segment_start {
        buf.write_view(raw[segment_start:i])
      }
      buf.write_string("%3A//")
      i = i + 3
      segment_start = i
    } else {
      i = i + 1
    }
  }
  if segment_start < len {
    buf.write_view(raw[segment_start:len])
  }
  buf.to_string()
}

///|
fn host_is_allowed(candidate : String, allowed_hosts : Array[String]) -> Bool {
  if allowed_hosts.is_empty() {
    return true
  }
  let lower = candidate.to_lower()
  for allowed in allowed_hosts {
    if lower == allowed {
      return true
    }
  }
  false
}

///|
fn build_rabbita_render_url(
  req : @http.Request,
  default_origin : String,
  trust_host : Bool,
  allowed_hosts : Array[String],
  trust_proxy : Bool,
) -> String {
  let (fallback_scheme, fallback_host) = split_origin(default_origin)
  let scheme = if trust_proxy {
    match req.headers.get("x-forwarded-proto") {
      Some(proto) => {
        let first = match proto.find(",") {
          Some(idx) => proto[:idx].trim().to_lower()
          None => proto.trim().to_lower()
        }
        if first == "https" || first == "http" {
          first
        } else {
          fallback_scheme
        }
      }
      None =>
        if trust_host && (req.url.scheme == "https" || req.url.scheme == "http") {
          req.url.scheme
        } else {
          fallback_scheme
        }
    }
  } else if trust_host &&
    (req.url.scheme == "https" || req.url.scheme == "http") {
    req.url.scheme
  } else {
    fallback_scheme
  }
  let host = if trust_host {
    let candidate = if !req.url.host.is_empty() {
      req.url.host.trim().to_owned()
    } else {
      match req.headers.get("host") {
        Some(raw) => raw.trim().to_owned()
        None => ""
      }
    }
    if is_valid_rabbita_host(candidate) &&
      host_is_allowed(candidate, allowed_hosts) {
      candidate
    } else {
      fallback_host
    }
  } else {
    fallback_host
  }
  let raw_path = if req.url.path.is_empty() {
    "/"
  } else if req.url.path.has_prefix("/") {
    req.url.path
  } else {
    "/\{req.url.path}"
  }
  let safe_path = sanitize_for_rabbita_url(raw_path)
  if req.url.raw_query.is_empty() {
    "\{scheme}://\{host}\{safe_path}"
  } else {
    let safe_query = sanitize_for_rabbita_url(req.url.raw_query)
    "\{scheme}://\{host}\{safe_path}?\{safe_query}"
  }
}

///|
#warnings("-alert_experimental")
async fn render_rabbita_app(
  app : @rabbita.App,
  url~ : String,
  head~ : Array[@html.Html],
  timeout_ms~ : Int32,
) -> String {
  app.render(url~, head~, timeout=timeout_ms)
}

///|
pub impl @ssr.SsrEngine for RabbitaAppEngine with fn engine_name(_self) -> String {
  "rabbita-app"
}

///|
fn is_html_space_cu(cu : Int32) -> Bool {
  cu == 32 || cu == 9 || cu == 10 || cu == 13 || cu == 12
}

///|
fn is_script_tag_boundary(html : String, idx : Int32) -> Bool {
  if idx >= html.length() {
    return true
  }
  let cu = html.code_unit_at(idx).to_int()
  is_html_space_cu(cu) || cu == 62 || cu == 47
}

///|
fn attrs_have_transcript_id(attrs : StringView) -> Bool {
  let len = attrs.length()
  let mut i : Int32 = 0
  while i < len {
    while i < len {
      let cu = attrs.code_unit_at(i).to_int()
      if is_html_space_cu(cu) || cu == 47 {
        i = i + 1
      } else {
        break
      }
    }
    if i >= len {
      break
    }
    let name_start = i
    while i < len {
      let cu = attrs.code_unit_at(i).to_int()
      if is_html_space_cu(cu) || cu == 61 || cu == 47 || cu == 62 {
        break
      }
      i = i + 1
    }
    if i == name_start {
      // Explicit forward-progress guard so stray delimiters (`=`, `>`, `/`) can never stall the loop
      i = i + 1
      continue
    }
    let attr_name = attrs[name_start:i].to_lower()
    while i < len && is_html_space_cu(attrs.code_unit_at(i).to_int()) {
      i = i + 1
    }
    let mut attr_val = ""
    if i < len && attrs.code_unit_at(i).to_int() == 61 {
      i = i + 1
      while i < len && is_html_space_cu(attrs.code_unit_at(i).to_int()) {
        i = i + 1
      }
      if i < len {
        let q = attrs.code_unit_at(i).to_int()
        if q == 34 || q == 39 {
          i = i + 1
          let val_start = i
          while i < len && attrs.code_unit_at(i).to_int() != q {
            i = i + 1
          }
          attr_val = attrs[val_start:i].to_owned()
          if i < len {
            i = i + 1
          }
        } else {
          let val_start = i
          while i < len {
            let cu = attrs.code_unit_at(i).to_int()
            if is_html_space_cu(cu) || cu == 62 {
              break
            }
            i = i + 1
          }
          attr_val = attrs[val_start:i].to_owned()
        }
      }
    }
    if attr_name == "id" && attr_val == "__rabbita_transcript" {
      return true
    }
  }
  false
}

///|
/// Scans every `<script ... id="__rabbita_transcript" ...>...</script>` tag in rendered HTML
/// and applies `escape_html_json` to its JSON payload so sequences such as `<!-- <script>` or
/// `</script>` cannot trigger HTML5 script-data double-escaped state breakout or XSS.
fn sanitize_rabbita_transcript_html(html : String) -> String {
  let total_len = html.length()
  let mut cursor : Int32 = 0
  let mut modified = false
  let sb = StringBuilder()
  let mut i : Int32 = 0
  while i + 7 <= total_len {
    if html.code_unit_at(i).to_int() != 60 {
      i = i + 1
      continue
    }
    // Check for `<script` (case-insensitive) followed by tag boundary
    if html[i:i + 7].to_lower() != "<script" ||
      !is_script_tag_boundary(html, i + 7) {
      i = i + 1
      continue
    }
    // Locate the real '>' closing the opening `<script ...>` tag (quote-aware)
    let mut j = i + 7
    let mut quote : Int32 = 0
    let mut open_end : Int32 = -1
    while j < total_len {
      let cu = html.code_unit_at(j).to_int()
      if quote != 0 {
        if cu == quote {
          quote = 0
        }
      } else if cu == 34 || cu == 39 {
        quote = cu
      } else if cu == 62 {
        open_end = j
        break
      }
      j = j + 1
    }
    if open_end < 0 {
      break
    }
    let attrs = html[i + 7:open_end]
    let body_start = open_end + 1
    if !attrs_have_transcript_id(attrs) {
      i = body_start
      continue
    }
    // Locate the real closing `</script` (case-insensitive + boundary) while respecting JSON strings
    let mut in_str = false
    let mut esc = false
    let mut body_end : Int32 = -1
    let mut first_raw_close : Int32 = -1
    let mut k = body_start
    while k < total_len {
      let cu = html.code_unit_at(k).to_int()
      if first_raw_close < 0 &&
        cu == 60 &&
        k + 8 <= total_len &&
        html[k:k + 8].to_lower() == "</script" &&
        is_script_tag_boundary(html, k + 8) {
        first_raw_close = k
      }
      if in_str {
        if esc {
          esc = false
        } else if cu == 92 {
          esc = true
        } else if cu == 34 {
          in_str = false
        }
        k = k + 1
        continue
      }
      if cu == 34 {
        in_str = true
        k = k + 1
        continue
      }
      if cu == 60 &&
        k + 8 <= total_len &&
        html[k:k + 8].to_lower() == "</script" &&
        is_script_tag_boundary(html, k + 8) {
        body_end = k
        break
      }
      k = k + 1
    }
    if body_end < body_start {
      // Malformed non-JSON payload: stay within the same tag by falling back to the
      // FIRST closing `</script` after `body_start` (never cross into later tags).
      if first_raw_close >= body_start {
        body_end = first_raw_close
      } else {
        i = body_start
        continue
      }
    }
    let raw_payload = html[body_start:body_end]
    let safe_payload = escape_html_json(raw_payload)
    if safe_payload != raw_payload.to_owned() {
      modified = true
      sb.write_stringview(html[cursor:body_start])
      sb.write_string(safe_payload)
      cursor = body_end
    }
    i = body_end + 8
  }
  if !modified {
    return html
  }
  sb.write_stringview(html[cursor:])
  sb.to_string()
}

///|
pub impl @ssr.SsrEngine for RabbitaAppEngine with fn render(self, req, ctx) -> @http.Response raise @ssr.SsrError {
  let url = build_rabbita_render_url(
    req,
    self.default_origin,
    self.trust_host,
    self.allowed_hosts,
    self.trust_proxy,
  )
  let head_nodes = self.head.copy()
  if self.inject_warren_client {
    let warren = WarrenConfig::from_env(ctx.app_ctx.env())
    match warren.client_script() {
      Some(script_node) => head_nodes.push(script_node)
      None => ()
    }
  }
  let app = (self.factory)(req, ctx) catch {
    err => raise as_ssr_error(err, "RabbitaAppEngine factory failed")
  }
  let html = render_rabbita_app(
    app,
    url~,
    head=head_nodes,
    timeout_ms=self.timeout_ms,
  ) catch {
    err =>
      match err {
        @ssr.SsrError::EngineUnavailable(_)
        | @ssr.SsrError::RenderTimeout(_)
        | @ssr.SsrError::MemoryLimitExceeded(_)
        | @ssr.SsrError::ScriptException(_)
        | @ssr.SsrError::LoopbackDepthExceeded(_)
        | @ssr.SsrError::UpstreamFailure(_) =>
          raise as_ssr_error(err, "RabbitaAppEngine render failed")
        other =>
          if other.to_string() == "TimeoutError" {
            raise @ssr.SsrError::RenderTimeout(timeout_ms=self.timeout_ms)
          } else {
            raise as_ssr_error(other, "RabbitaAppEngine render failed")
          }
      }
  }
  html_response(sanitize_rabbita_transcript_html(html), status=200)
}

///|
pub extend RabbitaAppEngine with @ssr.SsrEngine::{engine_name, render}
