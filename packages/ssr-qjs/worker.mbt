///|
priv enum WorkerSource {
  EsmSources(entry_specifier~ : String, modules~ : Map[String, String])
  EmbeddedBytecode(
    entry_specifier~ : String,
    modules~ : Map[String, Bytes],
    async_hooks_bytecode~ : Bytes,
  )
}

///|
priv struct QjsRuntimeHelpers {
  rt_obj : @qjs.Value
  invoke_fetch : @qjs.Value
  take_pending_fetches : @qjs.Value
  resolve_fetch : @qjs.Value
  reject_fetch : @qjs.Value
  clear_als : @qjs.Value
  inspect_response : @qjs.Value
  read_stream_chunk : @qjs.Value
  cancel_stream : @qjs.Value
  abort_request : @qjs.Value
  next_timer_delay_ms : @qjs.Value
  fire_one_due_timer : @qjs.Value
  reset_request_state : @qjs.Value
}

///|
fn QjsRuntimeHelpers::destroy(self : QjsRuntimeHelpers) -> Unit {
  self.reset_request_state.destroy()
  self.fire_one_due_timer.destroy()
  self.next_timer_delay_ms.destroy()
  self.abort_request.destroy()
  self.cancel_stream.destroy()
  self.read_stream_chunk.destroy()
  self.inspect_response.destroy()
  self.clear_als.destroy()
  self.reject_fetch.destroy()
  self.resolve_fetch.destroy()
  self.take_pending_fetches.destroy()
  self.invoke_fetch.destroy()
  self.rt_obj.destroy()
}

///|
fn extract_runtime_helpers(
  ctx : @qjs.Context,
) -> Result[QjsRuntimeHelpers, String] {
  let global = ctx.global_object()
  defer global.destroy()
  let rt_obj = global.get_property(ctx, "__ciallo_runtime")
  if !rt_obj.is_object() {
    rt_obj.destroy()
    return Err("__ciallo_runtime missing after WinterTC bootstrap")
  }
  let invoke_fetch = rt_obj.get_property(ctx, "invokeFetch")
  let take_pending_fetches = rt_obj.get_property(ctx, "takePendingFetches")
  let resolve_fetch = rt_obj.get_property(ctx, "resolveFetch")
  let reject_fetch = rt_obj.get_property(ctx, "rejectFetch")
  let clear_als = rt_obj.get_property(ctx, "clearAls")
  let inspect_response = rt_obj.get_property(ctx, "inspectResponse")
  let read_stream_chunk = rt_obj.get_property(ctx, "readStreamChunk")
  let cancel_stream = rt_obj.get_property(ctx, "cancelStream")
  let abort_request = rt_obj.get_property(ctx, "abortRequest")
  let next_timer_delay_ms = rt_obj.get_property(ctx, "nextTimerDelayMs")
  let fire_one_due_timer = rt_obj.get_property(ctx, "fireOneDueTimer")
  let reset_request_state = rt_obj.get_property(ctx, "resetRequestState")
  let helpers : QjsRuntimeHelpers = {
    rt_obj,
    invoke_fetch,
    take_pending_fetches,
    resolve_fetch,
    reject_fetch,
    clear_als,
    inspect_response,
    read_stream_chunk,
    cancel_stream,
    abort_request,
    next_timer_delay_ms,
    fire_one_due_timer,
    reset_request_state,
  }
  if !helpers.invoke_fetch.is_function(ctx) ||
    !helpers.take_pending_fetches.is_function(ctx) ||
    !helpers.resolve_fetch.is_function(ctx) ||
    !helpers.reject_fetch.is_function(ctx) ||
    !helpers.clear_als.is_function(ctx) ||
    !helpers.inspect_response.is_function(ctx) ||
    !helpers.read_stream_chunk.is_function(ctx) ||
    !helpers.cancel_stream.is_function(ctx) ||
    !helpers.abort_request.is_function(ctx) ||
    !helpers.next_timer_delay_ms.is_function(ctx) ||
    !helpers.fire_one_due_timer.is_function(ctx) ||
    !helpers.reset_request_state.is_function(ctx) {
    helpers.destroy()
    return Err("__ciallo_runtime helper methods are incomplete")
  }
  // Remove `__ciallo_runtime` from globalThis now that the host holds private handles
  // so user JS code cannot access or tamper with the internal bridge.
  let del_res = ctx.eval("delete globalThis.__ciallo_runtime;")
  if del_res.is_exception() {
    let exc = ctx.get_exception()
    exc.destroy()
  }
  del_res.destroy()
  Ok(helpers)
}

