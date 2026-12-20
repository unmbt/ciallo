///|
/// Production Native `@runtime.HttpClient` built on `moonbitlang/core/async/http`.
/// Supports per-origin HTTP/1.1 Keep-Alive connection pooling, timeouts, cancellation
/// propagation, bounded redirect following, response size limits, multi-value header
/// folding, full Cookie extension attributes, and streaming SSE/NDJSON responses.

///|
fn webstd_method_to_std(m : @http.Method) -> @std_http.RequestMethod {
  match m {
    Get => @std_http.RequestMethod::Get
    Head => @std_http.RequestMethod::Head
    Post => @std_http.RequestMethod::Post
    Put => @std_http.RequestMethod::Put
    Delete => @std_http.RequestMethod::Delete
    Connect => @std_http.RequestMethod::Connect
    Options => @std_http.RequestMethod::Options
    Trace => @std_http.RequestMethod::Trace
    Patch => @std_http.RequestMethod::Patch
    Custom(s) => @std_http.RequestMethod::Extension(s)
  }
}

///|
fn is_idempotent_method(m : @http.Method) -> Bool {
  match m {
    Get | Head | Options | Put | Delete | Trace => true
    _ => false
  }
}

///|
fn is_redirect_status(code : Int32) -> Bool {
  code == 301 || code == 302 || code == 303 || code == 307 || code == 308
}

///|
fn is_streaming_content_type(ct : String) -> Bool {
  let lower = ct.to_lower()
  lower.contains("text/event-stream") || lower.contains("application/x-ndjson")
}

///|
fn has_connection_close(headers : @http.Headers) -> Bool {
  for val in headers.get_all("connection") {
    for part in val.split(",") {
      if part.trim().to_lower() == "close" {
        return true
      }
    }
  }
  false
}

///|
fn remove_dot_segments(path : String) -> String {
  let segments : Array[String] = []
  let mut trailing_slash = path.has_suffix("/")
  for part in path.split("/") {
    let seg = part.to_owned()
    if seg == "" || seg == "." {
      if seg == "." {
        trailing_slash = true
      }
    } else if seg == ".." {
      if !segments.is_empty() {
        ignore(segments.pop())
      }
      trailing_slash = true
    } else {
      segments.push(seg)
      trailing_slash = false
    }
  }
  if segments.is_empty() {
    "/"
  } else {
    let joined = "/" + segments.join("/")
    if trailing_slash {
      "\{joined}/"
    } else {
      joined
    }
  }
}

