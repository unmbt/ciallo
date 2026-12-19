///|
#derive(Debug, Eq)
pub(all) struct CorsOptions {
  allowed_origins : Array[String]
  allowed_methods : Array[String]
  allowed_headers : Array[String]
  exposed_headers : Array[String]
  allow_credentials : Bool
  max_age_secs : Int32?
  reject_disallowed_preflight : Bool
  allow_localhost_any_port : Bool
}

///|
pub fn CorsOptions::CorsOptions(
  allowed_origins~ : Array[String] = ["*"],
  allowed_methods~ : Array[String] = [
    "GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS",
  ],
  allowed_headers~ : Array[String] = [
    "Content-Type", "Authorization", "X-CSRF-Token", "Idempotency-Key",
  ],
  exposed_headers~ : Array[String] = [],
  allow_credentials~ : Bool = false,
  max_age_secs? : Int32,
  reject_disallowed_preflight~ : Bool = false,
  allow_localhost_any_port~ : Bool = false,
) -> CorsOptions {
  {
    allowed_origins,
    allowed_methods,
    allowed_headers,
    exposed_headers,
    allow_credentials,
    max_age_secs,
    reject_disallowed_preflight,
    allow_localhost_any_port,
  }
}

///|
fn is_valid_cors_port(port : StringView) -> Bool {
  let len = port.length()
  if len == 0 || len > 5 {
    return false
  }
  let mut first = true
  let mut val = 0
  for ch in port {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return false
    }
    if first && c == 48 {
      return false
    }
    first = false
    val = val * 10 + (c - 48)
  }
  val >= 1 && val <= 65535
}

///|
fn matches_exact_localhost_origin(
  origin : String,
  expected_scheme : String?,
  expected_host : String?,
  require_port : Bool,
) -> Bool {
  let (scheme, rest) = if origin.has_prefix("http://") {
    ("http", origin[7:])
  } else if origin.has_prefix("https://") {
    ("https", origin[8:])
  } else {
    return false
  }
  match expected_scheme {
    Some(s) if s != scheme => return false
    _ => ()
  }
  let host_allowed = (h : String) => {
    match expected_host {
      Some(expected) => expected == h
      None => true
    }
  }
  if !require_port {
    if (rest == "localhost" && host_allowed("localhost")) ||
      (rest == "127.0.0.1" && host_allowed("127.0.0.1")) {
      return true
    }
  }
  if rest.has_prefix("localhost:") && host_allowed("localhost") {
    return is_valid_cors_port(rest[10:])
  }
  if rest.has_prefix("127.0.0.1:") && host_allowed("127.0.0.1") {
    return is_valid_cors_port(rest[10:])
  }
  false
}

///|
fn resolve_cors_origin(opts : CorsOptions, origin : String) -> String? {
  for allowed in opts.allowed_origins {
    if allowed == "*" {
      // Never reflect arbitrary Origin with credentials; wildcard + credentials is forbidden
      return if opts.allow_credentials { None } else { Some("*") }
    }
    if allowed == origin {
      return Some(origin)
    }
    if allowed == "http://localhost:[*]" &&
      matches_exact_localhost_origin(
        origin,
        Some("http"),
        Some("localhost"),
        true,
      ) {
      return Some(origin)
    }
    if allowed == "https://localhost:[*]" &&
      matches_exact_localhost_origin(
        origin,
        Some("https"),
        Some("localhost"),
        true,
      ) {
      return Some(origin)
    }
    if allowed == "http://127.0.0.1:[*]" &&
      matches_exact_localhost_origin(
        origin,
        Some("http"),
        Some("127.0.0.1"),
        true,
      ) {
      return Some(origin)
    }
    if allowed == "https://127.0.0.1:[*]" &&
      matches_exact_localhost_origin(
        origin,
        Some("https"),
        Some("127.0.0.1"),
        true,
      ) {
      return Some(origin)
    }
  }
  if opts.allow_localhost_any_port &&
    matches_exact_localhost_origin(origin, None, None, false) {
    return Some(origin)
  }
  None
}

