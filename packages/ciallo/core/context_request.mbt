///|
/// Returns the matched low-cardinality route pattern (e.g. `/users/:id`) if routing succeeded.
pub fn Context::route_pattern(self : Context) -> String? {
  self.matched_route_pattern
}

///|
pub fn Context::request(self : Context) -> @http.Request {
  self.req
}

///|
/// Replaces the inbound request body (e.g., after transparent `Content-Encoding` decompression)
/// and resets body caching so downstream extractors (`bytes`, `text`, `json`, `multipart_reader`,
/// typed routes) consume the new body seamlessly.
pub fn Context::replace_request_body(
  self : Context,
  body : @http.Body,
  remove_content_encoding~ : Bool = false,
) -> Unit {
  match self.body_state {
    Unread(@http.Body::Stream(old_s)) => (old_s.cancel)("request_body_replaced")
    _ => ()
  }
  let headers = self.req.headers.clone()
  if remove_content_encoding {
    headers.remove("content-encoding")
  }
  match body {
    @http.Body::Empty => headers.set("content-length", "0")
    @http.Body::Bytes(b) =>
      headers.set("content-length", b.length().to_string())
    @http.Body::Text(s) =>
      headers.set("content-length", @utf8.encode(s).length().to_string())
    @http.Body::Stream(_) => headers.remove("content-length")
  }
  self.req = { ..self.req, headers, body, }
  self.body_state = BodyState::Unread(body)
  match self.cold {
    Some(c) => c.cached_coerced_body = None
    None => ()
  }
}

///|
pub fn Context::params(self : Context) -> @router.RouteParams {
  match self.params {
    Some(p) => p
    None => @router.RouteParams::RouteParams()
  }
}

///|
pub fn Context::trace_ctx(self : Context) -> @runtime.TraceContext {
  match self.cold {
    Some({ cached_trace_ctx: Some(tc), .. }) => tc
    _ => {
      let tc = extract_trace_context(self.req, self.app.clock)
      self.cold_mut().cached_trace_ctx = Some(tc)
      tc
    }
  }
}

///|
pub fn Context::param(self : Context, name : StringView) -> String? {
  match self.params {
    Some(p) => p.get(name)
    None => None
  }
}

///|
/// Extracts a required path parameter or raises `400 Bad Request`.
#callsite(autofill(loc))
pub fn Context::require_param(
  self : Context,
  name : StringView,
  loc~ : SourceLoc,
) -> String raise HttpError {
  match self.param(name) {
    Some(v) if !v.is_empty() => v
    _ => raise HttpError::bad_request("missing path param '\{name}'", loc~)
  }
}

///|
pub fn[T : FromParam] Context::param_as(
  self : Context,
  name : StringView,
) -> T raise HttpError {
  let key = name.to_owned()
  match self.param(name) {
    Some(raw) =>
      FromParam::from_param(key, raw) catch {
        @schema.ValidationError::InvalidInput(issues~) =>
          raise HttpError::UnprocessableEntity(issues, loc=None)
      }
    None =>
      raise HttpError::UnprocessableEntity(
        [
          {
            path: "/\{key}",
            message: "missing required path parameter '\{key}'",
            expected: "required",
          },
        ],
        loc=None,
      )
  }
}

///|
pub fn Context::queries(
  self : Context,
) -> Map[String, Array[String]] raise HttpError {
  match self.cold {
    Some({ cached_queries: Some(q), .. }) => q
    _ => {
      let parsed = self.req.url.query_params() catch {
        err =>
          raise HttpError::BadRequest(
            "invalid query string: \{Repr(err)}",
            loc=None,
          )
      }
      self.cold_mut().cached_queries = Some(parsed)
      parsed
    }
  }
}

///|
pub fn Context::query(
  self : Context,
  key : StringView,
) -> String? raise HttpError {
  let q = self.queries()
  match q.get(key.to_owned()) {
    Some(vals) => if vals.is_empty() { None } else { Some(vals[0]) }
    None => None
  }
}

