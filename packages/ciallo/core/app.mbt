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
  priv background_error_handlers : Array[(String, Error) -> Unit]
  priv health_checks : Array[&@runtime.HealthCheck]
  priv health_check_names : Map[String, Bool]
  priv openapi_spec_configs : Array[(String, @openapi.OpenApiInfo)]
  priv openapi_spec_cache : Map[String, Bytes]
  priv openapi_html_cache : Map[String, Bytes]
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
    background_error_handlers: [],
    health_checks: [],
    health_check_names: Map([]),
    openapi_spec_configs: [],
    openapi_spec_cache: Map([]),
    openapi_html_cache: Map([]),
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
fn sort_lifecycles_topological(
  lifecycles : Array[&@runtime.Lifecycle],
) -> Array[&@runtime.Lifecycle] raise AppBuildError {
  let n = lifecycles.length()
  if n <= 1 {
    if n == 1 {
      let lname = lifecycles[0].lifecycle_name()
      for dep in lifecycles[0].depends_on() {
        if dep == lname {
          raise AppBuildError::LifecycleCycle(cycle=[lname, lname], loc=None)
        }
        raise AppBuildError::InvalidGuardConfig(
          reason="lifecycle '\{lname}' depends on unregistered lifecycle '\{dep}'",
          loc=None,
        )
      }
    }
    return lifecycles.copy()
  }
  let name_to_idx : Map[String, Int32] = Map([])
  for i in 0..<n {
    name_to_idx[lifecycles[i].lifecycle_name()] = i
  }
  let in_degree : Array[Int32] = Array::make(n, 0)
  let adj : Array[Array[Int32]] = Array::makei(n, _ => [])
  for i in 0..<n {
    let lname = lifecycles[i].lifecycle_name()
    let seen_dep : Map[Int32, Bool] = Map([])
    for dep in lifecycles[i].depends_on() {
      match name_to_idx.get(dep) {
        Some(dep_idx) => {
          if dep_idx == i {
            raise AppBuildError::LifecycleCycle(cycle=[lname, lname], loc=None)
          }
          if !seen_dep.contains(dep_idx) {
            seen_dep[dep_idx] = true
            adj[dep_idx].push(i)
            in_degree[i] += 1
          }
        }
        None =>
          raise AppBuildError::InvalidGuardConfig(
            reason="lifecycle '\{lname}' depends on unregistered lifecycle '\{dep}'",
            loc=None,
          )
      }
    }
  }
  // Stable Kahn's algorithm: pick smallest original registration index among ready nodes
  let visited : Array[Bool] = Array::make(n, false)
  let sorted : Array[&@runtime.Lifecycle] = Array(capacity=n)
  for _step in 0..<n {
    let mut picked = -1
    for i in 0..<n {
      if !visited[i] && in_degree[i] == 0 {
        picked = i
        break
      }
    }
    if picked < 0 {
      let cycle_nodes : Array[String] = []
      for i in 0..<n {
        if !visited[i] {
          cycle_nodes.push(lifecycles[i].lifecycle_name())
        }
      }
      raise AppBuildError::LifecycleCycle(cycle=cycle_nodes, loc=None)
    }
    visited[picked] = true
    sorted.push(lifecycles[picked])
    for nxt in adj[picked] {
      in_degree[nxt] -= 1
    }
  }
  sorted
}

///|
pub fn App::freeze(self : App) -> App raise AppBuildError {
  self.freeze_internal(validate_lifecycles=true)
}

