///|
priv enum BodyState {
  Unread(@http.Body)
  Buffered(Bytes, Json?)
  StreamConsumed
}

///|
priv enum HeaderOp {
  Set(String, String)
  Append(String, String)
  Remove(String)
}

///|
priv enum SseQueueItem {
  Chunk(Bytes)
  End
  Err(Error)
}

///|
const CTX_FLAG_AST_PASSTHROUGH : UInt32 = 1U

///|
const CTX_FLAG_DEFER_CLEANUPS_WS : UInt32 = 2U

///|
const CTX_FLAG_MOUNTED_CHILD : UInt32 = 4U

///|
/// Lazily-allocated cold fields rarely touched by plain requests (zero allocation on hot path).
priv struct ColdContext {
  mut cached_trace_ctx : @runtime.TraceContext?
  mut cached_queries : Map[String, Array[String]]?
  mut cached_cookies : Map[String, String]?
  mut cached_coerced_query : Json?
  mut cached_coerced_body : Json?
  mut status_override : Int32?
  mut header_ops : Array[HeaderOp]?
  mut pending_cookies : Array[@http.Cookie]?
  mut parsed_field_mask : @schema.FieldMask?
  mut ast_projected_body : String?
  mut ast_normalized_body : String?
  mut cleanup_hooks : Array[() -> Unit]?
  mount_prefix : String
}

///|
fn ColdContext::new() -> ColdContext {
  {
    cached_trace_ctx: None,
    cached_queries: None,
    cached_cookies: None,
    cached_coerced_query: None,
    cached_coerced_body: None,
    status_override: None,
    header_ops: None,
    pending_cookies: None,
    parsed_field_mask: None,
    ast_projected_body: None,
    ast_normalized_body: None,
    cleanup_hooks: None,
    mount_prefix: "",
  }
}

///|
/// 请求级上下文（热路径极简 12 字段 + 惰性冷字段容器 ColdContext?，95% 普通请求零冷分配）
pub struct Context {
  priv app : App
  priv mut req : @http.Request
  priv env : @runtime.Env
  priv exec_ctx : @runtime.ExecutionContext
  priv providers : @runtime.ContextStore
  priv mut params : @router.RouteParams?
  priv mut locals : @runtime.ContextStore?
  priv mut body_state : BodyState
  priv mut matched_plan : CompiledRoutePlan?
  priv mut matched_route_pattern : String?
  priv mut flags : UInt32
  priv mut cold : ColdContext?
}

///|
fn Context::new(
  app : App,
  req : @http.Request,
  env : @runtime.Env,
  exec_ctx : @runtime.ExecutionContext,
  providers : @runtime.ContextStore,
  initial_locals~ : @runtime.ContextStore? = None,
  initial_trace_ctx~ : @runtime.TraceContext? = None,
  is_mounted_child~ : Bool = false,
  mount_prefix~ : String = "",
) -> Context {
  let cold : ColdContext? = match (initial_trace_ctx, mount_prefix.is_empty()) {
    (None, true) => None
    (tc, _) =>
      Some({ ..ColdContext::new(), cached_trace_ctx: tc, mount_prefix, })
  }
  {
    app,
    req,
    env,
    exec_ctx,
    providers,
    params: None,
    locals: initial_locals,
    body_state: Unread(req.body),
    matched_plan: None,
    matched_route_pattern: None,
    flags: if is_mounted_child {
      CTX_FLAG_MOUNTED_CHILD
    } else {
      0U
    },
    cold,
  }
}

///|
fn Context::mount_prefix(self : Context) -> String {
  match self.cold {
    Some(c) => c.mount_prefix
    None => ""
  }
}

///|
fn Context::cold_mut(self : Context) -> ColdContext {
  match self.cold {
    Some(c) => c
    None => {
      let c = ColdContext::new()
      self.cold = Some(c)
      c
    }
  }
}

///|
fn Context::is_mounted_child(self : Context) -> Bool {
  (self.flags & CTX_FLAG_MOUNTED_CHILD) != 0U
}

///|
fn Context::is_ast_passthrough_active(self : Context) -> Bool {
  (self.flags & CTX_FLAG_AST_PASSTHROUGH) != 0U
}

///|
fn Context::set_ast_passthrough_active(self : Context, active : Bool) -> Unit {
  if active {
    self.flags = self.flags | CTX_FLAG_AST_PASSTHROUGH
  } else {
    self.flags = self.flags & CTX_FLAG_AST_PASSTHROUGH.lnot()
  }
}

///|
fn Context::is_defer_cleanups_to_ws(self : Context) -> Bool {
  (self.flags & CTX_FLAG_DEFER_CLEANUPS_WS) != 0U
}

