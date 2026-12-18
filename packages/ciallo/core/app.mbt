///|
let next_hook_id : Ref[Int64] = { val: 1L, }

///|
fn alloc_hook_id() -> Int64 {
  let id = next_hook_id.val
  next_hook_id.val = id + 1L
  id
}

///|
priv struct ScopedHook[H] {
  id : Int64
  scope : Scope
  hook : H
}

///|
priv struct TaggedHook[H] {
  id : Int64
  hook : H
}

///|
priv struct RouteEntry {
  meth : @http.Method
  path : String
  options : RouteOptions
  handler : Handler
  parse_hooks : Array[TaggedHook[ContextHook]]
  transform_hooks : Array[TaggedHook[ContextHook]]
  before_handle_hooks : Array[TaggedHook[EarlyHook]]
  around_hooks : Array[TaggedHook[AroundHook]]
  after_handle_hooks : Array[TaggedHook[ResponseHook]]
  map_response_hooks : Array[TaggedHook[ResponseHook]]
  after_response_hooks : Array[
    TaggedHook[async (Context, @http.Response) -> Unit],
  ]
  error_mappers : Array[TaggedHook[ErrorMapper]]
  trace_listeners : Array[TaggedHook[TraceListener]]
}

///|
priv struct MountEntry {
  prefix : String
  child : App
  entry : RouteEntry
}

///|
priv struct CompiledMount {
  prefix : String
  plan : CompiledRoutePlan
}

///|
fn[H] clone_scoped_hooks(arr : Array[ScopedHook[H]]) -> Array[ScopedHook[H]] {
  arr.copy()
}

///|
fn[H] snapshot_tagged_hooks(arr : Array[ScopedHook[H]]) -> Array[TaggedHook[H]] {
  arr.map(sh => { id: sh.id, hook: sh.hook, })
}

///|
fn[H] extract_hooks(arr : Array[ScopedHook[H]]) -> Array[H] {
  arr.map(sh => sh.hook)
}

///|
priv struct ScopedEarlyHook {
  id : Int64
  prefix : String?
  hook : EarlyHook
}

///|
fn[H] merge_deferred_global_hooks(
  entry_hooks : Array[TaggedHook[H]],
  root_hooks : Array[ScopedHook[H]],
) -> Array[H] {
  let out : Array[H] = Array(capacity=entry_hooks.length())
  let seen : Map[Int64, Bool] = Map([])
  for th in entry_hooks {
    if th.id > 0L {
      if seen.contains(th.id) {
        continue
      }
      seen[th.id] = true
    }
    out.push(th.hook)
  }
  for sh in root_hooks {
    if sh.scope == Global && !seen.contains(sh.id) {
      seen[sh.id] = true
      out.push(sh.hook)
    }
  }
  out
}

///|
fn[H] promote_hooks(
  target : Array[ScopedHook[H]],
  source : Array[ScopedHook[H]],
) -> Unit {
  for sh in source {
    let next_scope = match sh.scope {
      Local => continue
      Scoped => Local
      Global => Global
    }
    if sh.id > 0L {
      let mut found = false
      for i in 0..<target.length() {
        if target[i].id == sh.id {
          found = true
          if next_scope == Global && target[i].scope != Global {
            target[i] = { ..target[i], scope: Global, }
          }
          break
        }
      }
      if found {
        continue
      }
    }
    target.push({ id: sh.id, scope: next_scope, hook: sh.hook, })
  }
}

///|
fn[H] prepend_tagged_hooks(
  prefix : Array[TaggedHook[H]],
  base : Array[TaggedHook[H]],
) -> Array[TaggedHook[H]] {
  let out : Array[TaggedHook[H]] = Array(
    capacity=prefix.length() + base.length(),
  )
  let seen : Map[Int64, Bool] = Map([])
  for h in prefix {
    if h.id > 0L {
      if seen.contains(h.id) {
        continue
      }
      seen[h.id] = true
    }
    out.push(h)
  }
  for h in base {
    if h.id > 0L {
      if seen.contains(h.id) {
        continue
      }
      seen[h.id] = true
    }
    out.push(h)
  }
  out
}

///|
fn path_matches_prefix(path : String, prefix : String) -> Bool {
  if prefix.is_empty() || prefix == "/" {
    true
  } else if path == prefix {
    true
  } else if path.has_prefix(prefix) {
    path.length() > prefix.length() && path.code_unit_at(prefix.length()) == '/'
  } else {
    false
  }
}

///|
fn strip_mount_prefix(path : String, prefix : String) -> String {
  if path.length() <= prefix.length() {
    "/"
  } else {
    let rest = path[prefix.length():].to_owned()
    if rest.is_empty() {
      "/"
    } else {
      rest
    }
  }
}

///|
fn join_prefix(base : String, sub : String) -> String {
  let clean_base = if base.is_empty() || base == "/" {
    ""
  } else {
    let mut b = if base.has_prefix("/") { base } else { "/\{base}" }
    while b.length() > 1 && b.has_suffix("/") {
      b = b[:b.length() - 1].to_owned()
    }
    if b == "/" {
      ""
    } else {
      b
    }
  }
  let clean_sub = if sub.is_empty() || sub == "/" {
    ""
  } else {
    let mut s = if sub.has_prefix("/") { sub } else { "/\{sub}" }
    while s.length() > 1 && s.has_suffix("/") {
      s = s[:s.length() - 1].to_owned()
    }
    if s == "/" {
      ""
    } else {
      s
    }
  }
  let joined = "\{clean_base}\{clean_sub}"
  if joined.is_empty() {
    "/"
  } else {
    joined
  }
}

///|
const STAGE_PARSE : UInt32 = 0x0001U

///|
const STAGE_TRANSFORM_HOOKS : UInt32 = 0x0002U

///|
const STAGE_PARAMS_SCHEMA : UInt32 = 0x0004U

///|
const STAGE_QUERY_SCHEMA : UInt32 = 0x0008U

///|
const STAGE_BODY_SCHEMA : UInt32 = 0x0010U

///|
const STAGE_SPARSE_FIELDS : UInt32 = 0x0020U

///|
const STAGE_BEFORE_HANDLE : UInt32 = 0x0040U

///|
const STAGE_AFTER_HANDLE : UInt32 = 0x0080U

///|
const STAGE_MAP_RESPONSE : UInt32 = 0x0100U

///|
const STAGE_AFTER_RESPONSE : UInt32 = 0x0200U

///|
const STAGE_TRACE : UInt32 = 0x0400U

///|
const STAGE_RESP_SCHEMA : UInt32 = 0x0800U

///|
const STAGE_AROUND : UInt32 = 0x1000U

///|
const STAGE_TRANSFORM_ANY : UInt32 = 0x003EU

///|
/// Frozen per-route execution plan built once during `App::freeze()`.
/// Precomputes active stage bitmask, merges deferred root `Scope::Global` hooks,
/// and compiles params/query/body/response schemas so hot `App::fetch` calls skip empty stages
/// with a single bitwise check and never recompile NFAs.
priv struct CompiledRoutePlan {
  options : RouteOptions
  handler : Handler
  parse_hooks : Array[ContextHook]
  transform_hooks : Array[ContextHook]
  before_handle_hooks : Array[EarlyHook]
  around_hooks : Array[AroundHook]
  after_handle_hooks : Array[ResponseHook]
  map_response_hooks : Array[ResponseHook]
  after_response_hooks : Array[async (Context, @http.Response) -> Unit]
  error_mappers : Array[ErrorMapper]
  trace_listeners : Array[TraceListener]
  stage_mask : UInt32
  effective_sse_heartbeat_ms : Int32?
  params_compiled : @schema.CompiledSchema?
  query_compiled : @schema.CompiledSchema?
  body_validator : @schema.CompiledSchema?
  response_compiled : @schema.CompiledSchema?
}

