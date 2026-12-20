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
  child : App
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
const STAGE_BODY_OPTIONAL : UInt32 = 0x2000U

///|
const STAGE_TRANSFORM_ANY : UInt32 = 0x203EU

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
fn request_body_is_optional(request_body : @openapi.RequestBodySpec?) -> Bool {
  match request_body {
    Some(spec) =>
      match spec {
        @openapi.RequestBodySpec::Json(required~, ..) => !required
        @openapi.RequestBodySpec::Multipart(required~, ..) => !required
        @openapi.RequestBodySpec::FormUrlEncoded(required~, ..) => !required
        @openapi.RequestBodySpec::Raw(required~, ..) => !required
        @openapi.RequestBodySpec::Multi(required~, ..) => !required
        @openapi.RequestBodySpec::.. => false
      }
    None => false
  }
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
      if request_body_is_optional(entry.options.request_body) {
        mask = mask | STAGE_BODY_OPTIONAL
      }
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