///|
priv struct QjsWorker {
  rt : @qjs.Runtime
  ctx : @qjs.Context
  interrupt : @qjs.InterruptFlag
  helpers : QjsRuntimeHelpers
  entry_module : @qjs.Value
  entry_this : @qjs.Value
  entry_fetch : @qjs.Value
  mut next_req_id : Int32
  mut requests_handled : Int32
  mut slice_timed_out : Bool
  mut destroyed : Bool
}

///|
/// Strictly enforces QuickJS GC destruction order:
/// 1. Destroy ALL retained `Value` handles
/// 2. Destroy `Context`
/// 3. Clear runtime interrupt & module loader, then destroy `Runtime`
fn QjsWorker::destroy(self : QjsWorker) -> Unit {
  if self.destroyed {
    return
  }
  self.destroyed = true
  self.interrupt.clear_timeout()
  self.interrupt.set(false)
  self.entry_fetch.destroy()
  self.entry_this.destroy()
  self.entry_module.destroy()
  self.helpers.destroy()
  self.ctx.destroy()
  self.rt.clear_interrupt()
  self.rt.disable_module_loader()
  self.rt.destroy()
}

///|
fn[T] QjsWorker::with_cpu_slice(
  self : QjsWorker,
  slice_ms : Int32,
  f : () -> T,
) -> T {
  self.rt.update_stack_top()
  self.interrupt.reset()
  let budget = if slice_ms < 1 { 1 } else { slice_ms }
  self.interrupt.set_timeout_ms(budget.to_uint64())
  defer {
    if self.interrupt.is_timed_out() {
      self.slice_timed_out = true
    }
    self.interrupt.clear_timeout()
  }
  f()
}

///|
fn is_interrupted_message(msg : String) -> Bool {
  let lower = msg.to_lower()
  lower == "internalerror: interrupted" || lower == "interrupted"
}

///|
fn is_oom_message(msg : String) -> Bool {
  let lower = msg.to_lower()
  lower.contains("out of memory") || lower.contains("memory limit")
}

///|
fn QjsWorker::classify_js_error(
  self : QjsWorker,
  message : String,
  stack : String?,
  options : QjsPoolOptions,
) -> (@ssr.SsrError, Bool) {
  if self.interrupt.is_timed_out() ||
    self.slice_timed_out ||
    is_interrupted_message(message) {
    return (
      @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
      true,
    )
  }
  if is_oom_message(message) {
    return (
      @ssr.SsrError::MemoryLimitExceeded(limit_bytes=options.max_memory_bytes),
      true,
    )
  }
  (@ssr.SsrError::ScriptException(message~, stack~), false)
}

///|
fn QjsWorker::extract_value_error(
  self : QjsWorker,
  err_val : @qjs.Value,
  options : QjsPoolOptions,
) -> (@ssr.SsrError, Bool) {
  let msg = match self.ctx.try_to_string(err_val) {
    Ok(s) => s
    Err(e) => e.message()
  }
  let stack : String? = if err_val.is_object() {
    let st = err_val.get_property(self.ctx, "stack")
    defer st.destroy()
    if st.is_string() {
      match self.ctx.try_to_string(st) {
        Ok(s) if !s.is_empty() => Some(s)
        _ => None
      }
    } else {
      None
    }
  } else {
    None
  }
  self.classify_js_error(msg, stack, options)
}

///|
fn QjsWorker::extract_context_exception(
  self : QjsWorker,
  options : QjsPoolOptions,
) -> (@ssr.SsrError, Bool) {
  let exc = self.ctx.get_exception()
  defer exc.destroy()
  if exc.is_undefined() || exc.is_null() {
    if self.interrupt.is_timed_out() || self.slice_timed_out {
      return (
        @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
        true,
      )
    }
    return (
      @ssr.SsrError::ScriptException(
        message="Unknown QuickJS exception",
        stack=None,
      ),
      false,
    )
  }
  self.extract_value_error(exc, options)
}