///|
fn App::compile_route_plan(
  self : App,
  entry : RouteEntry,
  handler_override? : Handler,
) -> CompiledRoutePlan {
  let parse_hooks = merge_deferred_global_hooks(
    entry.parse_hooks,
    self.parse_hooks,
  )
  let transform_hooks = merge_deferred_global_hooks(
    entry.transform_hooks,
    self.transform_hooks,
  )
  let before_handle_hooks = merge_deferred_global_hooks(
    entry.before_handle_hooks,
    self.before_handle_hooks,
  )
  let around_hooks = merge_deferred_global_hooks(
    entry.around_hooks,
    self.around_hooks,
  )
  let after_handle_hooks = merge_deferred_global_hooks(
    entry.after_handle_hooks,
    self.after_handle_hooks,
  )
  let map_response_hooks = merge_deferred_global_hooks(
    entry.map_response_hooks,
    self.map_response_hooks,
  )
  let after_response_hooks = merge_deferred_global_hooks(
    entry.after_response_hooks,
    self.after_response_hooks,
  )
  let error_mappers = merge_deferred_global_hooks(
    entry.error_mappers,
    self.error_mappers,
  )
  let trace_listeners = merge_deferred_global_hooks(
    entry.trace_listeners,
    self.trace_listeners,
  )
  let mut mask : UInt32 = 0U
  if !parse_hooks.is_empty() {
    mask = mask | STAGE_PARSE
  }
  if !transform_hooks.is_empty() {
    mask = mask | STAGE_TRANSFORM_HOOKS
  }
  let params_compiled = match entry.options.params_schema {
    Some(ps) => {
      mask = mask | STAGE_PARAMS_SCHEMA
      Some(@schema.CompiledSchema::compile(ps))
    }
    None => None
  }
  let query_compiled = match entry.options.query_schema {
    Some(qs) => {
      mask = mask | STAGE_QUERY_SCHEMA
      Some(@schema.CompiledSchema::compile(qs))
    }
    None => None
  }
  let body_validator = match entry.options.body_schema {
    Some(bs) => {
      mask = mask | STAGE_BODY_SCHEMA
      Some(@schema.CompiledSchema::compile(bs))
    }
    None => None
  }
  if entry.options.allow_sparse_fields {
    mask = mask | STAGE_SPARSE_FIELDS
  }
  if !before_handle_hooks.is_empty() {
    mask = mask | STAGE_BEFORE_HANDLE
  }
  if !around_hooks.is_empty() {
    mask = mask | STAGE_AROUND
  }
  if !after_handle_hooks.is_empty() {
    mask = mask | STAGE_AFTER_HANDLE
  }
  if !map_response_hooks.is_empty() {
    mask = mask | STAGE_MAP_RESPONSE
  }
  if !after_response_hooks.is_empty() {
    mask = mask | STAGE_AFTER_RESPONSE
  }
  if !trace_listeners.is_empty() {
    mask = mask | STAGE_TRACE
  }
  let response_compiled = match entry.options.response_schema {
    Some(rs) => {
      mask = mask | STAGE_RESP_SCHEMA
      Some(@schema.CompiledSchema::compile(rs))
    }
    None => None
  }
  let effective_sse_heartbeat_ms = match entry.options.sse_heartbeat_ms {
    Some(ms) => Some(ms)
    None => self.options.default_sse_heartbeat_ms
  }
  let effective_handler = match handler_override {
    Some(h) => h
    None => entry.handler
  }
  {
    options: entry.options,
    handler: effective_handler,
    parse_hooks,
    transform_hooks,
    before_handle_hooks,
    around_hooks,
    after_handle_hooks,
    map_response_hooks,
    after_response_hooks,
    error_mappers,
    trace_listeners,
    stage_mask: mask,
    effective_sse_heartbeat_ms,
    params_compiled,
    query_compiled,
    body_validator,
    response_compiled,
  }
}

///|
/// ciallo 应用引擎（组装期可变 Builder，首次调用 App::fetch 或显式 App::freeze 后拍平冻结为只读结构，此后篡改抛 AppBuildError::AlreadyFrozen）
pub struct App {
  priv prefix : String
  priv options : AppOptions
  priv clock : &@runtime.Clock
  priv mut frozen : Bool
  priv mut validate_router : @router.Router[Unit]
  priv mut compiled_router : @router.Router[CompiledRoutePlan]?
  priv mut fallback_entry : RouteEntry?
  priv mut fallback_allow_override : Bool
  priv mut compiled_fallback : CompiledRoutePlan?
  priv mut compiled_mounts : Array[CompiledMount]
  priv mut frozen_map_hooks : Array[ResponseHook]
  priv mut frozen_after_resp_hooks : Array[
    async (Context, @http.Response) -> Unit,
  ]
  priv mut frozen_error_mappers : Array[ErrorMapper]
  priv mut frozen_trace_listeners : Array[TraceListener]
  priv mut has_any_trace_listeners : Bool
  priv mut has_request_hooks : Bool
  priv routes : Array[RouteEntry]
  priv mounts : Array[MountEntry]
  priv request_hooks : Array[ScopedEarlyHook]
  priv parse_hooks : Array[ScopedHook[ContextHook]]
  priv transform_hooks : Array[ScopedHook[ContextHook]]
  priv before_handle_hooks : Array[ScopedHook[EarlyHook]]
  priv around_hooks : Array[ScopedHook[AroundHook]]
  priv after_handle_hooks : Array[ScopedHook[ResponseHook]]
  priv map_response_hooks : Array[ScopedHook[ResponseHook]]
  priv after_response_hooks : Array[
    ScopedHook[async (Context, @http.Response) -> Unit],
  ]
  priv error_mappers : Array[ScopedHook[ErrorMapper]]
  priv trace_listeners : Array[ScopedHook[TraceListener]]
  priv providers : @runtime.ContextStore
  priv lifecycles : Array[&@runtime.Lifecycle]
  priv lifecycle_names : Map[String, Bool]
  priv health_checks : Array[&@runtime.HealthCheck]
  priv health_check_names : Map[String, Bool]
  priv seen_plugins : Map[String, Bool]
}

///|
pub fn App::App(
  prefix? : String,
  options~ : AppOptions = AppOptions::AppOptions(),
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
) -> App {
  let effective_prefix = match prefix {
    Some(p) => p
    None =>
      match options.prefix {
        Some(p) => p
        None => ""
      }
  }
  {
    prefix: effective_prefix,
    options,
    clock,
    frozen: false,
    validate_router: @router.Router::Router(),
    compiled_router: None,
    fallback_entry: None,
    fallback_allow_override: false,
    compiled_fallback: None,
    compiled_mounts: [],
    frozen_map_hooks: [],
    frozen_after_resp_hooks: [],
    frozen_error_mappers: [],
    frozen_trace_listeners: [],
    has_any_trace_listeners: false,
    has_request_hooks: false,
    routes: [],
    mounts: [],
    request_hooks: [],
    parse_hooks: [],
    transform_hooks: [],
    before_handle_hooks: [],
    around_hooks: [],
    after_handle_hooks: [],
    map_response_hooks: [],
    after_response_hooks: [],
    error_mappers: [],
    trace_listeners: [],
    providers: @runtime.ContextStore::ContextStore(),
    lifecycles: [],
    lifecycle_names: Map([]),
    health_checks: [],
    health_check_names: Map([]),
    seen_plugins: Map([]),
  }
}

///|
fn App::ensure_mutable(self : App) -> Unit raise AppBuildError {
  if self.frozen {
    raise AppBuildError::AlreadyFrozen(loc=None)
  }
}