///|
fn resolve_redirect_url(current_url : String, location : String) -> String {
  let loc = location.trim().to_owned()
  let lower_loc = loc.to_lower()
  if lower_loc.has_prefix("http://") || lower_loc.has_prefix("https://") {
    return loc
  }
  // Reject explicit non-http(s) schemes (e.g. file://, javascript:, data:)
  match loc.find(":") {
    Some(colon) if colon > 0 => {
      let slash = loc.find("/")
      let qmark = loc.find("?")
      let hash = loc.find("#")
      let before_delim = match (slash, qmark, hash) {
        (Some(s), _, _) if s < colon => false
        (_, Some(q), _) if q < colon => false
        (_, _, Some(h)) if h < colon => false
        _ => true
      }
      if before_delim {
        return loc
      }
    }
    _ => ()
  }
  let base_no_frag = match current_url.find("#") {
    Some(idx) => current_url[:idx].to_owned()
    None => current_url
  }
  match base_no_frag.find("://") {
    Some(scheme_end) => {
      let scheme = base_no_frag[:scheme_end].to_owned()
      let after_scheme = scheme_end + 3
      let rest = base_no_frag[after_scheme:]
      let slash = rest.find("/")
      let qmark = rest.find("?")
      let auth_end_rel : Int32? = match (slash, qmark) {
        (Some(s), Some(q)) => Some(if s < q { s } else { q })
        (Some(s), None) => Some(s)
        (None, Some(q)) => Some(q)
        (None, None) => None
      }
      let origin = match auth_end_rel {
        Some(rel) => base_no_frag[:after_scheme + rel].to_owned()
        None => base_no_frag
      }
      let base_path_and_q = match auth_end_rel {
        Some(rel) => base_no_frag[after_scheme + rel:].to_owned()
        None => "/"
      }
      let base_path = match base_path_and_q.find("?") {
        Some(q) => if q == 0 { "/" } else { base_path_and_q[:q].to_owned() }
        None => if base_path_and_q.is_empty() { "/" } else { base_path_and_q }
      }
      if loc.has_prefix("//") {
        "\{scheme}:\{loc}"
      } else if loc.has_prefix("#") {
        "\{base_no_frag}\{loc}"
      } else if loc.has_prefix("?") {
        "\{origin}\{base_path}\{loc}"
      } else if loc.has_prefix("/") {
        let (p_part, suffix) = match (loc.find("?"), loc.find("#")) {
          (Some(q), Some(h)) => {
            let cut = if q < h { q } else { h }
            (loc[:cut].to_owned(), loc[cut:].to_owned())
          }
          (Some(q), None) => (loc[:q].to_owned(), loc[q:].to_owned())
          (None, Some(h)) => (loc[:h].to_owned(), loc[h:].to_owned())
          (None, None) => (loc, "")
        }
        "\{origin}\{remove_dot_segments(p_part)}\{suffix}"
      } else {
        // Relative path against base_path directory (RFC 3986 §5.2.3)
        let dir = match base_path.rev_find("/") {
          Some(idx) => base_path[:idx + 1].to_owned()
          None => "/"
        }
        let (p_part, suffix) = match (loc.find("?"), loc.find("#")) {
          (Some(q), Some(h)) => {
            let cut = if q < h { q } else { h }
            (loc[:cut].to_owned(), loc[cut:].to_owned())
          }
          (Some(q), None) => (loc[:q].to_owned(), loc[q:].to_owned())
          (None, Some(h)) => (loc[:h].to_owned(), loc[h:].to_owned())
          (None, None) => (loc, "")
        }
        let merged = remove_dot_segments("\{dir}\{p_part}")
        "\{origin}\{merged}\{suffix}"
      }
    }
    None => loc
  }
}

///|
fn strip_default_port(scheme : StringView, authority : String) -> String {
  let lower_auth = authority.to_lower()
  let default_suffix = if scheme == "http" {
    ":80"
  } else if scheme == "https" {
    ":443"
  } else {
    return lower_auth
  }
  if lower_auth.has_suffix(default_suffix) {
    let prefix = lower_auth[:lower_auth.length() - default_suffix.length()].to_owned()
    // For IPv6 `[::1]:80` -> `[::1]`; for host:80 -> `host` (guard against bare IPv6 without brackets)
    if prefix.has_suffix("]") || !prefix.contains(":") {
      return prefix
    }
  }
  lower_auth
}

///|
fn extract_origin(url : String) -> String {
  let no_frag = match url.find("#") {
    Some(idx) => url[:idx].to_owned()
    None => url
  }
  match no_frag.find("://") {
    Some(scheme_end) => {
      let scheme = no_frag[:scheme_end].to_lower()
      let after_scheme = scheme_end + 3
      let slash = no_frag[after_scheme:].find("/")
      let qmark = no_frag[after_scheme:].find("?")
      let end_rel : Int32? = match (slash, qmark) {
        (Some(s), Some(q)) => Some(if s < q { s } else { q })
        (Some(s), None) => Some(s)
        (None, Some(q)) => Some(q)
        (None, None) => None
      }
      let authority = match end_rel {
        Some(rel) => no_frag[after_scheme:after_scheme + rel].to_owned()
        None => no_frag[after_scheme:].to_owned()
      }
      "\{scheme}://\{strip_default_port(scheme, authority)}"
    }
    None => ""
  }
}

