///|
const MAX_SUBFETCH_BODY_BYTES : Int64 = 16_777_216L

///|
const MAX_TOTAL_SUBFETCH_BYTES_PER_RENDER : Int64 = 16_777_216L

///|
const MAX_SUBFETCHES_PER_BATCH : Int32 = 32

///|
const MAX_SUBFETCHES_PER_RENDER : Int32 = 128

///|
const MAX_TIMER_TICKS_PER_RENDER : Int32 = 256

///|
const MAX_INBOUND_BODY_BYTES : Int64 = 4_194_304L

///|
const INTERNAL_ORIGIN : String = "http://ciallo.internal"

///|
#derive(Debug, Eq)
pub(all) struct QjsPoolOptions {
  pool_size : Int32
  min_idle : Int32
  acquire_timeout_ms : Int32
  max_cpu_slice_ms : Int32
  max_render_wall_ms : Int32
  max_memory_bytes : Int64
  max_stack_bytes : Int64
  allow_external_fetch : Bool
  gc_interval_requests : Int32
  max_requests_per_worker : Int32
}

///|
pub extend QjsPoolOptions with Debug::{to_repr}

///|
fn normalize_pool_options(opts : QjsPoolOptions) -> QjsPoolOptions {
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
    max_memory_bytes: if opts.max_memory_bytes < 1_048_576L {
      1_048_576L
    } else {
      opts.max_memory_bytes
    },
    max_stack_bytes: if opts.max_stack_bytes < 262_144L {
      262_144L
    } else {
      opts.max_stack_bytes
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
  }
}

///|
pub fn QjsPoolOptions::QjsPoolOptions(
  pool_size~ : Int32 = 4,
  min_idle~ : Int32 = 1,
  acquire_timeout_ms~ : Int32 = 2000,
  max_cpu_slice_ms~ : Int32 = 500,
  max_render_wall_ms~ : Int32 = 5000,
  max_memory_bytes~ : Int64 = 67_108_864L,
  max_stack_bytes~ : Int64 = 1_048_576L,
  allow_external_fetch~ : Bool = false,
  gc_interval_requests~ : Int32 = 32,
  max_requests_per_worker~ : Int32 = 1000,
) -> QjsPoolOptions {
  normalize_pool_options({
    pool_size,
    min_idle,
    acquire_timeout_ms,
    max_cpu_slice_ms,
    max_render_wall_ms,
    max_memory_bytes,
    max_stack_bytes,
    allow_external_fetch,
    gc_interval_requests,
    max_requests_per_worker,
  })
}

///|
pub(all) struct EmbeddedModuleEntry {
  specifier : String
  bytecode : Bytes
}

///|
pub(all) struct EmbeddedQjsBundle {
  entry_specifier : String
  modules : Array[EmbeddedModuleEntry]
}

///|
/// Compiles an in-memory ESM module map into a precompiled `EmbeddedQjsBundle`
/// whose bytecode entries can be mounted zero-copy (`rom_data=true`) across
/// multiple QuickJS workers via `QjsSsrEngine::from_embedded`.
pub fn compile_esm_bundle(
  entry_specifier~ : String,
  modules~ : Map[String, String],
) -> EmbeddedQjsBundle raise @ssr.SsrError {
  let resolved_entry = if modules.contains(entry_specifier) {
    entry_specifier
  } else if entry_specifier.has_prefix("/") &&
    modules.contains(entry_specifier[1:].to_owned()) {
    entry_specifier[1:].to_owned()
  } else if !entry_specifier.has_prefix("/") &&
    modules.contains("/\{entry_specifier}") {
    "/\{entry_specifier}"
  } else {
    raise @ssr.SsrError::EngineUnavailable(
      "entry specifier '\{entry_specifier}' not found in modules",
    )
  }
  let keys : Array[String] = []
  for k, _ in modules {
    keys.push(k)
  }
  keys.sort()
  let entries : Array[EmbeddedModuleEntry] = []
  for spec in keys {
    let code = modules[spec]
    let bc = match compile_module_bytecode_standalone(code, spec) {
      Ok(bytes) => bytes
      Err(msg) => raise @ssr.SsrError::ScriptException(message=msg, stack=None)
    }
    entries.push({ specifier: spec, bytecode: bc, })
  }
  { entry_specifier: resolved_entry, modules: entries, }
}

///|
pub struct QjsSsrEngine {
  priv pool : @pool.Pool[QjsWorker]
  priv release_queue : @aqueue.Queue[@pool.Lease[QjsWorker]]
  priv bg_running : Ref[Bool]
  priv options : QjsPoolOptions
  priv external_http_client : &@runtime.HttpClient?
}