///|
fn App::freeze_internal(
  self : App,
  validate_lifecycles~ : Bool,
) -> App raise AppBuildError {
  if !self.frozen {
    let sorted_lifecycles = if validate_lifecycles {
      sort_lifecycles_topological(self.lifecycles)
    } else {
      self.lifecycles.copy()
    }
    let frozen_map_hooks = extract_hooks(self.map_response_hooks)
    let frozen_after_resp_hooks = extract_hooks(self.after_response_hooks)
    let frozen_error_mappers = extract_hooks(self.error_mappers)
    let frozen_trace_listeners = extract_hooks(self.trace_listeners)
    let has_request_hooks = !self.request_hooks.is_empty()
    let mut any_trace = !frozen_trace_listeners.is_empty()
    let r : @router.Router[CompiledRoutePlan] = @router.Router::Router()
    for entry in self.routes {
      let plan = self.compile_route_plan(entry)
      if (plan.stage_mask & STAGE_TRACE) != 0U {
        any_trace = true
      }
      r.add(entry.meth, entry.path, plan) catch {
        err => raise map_route_conflict(err)
      }
    }
    let compiled_mounts : Array[CompiledMount] = Array(
      capacity=self.mounts.length(),
    )
    for m in self.mounts {
      ignore(m.child.freeze_internal(validate_lifecycles=false))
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
      compiled_mounts.push({
        prefix: mount_prefix,
        child: child_app,
        plan: mount_plan,
      })
    }
    compiled_mounts.sort_by((a, b) => b.prefix.length() - a.prefix.length())
    let compiled_fallback = match self.fallback_entry {
      Some(fb_entry) => {
        let fb_plan = self.compile_route_plan(fb_entry)
        if (fb_plan.stage_mask & STAGE_TRACE) != 0U {
          any_trace = true
        }
        Some(fb_plan)
      }
      None => None
    }
    // Pre-build & validate registered OpenAPI docs specs at freeze time (fail-fast)
    let built_specs : Array[(String, Bytes)] = Array(
      capacity=self.openapi_spec_configs.length(),
    )
    for cfg in self.openapi_spec_configs {
      let doc = self.openapi_document(cfg.1)
      let encoded = @utf8.encode(doc.to_json().stringify())
      built_specs.push((cfg.0, encoded))
    }
    // Commit all frozen state atomically only after every validation succeeds
    self.lifecycles.clear()
    for lc in sorted_lifecycles {
      self.lifecycles.push(lc)
    }
    self.frozen_map_hooks = frozen_map_hooks
    self.frozen_after_resp_hooks = frozen_after_resp_hooks
    self.frozen_error_mappers = frozen_error_mappers
    self.frozen_trace_listeners = frozen_trace_listeners
    self.has_request_hooks = has_request_hooks
    self.compiled_mounts = compiled_mounts
    self.compiled_fallback = compiled_fallback
    self.has_any_trace_listeners = any_trace
    self.compiled_router = Some(r)
    self.openapi_spec_cache.clear()
    for pair in built_specs {
      self.openapi_spec_cache[pair.0] = pair.1
    }
    self.frozen = true
  }
  self
}

///|
fn App::rebuild_validate_router(self : App) -> Unit raise AppBuildError {
  let r : @router.Router[Unit] = @router.Router::Router()
  for entry in self.routes {
    r.add(entry.meth, entry.path, ()) catch {
      err => raise map_route_conflict(err)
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

  // 7. Merge OpenAPI spec registrations and background error handlers
  for cfg in plugin.openapi_spec_configs {
    self.openapi_spec_configs.push(cfg)
  }
  for h in plugin.background_error_handlers {
    self.background_error_handlers.push(h)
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
fn App::register_openapi_spec(
  self : App,
  cache_key : String,
  info : @openapi.OpenApiInfo,
) -> Unit {
  self.openapi_spec_configs.push((cache_key, info))
}

///|
fn App::get_cached_openapi_spec(self : App, cache_key : String) -> Bytes? {
  self.openapi_spec_cache.get(cache_key)
}

///|
fn App::get_or_insert_openapi_html(
  self : App,
  cache_key : String,
  build : () -> Bytes,
) -> Bytes {
  match self.openapi_html_cache.get(cache_key) {
    Some(b) => b
    None => {
      let b = build()
      self.openapi_html_cache[cache_key] = b
      b
    }
  }
}

///|
/// Registers a handler invoked whenever a `Lifecycle::run_background` task fails with an error.
pub fn App::on_background_error(
  self : App,
  handler : (String, Error) -> Unit,
) -> App raise AppBuildError {
  self.ensure_mutable()
  self.background_error_handlers.push(handler)
  self
}

///|
/// Returns `true` if one or more custom background error handlers were registered via `on_background_error`.
pub fn App::has_background_error_handlers(self : App) -> Bool {
  !self.background_error_handlers.is_empty()
}

///|
pub fn App::spawn_lifecycle_tasks(
  self : App,
  group : @async.TaskGroup,
  on_error? : (String, Error) -> Unit,
) -> Unit {
  for lc in self.lifecycles {
    let lname = lc.lifecycle_name()
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      lc.run_background() catch {
        err => {
          match on_error {
            Some(cb) => cb(lname, err)
            None => ()
          }
          for cb in self.background_error_handlers {
            cb(lname, err)
          }
        }
      }
    })
  }
}

///|
pub async fn App::start_lifecycles(
  self : App,
  group? : @async.TaskGroup,
) -> Unit {
  if !self.frozen {
    ignore(self.freeze())
  }
  let mut started_count = 0
  errdefer @async.protect_from_cancel(() => {
    let mut i = started_count - 1
    while i >= 0 {
      self.lifecycles[i].on_stop() catch {
        _ => ()
      }
      i = i - 1
    }
  })
  for lc in self.lifecycles {
    lc.on_start()
    started_count = started_count + 1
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
    self.lifecycles[i].on_stop() catch {
      _ => ()
    }
    i = i - 1
  }
}