///|
fn Context::set_defer_cleanups_to_ws(self : Context) -> Unit {
  self.flags = self.flags | CTX_FLAG_DEFER_CLEANUPS_WS
}

///|
fn Context::clear_status_override(self : Context) -> Unit {
  match self.cold {
    Some(c) => c.status_override = None
    None => ()
  }
}

///|
fn Context::route_response_schema(self : Context) -> @schema.SchemaNode? {
  match self.matched_plan {
    Some(p) => p.options.response_schema
    None => None
  }
}

///|
fn Context::route_compiled_response_schema(
  self : Context,
) -> @schema.CompiledSchema? {
  match self.matched_plan {
    Some(p) => p.response_compiled
    None => None
  }
}

///|
fn Context::effective_sse_heartbeat_ms(self : Context) -> Int32? {
  match self.matched_plan {
    Some(p) => p.effective_sse_heartbeat_ms
    None => self.app.options.default_sse_heartbeat_ms
  }
}

///|
fn Context::ensure_locals(self : Context) -> @runtime.ContextStore {
  match self.locals {
    Some(s) => s
    None => {
      let s = @runtime.ContextStore::ContextStore()
      self.locals = Some(s)
      s
    }
  }
}

///|
/// Creates a detached `Context` for background `wait_until` tasks (e.g. SSR SWR revalidation)
/// that shares read-only app/env/providers/clock without referencing the completed request's
/// cleaned-up locals, pending headers/cookies, or cleanup hooks.
pub fn Context::detach_for_background(
  self : Context,
  req : @http.Request,
) -> Context {
  Context::new(
    self.app,
    req,
    self.env,
    @runtime.ExecutionContext::ExecutionContext(),
    self.providers,
  )
}

///|
/// Runs and clears cleanup hooks registered on a detached background `Context`
/// (created via `detach_for_background`) once the background task completes.
pub fn Context::run_background_cleanups(self : Context) -> Unit {
  self.run_cleanups()
}

///|
/// Registers a synchronous request-end cleanup callback guaranteed to run via `defer`
/// even when the request coroutine is cancelled mid-flight (prevents lock/resource deadlocks).
pub fn Context::on_cleanup(self : Context, cleanup : () -> Unit) -> Unit {
  let c = self.cold_mut()
  match c.cleanup_hooks {
    Some(hooks) => hooks.push(cleanup)
    None => c.cleanup_hooks = Some([cleanup])
  }
}

///|
fn Context::run_cleanups(self : Context) -> Unit {
  match self.cold {
    None => ()
    Some(c) =>
      match c.cleanup_hooks {
        None => ()
        Some(hooks) => {
          let mut i = hooks.length() - 1
          while i >= 0 {
            hooks[i]()
            i -= 1
          }
          hooks.clear()
        }
      }
  }
}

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
/// Extracts a required non-empty path parameter or raises `400 Bad Request`.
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
pub async fn Context::bytes(self : Context, max_bytes? : Int64) -> Bytes {
  let limit = self.effective_max_body_bytes(max_bytes)
  match self.body_state {
    Buffered(data, _) => {
      if data.length().to_int64() > limit {
        raise HttpError::PayloadTooLarge(limit, loc=None)
      }
      data
    }
    StreamConsumed => raise @http.StreamError::StreamAlreadyConsumed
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
        err => raise err
      }
      self.body_state = Buffered(data, None)
      data
    }
  }
}