///|
fn lookup_source_module(
  modules : Map[String, String],
  specifier : String,
) -> String? {
  match modules.get(specifier) {
    Some(src) => Some(src)
    None =>
      if specifier == "node:async_hooks" || specifier == "async_hooks" {
        Some(@wintertc.node_async_hooks_esm_source)
      } else if specifier.has_prefix("/") {
        modules.get(specifier[1:].to_owned())
      } else {
        modules.get("/\{specifier}")
      }
  }
}

///|
fn lookup_bytecode_module(
  modules : Map[String, Bytes],
  async_hooks_bytecode : Bytes,
  specifier : String,
) -> Bytes? {
  match modules.get(specifier) {
    Some(bc) => Some(bc)
    None =>
      if specifier == "node:async_hooks" || specifier == "async_hooks" {
        Some(async_hooks_bytecode)
      } else if specifier.has_prefix("/") {
        modules.get(specifier[1:].to_owned())
      } else {
        modules.get("/\{specifier}")
      }
  }
}

///|
fn drain_init_jobs(
  rt : @qjs.Runtime,
  ctx : @qjs.Context,
  interrupt : @qjs.InterruptFlag,
) -> Result[Unit, String] {
  while rt.is_job_pending() {
    let status = rt.execute_pending_job()
    if status < 0 {
      if interrupt.is_timed_out() {
        return Err("QuickJS worker init timed out")
      }
      return Err(ctx.exception_message())
    }
  }
  Ok(())
}

///|
/// Extracts `(entry_fetch, entry_this)` from the evaluated entry ES module so
/// `export default { config, async fetch(req) { return this.config; } }` preserves `this`.
fn extract_fetch_handler_from_module(
  ctx : @qjs.Context,
  mod_val : @qjs.Value,
) -> Result[(@qjs.Value, @qjs.Value), String] {
  let ns = match ctx.module_namespace(mod_val) {
    Ok(n) => n
    Err(e) =>
      return Err("failed to read entry module namespace: \{e.message()}")
  }
  defer ns.destroy()
  let def = ns.get_property(ctx, "default")
  defer def.destroy()
  if def.is_object() {
    let f = def.get_property(ctx, "fetch")
    if f.is_function(ctx) {
      return Ok((f, def.dup()))
    }
    f.destroy()
  }
  if def.is_function(ctx) {
    return Ok((def.dup(), ctx.undefined()))
  }
  let named = ns.get_property(ctx, "fetch")
  if named.is_function(ctx) {
    return Ok((named, ctx.undefined()))
  }
  named.destroy()
  Err(
    "entry module must export `default.fetch(req, env, ctx)` or named `fetch`",
  )
}

///|
fn compile_module_bytecode_standalone(
  code : String,
  filename : String,
) -> Result[Bytes, String] {
  let rt = @qjs.Runtime::new()
  defer rt.destroy()
  let ctx = rt.new_context()
  defer ctx.destroy()
  match ctx.compile(code, filename~, is_module=true) {
    Ok(bc) => Ok(bc)
    Err(e) => Err("failed to compile module '\{filename}': \{e.message()}")
  }
}

///|
fn compile_script_bytecode_standalone(
  code : String,
  filename : String,
) -> Result[Bytes, String] {
  let rt = @qjs.Runtime::new()
  defer rt.destroy()
  let ctx = rt.new_context()
  defer ctx.destroy()
  match ctx.compile(code, filename~, is_module=false) {
    Ok(bc) => Ok(bc)
    Err(e) => Err("failed to compile script '\{filename}': \{e.message()}")
  }
}

///|
let cached_bootstrap_bytecode : Ref[Bytes?] = { val: None, }

///|
fn get_bootstrap_bytecode() -> Result[Bytes, String] {
  match cached_bootstrap_bytecode.val {
    Some(bc) => Ok(bc)
    None =>
      match
        compile_script_bytecode_standalone(
          @wintertc.wintertc_bootstrap_js, "<ciallo-wintertc-bootstrap>",
        ) {
        Ok(bc) => {
          cached_bootstrap_bytecode.val = Some(bc)
          Ok(bc)
        }
        Err(e) => Err(e)
      }
  }
}