///|
/// Splits an absolute HTTP/HTTPS URL into `(origin_uri, normalized_origin_key, request_target)`.
fn split_origin_and_target(
  url : String,
) -> (String, String, String) raise @runtime.RuntimeError {
  let no_frag = match url.find("#") {
    Some(idx) => url[:idx].to_owned()
    None => url
  }
  let scheme_end = match no_frag.find("://") {
    Some(idx) => idx
    None =>
      raise @runtime.RuntimeError::IoFailure(
        "HTTP request URL missing scheme: \{url}",
      )
  }
  let scheme = no_frag[:scheme_end].to_lower()
  if scheme != "http" && scheme != "https" {
    raise @runtime.RuntimeError::IoFailure(
      "unsupported HTTP request scheme in URL: \{url}",
    )
  }
  let after_scheme = scheme_end + 3
  let slash = no_frag[after_scheme:].find("/")
  let qmark = no_frag[after_scheme:].find("?")
  let (origin, target) = match (slash, qmark) {
    (Some(s), Some(q)) =>
      if s < q {
        (
          no_frag[:after_scheme + s].to_owned(),
          no_frag[after_scheme + s:].to_owned(),
        )
      } else {
        (
          no_frag[:after_scheme + q].to_owned(),
          "/\{no_frag[after_scheme + q:].to_owned()}",
        )
      }
    (Some(s), None) =>
      (
        no_frag[:after_scheme + s].to_owned(),
        no_frag[after_scheme + s:].to_owned(),
      )
    (None, Some(q)) =>
      (
        no_frag[:after_scheme + q].to_owned(),
        "/\{no_frag[after_scheme + q:].to_owned()}",
      )
    (None, None) => (no_frag, "/")
  }
  if origin.length() <= after_scheme {
    raise @runtime.RuntimeError::IoFailure(
      "HTTP request URL missing host: \{url}",
    )
  }
  let authority = origin[after_scheme:].to_owned()
  let normalized_auth = strip_default_port(scheme, authority)
  let origin_key = "\{scheme}://\{normalized_auth}"
  let connect_uri = "\{scheme}://\{authority}"
  (connect_uri, origin_key, target)
}

///|
fn std_cookie_to_webstd(c : @std_http.Cookie) -> @http.Cookie {
  let mut same_site : @http.SameSite? = None
  let mut partitioned = false
  for ext in c.extensions {
    let trimmed = ext.trim().to_owned()
    match trimmed.find("=") {
      Some(eq_idx) => {
        let k = trimmed[:eq_idx].trim().to_lower()
        if k == "samesite" {
          let val = trimmed[eq_idx + 1:].trim().to_lower()
          if val == "lax" {
            same_site = Some(@http.SameSite::Lax)
          } else if val == "strict" {
            same_site = Some(@http.SameSite::Strict)
          } else if val == "none" {
            same_site = Some(@http.SameSite::None)
          }
        }
      }
      None => if trimmed.to_lower() == "partitioned" { partitioned = true }
    }
  }
  let opts = @http.CookieOptions::CookieOptions(
    path?=c.path,
    domain?=c.domain,
    max_age?=c.max_age,
    expires?=c.expires_raw,
    secure=c.secure,
    http_only=c.http_only,
    same_site?,
    partitioned~,
  )
  @http.Cookie::Cookie(c.name, c.value, options=opts)
}

///|
fn build_std_request_headers(
  headers : @http.Headers,
  fixed_body_len : Int32?,
) -> Map[@std_http.CaseInsensitiveString, String] {
  let grouped : Map[String, Array[String]] = Map([])
  for pair in headers.entries() {
    let k = pair.0.to_lower()
    if k != "content-length" && k != "transfer-encoding" && k != "host" {
      match grouped.get(k) {
        Some(arr) => arr.push(pair.1)
        None => grouped[k] = [pair.1]
      }
    }
  }
  let std_headers : Map[@std_http.CaseInsensitiveString, String] = Map([])
  grouped.each((k, vals) => {
    let sep = if k == "cookie" { "; " } else { ", " }
    std_headers[@std_http.CaseInsensitiveString(k)] = vals.join(sep)
  })
  match fixed_body_len {
    Some(len) if len > 0 =>
      std_headers[@std_http.CaseInsensitiveString("content-length")] = len.to_string()
    _ => ()
  }
  std_headers
}

///|
priv struct PooledHttpConn {
  conn : @std_http.ClientConnection
  last_used_at_ms : Int64
}

///|
/// Native HTTP/HTTPS outbound client implementing `@runtime.HttpClient` with
/// per-origin HTTP/1.1 Keep-Alive connection pooling.
pub struct NativeHttpClient {
  priv timeout_ms : Int32
  priv follow_redirects : Bool
  priv max_response_bytes : Int64
  priv max_redirects : Int32
  priv max_idle_per_origin : Int32
  priv idle_timeout_ms : Int64
  priv pool : Map[String, Array[PooledHttpConn]]
  priv mut closed : Bool
}

