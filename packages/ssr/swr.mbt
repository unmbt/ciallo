///|
const MAX_CACHEABLE_BODY_BYTES : Int64 = 524_288L

///|
const MAX_PRERENDER_MEM_ENTRIES : Int32 = 256

///|
const MAX_PRERENDER_MEM_BYTES : Int64 = 33_554_432L

///|
const SSR_CACHE_HEADER : String = "x-ciallo-ssr-cache"

///|
priv struct CachedPage {
  status : Int32
  stored_at_ms : Int64
  headers : Array[(String, String)]
  body : Bytes
}

///|
/// Bounded FIFO-evicting in-memory cache for `Prerender` mode when `KvStore` is `None`.
/// Prevents OOM DoS from unique query strings or wildcard path explosions.
priv struct BoundedPrerenderCache {
  entries : Map[String, CachedPage]
  order : Array[String]
  mut total_bytes : Int64
  max_entries : Int32
  max_bytes : Int64
}

///|
fn BoundedPrerenderCache::new(
  max_entries~ : Int32 = MAX_PRERENDER_MEM_ENTRIES,
  max_bytes~ : Int64 = MAX_PRERENDER_MEM_BYTES,
) -> BoundedPrerenderCache {
  { entries: Map([]), order: [], total_bytes: 0L, max_entries, max_bytes, }
}

///|
fn cached_page_weight(key : String, page : CachedPage) -> Int64 {
  key.length().to_int64() + page.body.length().to_int64()
}

///|
fn BoundedPrerenderCache::get(
  self : BoundedPrerenderCache,
  key : String,
) -> CachedPage? {
  self.entries.get(key)
}

///|
fn BoundedPrerenderCache::put(
  self : BoundedPrerenderCache,
  key : String,
  page : CachedPage,
) -> Unit {
  let weight = cached_page_weight(key, page)
  if self.max_entries <= 0 || weight > self.max_bytes {
    return
  }
  match self.entries.get(key) {
    Some(old) => {
      self.total_bytes = self.total_bytes - cached_page_weight(key, old)
      for i in 0..<self.order.length() {
        if self.order[i] == key {
          ignore(self.order.remove(i))
          break
        }
      }
    }
    None => ()
  }
  while !self.order.is_empty() &&
        (
          self.entries.length() >= self.max_entries ||
          self.total_bytes + weight > self.max_bytes
        ) {
    let oldest = self.order.remove(0)
    match self.entries.get(oldest) {
      Some(evicted) => {
        self.total_bytes = self.total_bytes -
          cached_page_weight(oldest, evicted)
        self.entries.remove(oldest)
      }
      None => ()
    }
  }
  if self.total_bytes < 0L {
    self.total_bytes = 0L
  }
  self.entries[key] = page
  self.order.push(key)
  self.total_bytes = self.total_bytes + weight
}

///|
priv struct BufferedResponse {
  status : Int32
  headers : Array[(String, String)]
  cookies : Array[@http.Cookie]
  body : Bytes
  cache_status : String
}

///|
priv enum SwrOutcome {
  SharedBuffered(BufferedResponse)
  SingleCallerOnly(Ref[@http.Response?])
}

///|
fn cache_control_has_directive(cc : String, target : String) -> Bool {
  let low = cc.to_lower()
  for part in low.split(",") {
    let dir = part.trim().to_owned()
    if dir == target || dir.has_prefix("\{target}=") {
      return true
    }
  }
  false
}

///|
fn vary_headers_contains(vary_headers : Array[String], name : String) -> Bool {
  let target = name.to_lower()
  for h in vary_headers {
    if h.trim().to_lower() == target {
      return true
    }
  }
  false
}

