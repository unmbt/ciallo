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
/// Shared context lookup chain: request locals -> app providers -> env bindings.
fn[T] Context::lookup_context_value(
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
pub fn[T] Context::get(self : Context, key : @runtime.ContextKey[T]) -> T? {
  self.lookup_context_value(key)
}

///|
/// Reads a value strictly from request-scoped `locals` (without falling back to
/// app `providers` or `Env` bindings). Capability bundles use this to promote
/// per-request `Env` bindings into `locals` while preserving any explicit
/// request-local override set by an earlier hook.
pub fn[T] Context::get_local(
  self : Context,
  key : @runtime.ContextKey[T],
) -> T? {
  match self.locals {
    Some(store) => store.get(key)
    None => None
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
/// Alias of `Context::get` kept for provider-oriented call sites. Both look up
/// request locals, app providers (`app.provide`), and `Env` bindings in that order.
pub fn[T] Context::get_state(
  self : Context,
  key : @runtime.ContextKey[T],
) -> T? {
  self.lookup_context_value(key)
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