///|
fn QjsWorker::create(
  source : WorkerSource,
  options : QjsPoolOptions,
) -> Result[QjsWorker, String] {
  let rt = @qjs.Runtime::new()
  rt.set_memory_limit(options.max_memory_bytes.reinterpret_as_uint64())
  rt.set_max_stack_size(options.max_stack_bytes.reinterpret_as_uint64())
  rt.set_can_block(false)
  let interrupt = @qjs.InterruptFlag::new()
  rt.set_interrupt(interrupt)

  let ctx = rt.new_context()
  let mut keep_alive = false
  defer (if !keep_alive {
    ctx.destroy()
    rt.clear_interrupt()
    rt.disable_module_loader()
    rt.destroy()
  })

  match install_host_bindings(ctx) {
    Ok(_) => ()
    Err(e) => return Err(e)
  }

  rt.update_stack_top()
  interrupt.reset()
  interrupt.set_timeout_ms(options.max_cpu_slice_ms.to_uint64())
  defer interrupt.clear_timeout()

  let boot_bc = match get_bootstrap_bytecode() {
    Ok(bc) => bc
    Err(e) => return Err("WinterTC bootstrap compile failed: \{e}")
  }
  match ctx.eval_bytecode(boot_bc, rom_data=true) {
    Ok(boot_val) => boot_val.destroy()
    Err(e) => return Err("WinterTC bootstrap failed: \{e.message()}")
  }

  let helpers = match extract_runtime_helpers(ctx) {
    Ok(h) => h
    Err(e) => return Err(e)
  }
  let mut helpers_owned = false
  defer (if !helpers_owned { helpers.destroy() })

  let entry_module : @qjs.Value = match source {
    EsmSources(entry_specifier~, modules~) => {
      if !rt.set_module_loader(spec => lookup_source_module(modules, spec)) {
        return Err("failed to install QuickJS ESM source module loader")
      }
      let entry_code = match lookup_source_module(modules, entry_specifier) {
        Some(code) => code
        None =>
          return Err("entry module '\{entry_specifier}' not found in modules")
      }
      match
        ctx.eval_checked(
          entry_code,
          options=@qjs.EvalOptions::new(
            filename=entry_specifier,
            flags=@qjs.eval_type_module | @qjs.eval_flag_compile_only,
          ),
        ) {
        Ok(v) => v
        Err(e) =>
          return Err(
            "failed to compile entry module '\{entry_specifier}': \{e.message()}",
          )
      }
    }
    EmbeddedBytecode(entry_specifier~, modules~, async_hooks_bytecode~) => {
      if !rt.set_bytecode_module_loader(
          spec => lookup_bytecode_module(modules, async_hooks_bytecode, spec),
          rom_data=true,
        ) {
        return Err("failed to install QuickJS bytecode module loader")
      }
      let entry_bc = match
        lookup_bytecode_module(modules, async_hooks_bytecode, entry_specifier) {
        Some(bc) => bc
        None =>
          return Err(
            "entry module '\{entry_specifier}' not found in embedded bundle",
          )
      }
      match ctx.read_object_bytecode(entry_bc, rom_data=true) {
        Ok(v) => v
        Err(e) =>
          return Err(
            "failed to read embedded entry bytecode '\{entry_specifier}': \{e.message()}",
          )
      }
    }
  }
  let mut mod_owned = false
  defer (if !mod_owned { entry_module.destroy() })

  match ctx.eval_function(entry_module) {
    Ok(eval_res) => {
      defer eval_res.destroy()
      match drain_init_jobs(rt, ctx, interrupt) {
        Ok(_) => ()
        Err(e) => return Err("entry module evaluation failed: \{e}")
      }
      let eval_state = ctx.promise_state(eval_res)
      if eval_state == @qjs.promise_state_rejected {
        let reason = ctx.promise_result(eval_res)
        defer reason.destroy()
        let msg = reason.to_string_lossy(ctx)
        let stack_val = if reason.is_object() {
          Some(reason.get_property(ctx, "stack"))
        } else {
          None
        }
        let detail = match stack_val {
          Some(sv) => {
            defer sv.destroy()
            if sv.is_string() {
              let st = sv.to_string_lossy(ctx)
              if !st.is_empty() {
                "\{msg}\n\{st}"
              } else {
                msg
              }
            } else {
              msg
            }
          }
          None => msg
        }
        return Err("entry module top-level rejection: \{detail}")
      }
      if eval_state == @qjs.promise_state_pending {
        return Err("entry module top-level await did not settle during init")
      }
    }
    Err(e) => return Err("entry module evaluation failed: \{e.message()}")
  }

  let (entry_fetch, entry_this) = match
    extract_fetch_handler_from_module(ctx, entry_module) {
    Ok(pair) => pair
    Err(e) => return Err(e)
  }

  helpers_owned = true
  mod_owned = true
  keep_alive = true
  Ok({
    rt,
    ctx,
    interrupt,
    helpers,
    entry_module,
    entry_this,
    entry_fetch,
    next_req_id: 1,
    requests_handled: 0,
    slice_timed_out: false,
    destroyed: false,
  })
}

