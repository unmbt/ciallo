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
fn resolve_redirect_url(current_url : String, location : String) -> String {
  let loc = location.trim().to_owned()
  let lower_loc = loc.to_lower()
  if lower_loc.has_prefix("http://") || lower_loc.has_prefix("https://") {
    return loc
  }
  match current_url.find("://") {
    Some(scheme_end) => {
      let after_scheme = scheme_end + 3
      let origin = match current_url[after_scheme:].find("/") {
        Some(rel) => current_url[:after_scheme + rel].to_owned()
        None =>
          match current_url[after_scheme:].find("?") {
            Some(rel) => current_url[:after_scheme + rel].to_owned()
            None => current_url
          }
      }
      if loc.has_prefix("//") {
        let scheme = current_url[:scheme_end].to_owned()
        "\{scheme}:\{loc}"
      } else if loc.has_prefix("/") {
        "\{origin}\{loc}"
      } else {
        "\{origin}/\{loc}"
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
  priv max_response_bytes : Int64
  priv max_redirects : Int32
  priv max_idle_per_origin : Int32
  priv idle_timeout_ms : Int64
  priv pool : Map[String, Array[PooledHttpConn]]
  priv mut closed : Bool
}

///|
/// Creates a production Native `@runtime.HttpClient` with configurable timeout,
/// buffered response cap, redirect limit, and per-origin Keep-Alive pool settings.
pub fn native_http_client(
  timeout_ms~ : Int32 = 30_000,
  max_response_bytes~ : Int64 = 16_777_216L,
  max_redirects~ : Int32 = 5,
  max_idle_per_origin~ : Int32 = 16,
  idle_timeout_ms~ : Int64 = 60_000L,
) -> NativeHttpClient {
  {
    timeout_ms,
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
async fn NativeHttpClient::execute(
  self : NativeHttpClient,
  req : @http.Request,
  max_redirects~ : Int32 = self.max_redirects,
) -> @http.Response raise @runtime.RuntimeError {
  let mut cur_meth = req.meth
  let mut cur_url = req.url.to_string()
  let mut cur_headers = req.headers.clone()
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
          let small_redirect_body = match resp_headers.get("content-length") {
            Some(cl) =>
              match (Some(@string.parse_int64(cl.trim())) catch { _ => None }) {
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
          let next_url = resolve_redirect_url(cur_url, loc)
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
        _ => ()
      }
    }

    let cookies : Array[@http.Cookie] = resp_hdr.cookies.map(
      std_cookie_to_webstd,
    )
    let content_type = resp_headers.get("content-type").unwrap_or("")
    if !bodyless && is_streaming_content_type(content_type) {
      let finished = Ref(false)
      let close_conn = () => {
        if !finished.val {
          finished.val = true
          conn.close()
        }
      }
      let release_on_eof = () => {
        if !finished.val {
          finished.val = true
          if keep_alive {
            self.release_conn(origin_key, conn)
          } else {
            conn.close()
          }
        }
      }
      let stream = @http.ByteStream::ByteStream(
        next_chunk=() => {
          if finished.val {
            return None
          }
          let mut step_ok = false
          defer (if !step_ok { close_conn() })
          let chunk = conn.read() catch {
            _ => {
              close_conn()
              step_ok = true
              return None
            }
          }
          step_ok = true
          match chunk {
            Some(b) => Some(b)
            None => {
              release_on_eof()
              None
            }
          }
        },
        cancel=_ => close_conn(),
      )
      conn_owned = false
      return @http.Response::Response(
        status=resp_hdr.code,
        headers=resp_headers,
        cookies~,
        body=@http.Body::Stream(stream),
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
      let chunk = conn.read() catch {
        err =>
          raise @runtime.RuntimeError::IoFailure(
            "HTTP response body read failed: \{Repr(err)}",
          )
      }
      match chunk {
        Some(b) => {
          total += b.length().to_int64()
          if self.max_response_bytes > 0L && total > self.max_response_bytes {
            raise @runtime.RuntimeError::IoFailure(
              "HTTP response exceeded max_response_bytes (\{self.max_response_bytes})",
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
  max_redirects : Int32,
) -> @http.Response raise @runtime.RuntimeError {
  if self.timeout_ms > 0 {
    let opt = @async.with_timeout_opt(self.timeout_ms, () => {
      self.execute(req, max_redirects~)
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
          "HTTP request to \{req.url.to_string()} timed out after \{self.timeout_ms}ms",
        )
    }
  } else {
    self.execute(req, max_redirects~)
  }
}

///|
pub impl @runtime.HttpClient for NativeHttpClient with fn send(self, req) -> @http.Response raise @runtime.RuntimeError {
  self.send_with_limit(req, self.max_redirects)
}

///|
pub impl @runtime.HttpClient for NativeHttpClient with fn send_no_redirect(
  self,
  req,
) -> @http.Response raise @runtime.RuntimeError {
  self.send_with_limit(req, 0)
}
