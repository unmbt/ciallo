///|
fn extract_trace_context(
  req : @http.Request,
  clock : &@runtime.Clock,
) -> @runtime.TraceContext {
  let tracestate = req.headers.get("tracestate")
  match req.headers.get("traceparent") {
    Some(tp) =>
      match @runtime.parse_traceparent(tp) {
        Some(parsed) => { ..parsed.child_span(clock), tracestate, }
        None => { ..@runtime.TraceContext::new_root(clock), tracestate, }
      }
    None => { ..@runtime.TraceContext::new_root(clock), tracestate, }
  }
}

///|
fn record_phase(
  events : Array[TraceEvent],
  phase : LifecyclePhase,
  start_micros : Int64,
  end_micros : Int64,
) -> Unit {
  let dur = if end_micros >= start_micros {
    end_micros - start_micros
  } else {
    0L
  }
  events.push({ phase, start_micros, end_micros, duration_micros: dur, })
}

///|
fn error_to_http_error(err : Error) -> HttpError {
  match err {
    HttpError::BadRequest(m, loc~) => HttpError::BadRequest(m, loc~)
    HttpError::Unauthorized(m, loc~) => HttpError::Unauthorized(m, loc~)
    HttpError::Forbidden(m, loc~) => HttpError::Forbidden(m, loc~)
    HttpError::NotFound(m, loc~) => HttpError::NotFound(m, loc~)
    HttpError::MethodNotAllowed(a, loc~) => HttpError::MethodNotAllowed(a, loc~)
    HttpError::PayloadTooLarge(l, loc~) => HttpError::PayloadTooLarge(l, loc~)
    HttpError::UnsupportedMediaType(m, loc~) =>
      HttpError::UnsupportedMediaType(m, loc~)
    HttpError::UnprocessableEntity(i, loc~) =>
      HttpError::UnprocessableEntity(i, loc~)
    HttpError::TooManyRequests(m, loc~) => HttpError::TooManyRequests(m, loc~)
    HttpError::InternalError(m, loc~) => HttpError::InternalError(m, loc~)
    HttpError::Custom(status~, code~, message~, extensions~, loc~) =>
      HttpError::Custom(status~, code~, message~, extensions~, loc~)
    @schema.ValidationError::InvalidInput(issues~) =>
      HttpError::UnprocessableEntity(issues, loc=None)
    @url.UrlError::InvalidUrl(m) =>
      HttpError::BadRequest("invalid URL: \{m}", loc=None)
    @url.UrlError::InvalidPercentEncoding(m) =>
      HttpError::BadRequest("invalid percent encoding: \{m}", loc=None)
    @url.UrlError::NullByteForbidden =>
      HttpError::BadRequest("null byte forbidden in URL", loc=None)
    @http.StreamError::PayloadTooLarge(l) =>
      HttpError::PayloadTooLarge(l, loc=None)
    @http.StreamError::StreamReadError(m) =>
      HttpError::BadRequest("stream read error: \{m}", loc=None)
    @http.StreamError::StreamAborted(m) =>
      HttpError::BadRequest("stream aborted: \{m}", loc=None)
    @http.StreamError::StreamAlreadyConsumed =>
      HttpError::BadRequest("request stream already consumed", loc=None)
    @json.JsonDecodeError((p, msg)) =>
      HttpError::UnprocessableEntity(
        [{ path: p.to_string(), message: msg, expected: "valid JSON", }],
        loc=None,
      )
    other => HttpError::InternalError("unhandled error: \{other}", loc=None)
  }
}

///|
async fn run_on_error(
  ctx : Context,
  err : Error,
  mappers : Array[ErrorMapper],
  debug : Bool,
) -> (@http.Response, Bool) {
  for mapper in mappers {
    match mapper(ctx, err) {
      Some(resp) => return (resp, true)
      None => ()
    }
  }
  let http_err = error_to_http_error(err)
  (
    http_err.to_response(
      trace_id=ctx.trace_id(),
      instance=ctx.req.url.path,
      debug~,
    ),
    false,
  )
}

