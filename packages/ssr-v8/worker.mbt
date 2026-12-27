///|
priv struct WorkerSource {
  entry_specifier : String
  modules : Map[String, Bytes]
}

///|
priv struct V8WarmCache {
  mut warmed : Bool
  mut snapshot : Bytes?
  module_caches : Map[String, Bytes]
}

///|
let cached_wintertc_snapshot : Ref[Bytes?] = { val: None, }

///|
fn get_or_create_wintertc_snapshot() -> Result[Bytes, String] {
  match cached_wintertc_snapshot.val {
    Some(snap) => Ok(snap)
    None => {
      @v8.init_v8()
      let snap = @v8.create_snapshot(
        @utf8.encode(@wintertc.wintertc_snapshot_js),
        timeout_ms=5000,
      ) catch {
        err => return Err("failed to create WinterTC V8 snapshot: \{err}")
      }
      cached_wintertc_snapshot.val = Some(snap)
      Ok(snap)
    }
  }
}

///|
fn V8WarmCache::ensure_warmed(
  self : V8WarmCache,
  source : WorkerSource,
  options : V8PoolOptions,
) -> Result[Unit, String] {
  if self.warmed {
    return Ok(())
  }
  @v8.init_v8()
  if options.enable_snapshot {
    match get_or_create_wintertc_snapshot() {
      Ok(snap) => self.snapshot = Some(snap)
      Err(e) => return Err(e)
    }
  }
  if options.enable_code_cache && !source.modules.is_empty() {
    let iso_opt : @v8.Isolate? = Some(
      @v8.Isolate::new(
        snapshot?=self.snapshot,
        max_heap_mb=options.max_heap_mb,
        max_stack_kb=options.max_stack_kb,
      ),
    ) catch {
      _ => None
    }
    match iso_opt {
      Some(iso) => {
        defer iso.dispose()
        for spec, bytes in source.modules {
          let cache_opt : Bytes? = Some(
            iso.compile_module_code_cache(spec, bytes, eager=true),
          ) catch {
            _ => None
          }
          match cache_opt {
            Some(c) if !c.is_empty() => self.module_caches[spec] = c
            _ => ()
          }
        }
      }
      None => ()
    }
  }
  self.warmed = true
  Ok(())
}

///|
priv struct V8RuntimeHelpers {
  rt_obj : @v8.V8Value
  invoke_fetch : @v8.V8Value
  take_pending_fetches : @v8.V8Value
  resolve_fetch : @v8.V8Value
  reject_fetch : @v8.V8Value
  clear_als : @v8.V8Value
  inspect_response : @v8.V8Value
  read_stream_chunk : @v8.V8Value
  cancel_stream : @v8.V8Value
  abort_request : @v8.V8Value
  next_timer_delay_ms : @v8.V8Value
  fire_one_due_timer : @v8.V8Value
  reset_request_state : @v8.V8Value
}

///|
fn V8RuntimeHelpers::dispose(self : V8RuntimeHelpers) -> Unit {
  self.reset_request_state.dispose()
  self.fire_one_due_timer.dispose()
  self.next_timer_delay_ms.dispose()
  self.abort_request.dispose()
  self.cancel_stream.dispose()
  self.read_stream_chunk.dispose()
  self.inspect_response.dispose()
  self.clear_als.dispose()
  self.reject_fetch.dispose()
  self.resolve_fetch.dispose()
  self.take_pending_fetches.dispose()
  self.invoke_fetch.dispose()
  self.rt_obj.dispose()
}

