///|
#derive(Debug, Eq)
pub(all) struct V8PoolOptions {
  pool_size : Int32
  min_idle : Int32
  acquire_timeout_ms : Int32
  max_cpu_slice_ms : Int32
  max_render_wall_ms : Int32
  max_heap_mb : Int32
  max_stack_kb : Int32
  allow_external_fetch : Bool
  gc_interval_requests : Int32
  max_requests_per_worker : Int32
  enable_snapshot : Bool
  enable_code_cache : Bool
}

///|
pub extend V8PoolOptions with Debug::{to_repr}

///|
fn normalize_v8_pool_options(opts : V8PoolOptions) -> V8PoolOptions {
  let norm_pool_size = if opts.pool_size < 1 { 1 } else { opts.pool_size }
  let norm_min_idle = if opts.min_idle < 0 {
    0
  } else if opts.min_idle > norm_pool_size {
    norm_pool_size
  } else {
    opts.min_idle
  }
  {
    pool_size: norm_pool_size,
    min_idle: norm_min_idle,
    acquire_timeout_ms: if opts.acquire_timeout_ms < 1 {
      1
    } else {
      opts.acquire_timeout_ms
    },
    max_cpu_slice_ms: if opts.max_cpu_slice_ms < 1 {
      1
    } else {
      opts.max_cpu_slice_ms
    },
    max_render_wall_ms: if opts.max_render_wall_ms < 1 {
      1
    } else {
      opts.max_render_wall_ms
    },
    max_heap_mb: if opts.max_heap_mb < 8 {
      8
    } else {
      opts.max_heap_mb
    },
    max_stack_kb: if opts.max_stack_kb < 64 {
      64
    } else if opts.max_stack_kb > 960 {
      960
    } else {
      opts.max_stack_kb
    },
    allow_external_fetch: opts.allow_external_fetch,
    gc_interval_requests: if opts.gc_interval_requests < 0 {
      0
    } else {
      opts.gc_interval_requests
    },
    max_requests_per_worker: if opts.max_requests_per_worker < 0 {
      0
    } else {
      opts.max_requests_per_worker
    },
    enable_snapshot: opts.enable_snapshot,
    enable_code_cache: opts.enable_code_cache,
  }
}

///|
pub fn V8PoolOptions::V8PoolOptions(
  pool_size~ : Int32 = 4,
  min_idle~ : Int32 = 1,
  acquire_timeout_ms~ : Int32 = 2000,
  max_cpu_slice_ms~ : Int32 = 500,
  max_render_wall_ms~ : Int32 = 5000,
  max_heap_mb~ : Int32 = 128,
  max_stack_kb~ : Int32 = 960,
  allow_external_fetch~ : Bool = false,
  gc_interval_requests~ : Int32 = 64,
  max_requests_per_worker~ : Int32 = 10000,
  enable_snapshot~ : Bool = true,
  enable_code_cache~ : Bool = true,
) -> V8PoolOptions {
  normalize_v8_pool_options({
    pool_size,
    min_idle,
    acquire_timeout_ms,
    max_cpu_slice_ms,
    max_render_wall_ms,
    max_heap_mb,
    max_stack_kb,
    allow_external_fetch,
    gc_interval_requests,
    max_requests_per_worker,
    enable_snapshot,
    enable_code_cache,
  })
}

///|
struct V8SsrEngine {
  pool : @pool.Pool[V8Worker]
  release_queue : @aqueue.Queue[@pool.Lease[V8Worker]]
  bg_running : Ref[Bool]
  options : V8PoolOptions
  source : WorkerSource
  warm : V8WarmCache
  external_http_client : &@runtime.HttpClient?
}

///|
fn build_v8_engine(
  source : WorkerSource,
  raw_options : V8PoolOptions,
  external_http_client : &@runtime.HttpClient?,
) -> V8SsrEngine {
  let options = normalize_v8_pool_options(raw_options)
  let warm : V8WarmCache = {
    warmed: false,
    snapshot: None,
    module_caches: Map([]),
  }
  let pool_cfg = @pool.PoolConfig::PoolConfig(
    max_connections=options.pool_size,
    min_idle=options.min_idle,
    acquire_timeout_ms=options.acquire_timeout_ms,
    idle_timeout_ms=0L,
    max_lifetime_ms=0L,
  )
  let pool : @pool.Pool[V8Worker] = @pool.Pool::Pool(
    config=pool_cfg,
    connect=() => {
      match V8Worker::create(source, warm, options) {
        Ok(w) => w
        Err(msg) => raise @codec.DataError::ConnectionFailed(msg)
      }
    },
    close=worker => worker.destroy(),
  )
  let release_queue : @aqueue.Queue[@pool.Lease[V8Worker]] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  {
    pool,
    release_queue,
    bg_running: { val: false, },
    options,
    source,
    warm,
    external_http_client,
  }
}

///|
/// Constructs a `V8SsrEngine` from an in-memory ESM module map (`.mjs`, `.js`,
/// `.ts`, `.mts` — TypeScript files are transparently stripped by `unmbt/v8`
/// with 1:1 stack line alignment).
pub fn V8SsrEngine::from_esm_sources(
  entry_specifier~ : String,
  modules~ : Map[String, String],
  options~ : V8PoolOptions = V8PoolOptions::V8PoolOptions(),
  external_http_client? : &@runtime.HttpClient,
) -> V8SsrEngine {
  let encoded : Map[String, Bytes] = Map([])
  for k, v in modules {
    encoded[k] = @utf8.encode(v)
  }
  build_v8_engine(
    { entry_specifier, modules: encoded, },
    options,
    external_http_client,
  )
}

///|
/// Constructs a `V8SsrEngine` from pre-encoded UTF-8 ESM source bytes (e.g.,
/// statically embedded JS/TS bundles). Process-local V8 Heap Snapshot and ESM
/// Module Code Cache are generated automatically during `on_start` / first use.
pub fn V8SsrEngine::from_embedded_sources(
  entry_specifier~ : String,
  modules~ : Array[(String, Bytes)],
  options~ : V8PoolOptions = V8PoolOptions::V8PoolOptions(),
  external_http_client? : &@runtime.HttpClient,
) -> V8SsrEngine {
  let map : Map[String, Bytes] = Map([])
  for pair in modules {
    map[pair.0] = pair.1
  }
  build_v8_engine(
    { entry_specifier, modules: map, },
    options,
    external_http_client,
  )
}

