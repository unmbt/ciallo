///|
/// Applies Track 2 normalization and/or sparse FieldMask projection directly on the in-memory
/// JSON AST during Stage 5 (`Handle`) so responses undergo at most one `.stringify()` with
/// zero intermediate `@json.parse`. Outside Stage 5 (e.g. `OnError`, `MapResponse`), emits
/// the JSON payload untouched without applying the route's success schema or FieldMask.
fn Context::finalize_json_ast_response(
  self : Context,
  raw_json : Json,
  status : Int32,
  fast_normalized : Bool,
) -> @http.Response {
  if !self.is_ast_passthrough_active() {
    let headers = @http.Headers::Headers()
    headers.set("content-type", "application/json; charset=utf-8")
    return @http.Response::Response(
      status~,
      headers~,
      body=@http.Body::Text(raw_json.stringify()),
      normalized=fast_normalized,
    )
  }
  let route_schema = self.route_response_schema()
  let field_mask = match self.cold {
    Some(c) => c.parsed_field_mask
    None => None
  }
  let (final_json, normalized, projected) = match (field_mask, route_schema) {
    (Some(mask), Some(resp_schema)) =>
      (@schema.project_json(raw_json, resp_schema, mask), true, true)
    _ =>
      if fast_normalized {
        (raw_json, true, false)
      } else {
        match self.route_compiled_response_schema() {
          Some(compiled) => (compiled.normalize(raw_json), true, false)
          None =>
            match route_schema {
              Some(resp_schema) =>
                (@schema.normalize_json(raw_json, resp_schema), true, false)
              None => (raw_json, false, false)
            }
        }
      }
  }
  let body_text = final_json.stringify()
  if projected {
    self.cold_mut().ast_projected_body = Some(body_text)
  }
  if normalized && route_schema is Some(_) {
    self.cold_mut().ast_normalized_body = Some(body_text)
  }
  let headers = @http.Headers::Headers()
  headers.set("content-type", "application/json; charset=utf-8")
  @http.Response::Response(
    status~,
    headers~,
    body=@http.Body::Text(body_text),
    normalized~,
  )
}

///|
fn[T : ToJson + @schema.Schema] Context::typed_dto_response(
  self : Context,
  dto : T,
  default_status : Int32,
) -> @http.Response {
  let dto_id = @schema.Schema::schema_id((None : T?))
  if dto_id == Some("ciallo.NoContent") {
    return @http.Response::Response(
      status=204,
      headers=@http.Headers::Headers(),
      body=@http.Body::Empty,
      normalized=true,
    )
  }
  let has_dynamic = @schema.Schema::contains_dynamic_or_sensitive((None : T?))
  let id_matches = match self.route_response_schema() {
    None => true
    Some(route_schema) =>
      match (dto_id, route_schema.schema_id()) {
        (Some(a), Some(b)) => a == b
        _ => false
      }
  }
  let fast_normalized = !has_dynamic && id_matches
  self.finalize_json_ast_response(
    ToJson::to_json(dto),
    default_status,
    fast_normalized,
  )
}

///|
pub fn[T : ToJson + @schema.Schema] Context::ok(
  self : Context,
  dto : T,
) -> @http.Response {
  self.typed_dto_response(dto, 200)
}

///|
pub fn[T : ToJson + @schema.Schema] Context::created(
  self : Context,
  dto : T,
) -> @http.Response {
  self.typed_dto_response(dto, 201)
}

///|
pub fn Context::no_content(_self : Context) -> @http.Response {
  @http.Response::Response(
    status=204,
    headers=@http.Headers::Headers(),
    body=@http.Body::Empty,
    normalized=true,
  )
}

///|
pub fn Context::json_response(
  self : Context,
  value : Json,
  status~ : Int32 = 200,
) -> @http.Response {
  self.finalize_json_ast_response(value, status, false)
}

///|
pub fn Context::text_response(
  _self : Context,
  text : StringView,
  status~ : Int32 = 200,
) -> @http.Response {
  @http.Response::text(text, status~)
}

///|
fn is_safe_header_value(raw : String) -> Bool {
  if raw.trim().is_empty() {
    return false
  }
  for ch in raw {
    let c = ch.to_int()
    if c < 0x20 || c >= 0x7F {
      return false
    }
  }
  true
}

///|
fn is_bidi_or_c1_control(c : Int32) -> Bool {
  (c >= 0x80 && c <= 0x9F) ||
  c == 0x061C ||
  c == 0x200E ||
  c == 0x200F ||
  (c >= 0x202A && c <= 0x202E) ||
  (c >= 0x2066 && c <= 0x2069)
}