///|
fn build_qjs_engine(
  source : WorkerSource,
  raw_options : QjsPoolOptions,
  external_http_client : &@runtime.HttpClient?,
) -> QjsSsrEngine {
  let options = normalize_pool_options(raw_options)
  let pool_cfg = @pool.PoolConfig::PoolConfig(
    max_connections=options.pool_size,
    min_idle=options.min_idle,
    acquire_timeout_ms=options.acquire_timeout_ms,
    idle_timeout_ms=0L,
    max_lifetime_ms=0L,
  )
  let pool : @pool.Pool[QjsWorker] = @pool.Pool::Pool(
    config=pool_cfg,
    connect=() => {
      match QjsWorker::create(source, options) {
        Ok(w) => w
        Err(msg) => raise @codec.DataError::ConnectionFailed(msg)
      }
    },
    close=worker => worker.destroy(),
  )
  let release_queue : @aqueue.Queue[@pool.Lease[QjsWorker]] = @aqueue.Queue::Queue(
    kind=@aqueue.Kind::Unbounded,
  )
  {
    pool,
    release_queue,
    bg_running: { val: false, },
    options,
    external_http_client,
  }
}

///|
pub fn QjsSsrEngine::from_embedded(
  bundle~ : EmbeddedQjsBundle,
  options~ : QjsPoolOptions = QjsPoolOptions::QjsPoolOptions(),
  external_http_client? : &@runtime.HttpClient,
) -> QjsSsrEngine {
  let mod_map : Map[String, Bytes] = Map([])
  for entry in bundle.modules {
    mod_map[entry.specifier] = entry.bytecode
  }
  let async_hooks_bc = match
    compile_module_bytecode_standalone(
      node_async_hooks_esm_source, "node:async_hooks",
    ) {
    Ok(bc) => bc
    Err(_) => b""
  }
  build_qjs_engine(
    WorkerSource::EmbeddedBytecode(
      entry_specifier=bundle.entry_specifier,
      modules=mod_map,
      async_hooks_bytecode=async_hooks_bc,
    ),
    options,
    external_http_client,
  )
}

///|
pub fn QjsSsrEngine::from_esm_sources(
  entry_specifier~ : String,
  modules~ : Map[String, String],
  options~ : QjsPoolOptions = QjsPoolOptions::QjsPoolOptions(),
  external_http_client? : &@runtime.HttpClient,
) -> QjsSsrEngine {
  let cloned : Map[String, String] = Map([])
  for k, v in modules {
    cloned[k] = v
  }
  build_qjs_engine(
    WorkerSource::EsmSources(entry_specifier~, modules=cloned),
    options,
    external_http_client,
  )
}

///|
pub fn QjsSsrEngine::pool_stats(self : QjsSsrEngine) -> @pool.PoolStats {
  self.pool.stats()
}

