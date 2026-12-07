///|
priv struct IdempotencyPending {
  store_key : String
  lock_key : String
  owner_token : String
  fingerprint : String
  mut finished : Bool
  mut lock_acquired : Bool
}

///|
let idempotency_pending_key : @runtime.ContextKey[IdempotencyPending] = @runtime.ContextKey::ContextKey(
  "ciallo.resilience.idempotency.pending",
)

///|
priv struct CachedIdemResponse {
  fingerprint : String
  status : Int32
  headers : Array[(String, String)]
  cookies : Array[String]
  body_b64 : String
}

///|
fn encode_cached_resp(r : CachedIdemResponse) -> String {
  let hdr_json = Json::array(
    r.headers.map(p => Json::array([Json::string(p.0), Json::string(p.1)])),
  )
  let cookie_json = Json::array(r.cookies.map(c => Json::string(c)))
  Json::object(
    Map([
      ("fingerprint", Json::string(r.fingerprint)),
      ("status", Json::number(r.status.to_double())),
      ("headers", hdr_json),
      ("cookies", cookie_json),
      ("body_b64", Json::string(r.body_b64)),
    ]),
  ).stringify()
}

///|
fn decode_cached_resp(raw : String) -> CachedIdemResponse? {
  let parsed : Json? = Some(@json.parse(raw)) catch { _ => None }
  match parsed {
    Some(Object(m)) => {
      let fingerprint = match m.get("fingerprint") {
        Some(String(s)) => s
        _ => return None
      }
      let status = match m.get("status") {
        Some(Number(n, ..)) => n.to_int()
        _ => return None
      }
      let body_b64 = match m.get("body_b64") {
        Some(String(s)) => s
        _ => return None
      }
      let headers : Array[(String, String)] = []
      match m.get("headers") {
        Some(Array(arr)) =>
          for item in arr {
            match item {
              Array([String(k), String(v)]) => headers.push((k, v))
              _ => ()
            }
          }
        _ => ()
      }
      let cookies : Array[String] = []
      match m.get("cookies") {
        Some(Array(arr)) =>
          for item in arr {
            match item {
              String(c) => cookies.push(c)
              _ => ()
            }
          }
        _ => ()
      }
      Some({ fingerprint, status, headers, cookies, body_b64, })
    }
    _ => None
  }
}

///|
fn materialize_replayed_response(cached : CachedIdemResponse) -> @http.Response {
  let headers = @http.Headers::Headers(entries=cached.headers)
  headers.set("idempotency-replayed", "true")
  let cookies : Array[@http.Cookie] = []
  for raw_c in cached.cookies {
    match @http.Cookie::parse_set_cookie(raw_c) {
      Some(c) => cookies.push(c)
      None => ()
    }
  }
  let bytes = @crypto.base64url_decode(cached.body_b64) catch { _ => b"" }
  @http.Response::Response(
    status=cached.status,
    headers~,
    cookies~,
    body=if bytes.is_empty() {
      @http.Body::Empty
    } else {
      @http.Body::Bytes(bytes)
    },
    normalized=true,
  )
}

///|
fn default_idempotency_scope(ctx : @core.Context) -> String {
  let auth_hash = match ctx.header("authorization") {
    Some(a) if !a.is_empty() => @crypto.sha256_hex(@utf8.encode(a)[:])
    _ => "anon"
  }
  "\{auth_hash}:\{ctx.request().meth.as_str()}:\{ctx.request().url.path}"
}

///|
/// Stripe-style `Idempotency-Key` middleware bundle:
/// - Scopes keys per authenticated caller + method + path (`scope_key_fn`) to prevent cross-user leakage
/// - Coalesces concurrent in-flight requests with the same key via `@async.Cond`
/// - Guarantees lock release on cancellation via `ctx.on_cleanup` (zero in-flight deadlock)
/// - Persists deterministic 2xx/4xx responses (never caches 5xx transient errors)
pub struct IdempotencyBundle {
  kv : &@runtime.KvStore
  header_name : String
  key_prefix : String
  ttl_secs : Int32
  lock_ttl_secs : Int32
  skip_multipart_body_hash : Bool
  scope_key_fn : (@core.Context) -> String
  in_flight : Map[String, @async.Cond]
  priv instance_id : String
  priv mut token_seq : Int64
}

///|
pub fn IdempotencyBundle::IdempotencyBundle(
  kv~ : &@runtime.KvStore,
  header_name~ : String = "idempotency-key",
  key_prefix~ : String = "ciallo:idem:",
  ttl_secs~ : Int32 = 86400,
  lock_ttl_secs~ : Int32 = 60,
  skip_multipart_body_hash~ : Bool = true,
  scope_key_fn~ : (@core.Context) -> String = default_idempotency_scope,
) -> IdempotencyBundle {
  {
    kv,
    header_name,
    key_prefix,
    ttl_secs,
    lock_ttl_secs: if lock_ttl_secs > 0 {
      lock_ttl_secs
    } else {
      60
    },
    skip_multipart_body_hash,
    scope_key_fn,
    in_flight: Map([]),
    instance_id: generate_lock_nonce(),
    token_seq: 0L,
  }
}