///|
fn extract_v8_runtime_helpers(
  ctx : @v8.Context,
  rt_obj : @v8.V8Value,
  timeout_ms : Int32,
) -> Result[V8RuntimeHelpers, String] {
  if !(rt_obj.kind() is @v8.V8ValueKind::Object) {
    rt_obj.dispose()
    return Err("__ciallo_init_host did not return a runtime bridge object")
  }
  let get_fn = fn(name : String) -> Result[@v8.V8Value, String] {
    let v = rt_obj.get_property(ctx, name, timeout_ms~) catch {
      err => return Err("failed to read __ciallo_runtime.\{name}: \{err}")
    }
    if !(v.kind() is @v8.V8ValueKind::Function) {
      v.dispose()
      return Err("__ciallo_runtime.\{name} is not a function")
    }
    Ok(v)
  }
  let collected : Array[@v8.V8Value] = []
  let mut keep = false
  defer (if !keep {
    for v in collected {
      v.dispose()
    }
    rt_obj.dispose()
  })
  let names = [
    "invokeFetch", "takePendingFetches", "resolveFetch", "rejectFetch", "clearAls",
    "inspectResponse", "readStreamChunk", "cancelStream", "abortRequest", "nextTimerDelayMs",
    "fireOneDueTimer", "resetRequestState",
  ]
  for name in names {
    match get_fn(name) {
      Ok(f) => collected.push(f)
      Err(msg) => return Err(msg)
    }
  }
  keep = true
  Ok({
    rt_obj,
    invoke_fetch: collected[0],
    take_pending_fetches: collected[1],
    resolve_fetch: collected[2],
    reject_fetch: collected[3],
    clear_als: collected[4],
    inspect_response: collected[5],
    read_stream_chunk: collected[6],
    cancel_stream: collected[7],
    abort_request: collected[8],
    next_timer_delay_ms: collected[9],
    fire_one_due_timer: collected[10],
    reset_request_state: collected[11],
  })
}

///|
fn strip_specifier_query_and_hash(s : String) -> String {
  let mut cut = s.length()
  match s.find("?") {
    Some(i) if i < cut => cut = i
    _ => ()
  }
  match s.find("#") {
    Some(i) if i < cut => cut = i
    _ => ()
  }
  if cut < s.length() {
    s[:cut].to_owned()
  } else {
    s
  }
}

///|
fn lookup_exact_or_slash_module(
  modules : Map[String, Bytes],
  specifier : String,
) -> (String, Bytes)? {
  match modules.get(specifier) {
    Some(src) => Some((specifier, src))
    None =>
      if specifier.has_prefix("/") {
        let stripped = specifier[1:].to_owned()
        match modules.get(stripped) {
          Some(src) => Some((stripped, src))
          None => None
        }
      } else {
        let with_slash = "/\{specifier}"
        match modules.get(with_slash) {
          Some(src) => Some((with_slash, src))
          None => None
        }
      }
  }
}

///|
fn lookup_bytes_module_with_key(
  modules : Map[String, Bytes],
  specifier : String,
) -> (String, Bytes)? {
  if specifier == "node:async_hooks" || specifier == "async_hooks" {
    return Some(
      ("node:async_hooks", @utf8.encode(@wintertc.node_async_hooks_esm_source)),
    )
  }
  let slash_norm = specifier.replace_all(old="\\", new="/")
  match lookup_exact_or_slash_module(modules, slash_norm) {
    Some(pair) => Some(pair)
    None => {
      let stripped = strip_specifier_query_and_hash(slash_norm)
      if stripped != slash_norm {
        lookup_exact_or_slash_module(modules, stripped)
      } else {
        None
      }
    }
  }
}

///|
fn resolve_relative_specifier(referrer : String, specifier : String) -> String {
  let norm_ref = referrer.replace_all(old="\\", new="/")
  let norm_spec = specifier.replace_all(old="\\", new="/")
  if norm_spec.has_prefix("./") || norm_spec.has_prefix("../") {
    let base_dir = match norm_ref.rev_find("/") {
      Some(idx) => norm_ref[:idx + 1].to_owned()
      None => "/"
    }
    return @wintertc.collapse_dot_segments(base_dir + norm_spec)
  }
  if norm_spec.has_prefix("/") {
    return @wintertc.collapse_dot_segments(norm_spec)
  }
  norm_spec
}