///|
pub fn V8SsrEngine::pool_stats(self : V8SsrEngine) -> @pool.PoolStats {
  self.pool.stats()
}

///|
async fn V8SsrEngine::drain_release_queue(
  self : V8SsrEngine,
  skip_replenish~ : Bool = false,
) -> Unit noraise {
  while true {
    let next = self.release_queue.try_get() catch { _ => None }
    match next {
      Some(lease) => self.pool.release(lease, skip_replenish~)
      None => break
    }
  }
}

///|
priv struct RenderBudget {
  mut js_cpu_ms : Int64
  mut remaining_fetches : Int32
  mut remaining_bytes : Int64
  mut timer_ticks : Int32
}

///|
fn RenderBudget::new() -> RenderBudget {
  {
    js_cpu_ms: 0L,
    remaining_fetches: @wintertc.MAX_SUBFETCHES_PER_RENDER,
    remaining_bytes: @wintertc.MAX_TOTAL_SUBFETCH_BYTES_PER_RENDER,
    timer_ticks: 0,
  }
}

///|
fn V8Worker::read_strict_string(
  self : V8Worker,
  val : @v8.V8Value,
  field_name : String,
  options : V8PoolOptions,
) -> Result[String, (@ssr.SsrError, Bool)] {
  if !(val.kind() is @v8.V8ValueKind::String) {
    self.tainted_by_error = true
    return Err(
      (
        @ssr.SsrError::ScriptException(
          message="Expected primitive String for WinterTC bridge field '\{field_name}'",
          stack=None,
        ),
        true,
      ),
    )
  }
  let s = val.to_string(self.ctx) catch {
    err => {
      let (ssr_err, _) = self.classify_v8_error(err, options)
      self.tainted_by_error = true
      return Err((ssr_err, true))
    }
  }
  Ok(s)
}

///|
fn V8Worker::read_strict_int32(
  self : V8Worker,
  val : @v8.V8Value,
  field_name : String,
  slice_ms : Int32,
  options : V8PoolOptions,
) -> Result[Int32, (@ssr.SsrError, Bool)] {
  if !(val.kind() is @v8.V8ValueKind::Number) {
    self.tainted_by_error = true
    return Err(
      (
        @ssr.SsrError::ScriptException(
          message="Expected primitive Number for WinterTC bridge field '\{field_name}'",
          stack=None,
        ),
        true,
      ),
    )
  }
  let n = val.to_int32(self.ctx, timeout_ms=slice_ms) catch {
    err => {
      let (ssr_err, _) = self.classify_v8_error(err, options)
      self.tainted_by_error = true
      return Err((ssr_err, true))
    }
  }
  Ok(n)
}

///|
fn V8Worker::take_pending_fetches(
  self : V8Worker,
  slice_ms : Int32,
  options : V8PoolOptions,
) -> Result[Array[@wintertc.PendingJsFetch], (@ssr.SsrError, Bool)] {
  let arr = self.helpers.take_pending_fetches.call(
    self.ctx,
    self.helpers.rt_obj,
    [],
    timeout_ms=slice_ms,
  ) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  defer arr.dispose()
  if !(arr.kind() is @v8.V8ValueKind::Array) {
    self.tainted_by_error = true
    return Err(
      (
        @ssr.SsrError::ScriptException(
          message="WinterTC takePendingFetches did not return an Array",
          stack=None,
        ),
        true,
      ),
    )
  }
  let len = arr.array_length(self.ctx) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  let out : Array[@wintertc.PendingJsFetch] = Array(
    capacity=if len > 0 { len } else { 0 },
  )
  for i in 0..<len {
    let item = arr.get_index(self.ctx, i, timeout_ms=slice_ms) catch {
      err => return Err(self.classify_v8_error(err, options))
    }
    defer item.dispose()
    let id_v = item.get_property(self.ctx, "id", timeout_ms=slice_ms) catch {
      err => return Err(self.classify_v8_error(err, options))
    }
    defer id_v.dispose()
    let meth_v = item.get_property(self.ctx, "method", timeout_ms=slice_ms) catch {
      err => return Err(self.classify_v8_error(err, options))
    }
    defer meth_v.dispose()
    let url_v = item.get_property(self.ctx, "url", timeout_ms=slice_ms) catch {
      err => return Err(self.classify_v8_error(err, options))
    }
    defer url_v.dispose()
    let hdr_v = item.get_property(self.ctx, "headersJson", timeout_ms=slice_ms) catch {
      err => return Err(self.classify_v8_error(err, options))
    }
    defer hdr_v.dispose()
    let body_v = item.get_property(self.ctx, "bodyBytes", timeout_ms=slice_ms) catch {
      err => return Err(self.classify_v8_error(err, options))
    }
    defer body_v.dispose()
    let id = match self.read_strict_int32(id_v, "fetch.id", slice_ms, options) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let meth = match self.read_strict_string(meth_v, "fetch.method", options) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let url = match self.read_strict_string(url_v, "fetch.url", options) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let headers_json = match
      self.read_strict_string(hdr_v, "fetch.headersJson", options) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let body_bytes = body_v.to_bytes(self.ctx) catch {
      err => {
        let (ssr_err, _) = self.classify_v8_error(err, options)
        self.tainted_by_error = true
        return Err((ssr_err, true))
      }
    }
    out.push({ id, meth, url, headers_json, body_bytes, })
  }
  Ok(out)
}