///|
/// Request-side anti-cache-poisoning guard:
/// - Only GET / HEAD are cache-eligible.
/// - Requests carrying Cookie or Authorization MUST bypass shared cache unless
///   the route rule explicitly lists that header in `cache_vary_headers`.
fn is_request_cache_eligible(
  req : @http.Request,
  vary_headers : Array[String],
) -> Bool {
  if req.meth != @http.Method::Get && req.meth != @http.Method::Head {
    return false
  }
  if req.headers.has("cookie") && !vary_headers_contains(vary_headers, "cookie") {
    return false
  }
  if req.headers.has("authorization") &&
    !vary_headers_contains(vary_headers, "authorization") {
    return false
  }
  true
}

///|

///|
fn has_unlisted_vary_header(
  resp : @http.Response,
  vary_headers : Array[String],
) -> Bool {
  for val in resp.headers.get_all("vary") {
    for part in val.split(",") {
      let tok = part.trim().to_lower().to_owned()
      if tok.is_empty() {
        continue
      }
      if tok == "*" || !vary_headers_contains(vary_headers, tok) {
        return true
      }
    }
  }
  false
}

///|
fn merge_vary_headers(
  headers : @http.Headers,
  vary_headers : Array[String],
) -> Unit {
  if vary_headers.is_empty() {
    return
  }
  let existing : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  for val in headers.get_all("vary") {
    for part in val.split(",") {
      let t = part.trim().to_owned()
      let low = t.to_lower()
      if !t.is_empty() && !seen.contains(low) {
        seen[low] = true
        existing.push(t)
      }
    }
  }
  for h in vary_headers {
    let t = h.trim().to_owned()
    let low = t.to_lower()
    if !t.is_empty() && !seen.contains(low) {
      seen[low] = true
      existing.push(t)
    }
  }
  if !existing.is_empty() {
    headers.set("vary", existing.join(", "))
  }
}

///|
fn query_param_key(pair : String) -> String {
  match pair.find("=") {
    Some(eq_idx) => pair[:eq_idx].to_owned()
    None => pair
  }
}

///|
fn canonicalize_raw_query(raw_query : String) -> String {
  if raw_query.is_empty() {
    return ""
  }
  let parts : Array[(String, Int32, String)] = []
  let mut idx : Int32 = 0
  for seg in raw_query.split("&") {
    let s = seg.to_owned()
    if !s.is_empty() {
      parts.push((query_param_key(s), idx, s))
      idx = idx + 1
    }
  }
  // Stable sort by parameter key only so duplicate-key ordering (e.g. `?sort=price&sort=date`) is preserved
  parts.sort_by((a, b) => {
    let cmp = a.0.compare(b.0)
    if cmp != 0 {
      cmp
    } else {
      a.1.compare(b.1)
    }
  })
  let out : Array[String] = []
  for p in parts {
    out.push(p.2)
  }
  out.join("&")
}

///|
/// Checks whether a response contains private/per-user or unshareable (`Vary: *` or unlisted `Vary` headers)
/// state that must never be cached in shared KvStore or shared across coalesced SingleFlight waiters.
fn is_response_unshareable(
  resp : @http.Response,
  vary_headers : Array[String],
) -> Bool {
  if !resp.cookies.is_empty() || resp.headers.has("set-cookie") {
    return true
  }
  if has_unlisted_vary_header(resp, vary_headers) {
    return true
  }
  match resp.headers.get("cache-control") {
    Some(cc) =>
      cache_control_has_directive(cc, "private") ||
      cache_control_has_directive(cc, "no-store")
    None => false
  }
}

///|
/// Response-side anti-cache-poisoning guard:
/// Only status 200, non-private, non-no-cache, Vary-aligned responses may enter KvStore.
fn is_response_cacheable_headers(
  resp : @http.Response,
  vary_headers : Array[String],
) -> Bool {
  if resp.status != 200 {
    return false
  }
  if is_response_unshareable(resp, vary_headers) {
    return false
  }
  match resp.headers.get("cache-control") {
    Some(cc) if cache_control_has_directive(cc, "no-cache") => return false
    _ => ()
  }
  true
}

