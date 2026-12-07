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
/// 请求级上下文（内部采用 Unread | Buffered(Bytes, Json?) | StreamConsumed 三态缓存与惰性冷门容器分配）
pub struct Context {
  priv app : App
  priv req : @http.Request
  priv mut params : @router.RouteParams?
  priv mut cached_trace_ctx : @runtime.TraceContext?
  priv trace_clock : &@runtime.Clock
  priv env : @runtime.Env
  priv exec_ctx : @runtime.ExecutionContext
  priv mut locals : @runtime.ContextStore?
  priv providers : @runtime.ContextStore
  priv mut body_state : BodyState
  priv mut cached_queries : Map[String, Array[String]]?
  priv mut cached_cookies : Map[String, String]?
  priv mut cached_coerced_query : Json?
  priv mut cached_coerced_body : Json?
  priv mut status_override : Int32?
  priv mut header_ops : Array[HeaderOp]?
  priv mut pending_cookies : Array[@http.Cookie]?
  priv mut default_max_body_bytes : Int64
  priv mut route_max_body_bytes : Int64?
  priv mut route_response_schema : @schema.SchemaNode?
  priv mut route_compiled_response_schema : @schema.CompiledSchema?
  priv mut parsed_field_mask : @schema.FieldMask?
  priv mut ast_passthrough_active : Bool
  priv mut ast_projected_body : String?
  priv mut ast_normalized_body : String?
  priv mut route_status_default : Int32?
  priv mut effective_sse_heartbeat_ms : Int32?
  priv mut matched_route_pattern : String?
  priv mut cleanup_hooks : Array[() -> Unit]?
  priv mut defer_cleanups_to_ws : Bool
  priv is_mounted_child : Bool
}