///|
/// Settles each fetch one-by-one while keeping its captured `AsyncLocalStorage`
/// snapshot active during microtask checkpoint draining, then clearing ALS.
fn V8Worker::settle_fetches_with_als(
  self : V8Worker,
  outcomes : Array[@wintertc.SubFetchOutcome],
  options : V8PoolOptions,
  deadline_ms : Int64,
  budget : RenderBudget,
) -> Result[Unit, (@ssr.SsrError, Bool)] {
  for outcome in outcomes {
    let slice_ms = @wintertc.compute_slice_budget(
      options.max_cpu_slice_ms,
      deadline_ms,
    )
    if slice_ms <= 0 {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
          true,
        ),
      )
    }
    let t0 = @async.now()
    let settled_ok : Result[Unit, (@ssr.SsrError, Bool)] = match outcome {
      @wintertc.SubFetchOutcome::Resolved(id~, status~, headers_json~, body~) => {
        let step = fn() -> Unit raise @v8.V8Error {
          let id_v = self.ctx.new_int32(id)
          defer id_v.dispose()
          let st_v = self.ctx.new_int32(status)
          defer st_v.dispose()
          let hdr_v = self.ctx.new_string(headers_json)
          defer hdr_v.dispose()
          let body_v = self.ctx.new_uint8_array(body)
          defer body_v.dispose()
          let res = self.helpers.resolve_fetch.call(
            self.ctx,
            self.helpers.rt_obj,
            [id_v, st_v, hdr_v, body_v],
            timeout_ms=slice_ms,
          )
          res.dispose()
          self.ctx.perform_microtask_checkpoint(timeout_ms=slice_ms)
        }
        try {
          step()
          Ok(())
        } catch {
          err => Err(self.classify_v8_error(err, options))
        }
      }
      @wintertc.SubFetchOutcome::Rejected(id~, message~) => {
        let step = fn() -> Unit raise @v8.V8Error {
          let id_v = self.ctx.new_int32(id)
          defer id_v.dispose()
          let msg_v = self.ctx.new_string(message)
          defer msg_v.dispose()
          let res = self.helpers.reject_fetch.call(
            self.ctx,
            self.helpers.rt_obj,
            [id_v, msg_v],
            timeout_ms=slice_ms,
          )
          res.dispose()
          self.ctx.perform_microtask_checkpoint(timeout_ms=slice_ms)
        }
        try {
          step()
          Ok(())
        } catch {
          err => Err(self.classify_v8_error(err, options))
        }
      }
      @wintertc.SubFetchOutcome::FatalError(_) => Ok(())
    }
    budget.js_cpu_ms = budget.js_cpu_ms + (@async.now() - t0)
    self.clear_als(slice_ms)
    match settled_ok {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    if self.tainted_by_termination {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
          true,
        ),
      )
    }
    if self.tainted_by_oom {
      return Err(
        (
          @ssr.SsrError::MemoryLimitExceeded(
            limit_bytes=options.max_heap_mb.to_int64() * 1_048_576L,
          ),
          true,
        ),
      )
    }
    if self.tainted_by_error {
      return Err(
        (
          @ssr.SsrError::ScriptException(
            message="V8 internal runtime bridge error during ALS cleanup",
            stack=None,
          ),
          true,
        ),
      )
    }
    if budget.js_cpu_ms >= options.max_cpu_slice_ms.to_int64() * 2L {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
          true,
        ),
      )
    }
  }
  Ok(())
}

///|
fn V8Worker::drain_microtasks(
  self : V8Worker,
  slice_ms : Int32,
  options : V8PoolOptions,
) -> Result[Unit, (@ssr.SsrError, Bool)] {
  self.ctx.perform_microtask_checkpoint(timeout_ms=slice_ms) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  Ok(())
}

///|
fn V8Worker::next_timer_delay(
  self : V8Worker,
  slice_ms : Int32,
  options : V8PoolOptions,
) -> Result[Int32, (@ssr.SsrError, Bool)] {
  let v = self.helpers.next_timer_delay_ms.call(
    self.ctx,
    self.helpers.rt_obj,
    [],
    timeout_ms=slice_ms,
  ) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  defer v.dispose()
  self.read_strict_int32(v, "nextTimerDelayMs", slice_ms, options)
}

///|
/// Fires ONE due timer while keeping its captured ALS snapshot active during
/// immediate microtask draining, then clears ALS.
fn V8Worker::fire_one_due_timer_with_als(
  self : V8Worker,
  slice_ms : Int32,
  options : V8PoolOptions,
) -> Result[Bool, (@ssr.SsrError, Bool)] {
  let step = fn() -> Bool raise @v8.V8Error {
    let v = self.helpers.fire_one_due_timer.call(
      self.ctx,
      self.helpers.rt_obj,
      [],
      timeout_ms=slice_ms,
    )
    defer v.dispose()
    if !(v.kind() is @v8.V8ValueKind::Boolean) {
      raise @v8.V8Error::RuntimeError(
        message="fireOneDueTimer did not return a Boolean",
        stack="",
        line=-1,
        column=-1,
      )
    }
    let fired = v.to_bool(self.ctx)
    if fired {
      self.ctx.perform_microtask_checkpoint(timeout_ms=slice_ms)
    }
    fired
  }
  let res : Result[Bool, (@ssr.SsrError, Bool)] = Ok(step()) catch {
    err => Err(self.classify_v8_error(err, options))
  }
  self.clear_als(slice_ms)
  match res {
    Err(e) => Err(e)
    Ok(fired) =>
      if self.tainted_by_termination {
        Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
            true,
          ),
        )
      } else if self.tainted_by_oom {
        Err(
          (
            @ssr.SsrError::MemoryLimitExceeded(
              limit_bytes=options.max_heap_mb.to_int64() * 1_048_576L,
            ),
            true,
          ),
        )
      } else if self.tainted_by_error {
        Err(
          (
            @ssr.SsrError::ScriptException(
              message="V8 internal runtime bridge error during timer ALS cleanup",
              stack=None,
            ),
            true,
          ),
        )
      } else {
        Ok(fired)
      }
  }
}