///|
fn QjsWorker::clear_als(self : QjsWorker, slice_ms : Int32) -> Unit {
  if self.destroyed {
    return
  }
  self.with_cpu_slice(slice_ms, () => {
    let res = self.helpers.clear_als.call(self.ctx, self.helpers.rt_obj, [])
    if res.is_exception() {
      let exc = self.ctx.get_exception()
      exc.destroy()
    }
    res.destroy()
  })
}

///|
/// Resets per-request state (aborts request AbortController, clears ALS/timers/fetches)
/// and verifies the worker is genuinely clean (`!exception && !slice_timed_out && !is_job_pending`).
/// Returns `false` if the worker must be tainted & destroyed rather than reused.
fn QjsWorker::reset_request_state(self : QjsWorker, req_id : Int32) -> Bool {
  // SSR-02: Once a CPU slice timed out (even if JS caught InternalError: interrupted
  // inside try/catch and returned a fallback response), the worker's module globals may
  // be half-mutated; NEVER clear `slice_timed_out` or return a tainted worker to the pool.
  if self.destroyed || self.slice_timed_out || self.interrupt.is_timed_out() {
    return false
  }
  let ok = self.with_cpu_slice(50, () => {
    let id_val = self.ctx.new_int32(req_id)
    defer id_val.destroy()
    let res = self.helpers.reset_request_state.call(
      self.ctx,
      self.helpers.rt_obj,
      [id_val],
    )
    let is_exc = res.is_exception()
    if is_exc {
      let exc = self.ctx.get_exception()
      exc.destroy()
    }
    res.destroy()
    !is_exc
  })
  ok && !self.slice_timed_out && !self.rt.is_job_pending()
}

///|
/// Accounts for a completed request on this worker, runs periodic cycle GC
/// (`gc_interval_requests`), and returns `false` when the worker has reached
/// `max_requests_per_worker` and should be smoothly rotated out of the pool.
fn QjsWorker::finish_request_maintenance(
  self : QjsWorker,
  options : QjsPoolOptions,
) -> Bool {
  if self.destroyed || self.slice_timed_out || self.interrupt.is_timed_out() {
    return false
  }
  self.requests_handled = self.requests_handled + 1
  if options.max_requests_per_worker > 0 &&
    self.requests_handled >= options.max_requests_per_worker {
    return false
  }
  if options.gc_interval_requests > 0 &&
    self.requests_handled % options.gc_interval_requests == 0 {
    self.rt.run_gc()
  }
  true
}

///|
fn QjsWorker::abort_request_and_cancel_reader(
  self : QjsWorker,
  req_id : Int32,
  reader_opt : @qjs.Value?,
  reason : String,
) -> Unit {
  if self.destroyed {
    match reader_opt {
      Some(r) => r.destroy()
      None => ()
    }
    return
  }
  self.with_cpu_slice(50, () => {
    let reason_val = self.ctx.new_string(reason)
    defer reason_val.destroy()
    let id_val = self.ctx.new_int32(req_id)
    defer id_val.destroy()
    let abort_res = self.helpers.abort_request.call(
      self.ctx,
      self.helpers.rt_obj,
      [id_val, reason_val],
    )
    if abort_res.is_exception() {
      let exc = self.ctx.get_exception()
      exc.destroy()
    }
    abort_res.destroy()
    match reader_opt {
      Some(reader) => {
        let cancel_res = self.helpers.cancel_stream.call(
          self.ctx,
          self.helpers.rt_obj,
          [reader, reason_val],
        )
        if cancel_res.is_exception() {
          let exc = self.ctx.get_exception()
          exc.destroy()
        }
        cancel_res.destroy()
        reader.destroy()
      }
      None => ()
    }
    let reset_res = self.helpers.reset_request_state.call(
      self.ctx,
      self.helpers.rt_obj,
      [id_val],
    )
    if reset_res.is_exception() {
      let exc = self.ctx.get_exception()
      exc.destroy()
    }
    reset_res.destroy()
  })
}