///|
fn resolve_source_module(
  modules : Map[String, Bytes],
  referrer : String,
  specifier : String,
) -> (String, Bytes) raise @v8.V8Error {
  if specifier == "node:async_hooks" || specifier == "async_hooks" {
    return (
      "node:async_hooks",
      @utf8.encode(@wintertc.node_async_hooks_esm_source),
    )
  }
  let normalized = resolve_relative_specifier(referrer, specifier)
  match lookup_bytes_module_with_key(modules, normalized) {
    Some(pair) => pair
    None =>
      match lookup_bytes_module_with_key(modules, specifier) {
        Some(pair) => pair
        None =>
          raise @v8.V8Error::ModuleError(
            message="Cannot find module '\{specifier}' imported from '\{referrer}'",
            stack="",
            line=-1,
            column=-1,
          )
      }
  }
}

///|
/// Extracts `(entry_fetch, entry_this)` from the evaluated entry ES module
/// namespace so `export default { config, async fetch(req) { return this.config; } }`
/// and callable default exports with a `.fetch` method both preserve `this`.
fn extract_fetch_handler_from_ns(
  ctx : @v8.Context,
  ns : @v8.V8Value,
  timeout_ms : Int32,
) -> Result[(@v8.V8Value, @v8.V8Value), String] {
  let def = ns.get_property(ctx, "default", timeout_ms~) catch {
    err => return Err("failed to read entry module default export: \{err}")
  }
  match def.kind() {
    @v8.V8ValueKind::Object | @v8.V8ValueKind::Function => {
      let f = def.get_property(ctx, "fetch", timeout_ms~) catch {
        err => {
          def.dispose()
          return Err("failed to read entry module default.fetch: \{err}")
        }
      }
      if f.kind() is @v8.V8ValueKind::Function {
        return Ok((f, def))
      }
      f.dispose()
      if def.kind() is @v8.V8ValueKind::Function {
        let undef = ctx.undefined() catch {
          err => {
            def.dispose()
            return Err("failed to construct undefined receiver: \{err}")
          }
        }
        return Ok((def, undef))
      }
      def.dispose()
    }
    _ => def.dispose()
  }
  let named = ns.get_property(ctx, "fetch", timeout_ms~) catch {
    err => return Err("failed to read entry module named fetch export: \{err}")
  }
  if named.kind() is @v8.V8ValueKind::Function {
    let undef = ctx.undefined() catch {
      err => {
        named.dispose()
        return Err("failed to construct undefined receiver: \{err}")
      }
    }
    return Ok((named, undef))
  }
  named.dispose()
  Err(
    "entry module must export `default.fetch(req, env, ctx)` or named `fetch`",
  )
}

///|
priv struct V8Worker {
  isolate : @v8.Isolate
  ctx : @v8.Context
  helpers : V8RuntimeHelpers
  entry_ns : @v8.V8Value
  entry_this : @v8.V8Value
  entry_fetch : @v8.V8Value
  mut next_req_id : Int32
  mut requests_handled : Int32
  mut tainted_by_termination : Bool
  mut tainted_by_oom : Bool
  mut tainted_by_error : Bool
  mut destroyed : Bool
}

///|
/// Deterministically disposes all retained `V8Value` handles, clears the
/// dynamic module resolver, then disposes `Context` and `Isolate`.
fn V8Worker::destroy(self : V8Worker) -> Unit {
  if self.destroyed {
    return
  }
  self.destroyed = true
  self.entry_fetch.dispose()
  self.entry_this.dispose()
  self.entry_ns.dispose()
  self.helpers.dispose()
  self.ctx.clear_module_resolver()
  self.ctx.dispose()
  self.isolate.dispose()
}