///|
fn V8Worker::poll_promise_settled(
  self : V8Worker,
  promise_val : @v8.V8Value,
  slice_ms : Int32,
  options : V8PoolOptions,
) -> Result[@v8.V8Value?, (@ssr.SsrError, Bool)] {
  let state = promise_val.promise_state(self.ctx) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  match state {
    @v8.PromiseState::Fulfilled => {
      let v = promise_val.promise_result(self.ctx, timeout_ms=slice_ms) catch {
        err => return Err(self.classify_v8_error(err, options))
      }
      Ok(Some(v))
    }
    @v8.PromiseState::Rejected => {
      let _ = promise_val.promise_result(self.ctx, timeout_ms=slice_ms) catch {
        err => return Err(self.classify_v8_error(err, options))
      }
      Err(
        (
          @ssr.SsrError::ScriptException(
            message="SSR Promise rejected",
            stack=None,
          ),
          false,
        ),
      )
    }
    @v8.PromiseState::Pending => Ok(None)
    @v8.PromiseState::NotPromise =>
      Err(
        (
          @ssr.SsrError::ScriptException(
            message="Expected Promise from WinterTC runtime bridge",
            stack=None,
          ),
          true,
        ),
      )
  }
}

///|
async fn sleep_or_cancel(
  delay_ms : Int32,
  is_cancelled : () -> Bool,
  cancel_cond : @async.Cond?,
) -> Unit noraise {
  if delay_ms <= 0 || is_cancelled() {
    return
  }
  match cancel_cond {
    Some(cond) =>
      ignore(
        @async.with_timeout_opt(delay_ms, () => {
          while !is_cancelled() {
            cond.wait()
          }
        }) catch {
          _ => None
        },
      )
    None => @async.sleep(delay_ms)
  }
}

///|
/// Pumps V8 microtasks, concurrent `fetch()` fan-outs (`@async.with_task_group`),
/// and host-driven `setTimeout` timers until `promise_val` settles, `is_cancelled()`
/// fires, or wall/CPU timeout expires.
async fn pump_promise_until_settled(
  worker : V8Worker,
  promise_val : @v8.V8Value,
  ssr_ctx : @ssr.SsrRenderContext,
  options : V8PoolOptions,
  external_client : &@runtime.HttpClient?,
  deadline_ms : Int64,
  budget : RenderBudget,
  is_cancelled~ : () -> Bool = () => false,
  cancel_cond~ : @async.Cond? = None,
) -> Result[@v8.V8Value, (@ssr.SsrError, Bool)] noraise {
  let max_cumulative_cpu_ms = options.max_cpu_slice_ms.to_int64() * 2L

  while true {
    if is_cancelled() {
      return Err(
        (
          @ssr.SsrError::ScriptException(
            message="SSR render cancelled",
            stack=None,
          ),
          true,
        ),
      )
    }
    let slice_ms = @wintertc.compute_slice_budget(
      options.max_cpu_slice_ms,
      deadline_ms,
    )
    if slice_ms <= 0 {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
          true,
        ),
      )
    }

    // 1. Drain V8 microtask queue within CPU slice
    let t_drain = @async.now()
    match worker.drain_microtasks(slice_ms, options) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    budget.js_cpu_ms = budget.js_cpu_ms + (@async.now() - t_drain)
    if budget.js_cpu_ms >= max_cumulative_cpu_ms {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
          true,
        ),
      )
    }

    // 2. Return immediately once target Promise has settled (preserves instant
    //    streaming TTFB for React 19 <Suspense> shells while background fetches run)
    match worker.poll_promise_settled(promise_val, slice_ms, options) {
      Ok(Some(v)) => return Ok(v)
      Ok(None) => ()
      Err(e) => return Err(e)
    }

    // 3. Fire a bounded burst of already-due (0ms) macrotask timers BEFORE awaiting slow fetch() I/O
    let mut immediate_burst : Int32 = 0
    while immediate_burst < 4 {
      let burst_slice = @wintertc.compute_slice_budget(
        options.max_cpu_slice_ms,
        deadline_ms,
      )
      if burst_slice <= 0 {
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
            true,
          ),
        )
      }
      let next_d = match worker.next_timer_delay(burst_slice, options) {
        Ok(d) => d
        Err(e) => return Err(e)
      }
      if next_d != 0 {
        break
      }
      immediate_burst = immediate_burst + 1
      budget.timer_ticks = budget.timer_ticks + 1
      if budget.timer_ticks > @wintertc.MAX_TIMER_TICKS_PER_RENDER {
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
            true,
          ),
        )
      }
      @async.pause()
      if is_cancelled() {
        return Err(
          (
            @ssr.SsrError::ScriptException(
              message="SSR render cancelled",
              stack=None,
            ),
            true,
          ),
        )
      }
      let fire_slice = @wintertc.compute_slice_budget(
        options.max_cpu_slice_ms,
        deadline_ms,
      )
      if fire_slice <= 0 {
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
            true,
          ),
        )
      }
      let t_fire = @async.now()
      match worker.fire_one_due_timer_with_als(fire_slice, options) {
        Ok(fired) => {
          budget.js_cpu_ms = budget.js_cpu_ms + (@async.now() - t_fire)
          if budget.js_cpu_ms >= max_cumulative_cpu_ms {
            return Err(
              (
                @ssr.SsrError::RenderTimeout(
                  timeout_ms=options.max_cpu_slice_ms,
                ),
                true,
              ),
            )
          }
          if !fired {
            break
          }
        }
        Err(e) => return Err(e)
      }
      match worker.poll_promise_settled(promise_val, fire_slice, options) {
        Ok(Some(v)) => return Ok(v)
        Ok(None) => ()
        Err(e) => return Err(e)
      }
    }

    // 4. Drain & concurrently execute all queued JS fetch() calls
    let pending = match worker.take_pending_fetches(slice_ms, options) {
      Ok(list) => list
      Err(e) => return Err(e)
    }
    if !pending.is_empty() {
      let rem_ms = deadline_ms - @async.now()
      if rem_ms <= 0L {
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
            true,
          ),
        )
      }
      let wait_budget = if rem_ms > 2147483647L {
        2147483647
      } else {
        rem_ms.to_int()
      }
      let fetch_opt = @async.with_timeout_opt(wait_budget, () => {
        match cancel_cond {
          None =>
            @wintertc.execute_fetches_concurrently(
              pending,
              ssr_ctx,
              allow_external_fetch=options.allow_external_fetch,
              external_client,
              budget.remaining_fetches,
              budget.remaining_bytes,
              engine_label="V8",
            )
          Some(cond) => {
            let result_ref : Ref[
              (Array[@wintertc.SubFetchOutcome], Int32, Int64)?,
            ] = { val: None, }
            @async.with_task_group(group => {
              let work = group.spawn(() => {
                result_ref.val = Some(
                  @wintertc.execute_fetches_concurrently(
                    pending,
                    ssr_ctx,
                    allow_external_fetch=options.allow_external_fetch,
                    external_client,
                    budget.remaining_fetches,
                    budget.remaining_bytes,
                    engine_label="V8",
                  ),
                )
              })
              group.spawn_bg(no_wait=true, () => {
                while !is_cancelled() {
                  cond.wait()
                }
                work.cancel()
              })
              ignore(work.wait())
            }) catch {
              _ => ()
            }
            match result_ref.val {
              Some(triple) => triple
              None => ([], 0, 0L)
            }
          }
        }
      }) catch {
        _ => None
      }
      if is_cancelled() {
        return Err(
          (
            @ssr.SsrError::ScriptException(
              message="SSR render cancelled",
              stack=None,
            ),
            true,
          ),
        )
      }
      let (outcomes, used_count, used_bytes) = match fetch_opt {
        Some(triple) => triple
        None =>
          return Err(
            (
              @ssr.SsrError::RenderTimeout(
                timeout_ms=options.max_render_wall_ms,
              ),
              true,
            ),
          )
      }
      budget.remaining_fetches = budget.remaining_fetches - used_count
      budget.remaining_bytes = budget.remaining_bytes - used_bytes
      for outcome in outcomes {
        match outcome {
          @wintertc.SubFetchOutcome::FatalError(ssr_err) =>
            return Err((ssr_err, true))
          _ => ()
        }
      }
      match
        worker.settle_fetches_with_als(outcomes, options, deadline_ms, budget) {
        Ok(_) => continue
        Err(e) => return Err(e)
      }
    }

    // 5. Advance host-driven timers (always yielding cooperatively)
    let timer_slice = @wintertc.compute_slice_budget(
      options.max_cpu_slice_ms,
      deadline_ms,
    )
    if timer_slice <= 0 {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
          true,
        ),
      )
    }
    let delay = match worker.next_timer_delay(timer_slice, options) {
      Ok(d) => d
      Err(e) => return Err(e)
    }
    if delay >= 0 {
      budget.timer_ticks = budget.timer_ticks + 1
      if budget.timer_ticks > @wintertc.MAX_TIMER_TICKS_PER_RENDER {
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
            true,
          ),
        )
      }
      let rem_ms = deadline_ms - @async.now()
      if rem_ms <= 0L {
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
            true,
          ),
        )
      }
      let rem_i32 = if rem_ms > 2147483647L {
        2147483647
      } else {
        rem_ms.to_int()
      }
      if delay > rem_i32 {
        sleep_or_cancel(rem_i32, is_cancelled, cancel_cond)
        if is_cancelled() {
          return Err(
            (
              @ssr.SsrError::ScriptException(
                message="SSR render cancelled",
                stack=None,
              ),
              true,
            ),
          )
        }
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
            true,
          ),
        )
      }
      if delay > 0 {
        sleep_or_cancel(delay, is_cancelled, cancel_cond)
      } else {
        @async.pause()
      }
      if is_cancelled() {
        return Err(
          (
            @ssr.SsrError::ScriptException(
              message="SSR render cancelled",
              stack=None,
            ),
            true,
          ),
        )
      }
      let fire_slice = @wintertc.compute_slice_budget(
        options.max_cpu_slice_ms,
        deadline_ms,
      )
      if fire_slice <= 0 {
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
            true,
          ),
        )
      }
      let t_fire = @async.now()
      match worker.fire_one_due_timer_with_als(fire_slice, options) {
        Ok(_) => {
          budget.js_cpu_ms = budget.js_cpu_ms + (@async.now() - t_fire)
          if budget.js_cpu_ms >= max_cumulative_cpu_ms {
            return Err(
              (
                @ssr.SsrError::RenderTimeout(
                  timeout_ms=options.max_cpu_slice_ms,
                ),
                true,
              ),
            )
          }
          continue
        }
        Err(e) => return Err(e)
      }
    }

    return Err(
      (
        @ssr.SsrError::ScriptException(
          message="SSR fetch() returned a Promise that never settled",
          stack=None,
        ),
        true,
      ),
    )
  }
  Err(
    (@ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms), true),
  )
}