///|
async fn QjsSsrEngine::drain_release_queue(
  self : QjsSsrEngine,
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
fn headers_to_json(headers : @http.Headers) -> String {
  let arr : Array[Json] = []
  for pair in headers.entries() {
    arr.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
  }
  Json::array(arr).stringify()
}

///|
fn is_hop_by_hop_response_header(name_lower : String) -> Bool {
  name_lower == "content-length" ||
  name_lower == "transfer-encoding" ||
  name_lower == "connection" ||
  name_lower == "keep-alive"
}

///|
fn parse_js_response_headers(
  headers_json : String,
) -> (@http.Headers, Array[@http.Cookie]) {
  let headers = @http.Headers::Headers()
  let cookies : Array[@http.Cookie] = []
  let parsed = @json.parse(headers_json) catch {
    _ => return (headers, cookies)
  }
  match parsed {
    Array(items) =>
      for item in items {
        match item {
          Array([String(k), String(v)]) => {
            let kl = k.to_lower()
            if is_hop_by_hop_response_header(kl) {
              continue
            }
            if kl == "set-cookie" {
              match @http.Cookie::parse_set_cookie(v) {
                Some(c) => cookies.push(c)
                None => headers.try_append(k, v) catch { _ => () }
              }
            } else {
              headers.try_append(k, v) catch {
                _ => ()
              }
            }
          }
          _ => ()
        }
      }
    _ => ()
  }
  (headers, cookies)
}

///|
fn parse_js_request_headers(headers_json : String) -> @http.Headers {
  let headers = @http.Headers::Headers()
  let parsed = @json.parse(headers_json) catch { _ => return headers }
  match parsed {
    Array(items) =>
      for item in items {
        match item {
          Array([String(k), String(v)]) =>
            headers.try_append(k, v) catch {
              _ => ()
            }
          _ => ()
        }
      }
    _ => ()
  }
  headers
}

///|
fn build_js_request_url(req : @http.Request) -> String {
  if !req.url.scheme.is_empty() && !req.url.host.is_empty() {
    return req.url.href()
  }
  let path = if req.url.path.is_empty() {
    "/"
  } else if req.url.path.has_prefix("/") {
    req.url.path
  } else {
    "/\{req.url.path}"
  }
  if req.url.raw_query.is_empty() {
    "\{INTERNAL_ORIGIN}\{path}"
  } else {
    "\{INTERNAL_ORIGIN}\{path}?\{req.url.raw_query}"
  }
}

///|
priv struct PendingJsFetch {
  id : Int32
  meth : String
  url : String
  headers_json : String
  body_bytes : Bytes
}

///|
priv enum SubFetchOutcome {
  Resolved(id~ : Int32, status~ : Int32, headers_json~ : String, body~ : Bytes)
  Rejected(id~ : Int32, message~ : String)
  FatalError(@ssr.SsrError)
}

///|
fn is_loopback_target(url : @url.Url) -> Bool {
  if url.host.is_empty() {
    return url.scheme.is_empty() &&
      url.path.has_prefix("/") &&
      !url.path.has_prefix("//") &&
      !url.path.has_prefix("/\\")
  }
  (url.scheme == "http" || url.scheme == "https") &&
  url.host.to_lower() == "ciallo.internal"
}

///|
fn QjsWorker::take_pending_fetches(
  self : QjsWorker,
  slice_ms : Int32,
) -> Result[Array[PendingJsFetch], String] {
  self.with_cpu_slice(slice_ms, () => {
    let arr = self.helpers.take_pending_fetches.call(
      self.ctx,
      self.helpers.rt_obj,
      [],
    )
    defer arr.destroy()
    if arr.is_exception() {
      return Err(self.ctx.exception_message())
    }
    let len_val = arr.get_property(self.ctx, "length")
    defer len_val.destroy()
    let len = len_val.to_int32(self.ctx)
    let out : Array[PendingJsFetch] = Array(
      capacity=if len > 0 { len } else { 0 },
    )
    for i in 0..<len {
      let item = arr.get_index(self.ctx, i.reinterpret_as_uint())
      defer item.destroy()
      let id_v = item.get_property(self.ctx, "id")
      let meth_v = item.get_property(self.ctx, "method")
      let url_v = item.get_property(self.ctx, "url")
      let hdr_v = item.get_property(self.ctx, "headersJson")
      let body_v = item.get_property(self.ctx, "bodyBytes")
      defer {
        body_v.destroy()
        hdr_v.destroy()
        url_v.destroy()
        meth_v.destroy()
        id_v.destroy()
      }
      let id = id_v.to_int32(self.ctx)
      let meth = meth_v.to_string_lossy(self.ctx)
      let url = url_v.to_string_lossy(self.ctx)
      let headers_json = hdr_v.to_string_lossy(self.ctx)
      let body_bytes = match body_v.to_bytes(self.ctx) {
        Ok(b) => b
        Err(_) => b""
      }
      out.push({ id, meth, url, headers_json, body_bytes, })
    }
    Ok(out)
  })
}

///|
/// Settles each fetch one-by-one while keeping that fetch's captured `AsyncLocalStorage`
/// snapshot active while draining QuickJS microtasks (`drain_microtasks`), then clearing ALS.
/// This guarantees native QuickJS `async`/`await` continuations in `Promise.all([als.run(A, ...), als.run(B, ...)])`
/// never clobber each other's ALS store.
fn QjsWorker::settle_fetches_with_als(
  self : QjsWorker,
  outcomes : Array[SubFetchOutcome],
  options : QjsPoolOptions,
  deadline_ms : Int64,
  js_cpu_ms : Ref[Int64],
) -> Result[Unit, (@ssr.SsrError, Bool)] {
  for outcome in outcomes {
    let slice_ms = compute_slice_budget(options.max_cpu_slice_ms, deadline_ms)
    if slice_ms <= 0 {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
          true,
        ),
      )
    }
    let t0 = @async.now()
    let settled_ok : Result[Unit, (@ssr.SsrError, Bool)] = self.with_cpu_slice(
      slice_ms,
      () => {
        match outcome {
          Resolved(id~, status~, headers_json~, body~) => {
            let id_v = self.ctx.new_int32(id)
            let st_v = self.ctx.new_int32(status)
            let hdr_v = self.ctx.new_string(headers_json)
            let body_v = self.ctx.new_uint8_array(body)
            defer {
              body_v.destroy()
              hdr_v.destroy()
              st_v.destroy()
              id_v.destroy()
            }
            let res = self.helpers.resolve_fetch.call(
              self.ctx,
              self.helpers.rt_obj,
              [id_v, st_v, hdr_v, body_v],
            )
            let is_exc = res.is_exception()
            res.destroy()
            if is_exc {
              return Err(self.extract_context_exception(options))
            }
          }
          Rejected(id~, message~) => {
            let id_v = self.ctx.new_int32(id)
            let msg_v = self.ctx.new_string(message)
            defer {
              msg_v.destroy()
              id_v.destroy()
            }
            let res = self.helpers.reject_fetch.call(
              self.ctx,
              self.helpers.rt_obj,
              [id_v, msg_v],
            )
            let is_exc = res.is_exception()
            res.destroy()
            if is_exc {
              return Err(self.extract_context_exception(options))
            }
          }
          FatalError(_) => return Ok(())
        }
        // Drain microtasks spawned by this fetch settlement under its captured ALS snapshot
        while self.rt.is_job_pending() {
          let status = self.rt.execute_pending_job()
          if status < 0 {
            return Err(self.extract_context_exception(options))
          }
        }
        Ok(())
      },
    )
    js_cpu_ms.val = js_cpu_ms.val + (@async.now() - t0)
    self.clear_als(50)
    match settled_ok {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    if js_cpu_ms.val >= options.max_cpu_slice_ms.to_int64() * 2L {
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
async fn execute_single_subfetch(
  item : PendingJsFetch,
  ssr_ctx : @ssr.SsrRenderContext,
  options : QjsPoolOptions,
  external_client : &@runtime.HttpClient?,
  per_fetch_byte_budget : Int64,
) -> SubFetchOutcome {
  let headers = parse_js_request_headers(item.headers_json)
  let body : @http.Body = if item.body_bytes.is_empty() {
    @http.Body::Empty
  } else {
    @http.Body::Bytes(item.body_bytes)
  }
  let sub_req = @http.Request::Request(
    meth=@http.Method::parse(item.meth),
    url=item.url,
    headers~,
    body~,
  ) catch {
    err =>
      return SubFetchOutcome::Rejected(
        id=item.id,
        message="Invalid URL: \{@debug.to_string(err)}",
      )
  }
  let resp : @http.Response = if is_loopback_target(sub_req.url) {
    (ssr_ctx.loopback_fetch)(sub_req) catch {
      err =>
        match err {
          @ssr.SsrError::LoopbackDepthExceeded(max_depth~) =>
            return SubFetchOutcome::FatalError(
              @ssr.SsrError::LoopbackDepthExceeded(max_depth~),
            )
          other =>
            return SubFetchOutcome::Rejected(
              id=item.id,
              message=@debug.to_string(other),
            )
        }
    }
  } else if options.allow_external_fetch {
    if !(sub_req.url.scheme == "http" || sub_req.url.scheme == "https") ||
      sub_req.url.host.is_empty() {
      return SubFetchOutcome::Rejected(
        id=item.id,
        message="External fetch only allows http:// or https:// URLs",
      )
    }
    match external_client {
      Some(client) =>
        client.send(sub_req) catch {
          err =>
            return SubFetchOutcome::Rejected(
              id=item.id,
              message=@debug.to_string(err),
            )
        }
      None =>
        return SubFetchOutcome::Rejected(
          id=item.id,
          message="External fetch enabled but no HttpClient was configured",
        )
    }
  } else {
    return SubFetchOutcome::Rejected(
      id=item.id,
      message="External fetch is disabled for QuickJS SSR (set allow_external_fetch=true)",
    )
  }
  let max_read = if per_fetch_byte_budget < MAX_SUBFETCH_BODY_BYTES {
    per_fetch_byte_budget
  } else {
    MAX_SUBFETCH_BODY_BYTES
  }
  let resp_bytes = resp.body.read_all_bytes(max_bytes=max_read) catch {
    err =>
      return SubFetchOutcome::Rejected(
        id=item.id,
        message="Failed to read fetch response body: \{err}",
      )
  }
  let all_hdrs = resp.headers.clone()
  for cookie in resp.cookies {
    all_hdrs.append("set-cookie", cookie.to_set_cookie_header())
  }
  SubFetchOutcome::Resolved(
    id=item.id,
    status=resp.status,
    headers_json=headers_to_json(all_hdrs),
    body=resp_bytes,
  )
}

///|
async fn execute_fetches_concurrently(
  items : Array[PendingJsFetch],
  ssr_ctx : @ssr.SsrRenderContext,
  options : QjsPoolOptions,
  external_client : &@runtime.HttpClient?,
  remaining_fetch_quota : Int32,
  remaining_byte_budget : Int64,
) -> (Array[SubFetchOutcome], Int32, Int64) {
  let allowed_count = {
    let cap_batch = if items.length() > MAX_SUBFETCHES_PER_BATCH {
      MAX_SUBFETCHES_PER_BATCH
    } else {
      items.length()
    }
    if cap_batch > remaining_fetch_quota {
      if remaining_fetch_quota > 0 {
        remaining_fetch_quota
      } else {
        0
      }
    } else {
      cap_batch
    }
  }
  let results : Array[SubFetchOutcome?] = Array::make(items.length(), None)
  let per_fetch_budget = if allowed_count > 0 && remaining_byte_budget > 0L {
    let share = remaining_byte_budget / allowed_count.to_int64()
    if share < 4096L {
      remaining_byte_budget
    } else {
      share
    }
  } else {
    0L
  }
  for i in allowed_count..<items.length() {
    results[i] = Some(
      SubFetchOutcome::Rejected(
        id=items[i].id,
        message="SSR sub-fetch concurrency/count limit exceeded",
      ),
    )
  }
  if allowed_count == 1 {
    results[0] = Some(
      execute_single_subfetch(
        items[0],
        ssr_ctx,
        options,
        external_client,
        per_fetch_budget,
      ),
    )
  } else if allowed_count > 1 {
    @async.with_task_group(group => {
      for i in 0..<allowed_count {
        let idx = i
        let item = items[idx]
        ignore(
          group.spawn(() => {
            results[idx] = Some(
              execute_single_subfetch(
                item, ssr_ctx, options, external_client, per_fetch_budget,
              ),
            )
          }),
        )
      }
    }) catch {
      _ => ()
    }
  }
  let out : Array[SubFetchOutcome] = Array(capacity=items.length())
  let mut bytes_used : Int64 = 0L
  for i in 0..<items.length() {
    match results[i] {
      Some(outcome) => {
        match outcome {
          Resolved(body~, ..) =>
            bytes_used = bytes_used + body.length().to_int64()
          _ => ()
        }
        out.push(outcome)
      }
      None =>
        out.push(
          SubFetchOutcome::Rejected(
            id=items[i].id,
            message="Concurrent fetch task cancelled",
          ),
        )
    }
  }
  (out, allowed_count, bytes_used)
}

///|
fn compute_slice_budget(max_cpu_slice_ms : Int32, deadline_ms : Int64) -> Int32 {
  let rem = deadline_ms - @async.now()
  if rem <= 0L {
    return 0
  }
  let rem_i32 = if rem > 2147483647L { 2147483647 } else { rem.to_int() }
  if rem_i32 < max_cpu_slice_ms {
    rem_i32
  } else {
    max_cpu_slice_ms
  }
}

///|
fn QjsWorker::drain_microtasks(
  self : QjsWorker,
  slice_ms : Int32,
  options : QjsPoolOptions,
) -> Result[Unit, (@ssr.SsrError, Bool)] {
  self.with_cpu_slice(slice_ms, () => {
    while self.rt.is_job_pending() {
      let status = self.rt.execute_pending_job()
      if status < 0 {
        return Err(self.extract_context_exception(options))
      }
    }
    Ok(())
  })
}

///|
fn QjsWorker::next_timer_delay(self : QjsWorker, slice_ms : Int32) -> Int32 {
  self.with_cpu_slice(slice_ms, () => {
    let v = self.helpers.next_timer_delay_ms.call(
      self.ctx,
      self.helpers.rt_obj,
      [],
    )
    defer v.destroy()
    if v.is_exception() {
      let exc = self.ctx.get_exception()
      exc.destroy()
      -1
    } else {
      v.to_int32(self.ctx)
    }
  })
}

///|
/// Fires ONE due timer while keeping its captured ALS snapshot active during
/// immediate microtask draining, then clears ALS. Returns `Ok(true)` if a timer fired.
fn QjsWorker::fire_one_due_timer_with_als(
  self : QjsWorker,
  slice_ms : Int32,
  options : QjsPoolOptions,
) -> Result[Bool, (@ssr.SsrError, Bool)] {
  let res = self.with_cpu_slice(slice_ms, () => {
    let v = self.helpers.fire_one_due_timer.call(
      self.ctx,
      self.helpers.rt_obj,
      [],
    )
    let is_exc = v.is_exception()
    let fired = if is_exc { false } else { v.to_bool(self.ctx) }
    v.destroy()
    if is_exc {
      return Err(self.extract_context_exception(options))
    }
    if fired {
      while self.rt.is_job_pending() {
        let status = self.rt.execute_pending_job()
        if status < 0 {
          return Err(self.extract_context_exception(options))
        }
      }
    }
    Ok(fired)
  })
  self.clear_als(50)
  res
}

///|
/// Pumps QuickJS microtasks, concurrent `fetch()` fan-outs (`@async.with_task_group`),
/// and host-driven `setTimeout` timers until `promise_val` settles, `is_cancelled()` fires,
/// or wall/CPU timeout expires.
async fn pump_promise_until_settled(
  worker : QjsWorker,
  promise_val : @qjs.Value,
  ssr_ctx : @ssr.SsrRenderContext,
  options : QjsPoolOptions,
  external_client : &@runtime.HttpClient?,
  deadline_ms : Int64,
  is_cancelled~ : () -> Bool = () => false,
) -> Result[@qjs.Value, (@ssr.SsrError, Bool)] noraise {
  let js_cpu_ms : Ref[Int64] = { val: 0L, }
  let max_cumulative_cpu_ms = options.max_cpu_slice_ms.to_int64() * 2L
  let mut remaining_fetches = MAX_SUBFETCHES_PER_RENDER
  let mut remaining_bytes = MAX_TOTAL_SUBFETCH_BYTES_PER_RENDER
  let mut timer_ticks : Int32 = 0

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
    let slice_ms = compute_slice_budget(options.max_cpu_slice_ms, deadline_ms)
    if slice_ms <= 0 {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
          true,
        ),
      )
    }

    // 1. Drain QuickJS microtask queue within CPU slice
    let t_drain = @async.now()
    match worker.drain_microtasks(slice_ms, options) {
      Ok(_) => ()
      Err(e) => return Err(e)
    }
    js_cpu_ms.val = js_cpu_ms.val + (@async.now() - t_drain)
    if js_cpu_ms.val >= max_cumulative_cpu_ms {
      return Err(
        (
          @ssr.SsrError::RenderTimeout(timeout_ms=options.max_cpu_slice_ms),
          true,
        ),
      )
    }

    // 2. Return immediately once target Promise has settled (preserves instant
    //    streaming TTFB for React 19 <Suspense> shells while background fetches run)
    let state = worker.ctx.promise_state(promise_val)
    if state == @qjs.promise_state_fulfilled {
      return Ok(worker.ctx.promise_result(promise_val))
    }
    if state == @qjs.promise_state_rejected {
      let reason = worker.ctx.promise_result(promise_val)
      defer reason.destroy()
      return Err(worker.extract_value_error(reason, options))
    }

    // 3. Fire a bounded burst of already-due (0ms) macrotask timers (e.g. MessageChannel /
    //    setImmediate / React 19 shell flush) BEFORE awaiting slow fetch() I/O, while
    //    strictly preventing self-rescheduling 0ms timers from starving pending fetches.
    let mut immediate_burst : Int32 = 0
    while immediate_burst < 4 && worker.next_timer_delay(slice_ms) == 0 {
      immediate_burst = immediate_burst + 1
      timer_ticks = timer_ticks + 1
      if timer_ticks > MAX_TIMER_TICKS_PER_RENDER {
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
      let fire_slice = compute_slice_budget(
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
          js_cpu_ms.val = js_cpu_ms.val + (@async.now() - t_fire)
          if js_cpu_ms.val >= max_cumulative_cpu_ms {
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
      let post_timer_state = worker.ctx.promise_state(promise_val)
      if post_timer_state == @qjs.promise_state_fulfilled {
        return Ok(worker.ctx.promise_result(promise_val))
      }
      if post_timer_state == @qjs.promise_state_rejected {
        let reason = worker.ctx.promise_result(promise_val)
        defer reason.destroy()
        return Err(worker.extract_value_error(reason, options))
      }
    }

    // 4. Drain & concurrently execute all queued JS fetch() calls
    let pending = match worker.take_pending_fetches(slice_ms) {
      Ok(list) => list
      Err(msg) => return Err(worker.classify_js_error(msg, None, options))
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
        execute_fetches_concurrently(
          pending, ssr_ctx, options, external_client, remaining_fetches, remaining_bytes,
        )
      }) catch {
        _ => None
      }
      // Re-check cancellation immediately after awaiting I/O before touching worker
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
      remaining_fetches = remaining_fetches - used_count
      remaining_bytes = remaining_bytes - used_bytes
      for outcome in outcomes {
        match outcome {
          FatalError(ssr_err) => return Err((ssr_err, true))
          _ => ()
        }
      }
      match
        worker.settle_fetches_with_als(
          outcomes, options, deadline_ms, js_cpu_ms,
        ) {
        Ok(_) => continue
        Err(e) => return Err(e)
      }
    }

    // 4. If still pending, advance host-driven timers (always yielding cooperatively)
    let delay = worker.next_timer_delay(slice_ms)
    if delay >= 0 {
      timer_ticks = timer_ticks + 1
      if timer_ticks > MAX_TIMER_TICKS_PER_RENDER {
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
        @async.sleep(rem_i32)
        return Err(
          (
            @ssr.SsrError::RenderTimeout(timeout_ms=options.max_render_wall_ms),
            true,
          ),
        )
      }
      if delay > 0 {
        @async.sleep(delay)
      } else {
        // Always yield cooperatively on 0ms timers so concurrent requests never starve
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
      let fire_slice = compute_slice_budget(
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
          js_cpu_ms.val = js_cpu_ms.val + (@async.now() - t_fire)
          if js_cpu_ms.val >= max_cumulative_cpu_ms {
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
priv enum InspectedJsResponse {
  Empty(status~ : Int32, headers_json~ : String)
  Buffered(status~ : Int32, headers_json~ : String, body~ : Bytes)
  Streaming(status~ : Int32, headers_json~ : String, reader~ : @qjs.Value)
}

///|
fn QjsWorker::inspect_js_response(
  self : QjsWorker,
  resp_val : @qjs.Value,
  slice_ms : Int32,
  options : QjsPoolOptions,
) -> Result[InspectedJsResponse, (@ssr.SsrError, Bool)] {
  self.with_cpu_slice(slice_ms, () => {
    let info = self.helpers.inspect_response.call(
      self.ctx,
      self.helpers.rt_obj,
      [resp_val],
    )
    defer info.destroy()
    if info.is_exception() {
      return Err(self.extract_context_exception(options))
    }
    let kind_v = info.get_property(self.ctx, "kind")
    let status_v = info.get_property(self.ctx, "status")
    let hdr_v = info.get_property(self.ctx, "headersJson")
    defer {
      hdr_v.destroy()
      status_v.destroy()
      kind_v.destroy()
    }
    let kind = kind_v.to_string_lossy(self.ctx)
    let raw_status = status_v.to_int32(self.ctx)
    let status = if raw_status < 100 || raw_status > 599 {
      200
    } else {
      raw_status
    }
    let headers_json = hdr_v.to_string_lossy(self.ctx)
    match kind {
      "empty" => Ok(InspectedJsResponse::Empty(status~, headers_json~))
      "bytes" => {
        let body_v = info.get_property(self.ctx, "bodyBytes")
        defer body_v.destroy()
        let body = match body_v.to_bytes(self.ctx) {
          Ok(b) => b
          Err(e) =>
            return Err(
              (
                @ssr.SsrError::ScriptException(
                  message="failed to read Response bytes: \{e.message()}",
                  stack=None,
                ),
                true,
              ),
            )
        }
        Ok(InspectedJsResponse::Buffered(status~, headers_json~, body~))
      }
      "stream" => {
        let reader = info.get_property(self.ctx, "reader")
        if !reader.is_object() {
          reader.destroy()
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
        Ok(InspectedJsResponse::Streaming(status~, headers_json~, reader~))
      }
      _ =>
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
  })
}

///|
fn QjsSsrEngine::build_streaming_body(
  self : QjsSsrEngine,
  lease : @pool.Lease[QjsWorker],
  req_id : Int32,
  reader : @qjs.Value,
  ssr_ctx : @ssr.SsrRenderContext,
  deadline_ms : Int64,
) -> @http.Body {
  let released : Ref[Bool] = { val: false, }
  let in_next_chunk : Ref[Bool] = { val: false, }
  let cancel_requested : Ref[Bool] = { val: false, }
  let active_reader : Ref[@qjs.Value?] = { val: Some(reader), }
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
      worker.slice_timed_out ||
      worker.interrupt.is_timed_out()
    if must_taint {
      worker.abort_request_and_cancel_reader(
        req_id,
        r_opt,
        cancel_reason_ref.val,
      )
    } else {
      match r_opt {
        Some(r) => r.destroy()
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
    // If `next_chunk` is currently suspended holding stack-owned JS Value handles,
    // defer teardown to `next_chunk` so QuickJS Runtime is NEVER destroyed while
    // `read_promise` is still live.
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
      let slice_ms = compute_slice_budget(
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
      // If this `next_chunk` coroutine itself is cancelled externally while awaiting,
      // inner `chunk_outcome` defers destroy all stack Value handles first, then this
      // defer cleanly marks the lease tainted and enqueues it for async release.
      defer {
        in_next_chunk.val = false
        if !normal_exit && !released.val {
          enqueue_tainted_sync()
        }
      }

      // Scope all temporary JS Value handles BEFORE calling release_async,
      // which may destroy the worker Runtime if the lease is tainted/closed.
      let chunk_outcome : Result[Bytes?, String] = {
        let read_promise = worker.with_cpu_slice(slice_ms, () => {
          worker.helpers.read_stream_chunk.call(
            worker.ctx,
            worker.helpers.rt_obj,
            [reader_val],
          )
        })
        if read_promise.is_exception() {
          let (err, _) = worker.extract_context_exception(self.options)
          read_promise.destroy()
          Err("SSR stream read failed: \{@debug.to_string(err)}")
        } else {
          defer read_promise.destroy()
          let chunk_res = pump_promise_until_settled(
            worker,
            read_promise,
            ssr_ctx,
            self.options,
            self.external_http_client,
            deadline_ms,
            is_cancelled=() => cancel_requested.val,
          )
          match chunk_res {
            Err((err, _)) => Err("SSR stream error: \{@debug.to_string(err)}")
            Ok(res_obj) => {
              defer res_obj.destroy()
              let done_v = res_obj.get_property(worker.ctx, "done")
              let is_done = done_v.to_bool(worker.ctx)
              done_v.destroy()
              if is_done {
                Ok(None)
              } else {
                let val_v = res_obj.get_property(worker.ctx, "value")
                defer val_v.destroy()
                match val_v.to_bytes(worker.ctx) {
                  Ok(bytes) => Ok(Some(bytes))
                  Err(e) =>
                    Err("SSR stream chunk decode failed: \{e.message()}")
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
pub impl @ssr.SsrEngine for QjsSsrEngine with fn engine_name(_self) -> String {
  "quickjs"
}

///|
pub impl @ssr.SsrEngine for QjsSsrEngine with fn render(self, req, ctx) -> @http.Response raise @ssr.SsrError {
  // Reclaim any sync-cancelled leases if Lifecycle background runner was not started
  self.drain_release_queue()

  // Read inbound request body BEFORE acquiring an exclusive QuickJS worker lease
  // so slow-dripping POST clients cannot exhaust the worker pool (Slowloris defense).
  let req_body_bytes = if req.meth is @http.Method::Get ||
    req.meth is @http.Method::Head {
    b""
  } else {
    req.body.read_all_bytes(max_bytes=MAX_INBOUND_BODY_BYTES) catch {
      _ =>
        raise @ssr.SsrError::ScriptException(
          message="failed to read inbound request body for QuickJS SSR",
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
            "QuickJS worker pool exhausted after \{timeout_ms}ms",
          )
        other =>
          raise @ssr.SsrError::ScriptException(
            message="QuickJS worker initialization failed: \{@debug.to_string(other)}",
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
  worker.slice_timed_out = false
  req_id = worker.next_req_id
  worker.next_req_id = worker.next_req_id + 1

  let req_url = build_js_request_url(req)
  let req_headers_json = headers_to_json(req.headers)
  let slice_ms = compute_slice_budget(
    self.options.max_cpu_slice_ms,
    deadline_ms,
  )
  if slice_ms <= 0 {
    lease.mark_tainted()
    raise @ssr.SsrError::RenderTimeout(
      timeout_ms=self.options.max_render_wall_ms,
    )
  }

  let fetch_promise = worker.with_cpu_slice(slice_ms, () => {
    let meth_v = worker.ctx.new_string(req.meth.as_str())
    let url_v = worker.ctx.new_string(req_url)
    let hdr_v = worker.ctx.new_string(req_headers_json)
    let body_v = worker.ctx.new_uint8_array(req_body_bytes)
    let id_v = worker.ctx.new_int32(req_id)
    let env_v = worker.ctx.new_string("{}")
    defer {
      env_v.destroy()
      id_v.destroy()
      body_v.destroy()
      hdr_v.destroy()
      url_v.destroy()
      meth_v.destroy()
    }
    worker.helpers.invoke_fetch.call(worker.ctx, worker.helpers.rt_obj, [
      worker.entry_fetch,
      worker.entry_this,
      meth_v,
      url_v,
      hdr_v,
      body_v,
      id_v,
      env_v,
    ])
  })
  if fetch_promise.is_exception() {
    let (err, _) = worker.extract_context_exception(self.options)
    fetch_promise.destroy()
    lease.mark_tainted()
    raise err
  }
  defer fetch_promise.destroy()

  let settled = pump_promise_until_settled(
    worker,
    fetch_promise,
    ctx,
    self.options,
    self.external_http_client,
    deadline_ms,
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
  defer resp_val.destroy()

  let inspect_slice = compute_slice_budget(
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
    Ok(InspectedJsResponse::Empty(status~, headers_json~)) => {
      let (headers, cookies) = parse_js_response_headers(headers_json)
      @http.Response::Response(
        status~,
        headers~,
        cookies~,
        body=@http.Body::Empty,
      )
    }
    Ok(InspectedJsResponse::Buffered(status~, headers_json~, body~)) => {
      let (headers, cookies) = parse_js_response_headers(headers_json)
      @http.Response::Response(
        status~,
        headers~,
        cookies~,
        body=@http.Body::Bytes(body),
      )
    }
    Ok(InspectedJsResponse::Streaming(status~, headers_json~, reader~)) => {
      let (headers, cookies) = parse_js_response_headers(headers_json)
      let body = self.build_streaming_body(
        lease, req_id, reader, ctx, deadline_ms,
      )
      handed_to_stream = true
      @http.Response::Response(status~, headers~, cookies~, body~)
    }
  }
}

///|
pub extend QjsSsrEngine with @ssr.SsrEngine::{engine_name, render}

///|
pub impl @runtime.Lifecycle for QjsSsrEngine with fn lifecycle_name(_self) -> String {
  "qjs-ssr-engine"
}

///|
pub impl @runtime.Lifecycle for QjsSsrEngine with fn on_start(self) -> Unit {
  self.pool.warm_up()
}

///|
pub impl @runtime.Lifecycle for QjsSsrEngine with fn on_stop(self) -> Unit {
  self.drain_release_queue(skip_replenish=true)
  self.pool.close()
}

///|
pub impl @runtime.Lifecycle for QjsSsrEngine with fn run_background(self) -> Unit {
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
pub extend QjsSsrEngine with @runtime.Lifecycle::{
  lifecycle_name,
  on_start,
  on_stop,
  run_background,
}

///|
pub impl @runtime.HealthCheck for QjsSsrEngine with fn check_name(_self) -> String {
  "qjs-ssr-engine"
}

///|
pub impl @runtime.HealthCheck for QjsSsrEngine with fn check(self) -> @runtime.HealthStatus {
  let start_ms = @async.now()
  self.drain_release_queue()
  let st = self.pool.stats()
  let elapsed_micros = (@async.now() - start_ms) * 1000L
  {
    name: "qjs-ssr-engine",
    ok: !st.closed,
    detail: Some(
      "total=\{st.total}, idle=\{st.idle}, in_use=\{st.in_use}, closed=\{st.closed}",
    ),
    elapsed_micros,
  }
}

///|
pub extend QjsSsrEngine with @runtime.HealthCheck::{check_name, check}

///|
/// Builds an `@ssr.SsrBundle` pre-wired with this engine's `SsrEngine`,
/// `Lifecycle` (warm-up / background drain / graceful shutdown), and `HealthCheck` (`/readyz`).
pub fn QjsSsrEngine::ssr_bundle(
  self : QjsSsrEngine,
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