///|
fn apply_cors_headers(
  resp : @http.Response,
  opts : CorsOptions,
  origin : String,
) -> @http.Response {
  match resolve_cors_origin(opts, origin) {
    None => resp
    Some(allowed_origin) => {
      let headers = resp.headers.clone()
      headers.set("access-control-allow-origin", allowed_origin)
      if allowed_origin != "*" {
        headers.append_vary("Origin")
      }
      if opts.allow_credentials {
        headers.set("access-control-allow-credentials", "true")
      }
      if !opts.exposed_headers.is_empty() {
        headers.set(
          "access-control-expose-headers",
          opts.exposed_headers.join(", "),
        )
      }
      @http.Response::Response(
        status=resp.status,
        headers~,
        cookies=resp.cookies.copy(),
        body=resp.body,
        normalized=resp.normalized,
      )
    }
  }
}

///|
/// Mounts root-level CORS preflight (`OPTIONS` -> `204`) and response headers onto `app`.
/// Rejects insecure `allow_credentials=true` combined with wildcard `"*"` origin at build time.
pub fn mount_cors(
  app : @core.App,
  options~ : CorsOptions = CorsOptions::CorsOptions(),
) -> @core.App raise @core.AppBuildError {
  if options.allow_credentials {
    for allowed in options.allowed_origins {
      if allowed == "*" {
        raise @core.AppBuildError::InvalidGuardConfig(
          reason="CORS allow_credentials=true cannot be combined with wildcard '*' in allowed_origins",
          loc=None,
        )
      }
    }
  }
  ignore(
    app.on_request(ctx => {
      if ctx.request().meth == @http.Method::Options {
        match ctx.header("origin") {
          Some(origin) =>
            match resolve_cors_origin(options, origin) {
              Some(allowed_origin) => {
                let h = @http.Headers::Headers()
                h.set("access-control-allow-origin", allowed_origin)
                if allowed_origin != "*" {
                  h.append_vary("Origin")
                }
                h.set(
                  "access-control-allow-methods",
                  options.allowed_methods.join(", "),
                )
                h.set(
                  "access-control-allow-headers",
                  options.allowed_headers.join(", "),
                )
                if options.allow_credentials {
                  h.set("access-control-allow-credentials", "true")
                }
                match options.max_age_secs {
                  Some(sec) => h.set("access-control-max-age", sec.to_string())
                  None => ()
                }
                return Some(@http.Response::empty(status=204, headers=h))
              }
              None =>
                if options.reject_disallowed_preflight {
                  return Some(
                    @core.HttpError::forbidden("CORS origin not allowed").to_response(
                      trace_id=ctx.trace_id(),
                    ),
                  )
                }
            }
          None => ()
        }
      }
      None
    }),
  )
  app.on_map_response(scope=@core.Scope::Global, (ctx, resp) => {
    match ctx.header("origin") {
      Some(origin) => apply_cors_headers(resp, options, origin)
      None => resp
    }
  })
}

///|
#derive(Debug, Eq)
pub(all) struct HelmetOptions {
  frame_options : String
  referrer_policy : String
  hsts : String?
  content_security_policy : String?
  coop : String
  permissions_policy : String?
}

///|
pub fn HelmetOptions::HelmetOptions(
  frame_options~ : String = "DENY",
  referrer_policy~ : String = "no-referrer",
  hsts? : String,
  content_security_policy? : String,
  coop~ : String = "same-origin",
  permissions_policy? : String,
) -> HelmetOptions {
  {
    frame_options,
    referrer_policy,
    hsts,
    content_security_policy,
    coop,
    permissions_policy,
  }
}

///|
pub struct HelmetBundle {
  options : HelmetOptions
}

///|
pub fn HelmetBundle::HelmetBundle(
  options~ : HelmetOptions = HelmetOptions::HelmetOptions(),
) -> HelmetBundle {
  { options, }
}

///|
pub impl @core.CapabilityBundle for HelmetBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-security-helmet")
}