///|
fn build_cache_key(
  prefix : String,
  norm_path : String,
  raw_query : String,
  headers : @http.Headers,
  vary_headers : Array[String],
) -> String {
  let canon_query = canonicalize_raw_query(raw_query)
  let path_and_query = if canon_query.is_empty() {
    norm_path
  } else {
    "\{norm_path}?\{canon_query}"
  }
  let base = "\{prefix}GET:\{path_and_query}"
  if vary_headers.is_empty() {
    return base
  }
  // Canonical sorted lowercase vary header names hashed via SHA-256 to prevent
  // key collisions and avoid leaking raw Cookie/Authorization values in KV keys.
  let norm_names : Array[String] = []
  for h in vary_headers {
    let low = h.trim().to_lower().to_owned()
    if !low.is_empty() && !norm_names.contains(low) {
      norm_names.push(low)
    }
  }
  norm_names.sort()
  let buf = @buffer.Buffer()
  for name in norm_names {
    let val = headers.get(name).unwrap_or("")
    let name_bytes = @utf8.encode(name)
    let val_bytes = @utf8.encode(val)
    buf.write_bytesview(@utf8.encode("\{name_bytes.length()}:"))
    buf.write_bytesview(name_bytes)
    buf.write_bytesview(@utf8.encode("=\{val_bytes.length()}:"))
    buf.write_bytesview(val_bytes)
    buf.write_byte(b'\n')
  }
  let digest = @crypto.sha256_hex(buf.to_bytes())
  "\{base}:v=\{digest}"
}

///|
fn encode_cached_page(page : CachedPage) -> String {
  let hdr_arr : Array[Json] = []
  for pair in page.headers {
    hdr_arr.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
  }
  let b64 = @base64.encode(page.body[:])
  let obj : Map[String, Json] = Map([
    ("v", Json::number(1.0)),
    ("status", Json::number(page.status.to_double())),
    ("stored_at_ms", Json::string(page.stored_at_ms.to_string())),
    ("headers", Json::array(hdr_arr)),
    ("body_b64", Json::string(b64)),
  ])
  Json::object(obj).stringify()
}

///|
fn decode_cached_page(raw : String) -> CachedPage? {
  let parsed = @json.parse(raw) catch { _ => return None }
  match parsed {
    Object(map) => {
      let status : Int32 = match map.get("status") {
        Some(Number(n, ..)) => n.to_int()
        _ => return None
      }
      let stored_at_ms : Int64 = match map.get("stored_at_ms") {
        Some(String(s)) => @string.parse_int64(s) catch { _ => return None }
        Some(Number(n, ..)) => n.to_int64()
        _ => return None
      }
      let headers : Array[(String, String)] = []
      match map.get("headers") {
        Some(Array(arr)) =>
          for item in arr {
            match item {
              Array([String(k), String(v)]) => headers.push((k, v))
              _ => return None
            }
          }
        _ => return None
      }
      let body = match map.get("body_b64") {
        Some(String(b64)) => @base64.decode(b64[:]) catch { _ => return None }
        _ => return None
      }
      Some({ status, stored_at_ms, headers, body, })
    }
    _ => None
  }
}

///|
fn response_with_cache_header(
  resp : @http.Response,
  cache_status : String,
) -> @http.Response {
  let h = resp.headers.clone()
  h.set(SSR_CACHE_HEADER, cache_status)
  { ..resp, headers: h, }
}

///|
fn CachedPage::to_response(
  self : CachedPage,
  cache_status : String,
  vary_headers~ : Array[String] = [],
) -> @http.Response {
  let headers = @http.Headers::Headers()
  for pair in self.headers {
    headers.append(pair.0, pair.1)
  }
  merge_vary_headers(headers, vary_headers)
  headers.set(SSR_CACHE_HEADER, cache_status)
  let body : @http.Body = if self.body.is_empty() {
    @http.Body::Empty
  } else {
    @http.Body::Bytes(self.body)
  }
  @http.Response::Response(status=self.status, headers~, body~)
}