///|
fn map_route_conflict(err : @router.RouteConflict) -> AppBuildError {
  match err {
    @router.RouteConflict::DuplicateRoute(meth~, path~) =>
      AppBuildError::DuplicateRoute(meth~, path~, loc=None)
    @router.RouteConflict::AmbiguousParam(path~, existing~, incoming~) =>
      AppBuildError::AmbiguousParam(path~, existing~, incoming~, loc=None)
    @router.RouteConflict::InvalidPattern(pattern~, reason~) =>
      AppBuildError::InvalidPattern(pattern~, reason~, loc=None)
    @router.RouteConflict::.. =>
      AppBuildError::InvalidPattern(
        pattern="",
        reason="unknown route conflict",
        loc=None,
      )
  }
}

///|
pub fn App::freeze(self : App) -> App {
  if !self.frozen {
    self.frozen_map_hooks = extract_hooks(self.map_response_hooks)
    self.frozen_after_resp_hooks = extract_hooks(self.after_response_hooks)
    self.frozen_error_mappers = extract_hooks(self.error_mappers)
    self.frozen_trace_listeners = extract_hooks(self.trace_listeners)
    self.has_request_hooks = !self.request_hooks.is_empty()
    let mut any_trace = !self.frozen_trace_listeners.is_empty()
    let r : @router.Router[CompiledRoutePlan] = @router.Router::Router()
    for entry in self.routes {
      let plan = self.compile_route_plan(entry)
      if (plan.stage_mask & STAGE_TRACE) != 0U {
        any_trace = true
      }
      r.add(entry.meth, entry.path, plan) catch {
        _ => ()
      }
    }
    let compiled_mounts : Array[CompiledMount] = Array(
      capacity=self.mounts.length(),
    )
    for m in self.mounts {
      ignore(m.child.freeze())
      let mount_prefix = m.prefix
      let child_app = m.child
      let premerged_providers = self.providers.clone()
      ignore(
        premerged_providers.merge_from(child_app.providers, allow_override=true),
      )
      let dispatch_handler : Handler = ctx => {
        let stripped_path = strip_mount_prefix(ctx.req.url.path, mount_prefix)
        let sub_url : @url.Url = { ..ctx.req.url, path: stripped_path, }
        let sub_body = match ctx.body_state {
          Buffered(data, _) => @http.Body::Bytes(data)
          Unread(b) => b
          StreamConsumed => ctx.req.body
        }
        let sub_req : @http.Request = {
          ..ctx.req,
          url: sub_url,
          body: sub_body,
        }
        let effective_providers = if ctx.is_mounted_child() {
          let merged = ctx.providers.clone()
          ignore(merged.merge_from(child_app.providers, allow_override=true))
          merged
        } else {
          premerged_providers
        }
        let shared_locals = ctx.ensure_locals()
        let child_trace = ctx.trace_ctx().child_span(child_app.clock)
        let child_mount_prefix = join_prefix(ctx.mount_prefix(), mount_prefix)
        let (resp, child_ws_upgraded, child_cleanup_runner) = child_app.fetch_mounted(
          sub_req,
          env=ctx.env,
          exec_ctx=ctx.exec_ctx,
          providers=effective_providers,
          shared_locals~,
          inherited_trace_ctx=child_trace,
          mount_prefix=child_mount_prefix,
        )
        if child_ws_upgraded {
          ctx.set_defer_cleanups_to_ws()
          // If parent fails after child returned 101, parent's defer will also reclaim child cleanups (idempotent).
          ctx.on_cleanup(child_cleanup_runner)
          match ctx.env.get_binding(@runtime.ws_upgrade_slot_key) {
            Some(slot) =>
              match slot.take() {
                Some(child_ws_cb) =>
                  slot.set(peer => {
                    defer ctx.run_cleanups()
                    child_ws_cb(peer)
                  })
                None => ()
              }
            None => ()
          }
        }
        resp
      }
      let mount_plan = self.compile_route_plan(
        m.entry,
        handler_override=dispatch_handler,
      )
      if (mount_plan.stage_mask & STAGE_TRACE) != 0U {
        any_trace = true
      }
      compiled_mounts.push({ prefix: mount_prefix, plan: mount_plan, })
    }
    compiled_mounts.sort_by((a, b) => b.prefix.length() - a.prefix.length())
    self.compiled_mounts = compiled_mounts
    match self.fallback_entry {
      Some(fb_entry) => {
        let fb_plan = self.compile_route_plan(fb_entry)
        if (fb_plan.stage_mask & STAGE_TRACE) != 0U {
          any_trace = true
        }
        self.compiled_fallback = Some(fb_plan)
      }
      None => self.compiled_fallback = None
    }
    self.has_any_trace_listeners = any_trace
    self.compiled_router = Some(r)
    self.frozen = true
  }
  self
}

///|
fn App::rebuild_validate_router(self : App) -> Unit {
  let r : @router.Router[Unit] = @router.Router::Router()
  for entry in self.routes {
    r.add(entry.meth, entry.path, ()) catch {
      _ => ()
    }
  }
  self.validate_router = r
}

///|
/// Registers a root-global Stage 1 (`Request`) hook executed before route matching.
/// Note: `on_request` hooks are always root-global and propagate upward through `use_bundle` / `use_plugin`
/// (including `guard_group`); use `on_before_handle` for route-scoped pre-handle guards.
pub fn App::on_request(self : App, hook : EarlyHook) -> App raise AppBuildError {
  self.ensure_mutable()
  self.request_hooks.push({ id: alloc_hook_id(), prefix: None, hook, })
  self
}

///|
pub fn App::on_parse(
  self : App,
  scope~ : Scope = Local,
  hook : ContextHook,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.parse_hooks.push({ id: alloc_hook_id(), scope, hook, })
  self
}

///|
pub fn App::on_transform(
  self : App,
  scope~ : Scope = Local,
  hook : ContextHook,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.transform_hooks.push({ id: alloc_hook_id(), scope, hook, })
  self
}

///|
pub fn App::on_before_handle(
  self : App,
  scope~ : Scope = Local,
  hook : EarlyHook,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.before_handle_hooks.push({ id: alloc_hook_id(), scope, hook, })
  self
}

///|
/// Registers an onion-style wrapping hook around Stage 5 (`Handle`) execution.
/// Zero-overhead for routes without `around` hooks (skipped via `STAGE_AROUND` bitmask).
pub fn App::on_around(
  self : App,
  scope~ : Scope = Local,
  hook : AroundHook,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.around_hooks.push({ id: alloc_hook_id(), scope, hook, })
  self
}

///|
pub fn App::on_after_handle(
  self : App,
  scope~ : Scope = Local,
  hook : ResponseHook,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.after_handle_hooks.push({ id: alloc_hook_id(), scope, hook, })
  self
}

///|
pub fn App::on_map_response(
  self : App,
  scope~ : Scope = Local,
  hook : ResponseHook,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.map_response_hooks.push({ id: alloc_hook_id(), scope, hook, })
  self
}

///|
pub fn App::on_after_response(
  self : App,
  scope~ : Scope = Local,
  hook : async (Context, @http.Response) -> Unit,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.after_response_hooks.push({ id: alloc_hook_id(), scope, hook, })
  self
}

///|
pub fn App::on_error(
  self : App,
  scope~ : Scope = Local,
  mapper : ErrorMapper,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.error_mappers.push({ id: alloc_hook_id(), scope, hook: mapper, })
  self
}

///|
pub fn App::on_trace(
  self : App,
  scope~ : Scope = Local,
  listener : TraceListener,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.trace_listeners.push({ id: alloc_hook_id(), scope, hook: listener, })
  self
}

///|
fn dedup_plugin_key(meta : PluginMeta) -> String {
  let seed = match meta.seed {
    Some(s) => s
    None => ""
  }
  "\{meta.name}::\{seed}"
}