///|
pub impl @core.CapabilityBundle for HelmetBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  let opts = self.options
  ignore(
    app.on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
      let headers = resp.headers.clone()
      headers.set("x-content-type-options", "nosniff")
      headers.set("x-frame-options", opts.frame_options)
      headers.set("referrer-policy", opts.referrer_policy)
      headers.set("cross-origin-opener-policy", opts.coop)
      match opts.hsts {
        Some(v) => headers.set("strict-transport-security", v)
        None => ()
      }
      match opts.content_security_policy {
        Some(v) => headers.set("content-security-policy", v)
        None => ()
      }
      match opts.permissions_policy {
        Some(v) => headers.set("permissions-policy", v)
        None => ()
      }
      @http.Response::Response(
        status=resp.status,
        headers~,
        cookies=resp.cookies.copy(),
        body=resp.body,
        normalized=resp.normalized,
      )
    }),
  )
}

///|
#derive(Debug, Eq)
pub(all) struct CsrfOptions {
  cookie_name : String
  header_name : String
  form_field_name : String
  allowed_origins : Array[String]
  /// Optional HMAC-SHA256 signing secret for stateless signed CSRF tokens (`nonce.mac`).
  secret : Bytes?
  /// Optional session cookie name bound into the HMAC-SHA256 CSRF signature to defeat subdomain cookie tossing.
  /// When `SessionBundle` is installed, automatically prefers the stable internal `Session::id()` (`_sid`)
  /// so AEAD cookie nonce rotations on `sess.set(...)` never invalidate open tabs' CSRF tokens.
  session_cookie_name : String?
  /// Bind signed CSRF tokens directly to `Session::id()` from `session_key` (default `false`).
  bind_session : Bool
  /// Trust `X-Forwarded-Proto` / `X-Forwarded-Host` when inferring the request origin behind a TLS-terminating proxy (default `false`).
  trust_proxy : Bool
  /// Enable Layer-1 browser Fetch Metadata (`Sec-Fetch-Site`) guard (default `true`).
  use_fetch_metadata : Bool
  /// Allow extracting `_csrf` from `multipart/form-data` bodies (default `false` so streaming uploads
  /// are never buffered in full; use `X-CSRF-Token` or `Sec-Fetch-Site` for multipart uploads).
  allow_multipart_form_field : Bool
  /// Hard upper bound in bytes when `allow_multipart_form_field=true` (default `65536` / 64 KiB).
  max_multipart_csrf_bytes : Int64
  /// Whether cookies issued by `ensure_csrf` / `rotate_csrf` set the `Secure` attribute (default `false`;
  /// automatically forced `true` for RFC 6265bis `__Host-` / `__Secure-` cookie names).
  cookie_secure : Bool
  /// `SameSite` attribute for cookies issued by `ensure_csrf` / `rotate_csrf` (default `Lax`).
  cookie_same_site : @http.SameSite
}

///|
pub fn CsrfOptions::CsrfOptions(
  cookie_name~ : String = "csrf_token",
  header_name~ : String = "x-csrf-token",
  form_field_name~ : String = "_csrf",
  allowed_origins~ : Array[String] = [],
  secret? : Bytes,
  session_cookie_name? : String,
  bind_session~ : Bool = false,
  trust_proxy~ : Bool = false,
  use_fetch_metadata~ : Bool = true,
  allow_multipart_form_field~ : Bool = false,
  max_multipart_csrf_bytes~ : Int64 = 65536L,
  cookie_secure~ : Bool = false,
  cookie_same_site~ : @http.SameSite = @http.SameSite::Lax,
) -> CsrfOptions {
  {
    cookie_name,
    header_name,
    form_field_name,
    allowed_origins,
    secret,
    session_cookie_name,
    bind_session,
    trust_proxy,
    use_fetch_metadata,
    allow_multipart_form_field,
    max_multipart_csrf_bytes: if max_multipart_csrf_bytes > 0L {
      max_multipart_csrf_bytes
    } else {
      65536L
    },
    cookie_secure,
    cookie_same_site,
  }
}