///|
/// Creates a production Native `@runtime.HttpClient` with configurable timeout,
/// redirect behavior, buffered response cap, and per-origin Keep-Alive pool settings.
pub fn native_http_client(
  timeout_ms~ : Int32 = 30_000,
  follow_redirects~ : Bool = true,
  max_response_bytes~ : Int64 = 16_777_216L,
  max_redirects~ : Int32 = 5,
  max_idle_per_origin~ : Int32 = 16,
  idle_timeout_ms~ : Int64 = 60_000L,
) -> NativeHttpClient {
  {
    timeout_ms,
    follow_redirects,
    max_response_bytes,
    max_redirects,
    max_idle_per_origin: if max_idle_per_origin < 0 {
      0
    } else {
      max_idle_per_origin
    },
    idle_timeout_ms,
    pool: Map([]),
    closed: false,
  }
}

///|
/// Closes all idle Keep-Alive connections cached by this client.
pub fn NativeHttpClient::close(self : NativeHttpClient) -> Unit {
  self.closed = true
  self.pool.each((_origin, entries) => {
    for entry in entries {
      entry.conn.close()
    }
  })
  self.pool.clear()
}

///|
fn NativeHttpClient::is_idle_expired(
  self : NativeHttpClient,
  entry : PooledHttpConn,
  now_ms : Int64,
) -> Bool {
  self.idle_timeout_ms > 0L &&
  now_ms - entry.last_used_at_ms >= self.idle_timeout_ms
}

///|
fn NativeHttpClient::prune_expired_origins(
  self : NativeHttpClient,
  now_ms : Int64,
) -> Unit {
  let empty_keys : Array[String] = []
  self.pool.each((origin, entries) => {
    let kept : Array[PooledHttpConn] = []
    for entry in entries {
      if self.is_idle_expired(entry, now_ms) {
        entry.conn.close()
      } else {
        kept.push(entry)
      }
    }
    if kept.is_empty() {
      empty_keys.push(origin)
    } else if kept.length() != entries.length() {
      entries.clear()
      for k in kept {
        entries.push(k)
      }
    }
  })
  for k in empty_keys {
    self.pool.remove(k)
  }
}

///|
async fn NativeHttpClient::acquire_conn(
  self : NativeHttpClient,
  connect_uri : String,
  origin_key : String,
) -> (@std_http.ClientConnection, Bool) raise @runtime.RuntimeError {
  if !self.closed && self.max_idle_per_origin > 0 {
    match self.pool.get(origin_key) {
      Some(entries) => {
        let now_ms = @async.now()
        while !entries.is_empty() {
          match entries.pop() {
            Some(entry) =>
              if self.is_idle_expired(entry, now_ms) {
                entry.conn.close()
              } else {
                if entries.is_empty() {
                  self.pool.remove(origin_key)
                }
                return (entry.conn, true)
              }
            None => break
          }
        }
        self.pool.remove(origin_key)
      }
      None => ()
    }
  }
  let conn = @std_http.ClientConnection::ClientConnection(connect_uri) catch {
    err =>
      raise @runtime.RuntimeError::IoFailure(
        "HTTP request connect failed for \{connect_uri}: \{err}",
      )
  }
  (conn, false)
}

///|
fn NativeHttpClient::release_conn(
  self : NativeHttpClient,
  origin_key : String,
  conn : @std_http.ClientConnection,
) -> Unit {
  if self.closed || self.max_idle_per_origin <= 0 || @async.is_being_cancelled() {
    conn.close()
    return
  }
  let now_ms = @async.now()
  if self.pool.length() > 256 && !self.pool.contains(origin_key) {
    self.prune_expired_origins(now_ms)
  }
  let entries = match self.pool.get(origin_key) {
    Some(arr) => {
      // Prune expired entries in this origin bucket first
      let mut i = 0
      while i < arr.length() {
        if self.is_idle_expired(arr[i], now_ms) {
          let removed = arr.remove(i)
          removed.conn.close()
        } else {
          i += 1
        }
      }
      arr
    }
    None => {
      let arr : Array[PooledHttpConn] = []
      self.pool[origin_key] = arr
      arr
    }
  }
  if entries.length() >= self.max_idle_per_origin {
    conn.close()
    return
  }
  entries.push({ conn, last_used_at_ms: now_ms, })
}

