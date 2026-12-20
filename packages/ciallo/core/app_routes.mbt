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
  security~ : Array[@openapi.SecurityRequirement] = [],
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
  // Apply group-level route defaults (params_schema, query_schema, security, tags) to sub's routes
  for i in 0..<sub.routes.length() {
    let entry = sub.routes[i]
    let opt = entry.options
    let merged_security : Array[@openapi.SecurityRequirement] = opt.security.copy()
    for req in security {
      if !merged_security.contains(req) {
        merged_security.push(req)
      }
    }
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
      security: merged_security,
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
  for h in child.background_error_handlers {
    self.background_error_handlers.push(h)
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