///|
/// Issues an HMAC-SHA256 signed CSRF token (`<nonce>.<b64url_hmac>`) bound to `session_id`
/// using length-prefixed framing to eliminate delimiter collisions.
pub fn issue_csrf_token(
  secret~ : BytesView,
  nonce~ : String,
  session_id~ : String = "",
) -> String {
  let payload = "\{session_id.length()}:\{session_id}:\{nonce}"
  let mac = @crypto.hmac_sha256(key=secret, data=@utf8.encode(payload)[:])
  let mac_b64 = @crypto.base64url_encode(mac[:])
  "\{nonce}.\{mac_b64}"
}

///|
/// Verifies an HMAC-SHA256 signed CSRF token produced by `issue_csrf_token`.
pub fn verify_signed_csrf_token(
  token : StringView,
  secret~ : BytesView,
  session_id~ : String = "",
) -> Bool {
  let tok = token.to_owned()
  match tok.rev_find(".") {
    None => false
    Some(dot) => {
      let nonce = tok[:dot].to_owned()
      let sig_b64 = tok[dot + 1:]
      if nonce.is_empty() || sig_b64.is_empty() {
        return false
      }
      let expected = issue_csrf_token(secret~, nonce~, session_id~)
      @crypto.constant_time_equal(
        @utf8.encode(tok)[:],
        @utf8.encode(expected)[:],
      )
    }
  }
}

///|
/// Builds a secure `__Host-csrf` `Set-Cookie` carrying an HMAC-signed CSRF token.
pub fn issue_csrf_cookie(
  secret~ : BytesView,
  nonce~ : String,
  session_id~ : String = "",
  cookie_name~ : String = "__Host-csrf",
  secure~ : Bool = true,
  same_site~ : @http.SameSite = @http.SameSite::Lax,
) -> @http.Cookie {
  let token = issue_csrf_token(secret~, nonce~, session_id~)
  @http.Cookie::Cookie(
    cookie_name,
    token,
    options=@http.CookieOptions::CookieOptions(
      path="/",
      http_only=false,
      secure~,
      same_site~,
    ),
  )
}

///|
fn origin_is_allowed(
  origin : String,
  req_origin : String,
  allowed_origins : Array[String],
) -> Bool {
  if !allowed_origins.is_empty() {
    for allowed in allowed_origins {
      if allowed == origin {
        return true
      }
    }
    return false
  }
  !req_origin.is_empty() && origin == req_origin
}