///|
fn is_oversized_typed_array_oom(msg : String, limit_bytes : Int64) -> Bool {
  let marker = "Invalid typed array length: "
  match msg.find(marker) {
    None => false
    Some(idx) => {
      let rest = msg[idx + marker.length():].trim().to_owned()
      if rest.has_prefix("Infinity") {
        return true
      }
      // Parse decimal or scientific notation (e.g. `2147483648`, `1e+30`, `1.5e+20`)
      let mut mantissa : Double = 0.0
      let mut frac_scale : Double = 0.1
      let mut seen_dot = false
      let mut digits = 0
      let mut i = 0
      let len = rest.length()
      while i < len {
        let cu = rest.code_unit_at(i).to_int()
        if cu >= 48 && cu <= 57 {
          digits = digits + 1
          let d = (cu - 48).to_double()
          if !seen_dot {
            mantissa = mantissa * 10.0 + d
          } else {
            mantissa = mantissa + d * frac_scale
            frac_scale = frac_scale * 0.1
          }
          i = i + 1
        } else if cu == 46 && !seen_dot {
          seen_dot = true
          i = i + 1
        } else {
          break
        }
      }
      if digits == 0 {
        return false
      }
      let mut exp : Int32 = 0
      if i < len {
        let e_cu = rest.code_unit_at(i).to_int()
        if e_cu == 101 || e_cu == 69 {
          i = i + 1
          let mut exp_neg = false
          if i < len {
            let sign_cu = rest.code_unit_at(i).to_int()
            if sign_cu == 45 {
              exp_neg = true
              i = i + 1
            } else if sign_cu == 43 {
              i = i + 1
            }
          }
          let mut exp_digits = 0
          while i < len {
            let cu = rest.code_unit_at(i).to_int()
            if cu >= 48 && cu <= 57 {
              exp_digits = exp_digits + 1
              if exp < 10000 {
                exp = exp * 10 + (cu - 48)
              }
              i = i + 1
            } else {
              break
            }
          }
          if exp_digits == 0 {
            return false
          }
          if exp_neg {
            exp = -exp
          }
        }
      }
      if exp >= 20 && mantissa > 0.0 {
        return true
      }
      if exp <= -20 {
        return false
      }
      let mut val = mantissa
      if exp > 0 {
        for _ in 0..<exp {
          val = val * 10.0
        }
      } else if exp < 0 {
        for _ in 0..<-exp {
          val = val * 0.1
        }
      }
      val >= limit_bytes.to_double()
    }
  }
}

///|
fn is_v8_oom_message(msg : String, limit_bytes : Int64) -> Bool {
  let lower = msg.to_lower()
  lower.contains("out of memory") ||
  lower.contains("memory limit") ||
  lower.contains("array buffer allocation failed") ||
  lower.contains("arraybuffer allocation failed") ||
  lower.contains("exceeds isolate max_heap_mb") ||
  is_oversized_typed_array_oom(msg, limit_bytes)
}

///|
fn V8Worker::classify_v8_error(
  self : V8Worker,
  err : @v8.V8Error,
  options : V8PoolOptions,
) -> (@ssr.SsrError, Bool) {
  let limit_bytes = options.max_heap_mb.to_int64() * 1_048_576L
  match err {
    @v8.V8Error::ExecutionTerminated(_) => {
      self.tainted_by_termination = true
      (@ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms), true)
    }
    @v8.V8Error::OutOfMemory(_) => {
      self.tainted_by_oom = true
      (@ssr.SsrError::MemoryLimitExceeded(limit_bytes~), true)
    }
    @v8.V8Error::SyntaxError(message~, stack~, ..) =>
      (
        @ssr.SsrError::ScriptException(
          message~,
          stack=if stack.is_empty() { None } else { Some(stack) },
        ),
        false,
      )
    @v8.V8Error::RuntimeError(message~, stack~, ..) =>
      if is_v8_oom_message(message, limit_bytes) {
        self.tainted_by_oom = true
        (@ssr.SsrError::MemoryLimitExceeded(limit_bytes~), true)
      } else {
        (
          @ssr.SsrError::ScriptException(
            message~,
            stack=if stack.is_empty() { None } else { Some(stack) },
          ),
          false,
        )
      }
    @v8.V8Error::ModuleError(message~, stack~, ..) =>
      (
        @ssr.SsrError::ScriptException(
          message~,
          stack=if stack.is_empty() { None } else { Some(stack) },
        ),
        false,
      )
    @v8.V8Error::TypeScriptError(message~, line~, column~) =>
      (
        @ssr.SsrError::ScriptException(
          message="\{message} (line \{line}, col \{column})",
          stack=None,
        ),
        false,
      )
    @v8.V8Error::IsolateDisposed(message~)
    | @v8.V8Error::InternalError(message~) =>
      (@ssr.SsrError::ScriptException(message~, stack=None), true)
    @v8.V8Error::InvalidArgument(message~)
    | @v8.V8Error::CodeCacheRejected(message~) =>
      (@ssr.SsrError::ScriptException(message~, stack=None), false)
  }
}