///|
fn BufferedResponse::to_response(self : BufferedResponse) -> @http.Response {
  let headers = @http.Headers::Headers()
  for pair in self.headers {
    headers.append(pair.0, pair.1)
  }
  headers.set(SSR_CACHE_HEADER, self.cache_status)
  let body : @http.Body = if self.body.is_empty() {
    @http.Body::Empty
  } else {
    @http.Body::Bytes(self.body)
  }
  @http.Response::Response(
    status=self.status,
    headers~,
    cookies=self.cookies.copy(),
    body~,
  )
}

///|
/// Reconstructs a ByteStream that replays already-read `prefix_chunks` first
/// before streaming the remainder of `inner` (preserving `inner.cancel`).
fn prepend_stream_chunks(
  prefix_chunks : Array[Bytes],
  inner : @http.ByteStream,
) -> @http.ByteStream {
  let idx : Ref[Int32] = { val: 0, }
  let cancelled : Ref[Bool] = { val: false, }
  @http.ByteStream::ByteStream(
    next_chunk=() => {
      if cancelled.val {
        return None
      }
      if idx.val < prefix_chunks.length() {
        let c = prefix_chunks[idx.val]
        idx.val = idx.val + 1
        Some(c)
      } else {
        (inner.next_chunk)()
      }
    },
    cancel=reason => {
      cancelled.val = true
      (inner.cancel)(reason)
    },
  )
}

///|
/// Attempts to collect `resp` into a cacheable byte snapshot (<= 512 KiB).
/// Guarantees `stream.cancel` runs via `defer` if buffering raises or is cancelled mid-stream.
async fn try_buffer_for_cache(
  resp : @http.Response,
) -> Result[Bytes, @http.Response] raise SsrError {
  match resp.body {
    @http.Body::Empty => Ok(b"")
    @http.Body::Bytes(b) =>
      if b.length().to_int64() <= MAX_CACHEABLE_BODY_BYTES {
        Ok(b)
      } else {
        Err(resp)
      }
    @http.Body::Text(s) => {
      let b = @utf8.encode(s)
      if b.length().to_int64() <= MAX_CACHEABLE_BODY_BYTES {
        Ok(b)
      } else {
        Err(resp)
      }
    }
    @http.Body::Stream(stream) => {
      let mut handed_off = false
      defer (if !handed_off { (stream.cancel)("swr_buffer_aborted") })
      let chunks : Array[Bytes] = []
      let mut total = 0L
      for ;; {
        let next = (stream.next_chunk)() catch {
          err =>
            raise SsrError::UpstreamFailure(
              "error reading SSR response stream: \{err}",
            )
        }
        match next {
          Some(chunk) => {
            chunks.push(chunk)
            total = total + chunk.length().to_int64()
            if total > MAX_CACHEABLE_BODY_BYTES {
              let rebuilt = prepend_stream_chunks(chunks, stream)
              handed_off = true
              return Err({ ..resp, body: @http.Body::Stream(rebuilt), })
            }
          }
          None => {
            handed_off = true
            break
          }
        }
      }
      let buf = @buffer.Buffer()
      for c in chunks {
        buf.write_bytesview(c)
      }
      Ok(buf.to_bytes())
    }
  }
}