///|
fn strip_unsafe_unicode_filename(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c < 0x20 || c == 0x7F || is_bidi_or_c1_control(c) {
      continue
    }
    sb.write_char(ch)
  }
  let cleaned = sb.to_string().trim().to_owned()
  if cleaned.is_empty() || cleaned == "." || cleaned == ".." {
    "upload"
  } else {
    cleaned
  }
}

///|
fn ascii_fallback_filename(s : String) -> (String, Bool) {
  let sb = StringBuilder()
  let mut has_non_ascii = false
  for ch in s {
    let c = ch.to_int()
    if c < 0x20 || c >= 0x7F {
      has_non_ascii = true
      sb.write_char('_')
    } else if ch == '"' || ch == '\\' || ch == ';' {
      sb.write_char('_')
    } else {
      sb.write_char(ch)
    }
  }
  let cleaned = sb.to_string().trim().to_owned()
  let fallback = if cleaned.is_empty() || cleaned == "." || cleaned == ".." {
    "upload"
  } else {
    cleaned
  }
  (fallback, has_non_ascii)
}

///|
fn hex_upper_nibble(n : Int32) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (55 + n).unsafe_to_char()
  }
}

///|
fn rfc5987_encode_utf8(s : String) -> String {
  let bytes = @utf8.encode(s)
  let sb = StringBuilder()
  for b in bytes {
    let v = b.to_int()
    let is_attr_char = (v >= 0x41 && v <= 0x5A) ||
      (v >= 0x61 && v <= 0x7A) ||
      (v >= 0x30 && v <= 0x39) ||
      v == 0x21 ||
      v == 0x23 ||
      v == 0x24 ||
      v == 0x26 ||
      v == 0x2B ||
      v == 0x2D ||
      v == 0x2E ||
      v == 0x5E ||
      v == 0x5F ||
      v == 0x60 ||
      v == 0x7C ||
      v == 0x7E
    if is_attr_char {
      sb.write_char(v.unsafe_to_char())
    } else {
      sb.write_char('%')
      sb.write_char(hex_upper_nibble((v >> 4) & 0x0F))
      sb.write_char(hex_upper_nibble(v & 0x0F))
    }
  }
  sb.to_string()
}

///|
/// Builds a hardened file download response with sanitized ASCII-safe `Content-Disposition`
/// (plus RFC 5987 `filename*=UTF-8''...` for non-ASCII filenames so JS/Edge Fetch `Headers`
/// never throw ByteString errors), mandatory `X-Content-Type-Options: nosniff`, and
/// ASCII-safe `Content-Type`.
pub fn Context::attachment_response(
  _self : Context,
  filename~ : String,
  content_type~ : String = "application/octet-stream",
  data~ : Bytes,
  inline_disposition~ : Bool = false,
) -> @http.Response {
  let sanitized = strip_unsafe_unicode_filename(
    @http.sanitize_filename(filename[:]),
  )
  let (ascii_name, has_non_ascii) = ascii_fallback_filename(sanitized)
  let safe_ct = if is_safe_header_value(content_type) {
    content_type.trim().to_owned()
  } else {
    "application/octet-stream"
  }
  let disposition = if inline_disposition { "inline" } else { "attachment" }
  let disp_value = if has_non_ascii {
    let encoded = rfc5987_encode_utf8(sanitized)
    "\{disposition}; filename=\"\{ascii_name}\"; filename*=UTF-8''\{encoded}"
  } else {
    "\{disposition}; filename=\"\{ascii_name}\""
  }
  let headers = @http.Headers::Headers()
  headers.set("content-type", safe_ct)
  headers.set("x-content-type-options", "nosniff")
  headers.set("content-disposition", disp_value)
  @http.Response::Response(status=200, headers~, body=@http.Body::Bytes(data))
}

///|
fn normalize_weak_etag(raw : StringView) -> String {
  let trimmed = raw.trim().to_owned()
  if trimmed.length() >= 2 &&
    (trimmed.has_prefix("W/") || trimmed.has_prefix("w/")) {
    trimmed[2:].trim().to_owned()
  } else {
    trimmed
  }
}

///|
fn etag_matches_if_none_match(
  if_none_match : StringView,
  etag : StringView,
) -> Bool {
  let target = normalize_weak_etag(etag)
  if target.is_empty() {
    return false
  }
  for part in if_none_match.to_owned().split(",") {
    let tok = part.trim()
    if tok == "*" {
      return true
    }
    if !tok.is_empty() && normalize_weak_etag(tok) == target {
      return true
    }
  }
  false
}

