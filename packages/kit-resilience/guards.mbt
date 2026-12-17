///|
/// Default bypass predicate for `concurrency_limit_guard`:
/// exempts liveness/readiness probes (`/healthz`, `/readyz`) and `OPTIONS` preflight requests.
pub fn default_concurrency_bypass(ctx : @core.Context) -> Bool {
  let req = ctx.request()
  if req.meth == @http.Method::Options {
    return true
  }
  let path = req.url.path
  path == "/healthz" || path == "/readyz"
}

///|
/// Creates an `@core.AroundHook` that protects inbound routes with `ConcurrencyLimiter`.
///
/// - Requests matching `bypass` (default: `/healthz`, `/readyz`, and `OPTIONS`) skip limiting.
/// - When `limiter` is at capacity, immediately rejects with `503 Service Unavailable`
///   RFC 9457 `ProblemDetails`, preserving `X-Trace-Id` and downstream `on_map_response`
///   (e.g. CORS) headers.
/// - Releases the acquired concurrency permit via `defer` on normal return, raised error,
///   or coroutine cancellation.
pub fn concurrency_limit_guard(
  limiter : ConcurrencyLimiter,
  bypass~ : (@core.Context) -> Bool = default_concurrency_bypass,
) -> @core.AroundHook {
  (ctx, next) => {
    if bypass(ctx) {
      return next(ctx)
    }
    if limiter.in_flight >= limiter.max_concurrent {
      let resp = @core.HttpError::custom(
        status=503,
        code="CONCURRENCY_LIMIT_EXCEEDED",
        message="Service temporarily overloaded; concurrency limit (\{limiter.max_concurrent}) exceeded",
        extensions=Map([
          ("max_concurrent", Json::number(limiter.max_concurrent.to_double())),
        ]),
      ).to_response(trace_id=ctx.trace_id(), instance=ctx.request().url.path)
      resp.headers.set("x-trace-id", ctx.trace_id())
      resp.headers.set("retry-after", "1")
      return resp
    }
    limiter.in_flight = limiter.in_flight + 1
    defer {
      limiter.in_flight = limiter.in_flight - 1
    }
    next(ctx)
  }
}

///|
/// Default `key_builder` for `repeat_submit_guard`:
/// skips safe read-only methods (`GET`, `HEAD`, `OPTIONS`) by returning `""`, and hashes
/// caller identity (Authorization SHA-256 or remote IP), method, path, query, and body.
async fn default_repeat_submit_key(ctx : @core.Context) -> String {
  let req = ctx.request()
  let meth = req.meth
  if meth == @http.Method::Get ||
    meth == @http.Method::Head ||
    meth == @http.Method::Options {
    return ""
  }
  let caller = match ctx.header("authorization") {
    Some(a) if !a.is_empty() => @crypto.sha256_hex(@utf8.encode(a)[:])
    _ =>
      match ctx.get(@core.remote_addr_key) {
        Some(ip) if !ip.is_empty() => ip
        _ => "anon"
      }
  }
  let caller_bytes = @utf8.encode(caller)
  let meth_bytes = @utf8.encode(meth.as_str())
  let path_bytes = @utf8.encode(req.url.path)
  let query_bytes = @utf8.encode(req.url.raw_query)
  let fp_buf = Buffer()
  fp_buf.write_bytesview(@utf8.encode("\{caller_bytes.length()}:")[:])
  fp_buf.write_bytesview(caller_bytes[:])
  fp_buf.write_bytesview(@utf8.encode("|\{meth_bytes.length()}:")[:])
  fp_buf.write_bytesview(meth_bytes[:])
  fp_buf.write_bytesview(@utf8.encode("|\{path_bytes.length()}:")[:])
  fp_buf.write_bytesview(path_bytes[:])
  fp_buf.write_bytesview(@utf8.encode("|\{query_bytes.length()}:")[:])
  fp_buf.write_bytesview(query_bytes[:])
  if is_multipart_form_data(ctx) {
    fp_buf.write_bytesview(b"|multipart-stream"[:])
  } else {
    let body_bytes = ctx.bytes()
    fp_buf.write_bytesview(@utf8.encode("|\{body_bytes.length()}:")[:])
    fp_buf.write_bytesview(body_bytes[:])
  }
  @crypto.sha256_hex(fp_buf.to_bytes()[:])
}

///|
/// Creates an `@core.EarlyHook` that prevents duplicate submissions within `interval_ms`
/// without requiring clients to send an explicit `Idempotency-Key` header.
///
/// - Builds a dedup key via `key_builder(ctx)`; an empty key skips the guard.
/// - Atomically claims the slot using `kv.put_if_absent(store_key, "1", ttl_sec=...)`.
/// - Rejects duplicate submissions with `409 Conflict` (or `429 Too Many Requests` when
///   `status=429`) RFC 9457 `ProblemDetails`, preserving `X-Trace-Id` and CORS headers.
/// - Fails closed (`503 Service Unavailable`) on KV errors unless `fail_open=true`.
pub fn repeat_submit_guard(
  kv~ : &@runtime.KvStore,
  interval_ms~ : Int32 = 3000,
  key_builder~ : async (@core.Context) -> String = default_repeat_submit_key,
  key_prefix~ : String = "ciallo:repeat:",
  status~ : Int32 = 409,
  fail_open~ : Bool = false,
) -> @core.EarlyHook {
  let effective_ms = if interval_ms < 1 { 1 } else { interval_ms }
  let ttl_raw = (effective_ms.to_int64() + 999L) / 1000L
  let ttl_sec = if ttl_raw < 1L {
    1
  } else if ttl_raw > 2_147_483_647L {
    2_147_483_647
  } else {
    ttl_raw.to_int()
  }
  let effective_status = if status >= 400 && status <= 599 {
    status
  } else {
    409
  }
  ctx => {
    let raw_key = key_builder(ctx)
    if raw_key.is_empty() {
      return None
    }
    let store_key = "\{key_prefix}\{raw_key}"
    let claim_res : Result[Bool, @runtime.RuntimeError] = Ok(
      kv.put_if_absent(store_key, "1", ttl_sec~),
    ) catch {
      err => Err(err)
    }
    match claim_res {
      Ok(true) => None
      Ok(false) => {
        let resp = @core.HttpError::custom(
          status=effective_status,
          code="REPEAT_SUBMIT",
          message="Duplicate submission detected; please retry later",
          extensions=Map([
            ("interval_ms", Json::number(effective_ms.to_double())),
          ]),
        ).to_response(trace_id=ctx.trace_id(), instance=ctx.request().url.path)
        resp.headers.set("x-trace-id", ctx.trace_id())
        if effective_status == 429 {
          resp.headers.set("retry-after", ttl_sec.to_string())
        }
        Some(resp)
      }
      Err(_) =>
        if fail_open {
          None
        } else {
          let resp = @core.HttpError::custom(
            status=503,
            code="REPEAT_SUBMIT_STORE_UNAVAILABLE",
            message="Repeat-submit deduplication store is temporarily unavailable",
          ).to_response(
            trace_id=ctx.trace_id(),
            instance=ctx.request().url.path,
          )
          resp.headers.set("x-trace-id", ctx.trace_id())
          Some(resp)
        }
    }
  }
}