///|
async fn SsrBundle::render_and_maybe_store_inner(
  self : SsrBundle,
  ctx : @core.Context,
  req : @http.Request,
  cache_key : String,
  store_kv : (&@runtime.KvStore, Int32?)?,
  store_mem : Bool,
  vary_headers : Array[String],
  reset_depth : Bool,
) -> SwrOutcome raise SsrError {
  let (ssr_ctx, loopback_cookies) = build_render_context(
    ctx,
    req,
    self.options.max_loopback_depth,
    reset_depth~,
  )
  let raw_resp = self.engine.render(req, ssr_ctx)
  let resp = merge_loopback_cookies(raw_resp, loopback_cookies)
  if is_response_unshareable(resp, vary_headers) {
    return SwrOutcome::SingleCallerOnly({
      val: Some(response_with_cache_header(resp, "BYPASS")),
    })
  }
  if !is_response_cacheable_headers(resp, vary_headers) {
    match resp.body {
      @http.Body::Empty =>
        return SwrOutcome::SharedBuffered({
          status: resp.status,
          headers: resp.headers.entries(),
          cookies: resp.cookies.copy(),
          body: b"",
          cache_status: "BYPASS",
        })
      @http.Body::Bytes(b) =>
        return SwrOutcome::SharedBuffered({
          status: resp.status,
          headers: resp.headers.entries(),
          cookies: resp.cookies.copy(),
          body: b,
          cache_status: "BYPASS",
        })
      @http.Body::Text(s) =>
        return SwrOutcome::SharedBuffered({
          status: resp.status,
          headers: resp.headers.entries(),
          cookies: resp.cookies.copy(),
          body: @utf8.encode(s),
          cache_status: "BYPASS",
        })
      @http.Body::Stream(_) =>
        return SwrOutcome::SingleCallerOnly({
          val: Some(response_with_cache_header(resp, "BYPASS")),
        })
    }
  }
  match try_buffer_for_cache(resp) {
    Ok(bytes) => {
      let cached_headers = resp.headers.clone()
      merge_vary_headers(cached_headers, vary_headers)
      let page : CachedPage = {
        status: resp.status,
        stored_at_ms: ctx.clock().now_ms(),
        headers: cached_headers.entries(),
        body: bytes,
      }
      match store_kv {
        Some((kv, ttl_opt)) => {
          let encoded = encode_cached_page(page)
          kv.put(cache_key[:], encoded[:], ttl_sec?=ttl_opt) catch {
            _ => ()
          }
        }
        None => ()
      }
      if store_mem {
        self.prerender_mem.put(cache_key, page)
      }
      SwrOutcome::SharedBuffered({
        status: page.status,
        headers: page.headers,
        cookies: [],
        body: page.body,
        cache_status: "MISS",
      })
    }
    Err(large_resp) =>
      SwrOutcome::SingleCallerOnly({
        val: Some(response_with_cache_header(large_resp, "BYPASS")),
      })
  }
}

///|
/// Renders and optionally buffers/stores the page under a single unified `timeout_ms` budget
/// (so a slow `Body::Stream` inside `try_buffer_for_cache` cannot outlive `render_timeout_ms`).
async fn SsrBundle::render_and_maybe_store(
  self : SsrBundle,
  ctx : @core.Context,
  req : @http.Request,
  cache_key : String,
  store_kv : (&@runtime.KvStore, Int32?)?,
  store_mem : Bool,
  vary_headers : Array[String],
  timeout_ms : Int32,
  reset_depth~ : Bool = false,
) -> SwrOutcome raise SsrError {
  if timeout_ms <= 0 {
    return self.render_and_maybe_store_inner(
      ctx, req, cache_key, store_kv, store_mem, vary_headers, reset_depth,
    )
  }
  let res = @async.with_timeout_opt(timeout_ms, () => {
    self.render_and_maybe_store_inner(
      ctx, req, cache_key, store_kv, store_mem, vary_headers, reset_depth,
    )
  }) catch {
    err => raise as_ssr_error(err)
  }
  match res {
    Some(outcome) => outcome
    None => raise SsrError::RenderTimeout(timeout_ms~)
  }
}

///|
fn discard_swr_outcome(outcome : SwrOutcome, reason : String) -> Unit {
  match outcome {
    SwrOutcome::SingleCallerOnly(slot) =>
      match slot.val {
        Some(resp) => {
          slot.val = None
          match resp.body {
            @http.Body::Stream(s) => (s.cancel)(reason)
            _ => ()
          }
        }
        None => ()
      }
    SwrOutcome::SharedBuffered(_) => ()
  }
}