///|
fn V8Worker::create(
  source : WorkerSource,
  warm : V8WarmCache,
  options : V8PoolOptions,
) -> Result[V8Worker, String] {
  match warm.ensure_warmed(source, options) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }

  let isolate = @v8.Isolate::new(
    snapshot?=warm.snapshot,
    max_heap_mb=options.max_heap_mb,
    max_stack_kb=options.max_stack_kb,
  ) catch {
    err => return Err("failed to create V8 Isolate: \{err}")
  }
  let mut keep_isolate = false
  defer (if !keep_isolate { isolate.dispose() })

  let ctx = @v8.Context::new(isolate) catch {
    err => return Err("failed to create V8 Context: \{err}")
  }
  let mut keep_ctx = false
  defer (if !keep_ctx {
    ctx.clear_module_resolver()
    ctx.dispose()
  })

  let init_timeout_ms : Int32 = {
    let base = if options.max_render_wall_ms > options.max_cpu_slice_ms {
      options.max_render_wall_ms
    } else {
      options.max_cpu_slice_ms
    }
    if base < 5000 {
      5000
    } else {
      base
    }
  }

  // Phase 1 (when snapshot is disabled): evaluate pure WinterTC bootstrap JS
  if warm.snapshot is None {
    let _ = ctx.eval_js(
      @wintertc.wintertc_snapshot_js,
      filename="<ciallo-wintertc-bootstrap>",
      timeout_ms=init_timeout_ms,
    ) catch {
      err => return Err("WinterTC V8 bootstrap failed: \{err}")
    }
  }

  // Phase 2: construct private host callbacks & invoke one-shot __ciallo_init_host
  let rt_obj = {
    let raw_host = build_v8_host_object(ctx) catch {
      err => return Err("failed to build V8 host bindings: \{err}")
    }
    defer raw_host.dispose()
    let global = ctx.global_object() catch {
      err => return Err("failed to read V8 global object: \{err}")
    }
    defer global.dispose()
    let init_fn = global.get_property(
      ctx,
      "__ciallo_init_host",
      timeout_ms=init_timeout_ms,
    ) catch {
      err => return Err("__ciallo_init_host missing after bootstrap: \{err}")
    }
    defer init_fn.dispose()
    if !(init_fn.kind() is @v8.V8ValueKind::Function) {
      return Err("__ciallo_init_host is not a function")
    }
    init_fn.call(ctx, global, [raw_host], timeout_ms=init_timeout_ms) catch {
      err => return Err("__ciallo_init_host failed: \{err}")
    }
  }

  let helpers = match extract_v8_runtime_helpers(ctx, rt_obj, init_timeout_ms) {
    Ok(h) => h
    Err(e) => return Err(e)
  }
  let mut keep_helpers = false
  defer (if !keep_helpers { helpers.dispose() })

  // Install persistent dynamic import() resolver sharing the same module map
  let resolve_fn = fn(
    referrer : String,
    specifier : String,
  ) -> (String, Bytes) raise @v8.V8Error {
    resolve_source_module(source.modules, referrer, specifier)
  }
  ctx.set_module_resolver(resolve_fn) catch {
    err => return Err("failed to install V8 module resolver: \{err}")
  }

  let (entry_key, entry_bytes) = match
    lookup_bytes_module_with_key(source.modules, source.entry_specifier) {
    Some(pair) => pair
    None =>
      return Err(
        "entry module '\{source.entry_specifier}' not found in modules",
      )
  }

  let (eval_val, entry_ns) = if options.enable_code_cache &&
    !warm.module_caches.is_empty() {
    let entry_cache = warm.module_caches.get(entry_key)
    let resolve_with_cache = fn(
      referrer : String,
      specifier : String,
    ) -> (String, Bytes, Bytes?) raise @v8.V8Error {
      let (id, bytes) = resolve_source_module(
        source.modules,
        referrer,
        specifier,
      )
      (id, bytes, warm.module_caches.get(id))
    }
    ctx.load_esm_with_cache(
      entry_key,
      entry_bytes,
      entry_code_cache?=entry_cache,
      resolve_with_cache,
      timeout_ms=init_timeout_ms,
      persist_modules=true,
      strict_cache=false,
    ) catch {
      err => return Err("failed to load entry module '\{entry_key}': \{err}")
    }
  } else {
    ctx.load_esm(
      entry_key,
      entry_bytes,
      resolve_fn,
      timeout_ms=init_timeout_ms,
      persist_modules=true,
    ) catch {
      err => return Err("failed to load entry module '\{entry_key}': \{err}")
    }
  }
  defer eval_val.dispose()
  let mut keep_ns = false
  defer (if !keep_ns { entry_ns.dispose() })

  ctx.perform_microtask_checkpoint(timeout_ms=init_timeout_ms) catch {
    err => return Err("entry module microtask checkpoint failed: \{err}")
  }

  let eval_state = eval_val.promise_state(ctx) catch {
    err => return Err("failed to inspect entry module evaluation state: \{err}")
  }
  match eval_state {
    @v8.PromiseState::Rejected => {
      let _ = eval_val.promise_result(ctx, timeout_ms=init_timeout_ms) catch {
        err => return Err("entry module top-level rejection: \{err}")
      }
      return Err("entry module top-level rejection")
    }
    @v8.PromiseState::Pending =>
      return Err("entry module top-level await did not settle during init")
    @v8.PromiseState::Fulfilled | @v8.PromiseState::NotPromise => ()
  }

  let (entry_fetch, entry_this) = match
    extract_fetch_handler_from_ns(ctx, entry_ns, init_timeout_ms) {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }

  keep_ns = true
  keep_helpers = true
  keep_ctx = true
  keep_isolate = true
  Ok({
    isolate,
    ctx,
    helpers,
    entry_ns,
    entry_this,
    entry_fetch,
    next_req_id: 1,
    requests_handled: 0,
    tainted_by_termination: false,
    tainted_by_oom: false,
    tainted_by_error: false,
    destroyed: false,
  })
}