///|
priv enum InspectedV8Response {
  Empty(status~ : Int32, headers_json~ : String)
  Buffered(status~ : Int32, headers_json~ : String, body~ : Bytes)
  Streaming(status~ : Int32, headers_json~ : String, reader~ : @v8.V8Value)
}

///|
fn V8Worker::inspect_js_response(
  self : V8Worker,
  resp_val : @v8.V8Value,
  slice_ms : Int32,
  options : V8PoolOptions,
) -> Result[InspectedV8Response, (@ssr.SsrError, Bool)] {
  let info = self.helpers.inspect_response.call(
    self.ctx,
    self.helpers.rt_obj,
    [resp_val],
    timeout_ms=slice_ms,
  ) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  defer info.dispose()
  let kind_v = info.get_property(self.ctx, "kind", timeout_ms=slice_ms) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  defer kind_v.dispose()
  let status_v = info.get_property(self.ctx, "status", timeout_ms=slice_ms) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  defer status_v.dispose()
  let hdr_v = info.get_property(self.ctx, "headersJson", timeout_ms=slice_ms) catch {
    err => return Err(self.classify_v8_error(err, options))
  }
  defer hdr_v.dispose()
  let kind = match self.read_strict_string(kind_v, "response.kind", options) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let raw_status = match
    self.read_strict_int32(status_v, "response.status", slice_ms, options) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let status = if raw_status < 100 || raw_status > 599 {
    200
  } else {
    raw_status
  }
  let headers_json = match
    self.read_strict_string(hdr_v, "response.headersJson", options) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  match kind {
    "empty" => Ok(InspectedV8Response::Empty(status~, headers_json~))
    "bytes" => {
      let body_v = info.get_property(self.ctx, "bodyBytes", timeout_ms=slice_ms) catch {
        err => return Err(self.classify_v8_error(err, options))
      }
      defer body_v.dispose()
      let body = body_v.to_bytes(self.ctx) catch {
        err => {
          let (ssr_err, _) = self.classify_v8_error(err, options)
          self.tainted_by_error = true
          return Err((ssr_err, true))
        }
      }
      Ok(InspectedV8Response::Buffered(status~, headers_json~, body~))
    }
    "stream" => {
      let reader = info.get_property(self.ctx, "reader", timeout_ms=slice_ms) catch {
        err => return Err(self.classify_v8_error(err, options))
      }
      if !(reader.kind() is @v8.V8ValueKind::Object) {
        reader.dispose()
        self.tainted_by_error = true
        return Err(
          (
            @ssr.SsrError::ScriptException(
              message="Streaming Response did not provide a valid ReadableStreamDefaultReader",
              stack=None,
            ),
            true,
          ),
        )
      }
      Ok(InspectedV8Response::Streaming(status~, headers_json~, reader~))
    }
    _ => {
      self.tainted_by_error = true
      Err(
        (
          @ssr.SsrError::ScriptException(
            message="Unexpected inspected Response kind: \{kind}",
            stack=None,
          ),
          true,
        ),
      )
    }
  }
}