///|
async fn send_on_conn(
  conn : @std_http.ClientConnection,
  meth : @http.Method,
  target : String,
  std_headers : Map[@std_http.CaseInsensitiveString, String],
  body_bytes : Bytes,
  body_stream : @http.ByteStream?,
  stage : Ref[Int32],
  url : String,
) -> @std_http.ResponseHeader raise @runtime.RuntimeError {
  stage.val = 0
  conn.request(webstd_method_to_std(meth), target, extra_headers=std_headers) catch {
    err =>
      raise @runtime.RuntimeError::IoFailure(
        "HTTP request header write failed for \{url}: \{err}",
      )
  }
  stage.val = 1
  match body_stream {
    Some(stream) => {
      defer (stream.cancel)("native_http_client_sent")
      for ;; {
        let chunk_opt = (stream.next_chunk)() catch {
          err =>
            raise @runtime.RuntimeError::IoFailure(
              "request body stream failed: \{err}",
            )
        }
        match chunk_opt {
          Some(chunk) =>
            if !chunk.is_empty() {
              conn.write(chunk[:]) catch {
                err =>
                  raise @runtime.RuntimeError::IoFailure(
                    "HTTP request body write failed: \{Repr(err)}",
                  )
              }
            }
          None => break
        }
      }
    }
    None =>
      if !body_bytes.is_empty() {
        conn.write(body_bytes[:]) catch {
          err =>
            raise @runtime.RuntimeError::IoFailure(
              "HTTP request body write failed: \{Repr(err)}",
            )
        }
      }
  }
  stage.val = 2
  conn.end_request() catch {
    err =>
      raise @runtime.RuntimeError::IoFailure(
        "HTTP response header read failed for \{url}: \{err}",
      )
  }
}

///|
async fn NativeHttpClient::send_once(
  self : NativeHttpClient,
  meth : @http.Method,
  url : String,
  headers : @http.Headers,
  body_bytes : Bytes,
  body_stream : @http.ByteStream?,
) -> (String, @std_http.ResponseHeader, @std_http.ClientConnection) raise @runtime.RuntimeError {
  let (connect_uri, origin_key, target) = split_origin_and_target(url)
  let fixed_body_len : Int32? = match body_stream {
    Some(_) => None
    None => if body_bytes.is_empty() { None } else { Some(body_bytes.length()) }
  }
  let std_headers = build_std_request_headers(headers, fixed_body_len)
  let (conn, reused) = self.acquire_conn(connect_uri, origin_key)
  let mut handed_off = false
  defer (if !handed_off { conn.close() })
  let stage : Ref[Int32] = { val: 0, }
  let first_res : Result[@std_http.ResponseHeader, @runtime.RuntimeError] = Ok(
    send_on_conn(
      conn, meth, target, std_headers, body_bytes, body_stream, stage, url,
    ),
  ) catch {
    err => Err(err)
  }
  match first_res {
    Ok(resp_hdr) => {
      handed_off = true
      (origin_key, resp_hdr, conn)
    }
    Err(first_err) => {
      conn.close()
      let can_retry_stale = reused &&
        body_stream is None &&
        (is_idempotent_method(meth) || stage.val == 0)
      if !can_retry_stale {
        raise first_err
      }
      let fresh_conn = @std_http.ClientConnection::ClientConnection(connect_uri) catch {
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "HTTP request connect failed for \{connect_uri}: \{err}",
          )
      }
      let mut fresh_handed_off = false
      defer (if !fresh_handed_off { fresh_conn.close() })
      let retry_stage : Ref[Int32] = { val: 0, }
      let resp_hdr = send_on_conn(
        fresh_conn, meth, target, std_headers, body_bytes, body_stream, retry_stage,
        url,
      )
      fresh_handed_off = true
      (origin_key, resp_hdr, fresh_conn)
    }
  }
}

///|
const NATIVE_STREAM_MAX_CHUNK_BYTES : Int32 = 65_536

///|
fn compute_read_timeout_ms(
  deadline_ms : Int64?,
  idle_read_timeout_ms : Int32?,
) -> (Int32?, Bool) {
  let mut budget : Int32? = None
  let mut from_total = false
  match deadline_ms {
    Some(dl) => {
      let rem = dl - @async.now()
      if rem <= 0L {
        return (Some(0), true)
      }
      let rem_i32 = if rem > 2_147_483_647L {
        2_147_483_647
      } else {
        rem.to_int()
      }
      budget = Some(rem_i32)
      from_total = true
    }
    None => ()
  }
  match idle_read_timeout_ms {
    Some(idle) if idle > 0 =>
      match budget {
        Some(cur) if cur <= idle => ()
        _ => {
          budget = Some(idle)
          from_total = false
        }
      }
    _ => ()
  }
  (budget, from_total)
}