///|
/// Checks whether the current request's `If-None-Match` header matches `etag`
/// using RFC 9110 §13.1.2 weak comparison (supporting `*` and comma-separated lists).
pub fn Context::etag_matches(self : Context, etag : StringView) -> Bool {
  match self.req.headers.get("if-none-match") {
    Some(inm) => etag_matches_if_none_match(inm[:], etag)
    None => false
  }
}

///|
fn format_safe_content_disposition(
  filename : String,
  inline_disposition : Bool,
) -> String {
  let sanitized = strip_unsafe_unicode_filename(
    @http.sanitize_filename(filename[:]),
  )
  let (ascii_name, has_non_ascii) = ascii_fallback_filename(sanitized)
  let disposition = if inline_disposition { "inline" } else { "attachment" }
  if has_non_ascii {
    let encoded = rfc5987_encode_utf8(sanitized)
    "\{disposition}; filename=\"\{ascii_name}\"; filename*=UTF-8''\{encoded}"
  } else {
    "\{disposition}; filename=\"\{ascii_name}\""
  }
}

///|
/// Builds a hardened streaming file response with RFC 9110 `Accept-Ranges: bytes`,
/// `206 Partial Content` (`Content-Range`), `416 Range Not Satisfiable`, `ETag` /
/// `If-None-Match` -> `304 Not Modified`, RFC 5987 `Content-Disposition` (`inline` or
/// `attachment`), and `X-Content-Type-Options: nosniff`.
/// Automatically cancels any unused `stream` on `304`, `416`, or `HEAD` responses.
pub fn Context::stream_file_response(
  self : Context,
  stream~ : @http.ByteStream?,
  total_size~ : Int64,
  content_type~ : String = "application/octet-stream",
  filename? : String,
  inline_disposition~ : Bool = false,
  etag? : String,
  cache_control? : String,
  range? : @http.ByteRange,
  unsatisfiable~ : Bool = false,
) -> @http.Response {
  let cancel_stream = (reason : String) => {
    match stream {
      Some(s) => (s.cancel)(reason)
      None => ()
    }
  }
  let safe_etag : String? = match etag {
    Some(e) if is_safe_header_value(e) => Some(e.trim().to_owned())
    _ => None
  }
  let safe_cc : String? = match cache_control {
    Some(cc) if is_safe_header_value(cc) => Some(cc.trim().to_owned())
    _ => None
  }
  let meth = self.req.meth
  // RFC 9110 §13.2.2: evaluate If-None-Match before Range for GET/HEAD
  if meth == @http.Method::Get || meth == @http.Method::Head {
    match safe_etag {
      Some(e) if self.etag_matches(e[:]) => {
        cancel_stream("not_modified")
        let headers = @http.Headers::Headers()
        headers.set("accept-ranges", "bytes")
        headers.set("etag", e)
        headers.set("x-content-type-options", "nosniff")
        match safe_cc {
          Some(cc) => headers.set("cache-control", cc)
          None => ()
        }
        return @http.Response::Response(
          status=304,
          headers~,
          body=@http.Body::Empty,
        )
      }
      _ => ()
    }
  }
  if unsatisfiable {
    cancel_stream("range_unsatisfiable")
    let headers = @http.Headers::Headers()
    headers.set("accept-ranges", "bytes")
    let size_for_hdr = if total_size >= 0L { total_size } else { 0L }
    headers.set("content-range", "bytes */\{size_for_hdr}")
    headers.set("x-content-type-options", "nosniff")
    match safe_etag {
      Some(e) => headers.set("etag", e)
      None => ()
    }
    return @http.Response::Response(
      status=416,
      headers~,
      body=@http.Body::Empty,
    )
  }
  let safe_ct = if is_safe_header_value(content_type) {
    content_type.trim().to_owned()
  } else {
    "application/octet-stream"
  }
  let headers = @http.Headers::Headers()
  headers.set("content-type", safe_ct)
  headers.set("accept-ranges", "bytes")
  headers.set("x-content-type-options", "nosniff")
  match filename {
    Some(name) =>
      headers.set(
        "content-disposition",
        format_safe_content_disposition(name, inline_disposition),
      )
    None => ()
  }
  match safe_etag {
    Some(e) => headers.set("etag", e)
    None => ()
  }
  match safe_cc {
    Some(cc) => headers.set("cache-control", cc)
    None => ()
  }
  let status : Int32 = match range {
    Some(r) => {
      headers.set("content-range", r.to_content_range_header(total_size))
      headers.set("content-length", r.length().to_string())
      206
    }
    None => {
      if total_size >= 0L {
        headers.set("content-length", total_size.to_string())
      }
      200
    }
  }
  if meth == @http.Method::Head {
    cancel_stream("head_request")
    return @http.Response::Response(status~, headers~, body=@http.Body::Empty)
  }
  let body : @http.Body = match stream {
    Some(s) => @http.Body::Stream(s)
    None => @http.Body::Empty
  }
  @http.Response::Response(status~, headers~, body~)
}