///|
fn is_safe_proxy_host(host : String) -> Bool {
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
fn last_comma_token(raw : String) -> String {
  match raw.rev_find(",") {
    Some(idx) => raw[idx + 1:].trim().to_owned()
    None => raw.trim().to_owned()
  }
}

///|
fn request_origin(req : @http.Request, trust_proxy~ : Bool = false) -> String {
  let mut scheme = req.url.scheme
  let mut host = req.url.host
  if trust_proxy {
    match req.headers.get("x-forwarded-proto") {
      Some(raw_p) => {
        let p = last_comma_token(raw_p).to_lower()
        if p == "https" || p == "http" {
          scheme = p
        }
      }
      None => ()
    }
    match req.headers.get("x-forwarded-host") {
      Some(raw_h) => {
        let h = last_comma_token(raw_h)
        if is_safe_proxy_host(h) {
          host = h
        }
      }
      None => ()
    }
  }
  if scheme.is_empty() || host.is_empty() {
    ""
  } else {
    "\{scheme}://\{host}"
  }
}

///|
fn extract_media_type(ct : String) -> String {
  let lower = ct.to_lower()
  match lower.find(";") {
    Some(idx) => lower[:idx].trim().to_owned()
    None => lower.trim().to_owned()
  }
}

///|
async fn extract_csrf_form_field(
  ctx : @core.Context,
  opts : CsrfOptions,
) -> String? {
  let field_name = opts.form_field_name
  if field_name.is_empty() {
    return None
  }
  let ct = match ctx.header("content-type") {
    Some(v) => v
    None => return None
  }
  let media = extract_media_type(ct)
  if media == "application/x-www-form-urlencoded" {
    let text = ctx.text() catch { _ => return None }
    let fd = @http.FormData::parse_urlencoded(text[:]) catch {
      _ => return None
    }
    return fd.get_text(field_name[:])
  }
  if media == "multipart/form-data" {
    if !opts.allow_multipart_form_field {
      return None
    }
    let limit = if opts.max_multipart_csrf_bytes > 0L {
      opts.max_multipart_csrf_bytes
    } else {
      65536L
    }
    match ctx.header("content-length") {
      Some(raw_len) =>
        match (Some(@string.parse_int64(raw_len.trim())) catch { _ => None }) {
          Some(cl) if cl > limit => return None
          _ => ()
        }
      None => ()
    }
    let raw = ctx.bytes(max_bytes=limit) catch { _ => return None }
    let fd = @http.FormData::parse_multipart(ct[:], raw[:]) catch {
      _ => return None
    }
    return fd.get_text(field_name[:])
  }
  None
}

///|
/// Request-accessible CSRF token issuer registered automatically by `CsrfBundle::install`.
pub struct CsrfIssuer {
  priv options : CsrfOptions
}

///|
/// Provider key under which `CsrfBundle` registers its `CsrfIssuer`.
pub let csrf_issuer_key : @runtime.ContextKey[CsrfIssuer] = @runtime.ContextKey::ContextKey(
  "ciallo.security.csrf_issuer",
  missing_status=500,
  missing_detail="CsrfBundle is not installed",
)

///|
let issued_csrf_local_key : @runtime.ContextKey[(String, String)] = @runtime.ContextKey::ContextKey(
  "ciallo.security.csrf_issued_local",
  missing_status=500,
)

///|
fn resolve_csrf_session_id(ctx : @core.Context, opts : CsrfOptions) -> String {
  if opts.bind_session {
    match ctx.get(session_key) {
      Some(sess) => sess.peek_id().unwrap_or("")
      None =>
        match opts.session_cookie_name {
          Some(sc) => ctx.cookie(sc).unwrap_or("")
          None => ""
        }
    }
  } else {
    match opts.session_cookie_name {
      Some(sc) =>
        match ctx.get(session_key) {
          Some(sess) => sess.peek_id().unwrap_or("")
          None => ctx.cookie(sc).unwrap_or("")
        }
      None => ""
    }
  }
}

///|
fn effective_csrf_cookie_secure(opts : CsrfOptions) -> Bool {
  let lower = opts.cookie_name.to_lower()
  opts.cookie_secure ||
  lower.has_prefix("__host-") ||
  lower.has_prefix("__secure-") ||
  opts.cookie_same_site == @http.SameSite::None
}

///|
/// Ensures the current request has a valid CSRF cookie (reusing a valid existing cookie when
/// `force_rotate=false`) and returns the token value for client headers or forms.
/// Requires `CsrfBundle` to be installed on the host `App`; raises `500` otherwise.
pub fn ensure_csrf(
  ctx : @core.Context,
  force_rotate~ : Bool = false,
) -> String raise @core.HttpError {
  let issuer = match ctx.get_state(csrf_issuer_key) {
    Some(i) => i
    None =>
      raise @core.HttpError::internal(
        "CsrfBundle is not installed (missing csrf_issuer_key provider)",
      )
  }
  let opts = issuer.options
  let sid = resolve_csrf_session_id(ctx, opts)
  if !force_rotate {
    match ctx.get(issued_csrf_local_key) {
      Some((cached_tok, cached_sid)) if !cached_tok.is_empty() &&
        cached_sid == sid => return cached_tok
      _ => ()
    }
    match ctx.cookie(opts.cookie_name) {
      Some(existing) if !existing.is_empty() =>
        match opts.secret {
          Some(sec) =>
            if verify_signed_csrf_token(
                existing[:],
                secret=sec[:],
                session_id=sid,
              ) {
              return existing
            }
          None => return existing
        }
      _ => ()
    }
  }
  let raw_nonce = security_random_bytes(16) catch {
    err =>
      raise @core.HttpError::internal(
        "failed to generate CSRF nonce: \{Repr(err)}",
      )
  }
  let nonce = @crypto.base64url_encode(raw_nonce[:])
  let token = match opts.secret {
    Some(sec) => issue_csrf_token(secret=sec[:], nonce~, session_id=sid)
    None => nonce
  }
  let secure = effective_csrf_cookie_secure(opts)
  let cookie = @http.Cookie::Cookie(
    opts.cookie_name,
    token,
    options=@http.CookieOptions::CookieOptions(
      path="/",
      http_only=false,
      secure~,
      same_site=opts.cookie_same_site,
    ),
  )
  if cookie.to_set_cookie_header().is_empty() {
    raise @core.HttpError::internal(
      "invalid CSRF cookie configuration for '\{opts.cookie_name}'",
    )
  }
  ctx.set_cookie(cookie)
  ctx.set(issued_csrf_local_key, (token, sid))
  token
}

///|
/// Unconditionally mints a fresh CSRF token bound to the current session ID and writes
/// a new `Set-Cookie` header (use after `sess.regenerate()` on login/register).
pub fn rotate_csrf(ctx : @core.Context) -> String raise @core.HttpError {
  ensure_csrf(ctx, force_rotate=true)
}

///|
/// Modern two-layer CSRF protection bundle:
/// 1. Fetch Metadata (`Sec-Fetch-Site` + `Origin`) guard for SSR-friendly progressive `<form method="POST">`
///    with deduplicated `Vary: Sec-Fetch-Site`.
/// 2. Double-submit (or HMAC-SHA256 signed `__Host-csrf`) token check reading from either
///    `X-CSRF-Token` header or `application/x-www-form-urlencoded` / `multipart/form-data` `_csrf` field.
pub struct CsrfBundle {
  options : CsrfOptions
}

///|
pub fn CsrfBundle::CsrfBundle(
  options~ : CsrfOptions = CsrfOptions::CsrfOptions(),
) -> CsrfBundle {
  { options, }
}

///|
pub impl @core.CapabilityBundle for CsrfBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-security-csrf")
}