///|
fn normalize_response_body_track2(
  resp : @http.Response,
  compiled_schema : @schema.CompiledSchema?,
  response_schema : @schema.SchemaNode?,
) -> @http.Response {
  if resp.normalized {
    return resp
  }
  let run_norm = (parsed : Json) => {
    match compiled_schema {
      Some(compiled) => compiled.normalize(parsed)
      None =>
        match response_schema {
          Some(schema) => @schema.normalize_json(parsed, schema)
          None => parsed
        }
    }
  }
  if compiled_schema is None && response_schema is None {
    return resp
  }
  match resp.body {
    @http.Body::Text(raw) =>
      match (Some(@json.parse(raw)) catch { _ => None }) {
        Some(parsed) => {
          let clean = run_norm(parsed)
          {
            ..resp,
            body: @http.Body::Text(clean.stringify()),
            normalized: true,
          }
        }
        None => resp
      }
    @http.Body::Bytes(b) =>
      match (Some(@utf8.decode(b)) catch { _ => None }) {
        Some(raw) =>
          match (Some(@json.parse(raw)) catch { _ => None }) {
            Some(parsed) => {
              let clean = run_norm(parsed)
              {
                ..resp,
                body: @http.Body::Text(clean.stringify()),
                normalized: true,
              }
            }
            None => resp
          }
        None => resp
      }
    _ => resp
  }
}

///|
fn apply_sparse_field_mask_parsed(
  resp : @http.Response,
  response_schema : @schema.SchemaNode?,
  mask : @schema.FieldMask,
) -> (@http.Response, Bool) {
  if mask.is_empty() {
    return (resp, false)
  }
  match response_schema {
    Some(schema) =>
      match resp.body {
        @http.Body::Text(raw) =>
          match (Some(@json.parse(raw)) catch { _ => None }) {
            Some(parsed) => {
              let projected = @schema.project_json(parsed, schema, mask)
              (
                {
                  ..resp,
                  body: @http.Body::Text(projected.stringify()),
                  normalized: true,
                },
                true,
              )
            }
            None => (resp, false)
          }
        @http.Body::Bytes(b) =>
          match (Some(@utf8.decode(b)) catch { _ => None }) {
            Some(raw) =>
              match (Some(@json.parse(raw)) catch { _ => None }) {
                Some(parsed) => {
                  let projected = @schema.project_json(parsed, schema, mask)
                  (
                    {
                      ..resp,
                      body: @http.Body::Text(projected.stringify()),
                      normalized: true,
                    },
                    true,
                  )
                }
                None => (resp, false)
              }
            None => (resp, false)
          }
        _ => (resp, false)
      }
    None => (resp, false)
  }
}

///|
fn strip_trailing_slashes(path : String) -> String {
  if path.length() <= 1 {
    return path
  }
  let mut end = path.length()
  while end > 1 && path.code_unit_at(end - 1) == '/' {
    end = end - 1
  }
  path[:end].to_owned()
}

///|
/// Validates and normalizes the redirect path to prevent open redirects:
/// - Rejects paths containing backslashes (`\`) or ASCII control characters (`<= 0x1F` or `0x7F`),
///   which WHATWG URL parsers normalize to `/` or strip (e.g. `/\evil.com/`, `/\t/evil.com/`).
/// - Collapses multiple leading slashes into a single `/` (e.g. `//evil.com/phish/` -> `/evil.com/phish`).
fn normalize_redirect_path(path : String) -> String? {
  for i in 0..<path.length() {
    let cu = path.code_unit_at(i).to_int()
    if cu == 0x5C || cu <= 0x1F || cu == 0x7F {
      return None
    }
  }
  let clean = strip_trailing_slashes(path)
  let mut start = 0
  while start < clean.length() && clean.code_unit_at(start) == '/' {
    start = start + 1
  }
  if start >= clean.length() {
    Some("/")
  } else {
    Some("/" + clean[start:].to_owned())
  }
}