///|
fn plugin_has_propagating_hooks(plugin : App) -> Bool {
  if !plugin.request_hooks.is_empty() {
    return true
  }
  for sh in plugin.parse_hooks {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.transform_hooks {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.before_handle_hooks {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.around_hooks {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.after_handle_hooks {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.map_response_hooks {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.after_response_hooks {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.error_mappers {
    if sh.scope != Local {
      return true
    }
  }
  for sh in plugin.trace_listeners {
    if sh.scope != Local {
      return true
    }
  }
  false
}

///|
/// 深拷贝挂载子应用容器快照（保证同一 plugin 实例可安全复用于多个父应用/单测互不污染）
pub fn App::use_plugin(
  self : App,
  meta? : PluginMeta,
  plugin : App,
) -> App raise AppBuildError {
  self.ensure_mutable()
  // 1. Idempotent deduplication by (name, seed)
  let mut pending_dedup_key : String? = None
  match meta {
    Some(m) => {
      let key = dedup_plugin_key(m)
      if self.seen_plugins.contains(key) {
        return self
      }
      if plugin_has_propagating_hooks(plugin) ||
        !plugin.routes.is_empty() ||
        !plugin.mounts.is_empty() ||
        plugin.fallback_entry is Some(_) ||
        !plugin.lifecycles.is_empty() ||
        !plugin.health_checks.is_empty() {
        pending_dedup_key = Some(key)
      }
    }
    None => ()
  }

  // 2. Pre-validate provider conflicts on a clone before mutating any App state
  let provider_check = self.providers.clone()
  match
    provider_check.merge_from(plugin.providers.clone(), allow_override=false) {
    Some(conflict_key) =>
      raise AppBuildError::DuplicateProvider(key_name=conflict_key, loc=None)
    None => ()
  }
  if self.fallback_entry is Some(_) &&
    plugin.fallback_entry is Some(_) &&
    !plugin.fallback_allow_override {
    raise AppBuildError::DuplicateFallback(loc=None)
  }

  // Deep-copy snapshots of parent's current active hooks
  let parent_parse = snapshot_tagged_hooks(self.parse_hooks)
  let parent_transform = snapshot_tagged_hooks(self.transform_hooks)
  let parent_before = snapshot_tagged_hooks(self.before_handle_hooks)
  let parent_around = snapshot_tagged_hooks(self.around_hooks)
  let parent_after = snapshot_tagged_hooks(self.after_handle_hooks)
  let parent_map = snapshot_tagged_hooks(self.map_response_hooks)
  let parent_after_resp = snapshot_tagged_hooks(self.after_response_hooks)
  let parent_err = snapshot_tagged_hooks(self.error_mappers)
  let parent_trace = snapshot_tagged_hooks(self.trace_listeners)

  // 3. Prefix join + stage merged routes & mounts & validate eagerly with rollback on conflict
  // Note: `entry.path` already includes `plugin.prefix` from `plugin.route(...)`.
  let sub_routes = plugin.routes.copy()
  let merged_entries : Array[RouteEntry] = Array(capacity=sub_routes.length())
  for entry in sub_routes {
    let full_path = join_prefix(self.prefix, entry.path)
    merged_entries.push({
      meth: entry.meth,
      path: full_path,
      options: entry.options,
      handler: entry.handler,
      parse_hooks: prepend_tagged_hooks(parent_parse, entry.parse_hooks.copy()),
      transform_hooks: prepend_tagged_hooks(
        parent_transform,
        entry.transform_hooks.copy(),
      ),
      before_handle_hooks: prepend_tagged_hooks(
        parent_before,
        entry.before_handle_hooks.copy(),
      ),
      around_hooks: prepend_tagged_hooks(
        parent_around,
        entry.around_hooks.copy(),
      ),
      after_handle_hooks: prepend_tagged_hooks(
        parent_after,
        entry.after_handle_hooks.copy(),
      ),
      map_response_hooks: prepend_tagged_hooks(
        parent_map,
        entry.map_response_hooks.copy(),
      ),
      after_response_hooks: prepend_tagged_hooks(
        parent_after_resp,
        entry.after_response_hooks.copy(),
      ),
      error_mappers: prepend_tagged_hooks(
        parent_err,
        entry.error_mappers.copy(),
      ),
      trace_listeners: prepend_tagged_hooks(
        parent_trace,
        entry.trace_listeners.copy(),
      ),
    })
  }
  let merged_mounts : Array[MountEntry] = Array(capacity=plugin.mounts.length())
  for m in plugin.mounts {
    let full_mount_prefix = join_prefix(self.prefix, m.prefix)
    for existing in self.mounts {
      if existing.prefix == full_mount_prefix {
        raise AppBuildError::DuplicateRoute(
          meth=@http.Method::Get,
          path=full_mount_prefix,
          loc=None,
        )
      }
    }
    let me = m.entry
    merged_mounts.push({
      prefix: full_mount_prefix,
      child: m.child,
      entry: {
        meth: me.meth,
        path: full_mount_prefix,
        options: me.options,
        handler: me.handler,
        parse_hooks: prepend_tagged_hooks(parent_parse, me.parse_hooks.copy()),
        transform_hooks: prepend_tagged_hooks(
          parent_transform,
          me.transform_hooks.copy(),
        ),
        before_handle_hooks: prepend_tagged_hooks(
          parent_before,
          me.before_handle_hooks.copy(),
        ),
        around_hooks: prepend_tagged_hooks(
          parent_around,
          me.around_hooks.copy(),
        ),
        after_handle_hooks: prepend_tagged_hooks(
          parent_after,
          me.after_handle_hooks.copy(),
        ),
        map_response_hooks: prepend_tagged_hooks(
          parent_map,
          me.map_response_hooks.copy(),
        ),
        after_response_hooks: prepend_tagged_hooks(
          parent_after_resp,
          me.after_response_hooks.copy(),
        ),
        error_mappers: prepend_tagged_hooks(parent_err, me.error_mappers.copy()),
        trace_listeners: prepend_tagged_hooks(
          parent_trace,
          me.trace_listeners.copy(),
        ),
      },
    })
  }
  let merged_fallback : RouteEntry? = match plugin.fallback_entry {
    Some(fb) =>
      Some({
        meth: fb.meth,
        path: fb.path,
        options: fb.options,
        handler: fb.handler,
        parse_hooks: prepend_tagged_hooks(parent_parse, fb.parse_hooks.copy()),
        transform_hooks: prepend_tagged_hooks(
          parent_transform,
          fb.transform_hooks.copy(),
        ),
        before_handle_hooks: prepend_tagged_hooks(
          parent_before,
          fb.before_handle_hooks.copy(),
        ),
        around_hooks: prepend_tagged_hooks(
          parent_around,
          fb.around_hooks.copy(),
        ),
        after_handle_hooks: prepend_tagged_hooks(
          parent_after,
          fb.after_handle_hooks.copy(),
        ),
        map_response_hooks: prepend_tagged_hooks(
          parent_map,
          fb.map_response_hooks.copy(),
        ),
        after_response_hooks: prepend_tagged_hooks(
          parent_after_resp,
          fb.after_response_hooks.copy(),
        ),
        error_mappers: prepend_tagged_hooks(parent_err, fb.error_mappers.copy()),
        trace_listeners: prepend_tagged_hooks(
          parent_trace,
          fb.trace_listeners.copy(),
        ),
      })
    None => None
  }
  for merged_entry in merged_entries {
    self.validate_router.add(merged_entry.meth, merged_entry.path, ()) catch {
      err => {
        self.rebuild_validate_router()
        raise map_route_conflict(err)
      }
    }
  }

  // All validations succeeded: commit state atomically
  match pending_dedup_key {
    Some(key) => self.seen_plugins[key] = true
    None => ()
  }
  plugin.seen_plugins.each((k, v) => if v { self.seen_plugins[k] = true })
  for merged_entry in merged_entries {
    self.routes.push(merged_entry)
  }
  for mm in merged_mounts {
    self.mounts.push(mm)
  }
  match merged_fallback {
    Some(fb) => {
      self.fallback_entry = Some(fb)
      self.fallback_allow_override = plugin.fallback_allow_override
    }
    None => ()
  }

  // Promote root-level Stage 1 request hooks (re-prefixing guard_group scoped hooks) and Scoped/Global hooks
  for rh in plugin.request_hooks {
    let re_prefixed = match rh.prefix {
      Some(p) => Some(join_prefix(self.prefix, p))
      None => None
    }
    let mut dup = false
    if rh.id > 0L {
      for existing in self.request_hooks {
        if existing.id == rh.id && existing.prefix == re_prefixed {
          dup = true
          break
        }
      }
    }
    if !dup {
      self.request_hooks.push({ id: rh.id, prefix: re_prefixed, hook: rh.hook, })
    }
  }
  promote_hooks(self.parse_hooks, clone_scoped_hooks(plugin.parse_hooks))
  promote_hooks(
    self.transform_hooks,
    clone_scoped_hooks(plugin.transform_hooks),
  )
  promote_hooks(
    self.before_handle_hooks,
    clone_scoped_hooks(plugin.before_handle_hooks),
  )
  promote_hooks(self.around_hooks, clone_scoped_hooks(plugin.around_hooks))
  promote_hooks(
    self.after_handle_hooks,
    clone_scoped_hooks(plugin.after_handle_hooks),
  )
  promote_hooks(
    self.map_response_hooks,
    clone_scoped_hooks(plugin.map_response_hooks),
  )
  promote_hooks(
    self.after_response_hooks,
    clone_scoped_hooks(plugin.after_response_hooks),
  )
  promote_hooks(self.error_mappers, clone_scoped_hooks(plugin.error_mappers))
  promote_hooks(
    self.trace_listeners,
    clone_scoped_hooks(plugin.trace_listeners),
  )

  // 4. Commit providers merge (already pre-validated)
  ignore(
    self.providers.merge_from(plugin.providers.clone(), allow_override=false),
  )

  // 5. Lifecycles topological merge (dedup by lifecycle_name)
  for lc in plugin.lifecycles {
    let lname = lc.lifecycle_name()
    if !self.lifecycle_names.contains(lname) {
      self.lifecycle_names[lname] = true
      self.lifecycles.push(lc)
    }
  }

  // 6. Health checks merge (dedup by check_name)
  for hc in plugin.health_checks {
    let hname = hc.check_name()
    if !self.health_check_names.contains(hname) {
      self.health_check_names[hname] = true
      self.health_checks.push(hc)
    }
  }

  self
}

///|
pub fn App::use_bundle(
  self : App,
  bundle : &CapabilityBundle,
) -> App raise AppBuildError {
  self.ensure_mutable()
  let meta = bundle.meta()
  let key = dedup_plugin_key(meta)
  if self.seen_plugins.contains(key) {
    return self
  }
  let sub = App::App(options=self.options, clock=self.clock)
  bundle.install(sub)
  self.use_plugin(meta~, sub)
}

///|
pub fn[T] App::provide(
  self : App,
  key : @runtime.ContextKey[T],
  value : T,
  allow_override~ : Bool = false,
) -> App raise AppBuildError {
  self.ensure_mutable()
  if !allow_override && self.providers.contains(key) {
    raise AppBuildError::DuplicateProvider(key_name=key.name(), loc=None)
  }
  self.providers.set(key, value)
  self
}

///|
pub fn App::register_lifecycle(
  self : App,
  component : &@runtime.Lifecycle,
) -> App raise AppBuildError {
  self.ensure_mutable()
  let lname = component.lifecycle_name()
  if !self.lifecycle_names.contains(lname) {
    self.lifecycle_names[lname] = true
    self.lifecycles.push(component)
  }
  self
}

///|
pub fn App::register_health_check(
  self : App,
  probe : &@runtime.HealthCheck,
) -> App raise AppBuildError {
  self.ensure_mutable()
  let hname = probe.check_name()
  if !self.health_check_names.contains(hname) {
    self.health_check_names[hname] = true
    self.health_checks.push(probe)
  }
  self
}

///|
pub fn App::health_checks(self : App) -> Array[&@runtime.HealthCheck] {
  self.health_checks.copy()
}

///|
pub fn App::spawn_lifecycle_tasks(self : App, group : @async.TaskGroup) -> Unit {
  for lc in self.lifecycles {
    group.spawn_bg(no_wait=true, allow_failure=true, () => lc.run_background())
  }
}

///|
pub async fn App::start_lifecycles(
  self : App,
  group? : @async.TaskGroup,
) -> Unit {
  for lc in self.lifecycles {
    lc.on_start()
  }
  match group {
    Some(g) => self.spawn_lifecycle_tasks(g)
    None => ()
  }
}

///|
pub async fn App::stop_lifecycles(self : App) -> Unit {
  let mut i = self.lifecycles.length() - 1
  while i >= 0 {
    self.lifecycles[i].on_stop()
    i = i - 1
  }
}

///|
fn merge_route_tags(
  group_tags : Array[String]?,
  route_tags : Array[String],
) -> Array[String] {
  match group_tags {
    None => route_tags
    Some(gt) =>
      if gt.is_empty() {
        route_tags
      } else {
        let out : Array[String] = []
        for t in gt {
          if !out.contains(t) {
            out.push(t)
          }
        }
        for t in route_tags {
          if !out.contains(t) {
            out.push(t)
          }
        }
        out
      }
  }
}

///|
/// Applies an imperative configuration callback to `self` and returns `self` for fluent chaining.
/// Useful for embedding `mount_*_routes(app)` helpers or conditional registrations without
/// breaking method chains or scattering `ignore(...)`.
pub fn App::configure(
  self : App,
  f : (App) -> Unit raise AppBuildError,
) -> App raise AppBuildError {
  self.ensure_mutable()
  f(self)
  self
}

///|
pub fn App::guard_group(
  self : App,
  prefix? : String,
  before_handle~ : Array[EarlyHook] = [],
  params_schema? : @schema.SchemaNode,
  query_schema? : @schema.SchemaNode,
  bearer_auth~ : Bool = false,
  tags? : Array[String],
  configure : (App) -> Unit raise AppBuildError,
) -> App raise AppBuildError {
  self.ensure_mutable()
  let sub = App::App(prefix?, options=self.options, clock=self.clock)
  // Clone parent's seen_plugins into child for dedup visibility
  self.seen_plugins.each((k, v) => sub.seen_plugins[k] = v)
  for h in before_handle {
    ignore(sub.on_before_handle(scope=Local, h))
  }
  configure(sub)
  // Scope or reject Stage 1 on_request hooks registered inside guard_group so they never leak across siblings
  if !sub.request_hooks.is_empty() {
    let eff_prefix = match prefix {
      Some(p) => join_prefix(self.prefix, p)
      None => join_prefix(self.prefix, "")
    }
    let group_rel_prefix = match prefix {
      Some(p) => join_prefix("", p)
      None => ""
    }
    let raw_req_hooks = sub.request_hooks.copy()
    sub.request_hooks.clear()
    for rh in raw_req_hooks {
      match rh.prefix {
        Some(_) => sub.request_hooks.push(rh)
        None => {
          if eff_prefix == "/" {
            raise AppBuildError::InvalidGuardConfig(
              reason="guard_group without a non-root prefix cannot register Stage 1 on_request hooks; specify a prefix or use on_before_handle",
              loc=None,
            )
          }
          sub.request_hooks.push({
            id: rh.id,
            prefix: Some(group_rel_prefix),
            hook: rh.hook,
          })
        }
      }
    }
  }
  // Apply group-level route defaults (params_schema, query_schema, bearer_auth, tags) to sub's routes
  for i in 0..<sub.routes.length() {
    let entry = sub.routes[i]
    let opt = entry.options
    let merged_opt : RouteOptions = {
      ..opt,
      tags: merge_route_tags(tags, opt.tags),
      params_schema: match opt.params_schema {
        Some(s) => Some(s)
        None => params_schema
      },
      query_schema: match opt.query_schema {
        Some(s) => Some(s)
        None => query_schema
      },
      bearer_auth: opt.bearer_auth || bearer_auth,
    }
    sub.routes[i] = { ..entry, options: merged_opt, }
  }
  self.use_plugin(sub)
}

///|
/// Mounts an independent sub-application under `prefix` with segment-boundary prefix stripping.
/// Requests matching `/prefix` or `/prefix/...` are forwarded to `child.fetch` with the prefix
/// stripped (`/` or `/...`), while inheriting parent global hooks, lifecycles, and health checks.
pub fn App::mount(
  self : App,
  prefix : StringView,
  child : App,
) -> App raise AppBuildError {
  self.ensure_mutable()
  let full_prefix = join_prefix(self.prefix, prefix.to_owned())
  if full_prefix == "/" {
    raise AppBuildError::InvalidPattern(
      pattern=prefix.to_owned(),
      reason="mount prefix must not be root '/'",
      loc=None,
    )
  }
  for existing in self.mounts {
    if existing.prefix == full_prefix {
      raise AppBuildError::DuplicateRoute(
        meth=@http.Method::Get,
        path=full_prefix,
        loc=None,
      )
    }
  }
  let entry : RouteEntry = {
    meth: @http.Method::Get,
    path: full_prefix,
    options: RouteOptions::RouteOptions(),
    handler: _ctx => @http.Response::empty(status=500),
    parse_hooks: snapshot_tagged_hooks(self.parse_hooks),
    transform_hooks: snapshot_tagged_hooks(self.transform_hooks),
    before_handle_hooks: snapshot_tagged_hooks(self.before_handle_hooks),
    around_hooks: snapshot_tagged_hooks(self.around_hooks),
    after_handle_hooks: snapshot_tagged_hooks(self.after_handle_hooks),
    map_response_hooks: snapshot_tagged_hooks(self.map_response_hooks),
    after_response_hooks: snapshot_tagged_hooks(self.after_response_hooks),
    error_mappers: snapshot_tagged_hooks(self.error_mappers),
    trace_listeners: snapshot_tagged_hooks(self.trace_listeners),
  }
  self.mounts.push({ prefix: full_prefix, child, entry, })
  for lc in child.lifecycles {
    let lname = lc.lifecycle_name()
    if !self.lifecycle_names.contains(lname) {
      self.lifecycle_names[lname] = true
      self.lifecycles.push(lc)
    }
  }
  for hc in child.health_checks {
    let hname = hc.check_name()
    if !self.health_check_names.contains(hname) {
      self.health_check_names[hname] = true
      self.health_checks.push(hc)
    }
  }
  self
}

///|
/// Registers an app-wide (not prefix-scoped) first-class fallback handler executed strictly
/// when `Router::match_route` returns `None` AND `Router::allowed_methods` is empty
/// (preserving `405 Method Not Allowed` and `204 OPTIONS`).
/// Inherits the current `App` lexical hooks (Stages 2..8 and `on_error`) and merges parent hooks via
/// `use_plugin`, without entering `self.routes` or `openapi_document`.
#callsite(autofill(loc))
pub fn App::fallback(
  self : App,
  allow_override~ : Bool = false,
  handler : Handler,
  loc~ : SourceLoc,
) -> App raise AppBuildError {
  self.ensure_mutable()
  if !allow_override && self.fallback_entry is Some(_) {
    raise AppBuildError::DuplicateFallback(loc=Some(loc))
  }
  let entry : RouteEntry = {
    meth: @http.Method::Get,
    path: "<fallback>",
    options: RouteOptions::RouteOptions(),
    handler,
    parse_hooks: snapshot_tagged_hooks(self.parse_hooks),
    transform_hooks: snapshot_tagged_hooks(self.transform_hooks),
    before_handle_hooks: snapshot_tagged_hooks(self.before_handle_hooks),
    around_hooks: snapshot_tagged_hooks(self.around_hooks),
    after_handle_hooks: snapshot_tagged_hooks(self.after_handle_hooks),
    map_response_hooks: snapshot_tagged_hooks(self.map_response_hooks),
    after_response_hooks: snapshot_tagged_hooks(self.after_response_hooks),
    error_mappers: snapshot_tagged_hooks(self.error_mappers),
    trace_listeners: snapshot_tagged_hooks(self.trace_listeners),
  }
  self.fallback_entry = Some(entry)
  self.fallback_allow_override = allow_override
  self
}

///|
pub fn App::route(
  self : App,
  meth : @http.Method,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : Handler,
) -> App raise AppBuildError {
  self.ensure_mutable()
  let full_path = join_prefix(self.prefix, path.to_owned())
  let before_list = snapshot_tagged_hooks(self.before_handle_hooks)
  for h in options.before_handle {
    before_list.push({ id: 0L, hook: h, })
  }
  let around_list = snapshot_tagged_hooks(self.around_hooks)
  for h in options.around {
    around_list.push({ id: 0L, hook: h, })
  }
  let after_list = snapshot_tagged_hooks(self.after_handle_hooks)
  for h in options.after_handle {
    after_list.push({ id: 0L, hook: h, })
  }
  let entry : RouteEntry = {
    meth,
    path: full_path,
    options,
    handler,
    parse_hooks: snapshot_tagged_hooks(self.parse_hooks),
    transform_hooks: snapshot_tagged_hooks(self.transform_hooks),
    before_handle_hooks: before_list,
    around_hooks: around_list,
    after_handle_hooks: after_list,
    map_response_hooks: snapshot_tagged_hooks(self.map_response_hooks),
    after_response_hooks: snapshot_tagged_hooks(self.after_response_hooks),
    error_mappers: snapshot_tagged_hooks(self.error_mappers),
    trace_listeners: snapshot_tagged_hooks(self.trace_listeners),
  }
  self.validate_router.add(meth, full_path, ()) catch {
    err => raise map_route_conflict(err)
  }
  self.routes.push(entry)
  self
}

///|
pub fn App::get(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : Handler,
) -> App raise AppBuildError {
  self.route(@http.Method::Get, path, options~, handler)
}

///|
pub fn App::post(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : Handler,
) -> App raise AppBuildError {
  self.route(@http.Method::Post, path, options~, handler)
}

///|
pub fn App::put(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : Handler,
) -> App raise AppBuildError {
  self.route(@http.Method::Put, path, options~, handler)
}

///|
pub fn App::patch(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : Handler,
) -> App raise AppBuildError {
  self.route(@http.Method::Patch, path, options~, handler)
}

///|
/// First-class WebSocket route handler receiving the authenticated request `Context`
/// (with path params, DI state, and TraceContext) and the upgraded `&@runtime.WsPeer`.
pub type WsHandler = async (Context, &@runtime.WsPeer) -> Unit

///|
fn header_has_upgrade_token(raw : String, target : String) -> Bool {
  for tok in raw.split(",") {
    if tok.trim().to_lower() == target {
      return true
    }
  }
  false
}

///|
/// Registers a first-class WebSocket route on `path`.
/// The HTTP upgrade handshake executes the full `App` pipeline (Stage 1 `Request` ->
/// Stage 4 `BeforeHandle` auth/CORS/rate-limit guards -> Stage 5 upgrade).
/// Failed guards short-circuit with standard RFC 9457 `401`/`403`/`429` responses before upgrading.
pub fn App::ws(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : WsHandler,
) -> App raise AppBuildError {
  let ws_opts : RouteOptions = { ..options, hide_from_openapi: true, }
  self.route(@http.Method::Get, path, options=ws_opts, ctx => {
    if ctx.req.meth != @http.Method::Get {
      raise HttpError::MethodNotAllowed([@http.Method::Get], loc=None)
    }
    let is_upgrade = match ctx.header("upgrade") {
      Some(v) => header_has_upgrade_token(v, "websocket")
      None => false
    }
    if !is_upgrade {
      raise HttpError::Custom(
        status=426,
        code="UPGRADE_REQUIRED",
        message="WebSocket upgrade required (missing 'Upgrade: websocket' header)",
        extensions=None,
        loc=None,
      )
    }
    match ctx.env.get_binding(@runtime.ws_upgrade_slot_key) {
      Some(slot) => {
        ctx.set_defer_cleanups_to_ws()
        slot.set(peer => {
          defer ctx.run_cleanups()
          handler(ctx, peer)
        })
      }
      None =>
        raise HttpError::Custom(
          status=501,
          code="NOT_IMPLEMENTED",
          message="WebSocket upgrade is not supported by the active runtime adapter",
          extensions=None,
          loc=None,
        )
    }
    let hdrs = @http.Headers::Headers()
    hdrs.set("upgrade", "websocket")
    hdrs.set("connection", "Upgrade")
    @http.Response::Response(status=101, headers=hdrs, body=@http.Body::Empty)
  })
}

///|
pub fn App::delete(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : Handler,
) -> App raise AppBuildError {
  self.route(@http.Method::Delete, path, options~, handler)
}

///|
fn[Resp : ToJson + @schema.Schema] build_typed_response(
  ctx : Context,
  dto : Resp,
  default_status : Int32,
) -> @http.Response {
  let resp_id = @schema.Schema::schema_id((None : Resp?))
  if resp_id == Some("ciallo.NoContent") {
    return @http.Response::Response(
      status=204,
      headers=@http.Headers::Headers(),
      body=@http.Body::Empty,
      normalized=true,
    )
  }
  let fast_normalized = !@schema.Schema::contains_dynamic_or_sensitive(
    (None : Resp?),
  )
  ctx.finalize_json_ast_response(
    ToJson::to_json(dto),
    default_status,
    fast_normalized,
  )
}

///|
fn[Resp : @schema.Schema] enrich_resp_options(
  _proxy : Resp?,
  options : RouteOptions,
  status : Int32?,
) -> (RouteOptions, Int32) {
  let resp_schema = @schema.Schema::schema_ref((None : Resp?))
  let is_no_content = @schema.Schema::schema_id((None : Resp?)) ==
    Some("ciallo.NoContent")
  let eff_status = match status {
    Some(s) => s
    None =>
      match options.status {
        Some(s) => s
        None => if is_no_content { 204 } else { 200 }
      }
  }
  let resp_kind = if is_no_content {
    @openapi.ResponseKind::Empty
  } else {
    @openapi.ResponseKind::Json(resp_schema)
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(eff_status),
    response_schema: Some(resp_schema),
    response_kind: Some(resp_kind),
  }
  (enriched, eff_status)
}

///|
pub fn[Resp : ToJson + @schema.Schema] App::get_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Resp,
) -> App raise AppBuildError {
  let (enriched, eff_status) = enrich_resp_options(
    (None : Resp?),
    options,
    status,
  )
  self.route(@http.Method::Get, path, options=enriched, ctx => {
    let dto = handler(ctx)
    build_typed_response(ctx, dto, eff_status)
  })
}

///|
fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::body_typed_route(
  self : App,
  meth : @http.Method,
  path : StringView,
  status : Int32?,
  options : RouteOptions,
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  let (enriched_resp, eff_status) = enrich_resp_options(
    (None : Resp?),
    options,
    status,
  )
  let is_no_content_req = @schema.Schema::schema_id((None : Req?)) ==
    Some("ciallo.NoContent")
  let enriched : RouteOptions = if is_no_content_req {
    { ..enriched_resp, body_schema: None, }
  } else {
    let req_schema = @schema.Schema::schema_ref((None : Req?))
    { ..enriched_resp, body_schema: Some(req_schema), }
  }
  self.route(meth, path, options=enriched, ctx => {
    let req_body : Req = if is_no_content_req {
      @json.from_json(Json::null()) catch {
        _ => ctx.json_as()
      }
    } else {
      ctx.json_as()
    }
    let dto = handler(ctx, req_body)
    build_typed_response(ctx, dto, eff_status)
  })
}

///|
pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::post_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  self.body_typed_route(@http.Method::Post, path, status, options, handler)
}

///|
pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::put_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  self.body_typed_route(@http.Method::Put, path, status, options, handler)
}

///|
pub fn[Req : FromJson + @schema.Schema, Resp : ToJson + @schema.Schema] App::patch_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Resp,
) -> App raise AppBuildError {
  self.body_typed_route(@http.Method::Patch, path, status, options, handler)
}

///|
pub fn[Resp : ToJson + @schema.Schema] App::delete_typed(
  self : App,
  path : StringView,
  status? : Int32,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Resp,
) -> App raise AppBuildError {
  let (enriched, eff_status) = enrich_resp_options(
    (None : Resp?),
    options,
    status,
  )
  self.route(@http.Method::Delete, path, options=enriched, ctx => {
    let dto = handler(ctx)
    build_typed_response(ctx, dto, eff_status)
  })
}

///|
fn[Req : FromJson + @schema.Schema] App::body_no_content_route(
  self : App,
  meth : @http.Method,
  path : StringView,
  options : RouteOptions,
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  let is_no_content_req = @schema.Schema::schema_id((None : Req?)) ==
    Some("ciallo.NoContent")
  let enriched : RouteOptions = {
    ..options,
    status: Some(204),
    body_schema: if is_no_content_req {
      None
    } else {
      Some(@schema.Schema::schema_ref((None : Req?)))
    },
    response_schema: None,
    response_kind: Some(@openapi.ResponseKind::Empty),
  }
  self.route(meth, path, options=enriched, ctx => {
    let req_body : Req = if is_no_content_req {
      @json.from_json(Json::null()) catch {
        _ => ctx.json_as()
      }
    } else {
      ctx.json_as()
    }
    handler(ctx, req_body)
    ctx.no_content()
  })
}

///|
fn App::unit_no_content_route(
  self : App,
  meth : @http.Method,
  path : StringView,
  options : RouteOptions,
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  let enriched : RouteOptions = {
    ..options,
    status: Some(204),
    body_schema: None,
    response_schema: None,
    response_kind: Some(@openapi.ResponseKind::Empty),
  }
  self.route(meth, path, options=enriched, ctx => {
    handler(ctx)
    ctx.no_content()
  })
}

///|
/// Registers a typed `POST` route returning `204 No Content` with `ResponseKind::Empty`
/// and automatically exporting `Req`'s schema to OpenAPI.
pub fn[Req : FromJson + @schema.Schema] App::post_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  self.body_no_content_route(@http.Method::Post, path, options, handler)
}

///|
/// Registers a typed `PUT` route returning `204 No Content` with `ResponseKind::Empty`
/// and automatically exporting `Req`'s schema to OpenAPI.
pub fn[Req : FromJson + @schema.Schema] App::put_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  self.body_no_content_route(@http.Method::Put, path, options, handler)
}

///|
/// Registers a typed `PATCH` route returning `204 No Content` with `ResponseKind::Empty`
/// and automatically exporting `Req`'s schema to OpenAPI.
pub fn[Req : FromJson + @schema.Schema] App::patch_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> Unit,
) -> App raise AppBuildError {
  self.body_no_content_route(@http.Method::Patch, path, options, handler)
}