///|
pub fn Context::cookies(self : Context) -> Map[String, String] {
  match self.cold {
    Some({ cached_cookies: Some(c), .. }) => c
    _ => {
      let parsed = match self.req.headers.get("cookie") {
        Some(raw) => @http.parse_cookies(raw)
        None => Map([])
      }
      self.cold_mut().cached_cookies = Some(parsed)
      parsed
    }
  }
}

///|
pub fn Context::cookie(self : Context, name : StringView) -> String? {
  self.cookies().get(name.to_owned())
}

///|
pub fn Context::header(self : Context, name : StringView) -> String? {
  self.req.headers.get(name)
}

///|
pub fn Context::trace_id(self : Context) -> String {
  self.trace_ctx().trace_id
}

///|
fn Context::effective_max_body_bytes(
  self : Context,
  call_max : Int64?,
) -> Int64 {
  match call_max {
    Some(v) => v
    None =>
      match self.matched_plan {
        Some({ options: { max_body_bytes: Some(v), .. }, .. }) => v
        _ => self.app.options.default_max_body_bytes
      }
  }
}

///|
pub async fn Context::bytes(
  self : Context,
  max_bytes? : Int64,
) -> Bytes raise HttpError {
  let limit = self.effective_max_body_bytes(max_bytes)
  match self.body_state {
    Buffered(data, _) => {
      if data.length().to_int64() > limit {
        raise HttpError::PayloadTooLarge(limit, loc=None)
      }
      data
    }
    StreamConsumed =>
      raise HttpError::BadRequest(
        "request body stream already consumed",
        loc=None,
      )
    Unread(body) => {
      match self.req.headers.get("content-length") {
        Some(raw_len) =>
          match
            (Some(@string.parse_int64(raw_len.trim())) catch { _ => None }) {
            Some(cl) =>
              if cl > limit {
                raise HttpError::PayloadTooLarge(limit, loc=None)
              }
            None => ()
          }
        None => ()
      }
      let data = body.read_all_bytes(max_bytes=limit) catch {
        @http.StreamError::PayloadTooLarge(l) =>
          raise HttpError::PayloadTooLarge(l, loc=None)
        @http.StreamError::StreamReadError(m) =>
          raise HttpError::BadRequest("stream read error: \{m}", loc=None)
        @http.StreamError::StreamAborted(m) =>
          raise HttpError::BadRequest(
            "request body stream aborted: \{m}",
            loc=None,
          )
        @http.StreamError::StreamAlreadyConsumed =>
          raise HttpError::BadRequest(
            "request body stream already consumed",
            loc=None,
          )
        other => raise error_to_http_error(other)
      }
      self.body_state = Buffered(data, None)
      data
    }
  }
}

///|
pub async fn Context::text(
  self : Context,
  max_bytes? : Int64,
) -> String raise HttpError {
  let raw = self.bytes(max_bytes?)
  @utf8.decode(raw) catch {
    _ =>
      raise HttpError::BadRequest("request body is not valid UTF-8", loc=None)
  }
}

///|
fn is_json_content_type(ct : String) -> Bool {
  let lower = ct.to_lower()
  let media = match lower.find(";") {
    Some(idx) => lower[:idx].trim().to_owned()
    None => lower.trim().to_owned()
  }
  media == "application/json" || media.has_suffix("+json")
}

///|
pub async fn Context::json(
  self : Context,
  max_bytes? : Int64,
) -> Json raise HttpError {
  match self.body_state {
    Buffered(data, Some(parsed)) => {
      let limit = self.effective_max_body_bytes(max_bytes)
      if data.length().to_int64() > limit {
        raise HttpError::PayloadTooLarge(limit, loc=None)
      }
      return parsed
    }
    _ => ()
  }
  match self.req.headers.get("content-type") {
    Some(ct) =>
      if !is_json_content_type(ct) {
        raise HttpError::UnsupportedMediaType(
          "expected application/json Content-Type, got '\{ct}'",
          loc=None,
        )
      }
    None =>
      raise HttpError::UnsupportedMediaType(
        "missing Content-Type header (expected application/json)",
        loc=None,
      )
  }
  let raw_bytes = self.bytes(max_bytes?)
  let raw_text = @utf8.decode(raw_bytes) catch {
    _ =>
      raise HttpError::BadRequest("request body is not valid UTF-8", loc=None)
  }
  let parsed = @json.parse(raw_text) catch {
    err => raise HttpError::BadRequest("malformed JSON body: \{err}", loc=None)
  }
  self.body_state = Buffered(raw_bytes, Some(parsed))
  parsed
}