///|
/// 框架唯一中立调度入口（Total Function：所有异常与校验错误内部收口为标准 @http.Response）
pub async fn App::fetch(
  self : App,
  req : @http.Request,
  env~ : @runtime.Env = @runtime.Env::Env(),
  exec_ctx~ : @runtime.ExecutionContext = @runtime.ExecutionContext::ExecutionContext(),
) -> @http.Response {
  self.fetch_internal(
    req,
    env~,
    exec_ctx~,
    providers_override=None,
    shared_locals=None,
    inherited_trace_ctx=None,
    is_mounted_child=false,
    mount_prefix="",
  ).0
}

///|
async fn App::fetch_mounted(
  self : App,
  req : @http.Request,
  env~ : @runtime.Env,
  exec_ctx~ : @runtime.ExecutionContext,
  providers~ : @runtime.ContextStore,
  shared_locals~ : @runtime.ContextStore,
  inherited_trace_ctx~ : @runtime.TraceContext,
  mount_prefix~ : String,
) -> (@http.Response, Bool, () -> Unit) {
  self.fetch_internal(
    req,
    env~,
    exec_ctx~,
    providers_override=Some(providers),
    shared_locals=Some(shared_locals),
    inherited_trace_ctx=Some(inherited_trace_ctx),
    is_mounted_child=true,
    mount_prefix~,
  )
}

///|
fn App::probe_route_match(
  self : App,
  meth : @http.Method,
  path : String,
) -> (Bool, Array[@http.Method]) {
  let router = match self.compiled_router {
    Some(r) => r
    None => return (false, [])
  }
  let direct_match = try router.match_route(meth, path) catch {
    _ => None
  } noraise {
    v => v
  }
  if direct_match is Some(_) {
    return (true, [])
  }
  let allowed = router.allowed_methods(path)
  for cm in self.compiled_mounts {
    if path_matches_prefix(path, cm.prefix) {
      let stripped = strip_mount_prefix(path, cm.prefix)
      let (child_matched, child_allowed) = cm.child.probe_route_match(
        meth, stripped,
      )
      if child_matched {
        return (true, [])
      }
      for m in child_allowed {
        if !allowed.contains(m) {
          allowed.push(m)
        }
      }
      break
    }
  }
  (false, allowed)
}