///|
pub impl @core.CapabilityBundle for CsrfBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  let opts = self.options
  match opts.secret {
    Some(sec) =>
      validate_secret_strength(sec[:], min_bytes=32, label="CsrfOptions.secret") catch {
        SecurityError::CryptoFailure(reason) =>
          raise @core.AppBuildError::InvalidGuardConfig(reason~, loc=None)
        err =>
          raise @core.AppBuildError::InvalidGuardConfig(
            reason="invalid CsrfOptions.secret: \{Repr(err)}",
            loc=None,
          )
      }
    None => ()
  }
  let probe = @http.Cookie::Cookie(
    opts.cookie_name,
    "probe",
    options=@http.CookieOptions::CookieOptions(
      path="/",
      http_only=false,
      secure=effective_csrf_cookie_secure(opts),
      same_site=opts.cookie_same_site,
    ),
  )
  if probe.to_set_cookie_header().is_empty() {
    raise @core.AppBuildError::InvalidGuardConfig(
      reason="CsrfBundle cookie_name '\{opts.cookie_name}' violates RFC 6265bis cookie rules",
      loc=None,
    )
  }
  ignore(app.provide(csrf_issuer_key, { options: opts, }, allow_override=true))
  ignore(
    app.on_before_handle(scope=@core.Scope::Global, ctx => {
      let meth = ctx.request().meth
      if meth == @http.Method::Get ||
        meth == @http.Method::Head ||
        meth == @http.Method::Options {
        return None
      }
      let req_org = request_origin(ctx.request(), trust_proxy=opts.trust_proxy)
      let origin_hdr = ctx.header("origin")

      // Layer 1: Browser Fetch Metadata (`Sec-Fetch-Site`)
      if opts.use_fetch_metadata {
        match ctx.header("sec-fetch-site") {
          Some(raw_sfs) => {
            let sfs = raw_sfs.trim().to_lower()
            if sfs == "cross-site" {
              let explicitly_allowed = match origin_hdr {
                Some(org) =>
                  !opts.allowed_origins.is_empty() &&
                  opts.allowed_origins.contains(org)
                None => false
              }
              if !explicitly_allowed {
                return Some(
                  @core.HttpError::forbidden("CSRF cross-site request rejected").to_response(
                    trace_id=ctx.trace_id(),
                  ),
                )
              }
            } else if sfs == "same-origin" {
              // Fast-pass same-origin browser submissions ONLY when Origin is present and verified
              // against allowed_origins (or request origin when allowlist is empty).
              match origin_hdr {
                Some(org) =>
                  if origin_is_allowed(org, req_org, opts.allowed_origins) {
                    return None
                  } else {
                    return Some(
                      @core.HttpError::forbidden("CSRF origin rejected").to_response(
                        trace_id=ctx.trace_id(),
                      ),
                    )
                  }
                None => () // Missing Origin falls through to strict allowlist + Layer 2 token check
              }
            }
          }
          None => ()
        }
      }

      // Enforce allowed_origins strictly (also closes missing-Origin bypass when allowed_origins is set)
      if !opts.allowed_origins.is_empty() {
        match origin_hdr {
          Some(origin) =>
            if !opts.allowed_origins.contains(origin) {
              return Some(
                @core.HttpError::forbidden("CSRF origin rejected").to_response(
                  trace_id=ctx.trace_id(),
                ),
              )
            }
          None =>
            return Some(
              @core.HttpError::forbidden("missing Origin header for CSRF check").to_response(
                trace_id=ctx.trace_id(),
              ),
            )
        }
      }

      // Layer 2: Double-submit / HMAC-signed cookie vs header OR form `_csrf` field
      let submitted_tok : String? = match ctx.header(opts.header_name) {
        Some(h) if !h.is_empty() => Some(h)
        _ => extract_csrf_form_field(ctx, opts)
      }
      match (ctx.cookie(opts.cookie_name), submitted_tok) {
        (Some(c_tok), Some(s_tok)) => {
          if c_tok.is_empty() ||
            !@crypto.constant_time_equal(
              @utf8.encode(c_tok)[:],
              @utf8.encode(s_tok)[:],
            ) {
            return Some(
              @core.HttpError::forbidden("CSRF token mismatch").to_response(
                trace_id=ctx.trace_id(),
              ),
            )
          }
          match opts.secret {
            Some(sec) => {
              let sid = resolve_csrf_session_id(ctx, opts)
              if !verify_signed_csrf_token(
                  c_tok[:],
                  secret=sec[:],
                  session_id=sid,
                ) {
                return Some(
                  @core.HttpError::forbidden("invalid signed CSRF token").to_response(
                    trace_id=ctx.trace_id(),
                  ),
                )
              }
            }
            None => ()
          }
          None
        }
        _ =>
          Some(
            @core.HttpError::forbidden("missing CSRF token").to_response(
              trace_id=ctx.trace_id(),
            ),
          )
      }
    }),
  )
  if opts.use_fetch_metadata {
    ignore(
      app.on_map_response(scope=@core.Scope::Global, (_ctx, resp) => {
        let headers = resp.headers.clone()
        headers.append_vary("Sec-Fetch-Site")
        @http.Response::Response(
          status=resp.status,
          headers~,
          cookies=resp.cookies.copy(),
          body=resp.body,
          normalized=resp.normalized,
        )
      }),
    )
  }
}