///|
fn V8Worker::record_taint_from_error(
  self : V8Worker,
  err : @v8.V8Error,
) -> Unit {
  match err {
    @v8.V8Error::ExecutionTerminated(_) => self.tainted_by_termination = true
    @v8.V8Error::OutOfMemory(_) => self.tainted_by_oom = true
    _ => self.tainted_by_error = true
  }
}

///|
fn V8Worker::clear_als(self : V8Worker, slice_ms : Int32) -> Unit {
  if self.destroyed ||
    self.tainted_by_termination ||
    self.tainted_by_oom ||
    self.tainted_by_error {
    return
  }
  let res = self.helpers.clear_als.call(
    self.ctx,
    self.helpers.rt_obj,
    [],
    timeout_ms=slice_ms,
  ) catch {
    err => {
      self.record_taint_from_error(err)
      return
    }
  }
  res.dispose()
}

///|
/// Resets per-request state (aborts request AbortController, clears ALS/timers/fetches),
/// drains any trailing microtasks triggered by abort listeners, and re-verifies that no
/// state (pending fetches, timers, or ALS) was smuggled during microtask draining.
/// Returns `false` if tainted or dirty so the pool destroys the worker.
fn V8Worker::reset_request_state(self : V8Worker, req_id : Int32) -> Bool {
  if self.destroyed ||
    self.tainted_by_termination ||
    self.tainted_by_oom ||
    self.tainted_by_error {
    return false
  }
  let id_val = self.ctx.new_int32(req_id) catch {
    err => {
      self.record_taint_from_error(err)
      return false
    }
  }
  defer id_val.dispose()
  let res1 = self.helpers.reset_request_state.call(
    self.ctx,
    self.helpers.rt_obj,
    [id_val],
    timeout_ms=50,
  ) catch {
    err => {
      self.record_taint_from_error(err)
      return false
    }
  }
  res1.dispose()
  self.ctx.perform_microtask_checkpoint(timeout_ms=50) catch {
    err => {
      self.record_taint_from_error(err)
      return false
    }
  }
  let res2 = self.helpers.reset_request_state.call(
    self.ctx,
    self.helpers.rt_obj,
    [],
    timeout_ms=50,
  ) catch {
    err => {
      self.record_taint_from_error(err)
      return false
    }
  }
  defer res2.dispose()
  if !(res2.kind() is @v8.V8ValueKind::Boolean) {
    self.tainted_by_error = true
    return false
  }
  let clean_after_drain = res2.to_bool(self.ctx) catch {
    err => {
      self.record_taint_from_error(err)
      return false
    }
  }
  if !clean_after_drain {
    self.tainted_by_error = true
    return false
  }
  !self.tainted_by_termination && !self.tainted_by_oom && !self.tainted_by_error
}