///|
async fn App::fetch_internal(
  self : App,
  req : @http.Request,
  env~ : @runtime.Env,
  exec_ctx~ : @runtime.ExecutionContext,
  providers_override~ : @runtime.ContextStore?,
  shared_locals~ : @runtime.ContextStore?,
  inherited_trace_ctx~ : @runtime.TraceContext?,
  is_mounted_child~ : Bool,
  mount_prefix~ : String,
) -> (@http.Response, Bool, () -> Unit) {
  let mut freeze_err : Error? = None
  if !self.frozen {
    ignore(self.freeze()) catch {
      err =>
        freeze_err = Some(
          HttpError::InternalError("App freeze failed: \{Repr(err)}", loc=None),
        )
    }
  }
  let router = match self.compiled_router {
    Some(r) => r
    None => @router.Router::Router()
  }
  let clock = self.clock
  let mut trace_active = self.has_any_trace_listeners
  let req_start = if trace_active { clock.now_micros() } else { 0L }
  let effective_providers = match providers_override {
    Some(p) => p
    None => self.providers
  }
  let ctx = Context::new(
    self,
    req,
    env,
    exec_ctx,
    effective_providers,
    initial_locals=shared_locals,
    initial_trace_ctx=inherited_trace_ctx,
    is_mounted_child~,
    mount_prefix~,
  )
  let mut ws_upgraded = false
  defer (if !ctx.is_defer_cleanups_to_ws() || !ws_upgraded {
    ctx.run_cleanups()
  })
  let mut events : Array[TraceEvent]? = None
  let push_phase = (phase : LifecyclePhase, start : Int64, end_ : Int64) => {
    let evs = match events {
      Some(arr) => arr
      None => {
        let arr : Array[TraceEvent] = []
        events = Some(arr)
        arr
      }
    }
    record_phase(evs, phase, start, end_)
  }

  let mut matched_plan : CompiledRoutePlan? = None
  let mut matched_pattern : String? = None

  let mut map_hooks = self.frozen_map_hooks
  let mut after_resp_hooks = self.frozen_after_resp_hooks
  let mut error_mappers = self.frozen_error_mappers
  let mut trace_listeners = self.frozen_trace_listeners
  let mut route_resp_schema : @schema.SchemaNode? = None
  let mut route_resp_compiled : @schema.CompiledSchema? = None
  let mut route_stage_mask : UInt32 = 0U

  let mut response_opt : @http.Response? = None
  let mut failed_err : Error? = freeze_err
  let mut early_returned = false

  let cancel_if_stream = (b : @http.Body, reason : String) => {
    match b {
      @http.Body::Stream(s) => (s.cancel)(reason)
      _ => ()
    }
  }

  // --- Stage 1: Request (Root App global only, before routing) ---
  if failed_err is None && (self.has_request_hooks || trace_active) {
    let s1 = if trace_active { clock.now_micros() } else { 0L }
    if self.has_request_hooks {
      try {
        for rh in self.request_hooks {
          let applies = match rh.prefix {
            Some(p) => path_matches_prefix(ctx.req.url.path, p)
            None => true
          }
          if applies {
            match (rh.hook)(ctx) {
              Some(early_resp) => {
                response_opt = Some(early_resp)
                early_returned = true
                break
              }
              None => ()
            }
          }
        }
      } catch {
        err => failed_err = Some(err)
      }
    }
    if trace_active {
      push_phase(Request, s1, clock.now_micros())
    }
  }

  // --- Route Matching Anchor (strictly between Stage 1 Request and Stage 2 Parse) ---
  if failed_err is None && !early_returned {
    if self.options.strict_trailing_slash_redirect &&
      req.url.path.length() > 1 &&
      req.url.path.has_suffix("/") {
      match normalize_redirect_path(req.url.path) {
        Some(clean_path) => {
          let target = if req.url.raw_query.is_empty() {
            clean_path
          } else {
            "\{clean_path}?\{req.url.raw_query}"
          }
          response_opt = Some(@http.Response::redirect(target, status=308))
          early_returned = true
          trace_active = !trace_listeners.is_empty()
        }
        None => ()
      }
    }
    if !early_returned {
      let match_res = try router.match_route(req.meth, req.url.path) catch {
        err => {
          failed_err = Some(err)
          trace_active = !trace_listeners.is_empty()
          None
        }
      } noraise {
        v => v
      }
      if failed_err is None {
        match match_res {
          Some(rm) => {
            let plan = rm.value
            matched_plan = Some(plan)
            matched_pattern = Some(rm.pattern)
            route_stage_mask = plan.stage_mask
            ctx.matched_plan = Some(plan)
            ctx.matched_route_pattern = Some(rm.pattern)
            ctx.params = Some(rm.params)
            map_hooks = plan.map_response_hooks
            after_resp_hooks = plan.after_response_hooks
            error_mappers = plan.error_mappers
            trace_listeners = plan.trace_listeners
            route_resp_schema = plan.options.response_schema
            route_resp_compiled = plan.response_compiled
            trace_active = (route_stage_mask & STAGE_TRACE) != 0U
          }
          None => {
            let allowed = router.allowed_methods(req.url.path)
            let mut matched_mount : CompiledMount? = None
            for cm in self.compiled_mounts {
              if path_matches_prefix(req.url.path, cm.prefix) {
                if allowed.is_empty() {
                  matched_mount = Some(cm)
                } else {
                  let stripped = strip_mount_prefix(req.url.path, cm.prefix)
                  let (child_matched, child_allowed) = cm.child.probe_route_match(
                    req.meth,
                    stripped,
                  )
                  if child_matched {
                    matched_mount = Some(cm)
                  } else {
                    for m in child_allowed {
                      if !allowed.contains(m) {
                        allowed.push(m)
                      }
                    }
                  }
                }
                break
              }
            }
            match matched_mount {
              Some(cm) => {
                let plan = cm.plan
                matched_plan = Some(plan)
                matched_pattern = Some("\{cm.prefix}/*")
                route_stage_mask = plan.stage_mask
                ctx.matched_plan = Some(plan)
                ctx.matched_route_pattern = Some("\{cm.prefix}/*")
                ctx.params = None
                map_hooks = plan.map_response_hooks
                after_resp_hooks = plan.after_response_hooks
                error_mappers = plan.error_mappers
                trace_listeners = plan.trace_listeners
                route_resp_schema = plan.options.response_schema
                route_resp_compiled = plan.response_compiled
                trace_active = (route_stage_mask & STAGE_TRACE) != 0U
              }
              None =>
                if !allowed.is_empty() {
                  if req.meth == @http.Method::Options {
                    trace_active = !trace_listeners.is_empty()
                    let h = @http.Headers::Headers()
                    h.set("allow", allowed.map(m => m.as_str()).join(", "))
                    response_opt = Some(
                      @http.Response::empty(status=204, headers=h),
                    )
                    early_returned = true
                  } else {
                    trace_active = !trace_listeners.is_empty()
                    failed_err = Some(
                      HttpError::MethodNotAllowed(allowed, loc=None),
                    )
                  }
                } else {
                  match self.compiled_fallback {
                    Some(plan) => {
                      matched_plan = Some(plan)
                      matched_pattern = Some("<fallback>")
                      route_stage_mask = plan.stage_mask
                      ctx.matched_plan = Some(plan)
                      ctx.matched_route_pattern = Some("<fallback>")
                      ctx.params = None
                      map_hooks = plan.map_response_hooks
                      after_resp_hooks = plan.after_response_hooks
                      error_mappers = plan.error_mappers
                      trace_listeners = plan.trace_listeners
                      route_resp_schema = plan.options.response_schema
                      route_resp_compiled = plan.response_compiled
                      trace_active = (route_stage_mask & STAGE_TRACE) != 0U
                    }
                    None => {
                      trace_active = !trace_listeners.is_empty()
                      failed_err = Some(
                        HttpError::NotFound(
                          "route not found: \{req.meth.as_str()} \{req.url.path}",
                          loc=None,
                        ),
                      )
                    }
                  }
                }
            }
          }
        }
      }
    }
  } else {
    trace_active = !trace_listeners.is_empty()
  }

  // --- Stages 2..6 (only when route matched and no error/early-return) ---
  if failed_err is None && !early_returned {
    guard matched_plan is Some(plan) else {
      return (
        @http.Response::empty(status=500),
        false,
        () => ctx.run_cleanups(),
      )
    }
    let mask = route_stage_mask

    // Stage 2: Parse
    if (mask & STAGE_PARSE) != 0U || trace_active {
      let s2 = if trace_active { clock.now_micros() } else { 0L }
      if (mask & STAGE_PARSE) != 0U {
        try {
          for hook in plan.parse_hooks {
            hook(ctx)
          }
        } catch {
          err => failed_err = Some(err)
        }
      }
      if trace_active {
        push_phase(Parse, s2, clock.now_micros())
      }
    }

    // Stage 3: Transform (Coercion & Schema validation + caching for params/query/body)
    if failed_err is None &&
      ((mask & STAGE_TRANSFORM_ANY) != 0U || trace_active) {
      let s3 = if trace_active { clock.now_micros() } else { 0L }
      if (mask & STAGE_TRANSFORM_ANY) != 0U {
        try {
          if (mask & STAGE_TRANSFORM_HOOKS) != 0U {
            for hook in plan.transform_hooks {
              hook(ctx)
            }
          }
          if (mask & STAGE_PARAMS_SCHEMA) != 0U {
            match plan.params_compiled {
              Some(pc) => {
                let raw_params : Map[String, String] = Map([])
                for pair in ctx.params().entries() {
                  raw_params[pair.0] = pair.1
                }
                ignore(pc.coerce_string_map(raw_params))
              }
              None => ()
            }
          }
          if (mask & STAGE_QUERY_SCHEMA) != 0U {
            match plan.query_compiled {
              Some(qc) => {
                let raw_q = ctx.queries()
                let coerced = qc.coerce_query_params(raw_q)
                ctx.cold_mut().cached_coerced_query = Some(coerced)
              }
              None => ()
            }
          }
          if (mask & STAGE_BODY_SCHEMA) != 0U {
            match plan.body_validator {
              Some(validator) => {
                let maybe_parsed : Json? = if (mask & STAGE_BODY_OPTIONAL) != 0U {
                  ctx.json_opt()
                } else {
                  Some(ctx.json())
                }
                match maybe_parsed {
                  Some(parsed) => {
                    let issues = validator.validate(parsed)
                    if !issues.is_empty() {
                      raise HttpError::UnprocessableEntity(issues, loc=None)
                    }
                    ctx.cold_mut().cached_coerced_body = Some(parsed)
                  }
                  None => ()
                }
              }
              None => ()
            }
          }
          if (mask & STAGE_SPARSE_FIELDS) != 0U {
            match ctx.query("fields") {
              Some(raw_fields) => {
                let parsed_mask = @schema.FieldMask::parse(raw_fields)
                if !parsed_mask.is_empty() {
                  ctx.cold_mut().parsed_field_mask = Some(parsed_mask)
                }
              }
              None => ()
            }
          }
        } catch {
          err => failed_err = Some(err)
        }
      }
      if trace_active {
        push_phase(Transform, s3, clock.now_micros())
      }
    }

    // Stage 4: BeforeHandle
    if failed_err is None &&
      ((mask & STAGE_BEFORE_HANDLE) != 0U || trace_active) {
      let s4 = if trace_active { clock.now_micros() } else { 0L }
      if (mask & STAGE_BEFORE_HANDLE) != 0U {
        try {
          for hook in plan.before_handle_hooks {
            match hook(ctx) {
              Some(early_resp) => {
                response_opt = Some(early_resp)
                early_returned = true
                break
              }
              None => ()
            }
          }
        } catch {
          err => failed_err = Some(err)
        }
      }
      if trace_active {
        push_phase(BeforeHandle, s4, clock.now_micros())
      }
    }

    // Stage 5: Handle (optional zero-overhead onion AroundHook wrapper chain)
    if failed_err is None && !early_returned {
      let s5 = if trace_active { clock.now_micros() } else { 0L }
      ctx.set_ast_passthrough_active(true)
      try {
        if (mask & STAGE_AROUND) == 0U {
          response_opt = Some((plan.handler)(ctx))
        } else {
          let mut next_fn : Next = plan.handler
          let mut idx = plan.around_hooks.length() - 1
          while idx >= 0 {
            let hook = plan.around_hooks[idx]
            let downstream = next_fn
            next_fn = c => hook(c, downstream)
            idx = idx - 1
          }
          response_opt = Some(next_fn(ctx))
        }
      } catch {
        err => failed_err = Some(err)
      }
      ctx.set_ast_passthrough_active(false)
      if trace_active {
        push_phase(Handle, s5, clock.now_micros())
      }
    }

    // Stage 6: AfterHandle
    if failed_err is None &&
      !early_returned &&
      ((mask & STAGE_AFTER_HANDLE) != 0U || trace_active) {
      let s6 = if trace_active { clock.now_micros() } else { 0L }
      if (mask & STAGE_AFTER_HANDLE) != 0U {
        let mut cur = match response_opt {
          Some(r) => r
          None => @http.Response::empty(status=500)
        }
        try {
          for hook in plan.after_handle_hooks {
            cur = hook(ctx, cur)
          }
          response_opt = Some(cur)
        } catch {
          err => {
            cancel_if_stream(cur.body, "after_handle_error")
            response_opt = None
            failed_err = Some(err)
          }
        }
      }
      if trace_active {
        push_phase(AfterHandle, s6, clock.now_micros())
      }
    }
  }

  // --- Stage 9: OnError (if any error raised in Stages 1..6) ---
  let mut recovered_by_mapper = false
  let mut pre_err_header_ops_len : Int32 = 0
  let mut pre_err_cookies_len : Int32 = 0
  let mut response = match failed_err {
    Some(err) => {
      match response_opt {
        Some(abandoned) => cancel_if_stream(abandoned.body, "pipeline_error")
        None => ()
      }
      let s9 = if trace_active { clock.now_micros() } else { 0L }
      ctx.clear_status_override()
      let (h_len, c_len) = ctx.metadata_snapshot_lens()
      pre_err_header_ops_len = h_len
      pre_err_cookies_len = c_len
      let (err_resp, recovered) = run_on_error(
        ctx,
        err,
        error_mappers,
        self.options.debug,
      )
      recovered_by_mapper = recovered
      if trace_active {
        push_phase(OnError, s9, clock.now_micros())
      }
      err_resp
    }
    None =>
      match response_opt {
        Some(r) => r
        None => @http.Response::empty(status=500)
      }
  }

  // --- Stage 7: MapResponse (metadata merge + Track 2 normalization + optional FieldMask + HEAD empty body + hooks) ---
  let s7 = if trace_active { clock.now_micros() } else { 0L }
  if failed_err is None {
    response = ctx.apply_response_metadata(response)
  } else if recovered_by_mapper {
    response = ctx.apply_recovered_error_metadata(
      response, pre_err_header_ops_len, pre_err_cookies_len,
    )
  }
  if failed_err is None {
    let mut projected_in_stage7 = false
    if (route_stage_mask & STAGE_SPARSE_FIELDS) != 0U {
      match ctx.cold {
        Some({ parsed_field_mask: Some(parsed_mask), ast_projected_body, .. }) => {
          let already_projected = match (ast_projected_body, response.body) {
            (Some(expected), @http.Body::Text(actual)) =>
              physical_equal(expected, actual)
            _ => false
          }
          if !already_projected {
            let (next_resp, did_project) = apply_sparse_field_mask_parsed(
              response, route_resp_schema, parsed_mask,
            )
            response = next_resp
            projected_in_stage7 = did_project
          }
        }
        _ => ()
      }
    }
    if (route_stage_mask & STAGE_RESP_SCHEMA) != 0U && !projected_in_stage7 {
      let ast_norm = match ctx.cold {
        Some(c) => c.ast_normalized_body
        None => None
      }
      let body_unchanged = match (ast_norm, response.body) {
        (Some(expected), @http.Body::Text(actual)) =>
          physical_equal(expected, actual)
        (None, _) => true
        _ => false
      }
      if !(response.normalized && body_unchanged) {
        response = normalize_response_body_track2(
          { ..response, normalized: false, },
          route_resp_compiled,
          route_resp_schema,
        )
      }
    }
  }
  if !map_hooks.is_empty() {
    try {
      for hook in map_hooks {
        response = hook(ctx, response)
      }
    } catch {
      err => {
        cancel_if_stream(response.body, "map_response_error")
        let s9 = if trace_active { clock.now_micros() } else { 0L }
        ctx.clear_status_override()
        let (h_len, c_len) = ctx.metadata_snapshot_lens()
        let (err_resp, map_recovered) = run_on_error(
          ctx,
          err,
          error_mappers,
          self.options.debug,
        )
        response = if map_recovered {
          ctx.apply_recovered_error_metadata(err_resp, h_len, c_len)
        } else {
          err_resp
        }
        if trace_active {
          push_phase(OnError, s9, clock.now_micros())
        }
      }
    }
  }
  // Ensure 204/304/1xx have empty body & no content-length; HEAD strips body while preserving exact UTF-8 Content-Length
  if response.status == 204 {
    cancel_if_stream(response.body, "body_stripped")
    let h = response.headers.clone()
    h.remove("content-type")
    h.remove("content-length")
    response = { ..response, headers: h, body: @http.Body::Empty, }
  } else if response.status == 304 ||
    (response.status >= 100 && response.status < 200) {
    cancel_if_stream(response.body, "body_stripped")
    let h = response.headers.clone()
    h.remove("content-length")
    response = { ..response, headers: h, body: @http.Body::Empty, }
  } else if req.meth == @http.Method::Head {
    cancel_if_stream(response.body, "body_stripped")
    let h = response.headers.clone()
    if !h.has("content-length") {
      match response.body {
        @http.Body::Text(s) =>
          h.set("content-length", utf8_byte_length(s).to_string())
        @http.Body::Bytes(b) => h.set("content-length", b.length().to_string())
        _ => ()
      }
    }
    response = { ..response, headers: h, body: @http.Body::Empty, }
  }
  if trace_active {
    push_phase(MapResponse, s7, clock.now_micros())
  }

  // --- Stage 8: AfterResponse (scheduled via ExecutionContext::wait_until) ---
  if !after_resp_hooks.is_empty() || trace_active {
    let s8 = if trace_active { clock.now_micros() } else { 0L }
    if !after_resp_hooks.is_empty() {
      let final_resp = response
      let hooks_snapshot = after_resp_hooks
      exec_ctx.wait_until(() => {
        for hook in hooks_snapshot {
          hook(ctx, final_resp)
        }
      })
    }
    if trace_active {
      push_phase(AfterResponse, s8, clock.now_micros())
    }
  }

  // --- Cross-cutting Trace Observer ---
  if trace_active {
    let end_ts = clock.now_micros()
    let total = if end_ts >= req_start { end_ts - req_start } else { 0L }
    let summary : TraceSummary = {
      meth: req.meth,
      path: req.url.path,
      pattern: matched_pattern,
      status: response.status,
      total_micros: total,
      events: match events {
        Some(arr) => arr
        None => []
      },
    }
    for listener in trace_listeners {
      listener(summary)
    }
  }
  if ctx.is_defer_cleanups_to_ws() &&
    failed_err is None &&
    response.status == 101 {
    ws_upgraded = true
  }
  (response, ws_upgraded, () => ctx.run_cleanups())
}

///|
/// Computes the exact UTF-8 byte length of a UTF-16 `String` without allocating an encoded `Bytes` buffer.
fn utf8_byte_length(s : String) -> Int32 {
  let len = s.length()
  let mut bytes = 0
  let mut i = 0
  while i < len {
    let cu = s.code_unit_at(i).to_int()
    if cu < 0x80 {
      bytes += 1
      i += 1
    } else if cu < 0x800 {
      bytes += 2
      i += 1
    } else if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
      let next_cu = s.code_unit_at(i + 1).to_int()
      if next_cu >= 0xDC00 && next_cu <= 0xDFFF {
        bytes += 4
        i += 2
      } else {
        bytes += 3
        i += 1
      }
    } else {
      bytes += 3
      i += 1
    }
  }
  bytes
}