///|
/// Parses an optional JSON request body. Returns `None` when the request body is empty
/// (without requiring `Content-Type: application/json`), or validates Content-Type & parses JSON when non-empty.
pub async fn Context::json_opt(
  self : Context,
  max_bytes? : Int64,
) -> Json? raise HttpError {
  match self.body_state {
    Buffered(data, Some(parsed)) => {
      let limit = self.effective_max_body_bytes(max_bytes)
      if data.length().to_int64() > limit {
        raise HttpError::PayloadTooLarge(limit, loc=None)
      }
      return Some(parsed)
    }
    _ => ()
  }
  let raw_bytes = self.bytes(max_bytes?)
  if raw_bytes.is_empty() {
    return None
  }
  match self.req.headers.get("content-type") {
    Some(ct) =>
      if !is_json_content_type(ct) {
        raise HttpError::UnsupportedMediaType(
          "expected application/json Content-Type, got '\{ct}'",
          loc=None,
        )
      }
    None =>
      raise HttpError::UnsupportedMediaType(
        "missing Content-Type header (expected application/json)",
        loc=None,
      )
  }
  let raw_text = @utf8.decode(raw_bytes) catch {
    _ =>
      raise HttpError::BadRequest("request body is not valid UTF-8", loc=None)
  }
  if raw_text.trim().is_empty() {
    return None
  }
  let parsed = @json.parse(raw_text) catch {
    err => raise HttpError::BadRequest("malformed JSON body: \{err}", loc=None)
  }
  self.body_state = Buffered(raw_bytes, Some(parsed))
  Some(parsed)
}

///|
/// Opens an incremental streaming `MultipartReader` over the request body without
/// buffering the entire upload into memory. Requires `Content-Type: multipart/form-data`.
pub fn Context::multipart_reader(
  self : Context,
  limits~ : @http.MultipartLimits = @http.MultipartLimits::MultipartLimits(),
) -> @http.MultipartReader raise HttpError {
  let ct = match self.req.headers.get("content-type") {
    Some(v) => v
    None =>
      raise HttpError::UnsupportedMediaType(
        "missing Content-Type header (expected multipart/form-data)",
        loc=None,
      )
  }
  let lower = ct.to_lower()
  let media = match lower.find(";") {
    Some(idx) => lower[:idx].trim().to_owned()
    None => lower.trim().to_owned()
  }
  if media != "multipart/form-data" {
    raise HttpError::UnsupportedMediaType(
      "expected multipart/form-data Content-Type, got '\{ct}'",
      loc=None,
    )
  }
  let body = match self.body_state {
    Unread(b) => {
      self.body_state = StreamConsumed
      b
    }
    Buffered(data, _) => {
      self.body_state = StreamConsumed
      @http.Body::Bytes(data)
    }
    StreamConsumed =>
      raise HttpError::BadRequest(
        "request body stream already consumed",
        loc=None,
      )
  }
  let reader = @http.MultipartReader::from_body(ct, body, limits~) catch {
    err => raise error_to_http_error(err)
  }
  self.on_cleanup(() => reader.close())
  reader
}

///|
/// Single uploaded file extracted from a `multipart/form-data` request.
#derive(Eq, Debug)
pub(all) struct UploadedFile {
  field_name : String
  file_name : String
  content_type : String
  data : Bytes
}