///|
/// SSE 响应（在 core 层内建基于有界 @async.Queue + with_timeout_opt(queue.get) 的取消安全 `: ping\n\n` 心跳，Native 与 JS 共享）
pub fn Context::sse_events(
  self : Context,
  next_event : async () -> @http.SseEvent?,
) -> @http.Response {
  match self.effective_sse_heartbeat_ms() {
    Some(hb_ms) if hb_ms > 0 && self.exec_ctx.has_scheduler() => {
      let queue : @async.Queue[SseQueueItem] = @async.Queue(
        kind=@aqueue.Kind::Blocking(16),
      )
      let cancelled : Ref[Bool] = { val: false, }
      let finished : Ref[Bool] = { val: false, }
      let producer_cancel : Ref[(() -> Unit)?] = { val: None, }
      let cancelled_early : Ref[Bool] = { val: false, }
      self.exec_ctx.wait_until(() => {
        defer {
          producer_cancel.val = None
          queue.close()
        }
        if cancelled.val {
          return
        }
        @async.with_task_group(bg_group => {
          let task = bg_group.spawn(allow_failure=true, () => {
            try {
              for ;; {
                if cancelled.val {
                  break
                }
                match next_event() {
                  Some(ev) => {
                    if cancelled.val {
                      break
                    }
                    queue.put(Chunk(ev.encode()))
                  }
                  None => {
                    queue.put(End)
                    break
                  }
                }
              }
            } catch {
              err => if !cancelled.val { queue.put(Err(err)) catch { _ => () } }
            }
          })
          producer_cancel.val = Some(() => task.cancel())
          if cancelled_early.val || cancelled.val {
            task.cancel()
          }
          ignore(task.wait())
        }) catch {
          _ => ()
        }
      })
      let stream = @http.ByteStream::ByteStream(
        next_chunk=() => {
          if finished.val || cancelled.val {
            return None
          }
          let item_opt = @async.with_timeout_opt(hb_ms, () => queue.get()) catch {
            _ => {
              finished.val = true
              cancelled.val = true
              cancelled_early.val = true
              match producer_cancel.val {
                Some(cancel_fn) => cancel_fn()
                None => ()
              }
              queue.close(clear=true)
              return None
            }
          }
          match item_opt {
            None => Some(b": ping\n\n")
            Some(Chunk(bytes)) => Some(bytes)
            Some(End) => {
              finished.val = true
              None
            }
            Some(Err(e)) => {
              finished.val = true
              raise e
            }
          }
        },
        cancel=_reason => {
          cancelled.val = true
          cancelled_early.val = true
          finished.val = true
          match producer_cancel.val {
            Some(cancel_fn) => cancel_fn()
            None => ()
          }
          queue.close(clear=true)
        },
      )
      @http.Response::sse(stream)
    }
    _ => @http.Response::sse_events(next_event)
  }
}

///|
pub fn Context::ndjson(
  _self : Context,
  next_item : async () -> Json?,
) -> @http.Response {
  @http.Response::ndjson(next_item)
}

///|
fn merge_cookies(
  base : Array[@http.Cookie],
  overrides : Array[@http.Cookie],
) -> Array[@http.Cookie] {
  let out : Array[@http.Cookie] = []
  let upsert = (c : @http.Cookie) => {
    let mut found = false
    for i in 0..<out.length() {
      let existing = out[i]
      if existing.name == c.name &&
        existing.path == c.path &&
        existing.domain == c.domain {
        out[i] = c
        found = true
        break
      }
    }
    if !found {
      out.push(c)
    }
  }
  for c in base {
    upsert(c)
  }
  for c in overrides {
    upsert(c)
  }
  out
}