///|
async fn SsrBundle::unwrap_swr_outcome(
  self : SsrBundle,
  outcome : SwrOutcome,
  ctx : @core.Context,
  req : @http.Request,
) -> @http.Response raise SsrError {
  match outcome {
    SwrOutcome::SharedBuffered(buf) => buf.to_response()
    SwrOutcome::SingleCallerOnly(slot) =>
      match slot.val {
        Some(resp) => {
          slot.val = None
          resp
        }
        None => {
          let (ssr_ctx, loopback_cookies) = build_render_context(
            ctx,
            req,
            self.options.max_loopback_depth,
          )
          let resp = merge_loopback_cookies(
            render_with_timeout(
              self.engine,
              req,
              ssr_ctx,
              self.options.render_timeout_ms,
            ),
            loopback_cookies,
          )
          response_with_cache_header(resp, "BYPASS")
        }
      }
  }
}

///|
fn make_detached_get_request(
  req : @http.Request,
  strip_depth_header~ : Bool = false,
) -> @http.Request {
  let headers = req.headers.clone()
  if strip_depth_header {
    headers.remove(LOOPBACK_DEPTH_HEADER)
  }
  { meth: @http.Method::Get, url: req.url, headers, body: @http.Body::Empty, }
}

///|
async fn SsrBundle::handle_prerender(
  self : SsrBundle,
  ctx : @core.Context,
  req : @http.Request,
  norm_path : String,
  vary_headers : Array[String],
) -> @http.Response raise SsrError {
  if !is_request_cache_eligible(req, vary_headers) {
    let (ssr_ctx, loopback_cookies) = build_render_context(
      ctx,
      req,
      self.options.max_loopback_depth,
    )
    let resp = merge_loopback_cookies(
      render_with_timeout(
        self.engine,
        req,
        ssr_ctx,
        self.options.render_timeout_ms,
      ),
      loopback_cookies,
    )
    return response_with_cache_header(resp, "BYPASS")
  }
  let cache_key = build_cache_key(
    "\{self.options.cache_key_prefix}prerender:",
    norm_path,
    req.url.raw_query,
    req.headers,
    vary_headers,
  )
  // Always fetch full GET representation from origin on cache miss so HEAD never poisons cache with empty body
  let origin_req = if req.meth == @http.Method::Head {
    make_detached_get_request(req)
  } else {
    req
  }
  match self.kv {
    Some(kv) => {
      let cached_raw = kv.get(cache_key[:]) catch { _ => None }
      match cached_raw {
        Some(raw) =>
          match decode_cached_page(raw) {
            Some(page) => return page.to_response("HIT", vary_headers~)
            None => ()
          }
        None => ()
      }
      let outcome = self.single_flight.do_once(cache_key[:], () => {
        self.render_and_maybe_store(
          ctx,
          origin_req,
          cache_key,
          Some((kv, None)),
          false,
          vary_headers,
          self.options.render_timeout_ms,
        )
      }) catch {
        err => raise as_ssr_error(err)
      }
      self.unwrap_swr_outcome(outcome, ctx, origin_req)
    }
    None => {
      match self.prerender_mem.get(cache_key) {
        Some(page) => return page.to_response("HIT", vary_headers~)
        None => ()
      }
      let outcome = self.single_flight.do_once(cache_key[:], () => {
        self.render_and_maybe_store(
          ctx,
          origin_req,
          cache_key,
          None,
          true,
          vary_headers,
          self.options.render_timeout_ms,
        )
      }) catch {
        err => raise as_ssr_error(err)
      }
      self.unwrap_swr_outcome(outcome, ctx, origin_req)
    }
  }
}