///|
fn attach_loc(err : HttpError, loc : SourceLoc) -> HttpError {
  match err {
    HttpError::BadRequest(m, ..) => HttpError::BadRequest(m, loc=Some(loc))
    HttpError::Unauthorized(m, ..) => HttpError::Unauthorized(m, loc=Some(loc))
    HttpError::Forbidden(m, ..) => HttpError::Forbidden(m, loc=Some(loc))
    HttpError::NotFound(m, ..) => HttpError::NotFound(m, loc=Some(loc))
    HttpError::MethodNotAllowed(a, ..) =>
      HttpError::MethodNotAllowed(a, loc=Some(loc))
    HttpError::PayloadTooLarge(l, ..) =>
      HttpError::PayloadTooLarge(l, loc=Some(loc))
    HttpError::UnsupportedMediaType(m, ..) =>
      HttpError::UnsupportedMediaType(m, loc=Some(loc))
    HttpError::UnprocessableEntity(i, ..) =>
      HttpError::UnprocessableEntity(i, loc=Some(loc))
    HttpError::TooManyRequests(m, ..) =>
      HttpError::TooManyRequests(m, loc=Some(loc))
    HttpError::InternalError(m, ..) =>
      HttpError::InternalError(m, loc=Some(loc))
    HttpError::Custom(status~, code~, message~, extensions~, ..) =>
      HttpError::Custom(status~, code~, message~, extensions~, loc=Some(loc))
  }
}

///|
fn map_upload_stream_error(err : Error, loc : SourceLoc) -> HttpError {
  match err {
    HttpError::UnsupportedMediaType(m, ..) =>
      HttpError::BadRequest(m, loc=Some(loc))
    @http.StreamError::PayloadTooLarge(limit) =>
      HttpError::PayloadTooLarge(limit, loc=Some(loc))
    @http.StreamError::StreamReadError(m) =>
      HttpError::BadRequest("invalid multipart upload: \{m}", loc=Some(loc))
    @http.StreamError::StreamAborted(m) =>
      HttpError::BadRequest("upload stream aborted: \{m}", loc=Some(loc))
    other => attach_loc(error_to_http_error(other), loc)
  }
}

///|
/// Streams a `multipart/form-data` request to extract a single uploaded file matching `field`
/// (or a fallback file part carrying a non-empty filename when `fallback_any_file=true`),
/// sanitizes its filename, enforces `max_bytes` / `max_parts`, and drains all remaining parts
/// to prevent connection leaks. An exact `part.name == field` match always takes precedence
/// over an earlier fallback part.
#callsite(autofill(loc))
pub async fn Context::read_uploaded_file(
  self : Context,
  field~ : String = "file",
  fallback_any_file~ : Bool = true,
  default_file_name~ : String = "upload.bin",
  max_bytes~ : Int64 = 10_485_760L,
  max_parts~ : Int32 = 8,
  loc~ : SourceLoc,
) -> UploadedFile raise HttpError {
  let eff_max_bytes = if max_bytes < 0L { 0L } else { max_bytes }
  let eff_max_parts = if max_parts < 1 { 1 } else { max_parts }
  let limits = @http.MultipartLimits::MultipartLimits(
    max_parts=eff_max_parts,
    max_part_bytes=eff_max_bytes,
  )
  let reader = self.multipart_reader(limits~) catch {
    err => raise map_upload_stream_error(err, loc)
  }
  defer reader.close()
  let mut uploaded : UploadedFile? = None
  let mut uploaded_is_exact = false
  for ;; {
    let part = match
      (reader.next_part() catch {
        err => raise map_upload_stream_error(err, loc)
      }) {
      Some(p) => p
      None => break
    }
    let has_non_empty_filename = match part.filename {
      Some(raw_f) => !raw_f.trim().is_empty()
      None => false
    }
    let is_exact = part.name == field
    let is_fallback = fallback_any_file && has_non_empty_filename
    let should_capture = if is_exact {
      !uploaded_is_exact
    } else if is_fallback {
      uploaded is None
    } else {
      false
    }
    if should_capture {
      let safe_name = if has_non_empty_filename {
        match part.safe_filename {
          Some(sf) if !sf.is_empty() => sf
          _ =>
            match part.filename {
              Some(raw_f) => @http.sanitize_filename(raw_f[:])
              None => @http.sanitize_filename(default_file_name[:])
            }
        }
      } else {
        @http.sanitize_filename(default_file_name[:])
      }
      let data = part.read_all_bytes(max_bytes=eff_max_bytes) catch {
        err => raise map_upload_stream_error(err, loc)
      }
      uploaded = Some({
        field_name: part.name,
        file_name: safe_name,
        content_type: part.content_type,
        data,
      })
      if is_exact {
        uploaded_is_exact = true
      }
    } else {
      part.drain() catch {
        err => raise map_upload_stream_error(err, loc)
      }
    }
  }
  match uploaded {
    Some(f) => f
    None =>
      raise HttpError::bad_request(
        "missing uploaded file part '\{field}'",
        loc~,
      )
  }
}