///|
#derive(Debug, Eq)
pub(all) struct AuthPrincipal {
  subject : String
  roles : Array[String]
  claims : JwtClaims
}

///|
pub let principal_key : @runtime.ContextKey[AuthPrincipal] = @runtime.ContextKey::ContextKey(
  "ciallo.security.principal",
  missing_status=401,
  missing_detail="authentication required",
)

///|
/// RFC 9110 §11.1 case-insensitive `Bearer` authorization scheme extractor.
fn extract_bearer_token(auth_header : String) -> StringView? {
  if auth_header.length() < 7 {
    return None
  }
  if auth_header[:7].to_lower() != "bearer " {
    return None
  }
  let tok = auth_header[7:].trim()
  if tok.is_empty() {
    None
  } else {
    Some(tok)
  }
}

///|
/// Creates an EarlyHook that verifies `Authorization: Bearer <jwt>` and sets `principal_key`.
/// Always enforces `exp`/`nbf` using `clock` (defaults to `@runtime.SystemClock::SystemClock()`).
pub fn jwt_auth_guard(
  secret~ : Bytes,
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  issuer? : String,
  audience? : String,
  leeway_secs~ : Int64 = 0L,
) -> @core.EarlyHook {
  ctx => {
    let auth = match ctx.header("authorization") {
      Some(v) => v
      None =>
        return Some(
          @core.HttpError::unauthorized("missing Authorization header").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    let token = match extract_bearer_token(auth) {
      Some(t) => t
      None =>
        return Some(
          @core.HttpError::unauthorized("expected Bearer token").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    let now_secs = clock.now_ms() / 1000L
    let claims = verify_jwt_hs256(
      token,
      secret=secret[:],
      now_secs~,
      issuer?,
      audience?,
      leeway_secs~,
    ) catch {
      SecurityError::TokenExpired(..) =>
        return Some(
          @core.HttpError::unauthorized("JWT expired").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
      _ =>
        return Some(
          @core.HttpError::unauthorized("invalid JWT").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    let subject = match claims.sub {
      Some(s) => s
      None => ""
    }
    ctx.set(principal_key, { subject, roles: claims.roles.copy(), claims, })
    None
  }
}

///|
fn resolve_context_roles(ctx : @core.Context) -> Array[String]? {
  match ctx.get(principal_key) {
    Some(p) => Some(p.roles)
    None =>
      match ctx.get(token_session_key) {
        Some(sess) => Some(sess.roles)
        None => None
      }
  }
}

///|
/// RBAC Guard: requires the authenticated principal or token session to hold ALL specified roles.
/// Short-circuits unauthorized requests with RFC 9457 `403 Forbidden`.
pub fn require_roles(required : Array[String]) -> @core.EarlyHook {
  ctx => {
    let roles = match resolve_context_roles(ctx) {
      Some(r) => r
      None =>
        return Some(
          @core.HttpError::unauthorized("authentication required").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    for req_role in required {
      let mut found = false
      for have in roles {
        if have == req_role {
          found = true
          break
        }
      }
      if !found {
        return Some(
          @core.HttpError::forbidden("missing required role: \{req_role}").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
      }
    }
    None
  }
}

///|
/// RBAC Guard: requires at least one of the specified roles.
pub fn require_any_role(allowed : Array[String]) -> @core.EarlyHook {
  ctx => {
    let roles = match resolve_context_roles(ctx) {
      Some(r) => r
      None =>
        return Some(
          @core.HttpError::unauthorized("authentication required").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    for req_role in allowed {
      for have in roles {
        if have == req_role {
          return None
        }
      }
    }
    Some(
      @core.HttpError::forbidden("insufficient role permissions").to_response(
        trace_id=ctx.trace_id(),
      ),
    )
  }
}

///|
/// ABAC Guard: evaluates an arbitrary attribute-based policy over Context and AuthPrincipal.
pub fn require_policy(
  policy : (@core.Context, AuthPrincipal) -> Bool,
  detail~ : String = "access denied by policy",
) -> @core.EarlyHook {
  ctx => {
    let principal = match ctx.get(principal_key) {
      Some(p) => p
      None =>
        return Some(
          @core.HttpError::unauthorized("authentication required").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    if policy(ctx, principal) {
      None
    } else {
      Some(
        @core.HttpError::forbidden(detail).to_response(trace_id=ctx.trace_id()),
      )
    }
  }
}