///|
fn is_multipart_form_data(ctx : @core.Context) -> Bool {
  match ctx.header("content-type") {
    Some(ct) => {
      let lower = ct.to_lower()
      let media = match lower.find(";") {
        Some(idx) => lower[:idx].trim().to_owned()
        None => lower.trim().to_owned()
      }
      media == "multipart/form-data"
    }
    None => false
  }
}

///|
pub impl @core.CapabilityBundle for IdempotencyBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-resilience-idempotency")
}

///|
pub impl @core.CapabilityBundle for IdempotencyBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  ignore(
    app.on_before_handle(scope=@core.Scope::Global, ctx => {
      let meth = ctx.request().meth
      if meth == @http.Method::Get ||
        meth == @http.Method::Head ||
        meth == @http.Method::Options {
        return None
      }
      let idem_key = match ctx.header(self.header_name) {
        Some(k) => {
          let trimmed = k.trim().to_owned()
          if trimmed.is_empty() {
            return None
          }
          trimmed
        }
        None => return None
      }
      let meth_bytes = @utf8.encode(meth.as_str())
      let path_bytes = @utf8.encode(ctx.request().url.path)
      let query_bytes = @utf8.encode(ctx.request().url.raw_query)
      let fp_buf = Buffer()
      fp_buf.write_bytesview(@utf8.encode("\{meth_bytes.length()}:")[:])
      fp_buf.write_bytesview(meth_bytes[:])
      fp_buf.write_bytesview(@utf8.encode("|\{path_bytes.length()}:")[:])
      fp_buf.write_bytesview(path_bytes[:])
      fp_buf.write_bytesview(@utf8.encode("|\{query_bytes.length()}:")[:])
      fp_buf.write_bytesview(query_bytes[:])
      if self.skip_multipart_body_hash && is_multipart_form_data(ctx) {
        // Preserve constant-memory streaming for `ctx.multipart_reader()` by skipping `ctx.bytes()`
        fp_buf.write_bytesview(b"|multipart-stream"[:])
      } else {
        let body_bytes = ctx.bytes()
        fp_buf.write_bytesview(@utf8.encode("|\{body_bytes.length()}:")[:])
        fp_buf.write_bytesview(body_bytes[:])
      }
      let fingerprint = @crypto.sha256_hex(fp_buf.to_bytes()[:])
      let scope = (self.scope_key_fn)(ctx)
      let store_key = "\{self.key_prefix}\{scope}:\{idem_key}"
      let lock_key = "\{store_key}:lock"
      // Wait for any concurrent local peer executing the same key, then immediately
      // claim the local in-flight lock synchronously before any async suspension.
      while self.in_flight.get(store_key) is Some(cond) {
        cond.wait()
      }
      let my_cond = @async.Cond::Cond()
      self.in_flight[store_key] = my_cond
      self.token_seq += 1L
      let attempt_nonce = generate_lock_nonce()
      let owner_token = "\{self.instance_id}:\{self.token_seq}:\{attempt_nonce}"
      let pending : IdempotencyPending = {
        store_key,
        lock_key,
        owner_token,
        fingerprint,
        finished: false,
        lock_acquired: false,
      }
      let release_local_lock = () => {
        if !pending.finished {
          pending.finished = true
          self.in_flight.remove(store_key)
          my_cond.broadcast()
        }
      }
      // Guarantee local lock release AND schedule fenced distributed lock cleanup on cancel/abort
      ctx.on_cleanup(() => {
        let need_remote_release = pending.lock_acquired
        release_local_lock()
        if need_remote_release {
          pending.lock_acquired = false
          ctx
          .exec_ctx()
          .wait_until(() => {
            @async.protect_from_cancel(() => {
              ignore(
                self.kv.delete_if_equals(lock_key, owner_token) catch {
                  _ => false
                },
              )
            }) catch {
              _ => ()
            }
          })
        }
      })
      // Check persisted store while holding the local lock
      match (self.kv.get(store_key) catch { _ => None }) {
        Some(raw) =>
          match decode_cached_resp(raw) {
            Some(cached) => {
              release_local_lock()
              if cached.fingerprint != fingerprint {
                return Some(
                  @core.HttpError::custom(
                    status=409,
                    code="IDEMPOTENCY_CONFLICT",
                    message="Idempotency-Key reused with different request payload",
                  ).to_response(trace_id=ctx.trace_id()),
                )
              } else {
                return Some(materialize_replayed_response(cached))
              }
            }
            None => ()
          }
        None => ()
      }
      // KIT-02 / SEC-05: Acquire distributed SET NX in-flight lock with unique owner token (fail closed on KV error)
      let lock_ttl = if self.ttl_secs > 0 && self.ttl_secs < self.lock_ttl_secs {
        self.ttl_secs
      } else {
        self.lock_ttl_secs
      }
      let claim_res : Result[Bool, @runtime.RuntimeError] = Ok(
        self.kv.put_if_absent(lock_key, owner_token, ttl_sec=lock_ttl),
      ) catch {
        err => Err(err)
      }
      let claimed = match claim_res {
        Ok(ok) => ok
        Err(_) => {
          release_local_lock()
          return Some(
            @core.HttpError::custom(
              status=503,
              code="IDEMPOTENCY_STORE_UNAVAILABLE",
              message="Idempotency lock store is temporarily unavailable",
            ).to_response(trace_id=ctx.trace_id()),
          )
        }
      }
      if !claimed {
        // Re-check store_key in case the peer finished right before our SET NX
        match (self.kv.get(store_key) catch { _ => None }) {
          Some(raw) =>
            match decode_cached_resp(raw) {
              Some(cached) => {
                release_local_lock()
                if cached.fingerprint != fingerprint {
                  return Some(
                    @core.HttpError::custom(
                      status=409,
                      code="IDEMPOTENCY_CONFLICT",
                      message="Idempotency-Key reused with different request payload",
                    ).to_response(trace_id=ctx.trace_id()),
                  )
                } else {
                  return Some(materialize_replayed_response(cached))
                }
              }
              None => ()
            }
          None => ()
        }
        release_local_lock()
        return Some(
          @core.HttpError::custom(
            status=409,
            code="IDEMPOTENCY_IN_FLIGHT",
            message="A request with this Idempotency-Key is currently in progress",
          ).to_response(trace_id=ctx.trace_id()),
        )
      }
      pending.lock_acquired = true
      ctx.set(idempotency_pending_key, pending)
      None
    }),
  )
  ignore(
    app.on_after_handle(scope=@core.Scope::Global, (ctx, resp) => {
      match ctx.get(idempotency_pending_key) {
        Some(pending) if !pending.finished => {
          defer (if !pending.finished {
            pending.finished = true
            match self.in_flight.get(pending.store_key) {
              Some(cond) => {
                self.in_flight.remove(pending.store_key)
                cond.broadcast()
              }
              None => ()
            }
          })
          let raw_bytes : Bytes = match resp.body {
            @http.Body::Empty => b""
            @http.Body::Text(s) => @utf8.encode(s)
            @http.Body::Bytes(b) => b
            @http.Body::Stream(_) => b""
          }
          // Only cache deterministic 2xx/3xx/4xx responses; never cache 5xx transient server failures.
          // Persist cache entry and release distributed lock in a single protect_from_cancel block
          // so sticky cancellation during kv.put cannot leak lock_key.
          let entry_json : String? = if !(resp.body is @http.Body::Stream(_)) &&
            resp.status < 500 {
            let cookies : Array[String] = []
            for c in resp.cookies {
              let line = c.to_set_cookie_header()
              if !line.is_empty() {
                cookies.push(line)
              }
            }
            let entry : CachedIdemResponse = {
              fingerprint: pending.fingerprint,
              status: resp.status,
              headers: resp.headers.entries(),
              cookies,
              body_b64: @crypto.base64url_encode(raw_bytes[:]),
            }
            Some(encode_cached_resp(entry))
          } else {
            None
          }
          @async.protect_from_cancel(() => {
            match entry_json {
              Some(encoded) =>
                self.kv.put(pending.store_key, encoded, ttl_sec=self.ttl_secs) catch {
                  _ => ()
                }
              None => ()
            }
            if pending.lock_acquired {
              pending.lock_acquired = false
              ignore(
                self.kv.delete_if_equals(pending.lock_key, pending.owner_token) catch {
                  _ => false
                },
              )
            }
          }) catch {
            _ => ()
          }
          resp
        }
        _ => resp
      }
    }),
  )
  ignore(
    app.on_error(scope=@core.Scope::Global, (ctx, _err) => {
      match ctx.get(idempotency_pending_key) {
        Some(pending) if !pending.finished => {
          pending.finished = true
          if pending.lock_acquired {
            pending.lock_acquired = false
            @async.protect_from_cancel(() => {
              ignore(
                self.kv.delete_if_equals(pending.lock_key, pending.owner_token) catch {
                  _ => false
                },
              )
            }) catch {
              _ => ()
            }
          }
          match self.in_flight.get(pending.store_key) {
            Some(cond) => {
              self.in_flight.remove(pending.store_key)
              cond.broadcast()
            }
            None => ()
          }
        }
        _ => ()
      }
      None
    }),
  )
}