///|
pub fn[T : FromJson] Context::decode_json(
  _self : Context,
  raw : Json,
) -> T raise HttpError {
  @json.from_json(raw) catch {
    @json.JsonDecodeError((p, msg)) =>
      raise HttpError::UnprocessableEntity(
        [{ path: p.to_string(), message: msg, expected: "valid JSON value", }],
        loc=None,
      )
  }
}

///|
pub fn[T : FromJson + @schema.Schema] Context::query_as(
  self : Context,
) -> T raise HttpError {
  let coerced = match self.cold {
    Some({ cached_coerced_query: Some(cached), .. }) => cached
    _ => {
      let raw_q = self.queries()
      let target_schema = @schema.Schema::schema_node((None : T?))
      let compiled = @schema.CompiledSchema::compile_cached(target_schema)
      let json = compiled.coerce_query_params(raw_q) catch {
        @schema.ValidationError::InvalidInput(issues~) =>
          raise HttpError::UnprocessableEntity(issues, loc=None)
      }
      self.cold_mut().cached_coerced_query = Some(json)
      json
    }
  }
  self.decode_json(coerced)
}

///|
pub async fn[T : FromJson + @schema.Schema] Context::json_as(
  self : Context,
  max_bytes? : Int64,
) -> T raise HttpError {
  let raw = match self.cold {
    Some({ cached_coerced_body: Some(cached), .. }) => cached
    _ => {
      let parsed = self.json(max_bytes?)
      let target_schema = @schema.Schema::schema_node((None : T?))
      let compiled = @schema.CompiledSchema::compile_cached(target_schema)
      let issues = compiled.validate(parsed)
      if !issues.is_empty() {
        raise HttpError::UnprocessableEntity(issues, loc=None)
      }
      self.cold_mut().cached_coerced_body = Some(parsed)
      parsed
    }
  }
  self.decode_json(raw)
}

///|
/// Parses and schema-validates an optional JSON request body into `T?`.
/// Returns `None` when the request body is empty; raises `HttpError` (`415`/`400`/`422`/`413`)
/// for invalid non-empty bodies. All extractor error paths surface as `HttpError`.
pub async fn[T : FromJson + @schema.Schema] Context::json_as_opt(
  self : Context,
  max_bytes? : Int64,
) -> T? raise HttpError {
  match self.cold {
    Some({ cached_coerced_body: Some(cached), .. }) =>
      return Some(self.decode_json(cached))
    _ => ()
  }
  match self.json_opt(max_bytes?) {
    None => None
    Some(parsed) => {
      let target_schema = @schema.Schema::schema_node((None : T?))
      let compiled = @schema.CompiledSchema::compile_cached(target_schema)
      let issues = compiled.validate(parsed)
      if !issues.is_empty() {
        raise HttpError::UnprocessableEntity(issues, loc=None)
      }
      self.cold_mut().cached_coerced_body = Some(parsed)
      Some(self.decode_json(parsed))
    }
  }
}