///|
async fn SsrBundle::handle_swr(
  self : SsrBundle,
  ctx : @core.Context,
  req : @http.Request,
  norm_path : String,
  ttl_secs : Int32,
  stale_while_revalidate_secs : Int32,
  vary_headers : Array[String],
) -> @http.Response raise SsrError {
  if !is_request_cache_eligible(req, vary_headers) {
    let (ssr_ctx, loopback_cookies) = build_render_context(
      ctx,
      req,
      self.options.max_loopback_depth,
    )
    let resp = merge_loopback_cookies(
      render_with_timeout(
        self.engine,
        req,
        ssr_ctx,
        self.options.render_timeout_ms,
      ),
      loopback_cookies,
    )
    return response_with_cache_header(resp, "BYPASS")
  }
  let kv = match self.kv {
    Some(k) => k
    None => {
      let (ssr_ctx, loopback_cookies) = build_render_context(
        ctx,
        req,
        self.options.max_loopback_depth,
      )
      let resp = merge_loopback_cookies(
        render_with_timeout(
          self.engine,
          req,
          ssr_ctx,
          self.options.render_timeout_ms,
        ),
        loopback_cookies,
      )
      return response_with_cache_header(resp, "BYPASS")
    }
  }
  let eff_ttl = if ttl_secs < 0 { 0 } else { ttl_secs }
  let eff_swr = if stale_while_revalidate_secs < 0 {
    0
  } else {
    stale_while_revalidate_secs
  }
  let total_ttl_secs_i64 = eff_ttl.to_int64() + eff_swr.to_int64()
  let kv_ttl : Int32? = if total_ttl_secs_i64 > 0L {
    let clamped = if total_ttl_secs_i64 > 2_147_483_647L {
      2_147_483_647
    } else {
      total_ttl_secs_i64.to_int()
    }
    Some(clamped)
  } else {
    None
  }
  let cache_key = build_cache_key(
    "\{self.options.cache_key_prefix}swr:",
    norm_path,
    req.url.raw_query,
    req.headers,
    vary_headers,
  )
  let cached_raw = kv.get(cache_key[:]) catch { _ => None }
  match cached_raw {
    Some(raw) =>
      match decode_cached_page(raw) {
        Some(page) => {
          let now_ms = ctx.clock().now_ms()
          let age_ms = if now_ms > page.stored_at_ms {
            now_ms - page.stored_at_ms
          } else {
            0L
          }
          let fresh_ms = eff_ttl.to_int64() * 1000L
          let max_stale_ms = total_ttl_secs_i64 * 1000L
          if age_ms < fresh_ms {
            return page.to_response("HIT", vary_headers~)
          }
          if age_ms < max_stale_ms {
            let reval_key = "reval:\{cache_key}"
            let reval_req = make_detached_get_request(
              req,
              strip_depth_header=true,
            )
            let bg_ctx = ctx.detach_for_background(reval_req)
            let reval_timeout = self.options.swr_revalidate_timeout_ms
            ctx
            .exec_ctx()
            .wait_until(() => {
              defer bg_ctx.run_background_cleanups()
              let run_reval : async () -> Unit = () => {
                let outcome = self.single_flight.do_once(reval_key[:], () => {
                  self.render_and_maybe_store(
                    bg_ctx,
                    reval_req,
                    cache_key,
                    Some((kv, kv_ttl)),
                    false,
                    vary_headers,
                    reval_timeout,
                    reset_depth=true,
                  )
                })
                discard_swr_outcome(outcome, "swr_reval_discarded")
              }
              if reval_timeout > 0 {
                ignore(
                  @async.with_timeout_opt(reval_timeout, run_reval) catch {
                    _ => None
                  },
                )
              } else {
                run_reval() catch {
                  _ => ()
                }
              }
            })
            return page.to_response("STALE", vary_headers~)
          }
        }
        None => ()
      }
    None => ()
  }
  // Always fetch full GET representation from origin on cache miss so HEAD never poisons cache with empty body
  let origin_req = if req.meth == @http.Method::Head {
    make_detached_get_request(req)
  } else {
    req
  }
  let outcome = self.single_flight.do_once(cache_key[:], () => {
    self.render_and_maybe_store(
      ctx,
      origin_req,
      cache_key,
      Some((kv, kv_ttl)),
      false,
      vary_headers,
      self.options.render_timeout_ms,
    )
  }) catch {
    err => raise as_ssr_error(err)
  }
  self.unwrap_swr_outcome(outcome, ctx, origin_req)
}