///|
fn V8SsrEngine::build_streaming_body(
  self : V8SsrEngine,
  lease : @pool.Lease[V8Worker],
  req_id : Int32,
  reader : @v8.V8Value,
  ssr_ctx : @ssr.SsrRenderContext,
  deadline_ms : Int64,
  budget : RenderBudget,
) -> @http.Body {
  let released : Ref[Bool] = { val: false, }
  let in_next_chunk : Ref[Bool] = { val: false, }
  let cancel_requested : Ref[Bool] = { val: false, }
  let cancel_cond = @async.Cond::Cond()
  let active_reader : Ref[@v8.V8Value?] = { val: Some(reader), }
  let cancel_reason_ref : Ref[String] = { val: "Client disconnected", }

  let enqueue_tainted_sync : () -> Unit = () => {
    if released.val {
      return
    }
    released.val = true
    let worker = lease.conn()
    let r_opt = active_reader.val
    active_reader.val = None
    worker.abort_request_and_cancel_reader(req_id, r_opt, cancel_reason_ref.val)
    // Eagerly dispose V8 native resources synchronously (idempotent) so native
    // heap memory is deterministically freed even if on_stop() already exited.
    worker.destroy()
    lease.mark_tainted()
    ignore(self.release_queue.try_put(lease) catch { _ => false })
    if !self.bg_running.val {
      ssr_ctx.app_ctx.exec_ctx().wait_until(() => self.drain_release_queue())
    }
  }

  let release_async = async fn(taint : Bool) -> Unit noraise {
    if released.val {
      return
    }
    released.val = true
    let worker = lease.conn()
    let r_opt = active_reader.val
    active_reader.val = None
    let mut must_taint = taint ||
      cancel_requested.val ||
      worker.tainted_by_termination ||
      worker.tainted_by_oom ||
      worker.tainted_by_error
    if must_taint {
      worker.abort_request_and_cancel_reader(
        req_id,
        r_opt,
        cancel_reason_ref.val,
      )
    } else {
      match r_opt {
        Some(r) => r.dispose()
        None => ()
      }
      if !worker.reset_request_state(req_id) ||
        !worker.finish_request_maintenance(self.options) {
        must_taint = true
      }
    }
    if must_taint {
      lease.mark_tainted()
    }
    self.pool.release(lease)
  }

  let on_sync_cleanup : () -> Unit = () => {
    if released.val {
      return
    }
    cancel_requested.val = true
    cancel_cond.broadcast()
    if in_next_chunk.val {
      return
    }
    enqueue_tainted_sync()
  }

  let raw_stream = @http.ByteStream::ByteStream(
    next_chunk=async fn() -> Bytes? {
      if released.val {
        return None
      }
      if cancel_requested.val {
        release_async(true)
        return None
      }
      let reader_val = match active_reader.val {
        Some(r) => r
        None => {
          release_async(false)
          return None
        }
      }
      let worker = lease.conn()
      let slice_ms = @wintertc.compute_slice_budget(
        self.options.max_cpu_slice_ms,
        deadline_ms,
      )
      if slice_ms <= 0 {
        cancel_reason_ref.val = "SSR stream timed out"
        release_async(true)
        raise @http.StreamError::StreamReadError(
          "SSR stream exceeded max_render_wall_ms",
        )
      }
      in_next_chunk.val = true
      let mut normal_exit = false
      defer {
        in_next_chunk.val = false
        if !normal_exit && !released.val {
          enqueue_tainted_sync()
        }
      }

      let chunk_outcome : Result[Bytes?, String] = {
        let read_promise_res : Result[@v8.V8Value, (@ssr.SsrError, Bool)] = Ok(
          worker.helpers.read_stream_chunk.call(
            worker.ctx,
            worker.helpers.rt_obj,
            [reader_val],
            timeout_ms=slice_ms,
          ),
        ) catch {
          err => Err(worker.classify_v8_error(err, self.options))
        }
        match read_promise_res {
          Err((err, _)) =>
            Err("SSR stream read failed: \{@debug.to_string(err)}")
          Ok(read_promise) => {
            defer read_promise.dispose()
            let chunk_res = pump_promise_until_settled(
              worker,
              read_promise,
              ssr_ctx,
              self.options,
              self.external_http_client,
              deadline_ms,
              budget,
              is_cancelled=() => cancel_requested.val,
              cancel_cond=Some(cancel_cond),
            )
            match chunk_res {
              Err((err, _)) => Err("SSR stream error: \{@debug.to_string(err)}")
              Ok(res_obj) => {
                defer res_obj.dispose()
                let prop_slice = @wintertc.compute_slice_budget(
                  self.options.max_cpu_slice_ms,
                  deadline_ms,
                )
                if prop_slice <= 0 {
                  Err("SSR stream exceeded max_render_wall_ms")
                } else {
                  let done_v_res : Result[@v8.V8Value, (@ssr.SsrError, Bool)] = Ok(
                    res_obj.get_property(
                      worker.ctx,
                      "done",
                      timeout_ms=prop_slice,
                    ),
                  ) catch {
                    err => Err(worker.classify_v8_error(err, self.options))
                  }
                  match done_v_res {
                    Err((err, _)) =>
                      Err(
                        "SSR stream chunk state error: \{@debug.to_string(err)}",
                      )
                    Ok(done_v) => {
                      defer done_v.dispose()
                      if !(done_v.kind() is @v8.V8ValueKind::Boolean) {
                        worker.tainted_by_error = true
                        Err("SSR stream chunk `done` field is not a Boolean")
                      } else {
                        let is_done_res : Result[Bool, (@ssr.SsrError, Bool)] = Ok(
                          done_v.to_bool(worker.ctx),
                        ) catch {
                          err =>
                            Err(worker.classify_v8_error(err, self.options))
                        }
                        match is_done_res {
                          Err((err, _)) =>
                            Err(
                              "SSR stream chunk done decode error: \{@debug.to_string(err)}",
                            )
                          Ok(true) => Ok(None)
                          Ok(false) => {
                            let val_v_res : Result[
                              @v8.V8Value,
                              (@ssr.SsrError, Bool),
                            ] = Ok(
                              res_obj.get_property(
                                worker.ctx,
                                "value",
                                timeout_ms=prop_slice,
                              ),
                            ) catch {
                              err =>
                                Err(worker.classify_v8_error(err, self.options))
                            }
                            match val_v_res {
                              Err((err, _)) =>
                                Err(
                                  "SSR stream chunk value error: \{@debug.to_string(err)}",
                                )
                              Ok(val_v) => {
                                defer val_v.dispose()
                                let bytes_res : Result[
                                  Bytes,
                                  (@ssr.SsrError, Bool),
                                ] = Ok(val_v.to_bytes(worker.ctx)) catch {
                                  err =>
                                    Err(
                                      worker.classify_v8_error(
                                        err,
                                        self.options,
                                      ),
                                    )
                                }
                                match bytes_res {
                                  Ok(bytes) => Ok(Some(bytes))
                                  Err((err, _)) =>
                                    Err(
                                      "SSR stream chunk decode failed: \{@debug.to_string(err)}",
                                    )
                                }
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }

      in_next_chunk.val = false
      normal_exit = true
      if cancel_requested.val {
        release_async(true)
        return None
      }
      match chunk_outcome {
        Ok(Some(bytes)) => Some(bytes)
        Ok(None) => {
          release_async(false)
          None
        }
        Err(msg) => {
          cancel_reason_ref.val = msg
          release_async(true)
          raise @http.StreamError::StreamReadError(msg)
        }
      }
    },
    cancel=reason => cancel_reason_ref.val = reason,
  )

  @http.Body::stream_with_cleanup(raw_stream, on_sync_cleanup)
}

///|
pub impl @ssr.SsrEngine for V8SsrEngine with fn engine_name(_self) -> String {
  "v8"
}

///|
pub impl @ssr.SsrEngine for V8SsrEngine with fn render(self, req, ctx) -> @http.Response raise @ssr.SsrError {
  self.drain_release_queue()

  // Read inbound request body BEFORE acquiring an exclusive V8 worker lease
  // so slow-dripping POST clients cannot exhaust the worker pool (Slowloris defense).
  let req_body_bytes = if req.meth is @http.Method::Get ||
    req.meth is @http.Method::Head {
    b""
  } else {
    req.body.read_all_bytes(max_bytes=@wintertc.MAX_INBOUND_BODY_BYTES) catch {
      _ =>
        raise @ssr.SsrError::ScriptException(
          message="failed to read inbound request body for V8 SSR",
          stack=None,
        )
    }
  }

  let deadline_ms = @async.now() + self.options.max_render_wall_ms.to_int64()
  let lease = self.pool.acquire() catch {
    err =>
      match err {
        @codec.DataError::PoolExhausted(timeout_ms~) =>
          raise @ssr.SsrError::EngineUnavailable(
            "V8 worker pool exhausted after \{timeout_ms}ms",
          )
        other =>
          raise @ssr.SsrError::ScriptException(
            message="V8 worker initialization failed: \{@debug.to_string(other)}",
            stack=None,
          )
      }
  }

  let mut handed_to_stream = false
  let mut req_id : Int32 = 0
  defer (if !handed_to_stream {
    let worker = lease.conn()
    let was_cancelled = @async.is_being_cancelled()
    if was_cancelled {
      worker.abort_request_and_cancel_reader(req_id, None, "Request cancelled")
      lease.mark_tainted()
    } else if !lease.is_tainted() {
      if !worker.reset_request_state(req_id) ||
        !worker.finish_request_maintenance(self.options) {
        lease.mark_tainted()
      }
    }
    @async.protect_from_cancel(() => {
      self.pool.release(lease, skip_replenish=was_cancelled)
    }) catch {
      _ => ()
    }
  })

  let worker = lease.conn()
  req_id = worker.next_req_id
  worker.next_req_id = worker.next_req_id + 1

  let req_url = @wintertc.build_js_request_url(req)
  let req_headers_json = @wintertc.headers_to_json(req.headers)
  let slice_ms = @wintertc.compute_slice_budget(
    self.options.max_cpu_slice_ms,
    deadline_ms,
  )
  if slice_ms <= 0 {
    lease.mark_tainted()
    raise @ssr.SsrError::RenderTimeout(
      timeout_ms=self.options.max_render_wall_ms,
    )
  }

  let invoke_res : Result[@v8.V8Value, (@ssr.SsrError, Bool)] = {
    let step = fn() -> @v8.V8Value raise @v8.V8Error {
      let meth_v = worker.ctx.new_string(req.meth.as_str())
      defer meth_v.dispose()
      let url_v = worker.ctx.new_string(req_url)
      defer url_v.dispose()
      let hdr_v = worker.ctx.new_string(req_headers_json)
      defer hdr_v.dispose()
      let body_v = worker.ctx.new_uint8_array(req_body_bytes)
      defer body_v.dispose()
      let id_v = worker.ctx.new_int32(req_id)
      defer id_v.dispose()
      let env_v = worker.ctx.new_string("{}")
      defer env_v.dispose()
      worker.helpers.invoke_fetch.call(
        worker.ctx,
        worker.helpers.rt_obj,
        [
          worker.entry_fetch,
          worker.entry_this,
          meth_v,
          url_v,
          hdr_v,
          body_v,
          id_v,
          env_v,
        ],
        timeout_ms=slice_ms,
      )
    }
    Ok(step()) catch {
      err => Err(worker.classify_v8_error(err, self.options))
    }
  }
  let fetch_promise = match invoke_res {
    Ok(p) => p
    Err((err, _)) => {
      lease.mark_tainted()
      raise err
    }
  }
  defer fetch_promise.dispose()

  let budget = RenderBudget::new()
  let settled = pump_promise_until_settled(
    worker,
    fetch_promise,
    ctx,
    self.options,
    self.external_http_client,
    deadline_ms,
    budget,
  )
  let resp_val = match settled {
    Ok(v) => v
    Err((err, should_taint)) => {
      if should_taint {
        lease.mark_tainted()
      }
      raise err
    }
  }
  defer resp_val.dispose()

  let inspect_slice = @wintertc.compute_slice_budget(
    self.options.max_cpu_slice_ms,
    deadline_ms,
  )
  if inspect_slice <= 0 {
    lease.mark_tainted()
    raise @ssr.SsrError::RenderTimeout(
      timeout_ms=self.options.max_render_wall_ms,
    )
  }

  match worker.inspect_js_response(resp_val, inspect_slice, self.options) {
    Err((err, should_taint)) => {
      if should_taint {
        lease.mark_tainted()
      }
      raise err
    }
    Ok(InspectedV8Response::Empty(status~, headers_json~)) => {
      let (headers, cookies) = @wintertc.parse_js_response_headers(headers_json)
      @http.Response::Response(
        status~,
        headers~,
        cookies~,
        body=@http.Body::Empty,
      )
    }
    Ok(InspectedV8Response::Buffered(status~, headers_json~, body~)) => {
      let (headers, cookies) = @wintertc.parse_js_response_headers(headers_json)
      @http.Response::Response(
        status~,
        headers~,
        cookies~,
        body=@http.Body::Bytes(body),
      )
    }
    Ok(InspectedV8Response::Streaming(status~, headers_json~, reader~)) => {
      let (headers, cookies) = @wintertc.parse_js_response_headers(headers_json)
      let body = self.build_streaming_body(
        lease, req_id, reader, ctx, deadline_ms, budget,
      )
      handed_to_stream = true
      @http.Response::Response(status~, headers~, cookies~, body~)
    }
  }
}

///|
pub extend V8SsrEngine with @ssr.SsrEngine::{engine_name, render}

///|
pub impl @runtime.Lifecycle for V8SsrEngine with fn lifecycle_name(_self) -> String {
  "v8-ssr-engine"
}

///|
pub impl @runtime.Lifecycle for V8SsrEngine with fn on_start(self) -> Unit {
  match self.warm.ensure_warmed(self.source, self.options) {
    Ok(_) => ()
    Err(msg) => raise @codec.DataError::ConnectionFailed(msg)
  }
  self.pool.warm_up()
}

///|
pub impl @runtime.Lifecycle for V8SsrEngine with fn on_stop(self) -> Unit {
  self.drain_release_queue(skip_replenish=true)
  self.pool.close()
}

///|
pub impl @runtime.Lifecycle for V8SsrEngine with fn run_background(self) -> Unit {
  self.bg_running.val = true
  defer {
    self.bg_running.val = false
    @async.protect_from_cancel(() => {
      self.drain_release_queue(skip_replenish=true)
    }) catch {
      _ => ()
    }
  }
  @async.with_task_group(group => {
    self.pool.start_background(group)
    while true {
      let lease = self.release_queue.get() catch { _ => break }
      self.pool.release(lease)
    }
  }) catch {
    _ => ()
  }
}

///|
pub extend V8SsrEngine with @runtime.Lifecycle::{
  lifecycle_name,
  on_start,
  on_stop,
  run_background,
}

///|
pub impl @runtime.HealthCheck for V8SsrEngine with fn check_name(_self) -> String {
  "v8-ssr-engine"
}

///|
pub impl @runtime.HealthCheck for V8SsrEngine with fn check(self) -> @runtime.HealthStatus {
  let start_ms = @async.now()
  self.drain_release_queue()
  let st = self.pool.stats()
  let elapsed_micros = (@async.now() - start_ms) * 1000L
  {
    name: "v8-ssr-engine",
    ok: !st.closed,
    detail: Some(
      "total=\{st.total}, idle=\{st.idle}, in_use=\{st.in_use}, closed=\{st.closed}",
    ),
    elapsed_micros,
  }
}

///|
pub extend V8SsrEngine with @runtime.HealthCheck::{check_name, check}

///|
/// Builds an `@ssr.SsrBundle` pre-wired with this engine's `SsrEngine`,
/// `Lifecycle` (WinterTC Snapshot / ESM Code Cache warm-up, pool warm-up,
/// background drain, graceful shutdown), and `HealthCheck` (`/readyz`).
pub fn V8SsrEngine::ssr_bundle(
  self : V8SsrEngine,
  assets? : &@static.AssetSource,
  kv? : &@runtime.KvStore,
  options~ : @ssr.SsrOptions = @ssr.SsrOptions::SsrOptions(),
) -> @ssr.SsrBundle {
  @ssr.SsrBundle::SsrBundle(
    engine=self as &@ssr.SsrEngine,
    assets?,
    kv?,
    lifecycle=self as &@runtime.Lifecycle,
    health_check=self as &@runtime.HealthCheck,
    options~,
  )
}