///|
async fn read_conn_chunk_with_timeout(
  conn : @std_http.ClientConnection,
  deadline_ms : Int64?,
  idle_read_timeout_ms : Int32?,
  url : String,
) -> Bytes? raise @runtime.RuntimeError {
  let (timeout_ms_opt, is_total) = compute_read_timeout_ms(
    deadline_ms, idle_read_timeout_ms,
  )
  match timeout_ms_opt {
    Some(0) =>
      raise @runtime.RuntimeError::Timeout(
        "HTTP response stream from \{url} exceeded total_timeout_ms",
      )
    Some(ms) => {
      let res = @async.with_timeout_opt(ms, () => {
        conn.read() catch {
          err =>
            raise @runtime.RuntimeError::IoFailure(
              "HTTP response body read failed: \{Repr(err)}",
            )
        }
      }) catch {
        @runtime.RuntimeError::Unavailable(_) as e => raise e
        @runtime.RuntimeError::IoFailure(_) as e => raise e
        @runtime.RuntimeError::Timeout(_) as e => raise e
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "HTTP response body read failed: \{err}",
          )
      }
      match res {
        Some(chunk_opt) => chunk_opt
        None =>
          if is_total {
            raise @runtime.RuntimeError::Timeout(
              "HTTP response stream from \{url} exceeded total_timeout_ms",
            )
          } else {
            raise @runtime.RuntimeError::Timeout(
              "HTTP response stream from \{url} exceeded idle_read_timeout_ms (\{ms}ms)",
            )
          }
      }
    }
    None =>
      conn.read() catch {
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "HTTP response body read failed: \{Repr(err)}",
          )
      }
  }
}