///|
/// Registers a bodyless `POST` route returning `204 No Content` with `ResponseKind::Empty`.
pub fn App::post_no_content_unit(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  self.unit_no_content_route(@http.Method::Post, path, options, handler)
}

///|
/// Registers a bodyless `DELETE` route returning `204 No Content` with `ResponseKind::Empty`.
pub fn App::delete_no_content(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> Unit,
) -> App raise AppBuildError {
  self.unit_no_content_route(@http.Method::Delete, path, options, handler)
}

///|
pub fn[Frame : ToJson + @schema.Schema] App::get_sse_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> async () -> @http.TypedSseEvent[Frame]?,
) -> App raise AppBuildError {
  let frame_schema = @schema.Schema::schema_ref((None : Frame?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive(
    (None : Frame?),
  )
  let compiled_frame = if needs_norm {
    Some(@schema.CompiledSchema::compile(frame_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    response_kind: Some(
      @openapi.ResponseKind::Sse(data_schema=frame_schema, event_schemas=None),
    ),
  }
  self.route(@http.Method::Get, path, options=enriched, ctx => {
    let next_typed = handler(ctx)
    ctx.sse_events(() => {
      match next_typed() {
        Some(ev) => {
          let raw_json = ToJson::to_json(ev.data)
          let safe_json = match compiled_frame {
            Some(compiled) => compiled.normalize(raw_json)
            None => raw_json
          }
          Some(
            @http.SseEvent::SseEvent(
              data=safe_json.stringify(),
              id?=ev.id,
              event?=ev.event,
              retry_ms?=ev.retry_ms,
            ),
          )
        }
        None => None
      }
    })
  })
}

///|
pub fn[Req : FromJson + @schema.Schema, Frame : ToJson + @schema.Schema] App::post_sse_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> async () -> @http.TypedSseEvent[Frame]?,
) -> App raise AppBuildError {
  let req_schema = @schema.Schema::schema_ref((None : Req?))
  let frame_schema = @schema.Schema::schema_ref((None : Frame?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive(
    (None : Frame?),
  )
  let compiled_frame = if needs_norm {
    Some(@schema.CompiledSchema::compile(frame_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    body_schema: Some(req_schema),
    response_kind: Some(
      @openapi.ResponseKind::Sse(data_schema=frame_schema, event_schemas=None),
    ),
  }
  self.route(@http.Method::Post, path, options=enriched, ctx => {
    let req_body : Req = ctx.json_as()
    let next_typed = handler(ctx, req_body)
    ctx.sse_events(() => {
      match next_typed() {
        Some(ev) => {
          let raw_json = ToJson::to_json(ev.data)
          let safe_json = match compiled_frame {
            Some(compiled) => compiled.normalize(raw_json)
            None => raw_json
          }
          Some(
            @http.SseEvent::SseEvent(
              data=safe_json.stringify(),
              id?=ev.id,
              event?=ev.event,
              retry_ms?=ev.retry_ms,
            ),
          )
        }
        None => None
      }
    })
  })
}

///|
pub fn[Item : ToJson + @schema.Schema] App::get_ndjson_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context) -> async () -> Item?,
) -> App raise AppBuildError {
  let item_schema = @schema.Schema::schema_ref((None : Item?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive((None : Item?))
  let compiled_item = if needs_norm {
    Some(@schema.CompiledSchema::compile(item_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    response_kind: Some(@openapi.ResponseKind::Ndjson(item_schema~)),
  }
  self.route(@http.Method::Get, path, options=enriched, ctx => {
    let next_item = handler(ctx)
    ctx.ndjson(() => {
      match next_item() {
        Some(item) => {
          let raw_json = ToJson::to_json(item)
          match compiled_item {
            Some(compiled) => Some(compiled.normalize(raw_json))
            None => Some(raw_json)
          }
        }
        None => None
      }
    })
  })
}

///|
pub fn[Req : FromJson + @schema.Schema, Item : ToJson + @schema.Schema] App::post_ndjson_typed(
  self : App,
  path : StringView,
  options~ : RouteOptions = RouteOptions::RouteOptions(),
  handler : async (Context, Req) -> async () -> Item?,
) -> App raise AppBuildError {
  let req_schema = @schema.Schema::schema_ref((None : Req?))
  let item_schema = @schema.Schema::schema_ref((None : Item?))
  let needs_norm = @schema.Schema::contains_dynamic_or_sensitive((None : Item?))
  let compiled_item = if needs_norm {
    Some(@schema.CompiledSchema::compile(item_schema))
  } else {
    None
  }
  let enriched : RouteOptions = {
    ..options,
    status: Some(200),
    body_schema: Some(req_schema),
    response_kind: Some(@openapi.ResponseKind::Ndjson(item_schema~)),
  }
  self.route(@http.Method::Post, path, options=enriched, ctx => {
    let req_body : Req = ctx.json_as()
    let next_item = handler(ctx, req_body)
    ctx.ndjson(() => {
      match next_item() {
        Some(item) => {
          let raw_json = ToJson::to_json(item)
          match compiled_item {
            Some(compiled) => Some(compiled.normalize(raw_json))
            None => Some(raw_json)
          }
        }
        None => None
      }
    })
  })
}

///|
fn App::collect_openapi_operations(
  self : App,
  prefix : String,
  ops : Array[@openapi.OperationSpec],
) -> Unit {
  for entry in self.routes {
    let opt = entry.options
    if opt.hide_from_openapi {
      continue
    }
    let full_path = if prefix.is_empty() {
      entry.path
    } else {
      join_prefix(prefix, entry.path)
    }
    let responses : Array[@openapi.ResponseSpec] = []
    let status = match opt.status {
      Some(s) => s
      None =>
        match opt.response_kind {
          Some(@openapi.ResponseKind::Empty) => 204
          _ => 200
        }
    }
    let kind = match opt.response_kind {
      Some(k) => k
      None =>
        match opt.response_schema {
          Some(s) => @openapi.ResponseKind::Json(s)
          None => @openapi.ResponseKind::Json(@schema.SchemaNode::Any)
        }
    }
    let desc = @http.status_reason(status)
    responses.push(
      @openapi.ResponseSpec::ResponseSpec(
        status~,
        description=if desc.is_empty() { "Success" } else { desc },
        kind~,
      ),
    )
    for err_resp in opt.error_responses {
      responses.push(err_resp)
    }
    ops.push(
      @openapi.OperationSpec::OperationSpec(
        meth=entry.meth,
        path=full_path,
        operation_id?=opt.operation_id,
        summary?=opt.summary,
        description?=opt.description,
        tags=opt.tags,
        deprecated=opt.deprecated,
        params_schema?=opt.params_schema,
        query_schema?=opt.query_schema,
        body_schema?=opt.body_schema,
        request_body?=opt.request_body,
        responses~,
        bearer_auth=opt.bearer_auth,
        security=opt.security,
      ),
    )
  }
  for m in self.mounts {
    let child_prefix = if prefix.is_empty() {
      m.prefix
    } else {
      join_prefix(prefix, m.prefix)
    }
    m.child.collect_openapi_operations(child_prefix, ops)
  }
}

///|
pub fn App::openapi_document(
  self : App,
  info : @openapi.OpenApiInfo,
) -> @openapi.OpenApiDocument raise AppBuildError {
  let ops : Array[@openapi.OperationSpec] = []
  self.collect_openapi_operations("", ops)
  @openapi.build_document(info, ops) catch {
    @openapi.OpenApiError::DuplicateOperationId(
      operation_id~,
      first_route~,
      second_route~,
    ) =>
      raise AppBuildError::DuplicateOperationId(
        operation_id~,
        routes=(first_route, second_route),
      )
    @openapi.OpenApiError::.. =>
      raise AppBuildError::InvalidPattern(
        pattern="",
        reason="OpenAPI generation error",
        loc=None,
      )
  }
}