///|
pub async fn Context::text(self : Context, max_bytes? : Int64) -> String {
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
pub async fn Context::json(self : Context, max_bytes? : Int64) -> Json {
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
      raise HttpError::InternalError(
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
pub fn[T : FromParam] Context::param_as(
  self : Context,
  name : StringView,
) -> T raise @schema.ValidationError {
  let key = name.to_owned()
  match self.param(name) {
    Some(raw) => FromParam::from_param(key, raw)
    None =>
      raise @schema.ValidationError::InvalidInput(issues=[
        {
          path: "/\{key}",
          message: "missing required path parameter '\{key}'",
          expected: "required",
        },
      ])
  }
}

///|
pub fn[T : FromJson + @schema.Schema] Context::query_as(
  self : Context,
) -> T raise {
  let coerced = match self.cold {
    Some({ cached_coerced_query: Some(cached), .. }) => cached
    _ => {
      let raw_q = self.queries()
      let target_schema = @schema.Schema::schema_node((None : T?))
      let compiled = @schema.CompiledSchema::compile_cached(target_schema)
      let json = compiled.coerce_query_params(raw_q)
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
) -> T {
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
pub fn[T] Context::set(
  self : Context,
  key : @runtime.ContextKey[T],
  value : T,
) -> Unit {
  let store = match self.locals {
    Some(s) => s
    None => {
      let s = @runtime.ContextStore::ContextStore()
      self.locals = Some(s)
      s
    }
  }
  store.set(key, value)
}

///|
pub fn[T] Context::get(self : Context, key : @runtime.ContextKey[T]) -> T? {
  match self.locals {
    Some(store) =>
      match store.get(key) {
        Some(v) => Some(v)
        None => self.env.get_binding(key)
      }
    None => self.env.get_binding(key)
  }
}

///|
pub fn[T] Context::require(
  self : Context,
  key : @runtime.ContextKey[T],
) -> T raise HttpError {
  match self.get(key) {
    Some(v) => v
    None => {
      let detail = match key.missing_detail() {
        Some(d) => d
        None => "missing required context value '\{key.name()}'"
      }
      match key.missing_status() {
        400 => raise HttpError::BadRequest(detail, loc=None)
        401 => raise HttpError::Unauthorized(detail, loc=None)
        403 => raise HttpError::Forbidden(detail, loc=None)
        404 => raise HttpError::NotFound(detail, loc=None)
        429 => raise HttpError::TooManyRequests(detail, loc=None)
        status =>
          raise HttpError::Custom(
            status~,
            code="MISSING_CONTEXT",
            message=detail,
            extensions=None,
            loc=None,
          )
      }
    }
  }
}

///|
pub fn[T] Context::get_state(
  self : Context,
  key : @runtime.ContextKey[T],
) -> T? {
  match self.locals {
    Some(store) =>
      match store.get(key) {
        Some(v) => return Some(v)
        None => ()
      }
    None => ()
  }
  match self.providers.get(key) {
    Some(v) => Some(v)
    None => self.env.get_binding(key)
  }
}

///|
pub fn[T] Context::state(
  self : Context,
  key : @runtime.ContextKey[T],
) -> T raise HttpError {
  match self.get_state(key) {
    Some(v) => v
    None =>
      raise HttpError::InternalError(
        "missing application provider '\{key.name()}'",
        loc=None,
      )
  }
}

///|
pub fn Context::status(self : Context, code : Int32) -> Unit {
  self.cold_mut().status_override = Some(code)
}

///|
fn Context::push_header_op(self : Context, op : HeaderOp) -> Unit {
  let c = self.cold_mut()
  match c.header_ops {
    Some(ops) => ops.push(op)
    None => c.header_ops = Some([op])
  }
}

///|
pub fn Context::set_header(
  self : Context,
  name : StringView,
  value : StringView,
) -> Unit {
  self.push_header_op(Set(name.to_owned(), value.to_owned()))
}

///|
pub fn Context::append_header(
  self : Context,
  name : StringView,
  value : StringView,
) -> Unit {
  self.push_header_op(Append(name.to_owned(), value.to_owned()))
}

///|
pub fn Context::remove_header(self : Context, name : StringView) -> Unit {
  self.push_header_op(Remove(name.to_owned()))
}

///|
pub fn Context::set_cookie(self : Context, cookie : @http.Cookie) -> Unit {
  let c = self.cold_mut()
  match c.pending_cookies {
    Some(cookies) => cookies.push(cookie)
    None => c.pending_cookies = Some([cookie])
  }
}

///|
pub fn Context::delete_cookie(
  self : Context,
  name : StringView,
  path~ : String = "/",
  domain? : String,
) -> Unit {
  let opts = @http.CookieOptions::CookieOptions(
    path~,
    domain?,
    max_age=0L,
    expires="Thu, 01 Jan 1970 00:00:00 GMT",
  )
  self.set_cookie(@http.Cookie::Cookie(name.to_owned(), "", options=opts))
}

///|
pub fn Context::env(self : Context) -> @runtime.Env {
  self.env
}

///|
pub fn Context::exec_ctx(self : Context) -> @runtime.ExecutionContext {
  self.exec_ctx
}

///|
/// Returns the frozen host `App` handling this request (for zero-network in-process loopback dispatch).
pub fn Context::app(self : Context) -> App {
  self.app
}

///|
/// Returns the host `App` clock (enabling deterministic `FixedClock` in trace child spans and SWR TTL checks).
pub fn Context::clock(self : Context) -> &@runtime.Clock {
  self.app.clock
}

///|
/// Returns the resolved client IP address bound to `remote_addr_key` by the runtime adapter,
/// or `None` when not present.
pub fn Context::client_ip(self : Context) -> String? {
  self.get(remote_addr_key)
}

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