///|
fn Context::apply_response_metadata(
  self : Context,
  resp : @http.Response,
) -> @http.Response {
  let c = match self.cold {
    None => return resp
    Some(c) => c
  }
  if c.status_override is None &&
    c.header_ops is None &&
    c.pending_cookies is None {
    return resp
  }
  let status = match c.status_override {
    Some(code) => code
    None => resp.status
  }
  let headers = match c.header_ops {
    None => resp.headers
    Some(ops) if ops.is_empty() => resp.headers
    Some(ops) => {
      let cloned = resp.headers.clone()
      for op in ops {
        match op {
          Set(k, v) => cloned.set(k, v)
          Append(k, v) => cloned.append(k, v)
          Remove(k) => cloned.remove(k)
        }
      }
      cloned
    }
  }
  let cookies = match c.pending_cookies {
    None => resp.cookies
    Some(pending) if pending.is_empty() => resp.cookies
    Some(pending) => merge_cookies(resp.cookies, pending)
  }
  { ..resp, status, headers, cookies, }
}

///|
fn Context::metadata_snapshot_lens(self : Context) -> (Int32, Int32) {
  let c = match self.cold {
    None => return (0, 0)
    Some(c) => c
  }
  let h_len = match c.header_ops {
    Some(ops) => ops.length()
    None => 0
  }
  let c_len = match c.pending_cookies {
    Some(cookies) => cookies.length()
    None => 0
  }
  (h_len, c_len)
}

///|
fn apply_header_ops(headers : @http.Headers, ops : ArrayView[HeaderOp]) -> Unit {
  for op in ops {
    match op {
      Set(k, v) => headers.set(k, v)
      Append(k, v) => headers.append(k, v)
      Remove(k) => headers.remove(k)
    }
  }
}

///|
/// Applies response metadata to a response recovered by a user `ErrorMapper` with
/// 3-layer chronological precedence:
/// 1. Pre-error `ctx` headers & cookies (base defaults, e.g. `X-Request-Id`, Session cookie)
/// 2. `ErrorMapper`'s returned `resp` headers & cookies (overrides stale pre-error values
///    such as `Content-Type`, `Cache-Control`, or cleared session cookies)
/// 3. Post-error `ctx` mutations made *inside* `ErrorMapper` (highest priority)
fn Context::apply_recovered_error_metadata(
  self : Context,
  resp : @http.Response,
  pre_header_ops_len : Int32,
  pre_cookies_len : Int32,
) -> @http.Response {
  let c = match self.cold {
    None => return resp
    Some(c) => c
  }
  if c.status_override is None &&
    c.header_ops is None &&
    c.pending_cookies is None {
    return resp
  }
  let status = match c.status_override {
    Some(code) => code
    None => resp.status
  }
  let headers = match c.header_ops {
    None => resp.headers
    Some(ops) if ops.is_empty() => resp.headers
    Some(ops) => {
      let merged = @http.Headers::Headers()
      if pre_header_ops_len > 0 {
        let pre_end = if pre_header_ops_len <= ops.length() {
          pre_header_ops_len
        } else {
          ops.length()
        }
        apply_header_ops(merged, ops[:pre_end])
      }
      // Layer 2: ErrorMapper's explicit response headers override stale pre-error values
      let resp_entries = resp.headers.entries()
      let seen_keys : Map[String, Bool] = Map([])
      for pair in resp_entries {
        let low = pair.0.to_lower()
        if !seen_keys.contains(low) {
          seen_keys[low] = true
          merged.remove(pair.0)
        }
      }
      for pair in resp_entries {
        merged.append(pair.0, pair.1)
      }
      // Layer 3: Header mutations performed inside ErrorMapper take highest priority
      if pre_header_ops_len < ops.length() {
        apply_header_ops(merged, ops[pre_header_ops_len:])
      }
      merged
    }
  }
  let cookies = match c.pending_cookies {
    None => resp.cookies
    Some(pending) if pending.is_empty() => resp.cookies
    Some(pending) => {
      let pre_end = if pre_cookies_len <= pending.length() {
        pre_cookies_len
      } else {
        pending.length()
      }
      let pre_list : Array[@http.Cookie] = []
      for i in 0..<pre_end {
        pre_list.push(pending[i])
      }
      let post_list : Array[@http.Cookie] = []
      for i in pre_end..<pending.length() {
        post_list.push(pending[i])
      }
      let base = merge_cookies([], pre_list)
      let with_resp = merge_cookies(base, resp.cookies)
      if post_list.is_empty() {
        with_resp
      } else {
        merge_cookies(with_resp, post_list)
      }
    }
  }
  { ..resp, status, headers, cookies, }
}