///|
async fn NativeHttpClient::execute(
  self : NativeHttpClient,
  req : @http.Request,
  max_redirects~ : Int32 = self.max_redirects,
  stream_response~ : Bool = false,
  deadline_ms~ : Int64? = None,
  idle_read_timeout_ms~ : Int32? = None,
  max_response_bytes~ : Int64 = self.max_response_bytes,
  decompress~ : Bool = true,
  on_redirect? : (Int32, String, String) -> @runtime.RedirectDecision,
) -> @http.Response raise @runtime.RuntimeError {
  let mut cur_meth = req.meth
  let mut cur_url = req.url.to_string()
  let mut cur_headers = req.headers.clone()
  if !decompress && !cur_headers.has("accept-encoding") {
    cur_headers.set("accept-encoding", "identity")
  }
  let (initial_bytes, initial_stream) : (Bytes, @http.ByteStream?) = match
    req.body {
    @http.Body::Empty => (b"", None)
    @http.Body::Text(s) => (@utf8.encode(s), None)
    @http.Body::Bytes(b) => (b, None)
    @http.Body::Stream(s) => (b"", Some(s))
  }
  let mut cur_bytes = initial_bytes
  let mut cur_stream = initial_stream
  let mut redirects_done = 0

  for ;; {
    let (origin_key, resp_hdr, conn) = self.send_once(
      cur_meth, cur_url, cur_headers, cur_bytes, cur_stream,
    )
    let mut conn_owned = true
    defer (if conn_owned { conn.close() })
    let resp_headers = @http.Headers::Headers()
    resp_hdr.headers.each((k, v) => resp_headers.append(k.to_string(), v))
    let bodyless = cur_meth == @http.Method::Head ||
      resp_hdr.code == 204 ||
      resp_hdr.code == 304 ||
      (resp_hdr.code >= 100 && resp_hdr.code < 200)
    let has_framing = resp_headers.has("content-length") ||
      resp_headers.has("transfer-encoding")
    let keep_alive = resp_hdr.code != 101 &&
      !has_connection_close(cur_headers) &&
      !has_connection_close(resp_headers) &&
      (bodyless || has_framing)

    let switches_to_get = resp_hdr.code == 303 ||
      (
        (resp_hdr.code == 301 || resp_hdr.code == 302) &&
        cur_meth == @http.Method::Post
      )
    let can_follow_body = cur_stream is None || switches_to_get
    if is_redirect_status(resp_hdr.code) &&
      redirects_done < max_redirects &&
      can_follow_body {
      match resp_headers.get("location") {
        Some(loc) if !loc.is_empty() => {
          let next_url = resolve_redirect_url(cur_url, loc)
          let should_follow = match on_redirect {
            Some(hook) =>
              match hook(redirects_done + 1, cur_url, next_url) {
                @runtime.RedirectDecision::Follow => true
                @runtime.RedirectDecision::Stop => false
                @runtime.RedirectDecision::Reject(reason) =>
                  raise @runtime.RuntimeError::IoFailure(
                    "HTTP redirect rejected at hop \{redirects_done + 1} to \{next_url}: \{reason}",
                  )
                @runtime.RedirectDecision::.. => false
              }
            None => true
          }
          if should_follow {
            let small_redirect_body = match resp_headers.get("content-length") {
              Some(cl) =>
                match
                  (Some(@string.parse_int64(cl.trim())) catch { _ => None }) {
                  Some(n) => n >= 0L && n <= 65_536L
                  None => false
                }
              None => bodyless
            }
            if keep_alive && small_redirect_body {
              let drained = try {
                conn.skip_response_body()
                true
              } catch {
                _ => false
              }
              if drained {
                conn_owned = false
                self.release_conn(origin_key, conn)
              }
            }
            if extract_origin(cur_url) != extract_origin(next_url) {
              cur_headers.remove("authorization")
              cur_headers.remove("cookie")
            }
            if switches_to_get {
              cur_meth = @http.Method::Get
              cur_bytes = b""
              cur_stream = None
              cur_headers.remove("content-type")
            }
            cur_url = next_url
            cur_headers = cur_headers.clone()
            redirects_done += 1
            continue
          }
        }
        _ => ()
      }
    }

    let cookies : Array[@http.Cookie] = resp_hdr.cookies.map(
      std_cookie_to_webstd,
    )
    let content_type = resp_headers.get("content-type").unwrap_or("")
    let should_stream = !bodyless &&
      (stream_response || is_streaming_content_type(content_type))
    if should_stream {
      let reached_eof : Ref[Bool] = { val: false, }
      let total_read : Ref[Int64] = { val: 0L, }
      let pending_buf : Ref[Bytes] = { val: b"", }
      let pending_off : Ref[Int32] = { val: 0, }
      let stream_url = cur_url
      let raw_stream = @http.ByteStream::ByteStream(
        next_chunk=() => {
          if pending_off.val < pending_buf.val.length() {
            let avail = pending_buf.val.length() - pending_off.val
            let take = if avail > NATIVE_STREAM_MAX_CHUNK_BYTES {
              NATIVE_STREAM_MAX_CHUNK_BYTES
            } else {
              avail
            }
            let slice = pending_buf.val[pending_off.val:pending_off.val + take].to_owned()
            pending_off.val = pending_off.val + take
            if pending_off.val >= pending_buf.val.length() {
              pending_buf.val = b""
              pending_off.val = 0
            }
            return Some(slice)
          }
          let chunk = read_conn_chunk_with_timeout(
            conn, deadline_ms, idle_read_timeout_ms, stream_url,
          )
          match chunk {
            Some(b) => {
              total_read.val = total_read.val + b.length().to_int64()
              if max_response_bytes > 0L && total_read.val > max_response_bytes {
                raise @http.StreamError::PayloadTooLarge(max_response_bytes)
              }
              if b.length() > NATIVE_STREAM_MAX_CHUNK_BYTES {
                let first = b[:NATIVE_STREAM_MAX_CHUNK_BYTES].to_owned()
                pending_buf.val = b
                pending_off.val = NATIVE_STREAM_MAX_CHUNK_BYTES
                Some(first)
              } else {
                Some(b)
              }
            }
            None => {
              reached_eof.val = true
              None
            }
          }
        },
        cancel=_ => (),
      )
      let wrapped = raw_stream.with_cleanup(() => {
        if reached_eof.val && keep_alive {
          self.release_conn(origin_key, conn)
        } else {
          conn.close()
        }
      })
      conn_owned = false
      return @http.Response::Response(
        status=resp_hdr.code,
        headers=resp_headers,
        cookies~,
        body=@http.Body::Stream(wrapped),
      )
    }

    if bodyless {
      if keep_alive {
        let ok = try {
          conn.skip_response_body()
          true
        } catch {
          _ => false
        }
        if ok {
          conn_owned = false
          self.release_conn(origin_key, conn)
        }
      }
      return @http.Response::Response(
        status=resp_hdr.code,
        headers=resp_headers,
        cookies~,
        body=@http.Body::Empty,
      )
    }
    let buf = Buffer()
    let mut total = 0L
    for ;; {
      let chunk = read_conn_chunk_with_timeout(
        conn, deadline_ms, idle_read_timeout_ms, cur_url,
      )
      match chunk {
        Some(b) => {
          total += b.length().to_int64()
          if max_response_bytes > 0L && total > max_response_bytes {
            raise @runtime.RuntimeError::IoFailure(
              "HTTP response exceeded max_response_bytes (\{max_response_bytes})",
            )
          }
          buf.write_bytesview(b[:])
        }
        None => break
      }
    }
    if keep_alive {
      conn_owned = false
      self.release_conn(origin_key, conn)
    }
    let out_bytes = buf.to_bytes()
    let body : @http.Body = if out_bytes.is_empty() {
      @http.Body::Empty
    } else {
      @http.Body::Bytes(out_bytes)
    }
    return @http.Response::Response(
      status=resp_hdr.code,
      headers=resp_headers,
      cookies~,
      body~,
    )
  }
}