///|
/// Accounts for a completed request on this worker, invokes periodic V8 low-memory
/// notification (`gc_interval_requests`), and returns `false` when the worker has
/// reached `max_requests_per_worker` and should smoothly rotate out of the pool.
fn V8Worker::finish_request_maintenance(
  self : V8Worker,
  options : V8PoolOptions,
) -> Bool {
  if self.destroyed ||
    self.tainted_by_termination ||
    self.tainted_by_oom ||
    self.tainted_by_error {
    return false
  }
  self.requests_handled = self.requests_handled + 1
  if options.max_requests_per_worker > 0 &&
    self.requests_handled >= options.max_requests_per_worker {
    return false
  }
  if options.gc_interval_requests > 0 &&
    self.requests_handled % options.gc_interval_requests == 0 {
    self.isolate.low_memory_notification()
  }
  true
}

///|
fn V8Worker::abort_request_and_cancel_reader(
  self : V8Worker,
  req_id : Int32,
  reader_opt : @v8.V8Value?,
  reason : String,
) -> Unit {
  if self.destroyed || self.tainted_by_termination || self.tainted_by_oom {
    match reader_opt {
      Some(r) => r.dispose()
      None => ()
    }
    return
  }
  let reason_val_opt : @v8.V8Value? = Some(self.ctx.new_string(reason)) catch {
    _ => None
  }
  let id_val_opt : @v8.V8Value? = Some(self.ctx.new_int32(req_id)) catch {
    _ => None
  }
  defer {
    match id_val_opt {
      Some(v) => v.dispose()
      None => ()
    }
    match reason_val_opt {
      Some(v) => v.dispose()
      None => ()
    }
  }
  match (id_val_opt, reason_val_opt) {
    (Some(id_val), Some(reason_val)) => {
      let abort_res : @v8.V8Value? = Some(
        self.helpers.abort_request.call(
          self.ctx,
          self.helpers.rt_obj,
          [id_val, reason_val],
          timeout_ms=50,
        ),
      ) catch {
        _ => None
      }
      match abort_res {
        Some(v) => v.dispose()
        None => ()
      }
      match reader_opt {
        Some(reader) => {
          let cancel_res : @v8.V8Value? = Some(
            self.helpers.cancel_stream.call(
              self.ctx,
              self.helpers.rt_obj,
              [reader, reason_val],
              timeout_ms=50,
            ),
          ) catch {
            _ => None
          }
          match cancel_res {
            Some(v) => v.dispose()
            None => ()
          }
          reader.dispose()
        }
        None => ()
      }
      let reset_res : @v8.V8Value? = Some(
        self.helpers.reset_request_state.call(
          self.ctx,
          self.helpers.rt_obj,
          [id_val],
          timeout_ms=50,
        ),
      ) catch {
        _ => None
      }
      match reset_res {
        Some(v) => v.dispose()
        None => ()
      }
    }
    _ =>
      match reader_opt {
        Some(r) => r.dispose()
        None => ()
      }
  }
}