///|
fn Context::new(
  app : App,
  req : @http.Request,
  trace_clock : &@runtime.Clock,
  env : @runtime.Env,
  exec_ctx : @runtime.ExecutionContext,
  providers : @runtime.ContextStore,
  default_max_body_bytes : Int64,
  default_sse_heartbeat_ms : Int32?,
  initial_locals~ : @runtime.ContextStore? = None,
  initial_trace_ctx~ : @runtime.TraceContext? = None,
  is_mounted_child~ : Bool = false,
) -> Context {
  {
    app,
    req,
    params: None,
    cached_trace_ctx: initial_trace_ctx,
    trace_clock,
    env,
    exec_ctx,
    locals: initial_locals,
    providers,
    body_state: Unread(req.body),
    cached_queries: None,
    cached_cookies: None,
    cached_coerced_query: None,
    cached_coerced_body: None,
    status_override: None,
    header_ops: None,
    pending_cookies: None,
    default_max_body_bytes,
    route_max_body_bytes: None,
    route_response_schema: None,
    route_compiled_response_schema: None,
    parsed_field_mask: None,
    ast_passthrough_active: false,
    ast_projected_body: None,
    ast_normalized_body: None,
    route_status_default: None,
    effective_sse_heartbeat_ms: default_sse_heartbeat_ms,
    matched_route_pattern: None,
    cleanup_hooks: None,
    defer_cleanups_to_ws: false,
    is_mounted_child,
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
    self.trace_clock,
    self.env,
    @runtime.ExecutionContext::ExecutionContext(),
    self.providers,
    self.default_max_body_bytes,
    self.effective_sse_heartbeat_ms,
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
  match self.cleanup_hooks {
    Some(hooks) => hooks.push(cleanup)
    None => self.cleanup_hooks = Some([cleanup])
  }
}

///|
fn Context::run_cleanups(self : Context) -> Unit {
  match self.cleanup_hooks {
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
pub fn Context::params(self : Context) -> @router.RouteParams {
  match self.params {
    Some(p) => p
    None => @router.RouteParams::RouteParams()
  }
}

///|
pub fn Context::trace_ctx(self : Context) -> @runtime.TraceContext {
  match self.cached_trace_ctx {
    Some(tc) => tc
    None => {
      let tc = extract_trace_context(self.req, self.trace_clock)
      self.cached_trace_ctx = Some(tc)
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
pub fn Context::queries(
  self : Context,
) -> Map[String, Array[String]] raise HttpError {
  match self.cached_queries {
    Some(q) => q
    None => {
      let parsed = self.req.url.query_params() catch {
        err =>
          raise HttpError::BadRequest(
            "invalid query string: \{Repr(err)}",
            loc=None,
          )
      }
      self.cached_queries = Some(parsed)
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
  match self.cached_cookies {
    Some(c) => c
    None => {
      let parsed = match self.req.headers.get("cookie") {
        Some(raw) => @http.parse_cookies(raw)
        None => Map([])
      }
      self.cached_cookies = Some(parsed)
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
      match self.route_max_body_bytes {
        Some(v) => v
        None => self.default_max_body_bytes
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
  let coerced = match self.cached_coerced_query {
    Some(cached) => cached
    None => {
      let raw_q = self.queries()
      let target_schema = @schema.Schema::schema_node((None : T?))
      let compiled = @schema.CompiledSchema::compile_cached(target_schema)
      let json = compiled.coerce_query_params(raw_q)
      self.cached_coerced_query = Some(json)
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
  let raw = match self.cached_coerced_body {
    Some(cached) => cached
    None => {
      let parsed = self.json(max_bytes?)
      let target_schema = @schema.Schema::schema_node((None : T?))
      let compiled = @schema.CompiledSchema::compile_cached(target_schema)
      let issues = compiled.validate(parsed)
      if !issues.is_empty() {
        raise HttpError::UnprocessableEntity(issues, loc=None)
      }
      self.cached_coerced_body = Some(parsed)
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
  self.status_override = Some(code)
}

///|
fn Context::push_header_op(self : Context, op : HeaderOp) -> Unit {
  match self.header_ops {
    Some(ops) => ops.push(op)
    None => self.header_ops = Some([op])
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
  match self.pending_cookies {
    Some(cookies) => cookies.push(cookie)
    None => self.pending_cookies = Some([cookie])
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
  self.trace_clock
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
  if !self.ast_passthrough_active {
    let headers = @http.Headers::Headers()
    headers.set("content-type", "application/json; charset=utf-8")
    return @http.Response::Response(
      status~,
      headers~,
      body=@http.Body::Text(raw_json.stringify()),
      normalized=fast_normalized,
    )
  }
  let (final_json, normalized, projected) = match
    (self.parsed_field_mask, self.route_response_schema) {
    (Some(mask), Some(resp_schema)) =>
      (@schema.project_json(raw_json, resp_schema, mask), true, true)
    _ =>
      if fast_normalized {
        (raw_json, true, false)
      } else {
        match self.route_compiled_response_schema {
          Some(compiled) => (compiled.normalize(raw_json), true, false)
          None =>
            match self.route_response_schema {
              Some(resp_schema) =>
                (@schema.normalize_json(raw_json, resp_schema), true, false)
              None => (raw_json, false, false)
            }
        }
      }
  }
  let body_text = final_json.stringify()
  if projected {
    self.ast_projected_body = Some(body_text)
  }
  if normalized {
    self.ast_normalized_body = Some(body_text)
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
  let id_matches = match self.route_response_schema {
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
/// SSE 响应（在 core 层内建基于有界 @async.Queue + with_timeout_opt(queue.get) 的取消安全 `: ping\n\n` 心跳，Native 与 JS 共享）
pub fn Context::sse_events(
  self : Context,
  next_event : async () -> @http.SseEvent?,
) -> @http.Response {
  match self.effective_sse_heartbeat_ms {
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
  if self.status_override is None &&
    self.header_ops is None &&
    self.pending_cookies is None {
    return resp
  }
  let status = match self.status_override {
    Some(code) => code
    None => resp.status
  }
  let headers = match self.header_ops {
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
  let cookies = match self.pending_cookies {
    None => resp.cookies
    Some(pending) if pending.is_empty() => resp.cookies
    Some(pending) => merge_cookies(resp.cookies, pending)
  }
  { ..resp, status, headers, cookies, }
}

///|
fn Context::metadata_snapshot_lens(self : Context) -> (Int32, Int32) {
  let h_len = match self.header_ops {
    Some(ops) => ops.length()
    None => 0
  }
  let c_len = match self.pending_cookies {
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
  if self.status_override is None &&
    self.header_ops is None &&
    self.pending_cookies is None {
    return resp
  }
  let status = match self.status_override {
    Some(code) => code
    None => resp.status
  }
  let headers = match self.header_ops {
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
  let cookies = match self.pending_cookies {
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