///|
async fn NativeHttpClient::send_with_limit(
  self : NativeHttpClient,
  req : @http.Request,
  options : @runtime.HttpSendOptions,
) -> @http.Response raise @runtime.RuntimeError {
  let max_redirects = if options.follow_redirects && self.follow_redirects {
    self.max_redirects
  } else {
    0
  }
  let effective_total_timeout = match options.total_timeout_ms {
    Some(t) => t
    None => self.timeout_ms
  }
  let effective_max_bytes = match options.max_response_bytes {
    Some(limit) => limit
    None => self.max_response_bytes
  }
  // Enforce monotonic end-to-end deadline across streaming reads when caller
  // explicitly sets `total_timeout_ms` (keeping default SSE streams alive while active).
  let deadline_ms : Int64? = match options.total_timeout_ms {
    Some(t) if t > 0 => Some(@async.now() + t.to_int64())
    _ => None
  }
  if effective_total_timeout > 0 {
    let opt = @async.with_timeout_opt(effective_total_timeout, () => {
      self.execute(
        req,
        max_redirects~,
        stream_response=options.stream_response,
        deadline_ms~,
        idle_read_timeout_ms=options.idle_read_timeout_ms,
        max_response_bytes=effective_max_bytes,
        decompress=options.decompress,
        on_redirect?=options.on_redirect,
      )
    }) catch {
      @runtime.RuntimeError::Unavailable(_) as e => raise e
      @runtime.RuntimeError::IoFailure(_) as e => raise e
      @runtime.RuntimeError::Timeout(_) as e => raise e
      err => raise @runtime.RuntimeError::IoFailure("\{err}")
    }
    match opt {
      Some(resp) => resp
      None =>
        raise @runtime.RuntimeError::Timeout(
          "HTTP request to \{req.url.to_string()} timed out after \{effective_total_timeout}ms",
        )
    }
  } else {
    self.execute(
      req,
      max_redirects~,
      stream_response=options.stream_response,
      deadline_ms~,
      idle_read_timeout_ms=options.idle_read_timeout_ms,
      max_response_bytes=effective_max_bytes,
      decompress=options.decompress,
      on_redirect?=options.on_redirect,
    )
  }
}

///|
pub impl @runtime.HttpClient for NativeHttpClient with fn send(self, req) -> @http.Response raise @runtime.RuntimeError {
  self.send_with_limit(req, @runtime.HttpSendOptions::HttpSendOptions())
}

///|
pub impl @runtime.HttpClient for NativeHttpClient with fn send_no_redirect(
  self,
  req,
) -> @http.Response raise @runtime.RuntimeError {
  self.send_with_limit(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=false),
  )
}

///|
pub impl @runtime.HttpClient for NativeHttpClient with fn send_with_options(
  self,
  req,
  options,
) -> @http.Response raise @runtime.RuntimeError {
  self.send_with_limit(req, options)
}
