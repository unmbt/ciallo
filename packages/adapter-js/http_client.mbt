///|
/// Cross-runtime JS/Edge `@runtime.HttpClient` built on global Web `fetch` + `AbortController`.
/// Supports true streaming outbound `Body::Stream` (`ReadableStream` + `duplex: "half"`),
/// streaming inbound responses via `ByteStream::with_cleanup`, `total_timeout_ms`,
/// `idle_read_timeout_ms`, `max_response_bytes`, and immediate upstream abort on cancellation.

///|
#external
priv type JsAbortController

///|
#external
priv type JsStreamReader

///|
extern "js" fn js_new_abort_controller() -> JsAbortController =
  #| () => new AbortController()

///|
extern "js" fn js_abort_controller_abort(
  ctrl : JsAbortController,
  reason : String,
) -> Unit =
  #| (ctrl, reason) => { try { ctrl.abort(reason); } catch (_) {} }

///|
extern "js" fn js_arm_timeout(
  ctrl : JsAbortController,
  timeout_ms : Int32,
) -> Unit =
  #| (ctrl, timeoutMs) => {
  #|   if (timeoutMs > 0) {
  #|     ctrl.__cialloTimer = setTimeout(() => {
  #|       try { ctrl.abort(new Error("timeout")); } catch (_) {}
  #|     }, timeoutMs);
  #|   }
  #| }

///|
extern "js" fn js_clear_timeout(ctrl : JsAbortController) -> Unit =
  #| (ctrl) => {
  #|   if (ctrl.__cialloTimer != null) {
  #|     clearTimeout(ctrl.__cialloTimer);
  #|     ctrl.__cialloTimer = null;
  #|   }
  #| }

///|
extern "js" fn js_fetch_request(
  url : String,
  meth : String,
  headers_flat : FixedArray[String],
  has_body : Bool,
  body_bytes : Bytes,
  ctrl : JsAbortController,
  follow_redirects : Bool,
) -> @js_async.Promise[JsResponse] =
  #| (url, method, headersFlat, hasBody, bodyBytes, ctrl, followRedirects) => {
  #|   const headers = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     headers.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   const init = {
  #|     method,
  #|     headers,
  #|     signal: ctrl.signal,
  #|     redirect: followRedirects ? "follow" : "manual",
  #|   };
  #|   if (hasBody && method !== "GET" && method !== "HEAD") {
  #|     init.body = bodyBytes;
  #|   }
  #|   return fetch(url, init);
  #| }

///|
extern "js" fn js_fetch_stream_request(
  url : String,
  meth : String,
  headers_flat : FixedArray[String],
  body_stream : @js_async.JsReadableStream,
  ctrl : JsAbortController,
  follow_redirects : Bool,
) -> @js_async.Promise[JsResponse] =
  #| (url, method, headersFlat, bodyStream, ctrl, followRedirects) => {
  #|   const headers = new Headers();
  #|   for (let i = 0; i + 1 < headersFlat.length; i += 2) {
  #|     headers.append(headersFlat[i], headersFlat[i + 1]);
  #|   }
  #|   const init = {
  #|     method,
  #|     headers,
  #|     signal: ctrl.signal,
  #|     redirect: followRedirects ? "follow" : "manual",
  #|   };
  #|   if (method !== "GET" && method !== "HEAD") {
  #|     init.body = bodyStream;
  #|     init.duplex = "half";
  #|   }
  #|   return fetch(url, init);
  #| }

///|
extern "js" fn js_resp_status(resp : JsResponse) -> Int32 =
  #| (resp) => resp.status | 0

///|
extern "js" fn js_resp_headers_flat(resp : JsResponse) -> FixedArray[String] =
  #| (resp) => {
  #|   const out = [];
  #|   if (resp.headers && typeof resp.headers.forEach === "function") {
  #|     resp.headers.forEach((v, k) => { out.push(String(k), String(v)); });
  #|   }
  #|   return out;
  #| }

///|
extern "js" fn js_resp_has_body(resp : JsResponse) -> Bool =
  #| (resp) => resp.body != null

///|
extern "js" fn js_resp_get_reader(resp : JsResponse) -> JsStreamReader =
  #| (resp) => resp.body.getReader()

///|
extern "js" fn js_reader_read_with_timeout(
  reader : JsStreamReader,
  timeout_ms : Int32,
) -> @js_async.Promise[JsPullChunk] =
  #| async (reader, timeoutMs) => {
  #|   const readP = reader.read();
  #|   if (timeoutMs <= 0) {
  #|     const res = await readP;
  #|     if (!res || res.done) return { done: true, timedOut: false, value: null };
  #|     const val = res.value instanceof Uint8Array ? res.value : new Uint8Array(res.value);
  #|     return { done: false, timedOut: false, value: val };
  #|   }
  #|   let timer = null;
  #|   try {
  #|     const raced = await Promise.race([
  #|       readP.then((r) => ({ kind: "read", res: r })),
  #|       new Promise((resolve) => {
  #|         timer = setTimeout(() => resolve({ kind: "timeout" }), timeoutMs);
  #|       }),
  #|     ]);
  #|     if (raced.kind === "timeout") {
  #|       readP.catch(() => {});
  #|       return { done: false, timedOut: true, value: null };
  #|     }
  #|     const r = raced.res;
  #|     if (!r || r.done) return { done: true, timedOut: false, value: null };
  #|     const val = r.value instanceof Uint8Array ? r.value : new Uint8Array(r.value);
  #|     return { done: false, timedOut: false, value: val };
  #|   } finally {
  #|     if (timer != null) clearTimeout(timer);
  #|   }
  #| }

///|
extern "js" fn js_pull_chunk_done(chunk : JsPullChunk) -> Bool =
  #| (c) => !c || !!c.done

///|
extern "js" fn js_pull_chunk_timed_out(chunk : JsPullChunk) -> Bool =
  #| (c) => !!c && !!c.timedOut

///|
extern "js" fn js_pull_chunk_bytes(chunk : JsPullChunk) -> Bytes =
  #| (c) => c.value

///|
extern "js" fn js_reader_cancel(
  reader : JsStreamReader,
  reason : String,
) -> Unit =
  #| (reader, reason) => {
  #|   try {
  #|     const p = reader.cancel(reason);
  #|     if (p && typeof p.catch === "function") p.catch(() => {});
  #|   } catch (_) {}
  #| }

///|
extern "js" fn js_resp_array_buffer_bytes(
  resp : JsResponse,
) -> @js_async.Promise[Bytes] =
  #| async (resp) => new Uint8Array(await resp.arrayBuffer())

///|
fn is_js_streaming_ct(ct : String) -> Bool {
  let lower = ct.to_lower()
  lower.contains("text/event-stream") || lower.contains("application/x-ndjson")
}

///|
fn compute_js_read_timeout_ms(
  deadline_ms : Int64?,
  idle_read_timeout_ms : Int32?,
) -> (Int32?, Bool) {
  let mut budget : Int32? = None
  let mut from_total = false
  match deadline_ms {
    Some(dl) => {
      let rem = dl - @async.now()
      if rem <= 0L {
        return (Some(0), true)
      }
      let rem_i32 = if rem > 2_147_483_647L {
        2_147_483_647
      } else {
        rem.to_int()
      }
      budget = Some(rem_i32)
      from_total = true
    }
    None => ()
  }
  match idle_read_timeout_ms {
    Some(idle) if idle > 0 =>
      match budget {
        Some(cur) if cur <= idle => ()
        _ => {
          budget = Some(idle)
          from_total = false
        }
      }
    _ => ()
  }
  (budget, from_total)
}

///|
fn build_outbound_js_readable_stream(
  stream : @http.ByteStream,
) -> @js_async.JsReadableStream {
  let closed = Ref(false)
  let on_cancel = () => {
    if !closed.val {
      closed.val = true
      (stream.cancel)("fetch_outbound_closed")
    }
  }
  let pull_next = () => {
    @js_async.Promise::from_async(() => {
      let mut result = js_pull_done()
      while !closed.val {
        let next = (stream.next_chunk)() catch {
          _ => {
            on_cancel()
            break
          }
        }
        match next {
          Some(chunk) =>
            if !chunk.is_empty() {
              if !closed.val {
                result = js_pull_value(chunk)
              }
              break
            }
          None => {
            on_cancel()
            break
          }
        }
      }
      result
    })
  }
  js_make_pull_stream(pull_next, on_cancel)
}

///|
async fn read_js_reader_chunk_with_timeout(
  reader : JsStreamReader,
  deadline_ms : Int64?,
  idle_read_timeout_ms : Int32?,
  url : String,
) -> Bytes? raise @runtime.RuntimeError {
  let (timeout_opt, is_total) = compute_js_read_timeout_ms(
    deadline_ms, idle_read_timeout_ms,
  )
  let ms = match timeout_opt {
    Some(0) =>
      raise @runtime.RuntimeError::Timeout(
        "fetch response stream from \{url} exceeded total_timeout_ms",
      )
    Some(v) => v
    None => 0
  }
  let raw_chunk = js_reader_read_with_timeout(reader, ms).wait() catch {
    err => {
      let msg = err.to_string()
      if msg.contains("timeout") || msg.contains("AbortError") {
        raise @runtime.RuntimeError::Timeout(
          "fetch response stream from \{url} aborted/timed out: \{msg}",
        )
      }
      raise @runtime.RuntimeError::IoFailure(
        "fetch response stream read failed: \{msg}",
      )
    }
  }
  if js_pull_chunk_timed_out(raw_chunk) {
    if is_total {
      raise @runtime.RuntimeError::Timeout(
        "fetch response stream from \{url} exceeded total_timeout_ms",
      )
    } else {
      raise @runtime.RuntimeError::Timeout(
        "fetch response stream from \{url} exceeded idle_read_timeout_ms (\{ms}ms)",
      )
    }
  }
  if js_pull_chunk_done(raw_chunk) {
    None
  } else {
    Some(js_pull_chunk_bytes(raw_chunk))
  }
}

///|
/// JavaScript / Edge outbound HTTP client implementing `@runtime.HttpClient`.
pub struct FetchHttpClient {
  priv timeout_ms : Int32
  priv follow_redirects : Bool
  priv max_redirects : Int32
  priv max_response_bytes : Int64
}

///|
/// Creates a Fetch-based `@runtime.HttpClient` with `AbortController` timeout & cancellation support,
/// symmetric `follow_redirects` / `max_redirects` / `max_response_bytes` options matching
/// `@ciallo_native.native_http_client` (both default to a 16 MiB response cap and redirect cap of 5).
pub fn fetch_http_client(
  timeout_ms~ : Int32 = 30_000,
  follow_redirects~ : Bool = true,
  max_redirects~ : Int32 = 5,
  max_response_bytes~ : Int64 = 16_777_216L,
) -> FetchHttpClient {
  { timeout_ms, follow_redirects, max_redirects, max_response_bytes, }
}

///|
extern "js" fn js_resolve_http_redirect_url(
  current_url : String,
  location : String,
) -> String =
  #| (currentUrl, location) => {
  #|   try {
  #|     const u = new URL(location, currentUrl);
  #|     if (u.protocol !== "http:" && u.protocol !== "https:") return "";
  #|     return u.href;
  #|   } catch (_) {
  #|     return "";
  #|   }
  #| }

///|
extern "js" fn js_url_origin(url : String) -> String =
  #| (url) => {
  #|   try { return new URL(url).origin; } catch (_) { return ""; }
  #| }

///|
fn is_js_redirect_status(code : Int32) -> Bool {
  code == 301 || code == 302 || code == 303 || code == 307 || code == 308
}

///|
fn flatten_js_headers(
  headers : @http.Headers,
  decompress : Bool,
) -> FixedArray[String] {
  let pairs : Array[String] = []
  let mut has_accept_encoding = false
  for pair in headers.entries() {
    if pair.0.to_lower() == "accept-encoding" {
      has_accept_encoding = true
    }
    pairs.push(pair.0)
    pairs.push(pair.1)
  }
  if !decompress && !has_accept_encoding {
    pairs.push("accept-encoding")
    pairs.push("identity")
  }
  FixedArray::from_array(pairs)
}

///|
async fn FetchHttpClient::send_impl(
  self : FetchHttpClient,
  req : @http.Request,
  options : @runtime.HttpSendOptions,
  hop_timeout_ms? : Int32,
) -> @http.Response raise @runtime.RuntimeError {
  let effective_follow_redirects = options.follow_redirects &&
    self.follow_redirects
  if effective_follow_redirects {
    return self.send_following_redirects(
      req,
      options,
      hook?=options.on_redirect,
    )
  }
  let headers_flat = flatten_js_headers(req.headers, options.decompress)
  let effective_max_bytes = match options.max_response_bytes {
    Some(limit) => limit
    None => self.max_response_bytes
  }
  let effective_timeout_ms = match hop_timeout_ms {
    Some(t) => t
    None =>
      match options.total_timeout_ms {
        Some(t) => t
        None => self.timeout_ms
      }
  }
  let stream_deadline_ms : Int64? = match options.total_timeout_ms {
    Some(t) if t > 0 => Some(@async.now() + t.to_int64())
    _ => None
  }
  let ctrl = js_new_abort_controller()
  js_arm_timeout(ctrl, effective_timeout_ms)
  let completed = Ref(false)
  let transferred_to_stream = Ref(false)
  defer (if !transferred_to_stream.val {
    js_clear_timeout(ctrl)
    if !completed.val {
      js_abort_controller_abort(ctrl, "cancelled")
    }
  })
  let req_url = req.url.to_string()
  let js_resp = match req.body {
    @http.Body::Stream(out_stream) => {
      let readable = build_outbound_js_readable_stream(out_stream)
      js_fetch_stream_request(
        req_url,
        req.meth.as_str(),
        headers_flat,
        readable,
        ctrl,
        effective_follow_redirects,
      ).wait() catch {
        err => {
          let msg = err.to_string()
          if msg.contains("timeout") || msg.contains("AbortError") {
            raise @runtime.RuntimeError::Timeout(
              "fetch request to \{req_url} aborted/timed out: \{msg}",
            )
          }
          raise @runtime.RuntimeError::IoFailure(
            "fetch request to \{req_url} failed: \{msg}",
          )
        }
      }
    }
    @http.Body::Empty =>
      js_fetch_request(
        req_url,
        req.meth.as_str(),
        headers_flat,
        false,
        b"",
        ctrl,
        effective_follow_redirects,
      ).wait() catch {
        err => {
          let msg = err.to_string()
          if msg.contains("timeout") || msg.contains("AbortError") {
            raise @runtime.RuntimeError::Timeout(
              "fetch request to \{req_url} aborted/timed out: \{msg}",
            )
          }
          raise @runtime.RuntimeError::IoFailure(
            "fetch request to \{req_url} failed: \{msg}",
          )
        }
      }
    @http.Body::Text(s) =>
      js_fetch_request(
        req_url,
        req.meth.as_str(),
        headers_flat,
        true,
        @utf8.encode(s),
        ctrl,
        effective_follow_redirects,
      ).wait() catch {
        err => {
          let msg = err.to_string()
          if msg.contains("timeout") || msg.contains("AbortError") {
            raise @runtime.RuntimeError::Timeout(
              "fetch request to \{req_url} aborted/timed out: \{msg}",
            )
          }
          raise @runtime.RuntimeError::IoFailure(
            "fetch request to \{req_url} failed: \{msg}",
          )
        }
      }
    @http.Body::Bytes(b) =>
      js_fetch_request(
        req_url,
        req.meth.as_str(),
        headers_flat,
        true,
        b,
        ctrl,
        effective_follow_redirects,
      ).wait() catch {
        err => {
          let msg = err.to_string()
          if msg.contains("timeout") || msg.contains("AbortError") {
            raise @runtime.RuntimeError::Timeout(
              "fetch request to \{req_url} aborted/timed out: \{msg}",
            )
          }
          raise @runtime.RuntimeError::IoFailure(
            "fetch request to \{req_url} failed: \{msg}",
          )
        }
      }
  }
  let status = js_resp_status(js_resp)
  let resp_flat = js_resp_headers_flat(js_resp)
  let resp_headers = @http.Headers::Headers()
  let mut i = 0
  while i + 1 < resp_flat.length() {
    resp_headers.append(resp_flat[i], resp_flat[i + 1])
    i += 2
  }
  let bodyless = req.meth == @http.Method::Head ||
    status == 204 ||
    status == 205 ||
    status == 304 ||
    (status >= 100 && status < 200)
  let ct = resp_headers.get("content-type").unwrap_or("")
  let should_stream = !bodyless &&
    js_resp_has_body(js_resp) &&
    (options.stream_response || is_js_streaming_ct(ct))
  if should_stream {
    // Only keep AbortController timer armed across stream lifetime when caller
    // explicitly specified `total_timeout_ms`.
    if stream_deadline_ms is None {
      js_clear_timeout(ctrl)
    }
    transferred_to_stream.val = true
    completed.val = true
    let reader = js_resp_get_reader(js_resp)
    let reached_eof : Ref[Bool] = { val: false, }
    let total_read : Ref[Int64] = { val: 0L, }
    let cancel_reason : Ref[String] = { val: "stream_closed", }
    let max_bytes = effective_max_bytes
    let idle_ms = options.idle_read_timeout_ms
    let raw_stream = @http.ByteStream::ByteStream(
      next_chunk=() => {
        let chunk_opt = read_js_reader_chunk_with_timeout(
          reader, stream_deadline_ms, idle_ms, req_url,
        )
        match chunk_opt {
          Some(b) => {
            total_read.val = total_read.val + b.length().to_int64()
            if max_bytes > 0L && total_read.val > max_bytes {
              cancel_reason.val = "payload_too_large"
              raise @http.StreamError::PayloadTooLarge(max_bytes)
            }
            Some(b)
          }
          None => {
            reached_eof.val = true
            None
          }
        }
      },
      cancel=reason => cancel_reason.val = reason,
    )
    let wrapped = raw_stream.with_cleanup(() => {
      js_clear_timeout(ctrl)
      if reached_eof.val {
        js_reader_cancel(reader, "eof")
      } else {
        js_reader_cancel(reader, cancel_reason.val)
        js_abort_controller_abort(ctrl, cancel_reason.val)
      }
    })
    return @http.Response::Response(
      status~,
      headers=resp_headers,
      body=@http.Body::Stream(wrapped),
    )
  }
  if bodyless || !js_resp_has_body(js_resp) {
    completed.val = true
    return @http.Response::Response(
      status~,
      headers=resp_headers,
      body=@http.Body::Empty,
    )
  }
  // Buffered path: when max_response_bytes or idle_read_timeout_ms is in effect,
  // drain via reader so bounds and per-chunk idle timeout are enforced incrementally.
  let has_incremental_limits = effective_max_bytes > 0L ||
    options.idle_read_timeout_ms is Some(_)
  if has_incremental_limits {
    let reader = js_resp_get_reader(js_resp)
    let mut eof = false
    defer (if !eof {
      js_reader_cancel(reader, "aborted")
      js_abort_controller_abort(ctrl, "aborted")
    })
    let buf = Buffer()
    let mut total = 0L
    for ;; {
      let chunk_opt = read_js_reader_chunk_with_timeout(
        reader,
        stream_deadline_ms,
        options.idle_read_timeout_ms,
        req_url,
      )
      match chunk_opt {
        Some(b) => {
          total += b.length().to_int64()
          if effective_max_bytes > 0L && total > effective_max_bytes {
            raise @runtime.RuntimeError::IoFailure(
              "HTTP response exceeded max_response_bytes (\{effective_max_bytes})",
            )
          }
          buf.write_bytesview(b[:])
        }
        None => {
          eof = true
          break
        }
      }
    }
    completed.val = true
    let out_bytes = buf.to_bytes()
    let body : @http.Body = if out_bytes.is_empty() {
      @http.Body::Empty
    } else {
      @http.Body::Bytes(out_bytes)
    }
    return @http.Response::Response(status~, headers=resp_headers, body~)
  }
  let out_bytes = js_resp_array_buffer_bytes(js_resp).wait() catch {
    err => {
      let msg = err.to_string()
      if msg.contains("timeout") || msg.contains("AbortError") {
        raise @runtime.RuntimeError::Timeout(
          "fetch response body from \{req_url} aborted/timed out: \{msg}",
        )
      }
      raise @runtime.RuntimeError::IoFailure(
        "failed reading fetch response body: \{msg}",
      )
    }
  }
  completed.val = true
  let body : @http.Body = if out_bytes.is_empty() {
    @http.Body::Empty
  } else {
    @http.Body::Bytes(out_bytes)
  }
  @http.Response::Response(status~, headers=resp_headers, body~)
}

///|
async fn FetchHttpClient::send_following_redirects(
  self : FetchHttpClient,
  req : @http.Request,
  options : @runtime.HttpSendOptions,
  hook? : (Int32, String, String) -> @runtime.RedirectDecision,
) -> @http.Response raise @runtime.RuntimeError {
  let max_redirects = self.max_redirects
  let mut cur_meth = req.meth
  let mut cur_url = req.url.to_string()
  let mut cur_headers = req.headers.clone()
  let mut cur_body = req.body
  let mut redirects_done = 0
  let has_explicit_total_timeout = options.total_timeout_ms is Some(_)
  let effective_total_ms = match options.total_timeout_ms {
    Some(t) => t
    None => self.timeout_ms
  }
  let overall_deadline_ms : Int64? = if effective_total_ms > 0 {
    Some(@async.now() + effective_total_ms.to_int64())
  } else {
    None
  }
  for ;; {
    let hop_rem_timeout : Int32? = match overall_deadline_ms {
      Some(dl) => {
        let rem = dl - @async.now()
        if rem <= 0L {
          raise @runtime.RuntimeError::Timeout(
            "fetch redirect chain to \{cur_url} exceeded total_timeout_ms",
          )
        }
        Some(if rem > 2_147_483_647L { 2_147_483_647 } else { rem.to_int() })
      }
      None => None
    }
    let manual_total_timeout : Int32? = if has_explicit_total_timeout {
      match hop_rem_timeout {
        Some(t) => Some(t)
        None => options.total_timeout_ms
      }
    } else {
      None
    }
    let manual_opts : @runtime.HttpSendOptions = {
      ..options,
      follow_redirects: false,
      total_timeout_ms: manual_total_timeout,
      on_redirect: None,
    }
    let cur_parsed = @url.Url::parse(cur_url) catch {
      err =>
        raise @runtime.RuntimeError::IoFailure(
          "invalid redirect target URL '\{cur_url}': \{Repr(err)}",
        )
    }
    let hop_req : @http.Request = {
      meth: cur_meth,
      url: cur_parsed,
      headers: cur_headers,
      body: cur_body,
    }
    let resp = self.send_impl(
      hop_req,
      manual_opts,
      hop_timeout_ms?=hop_rem_timeout,
    )
    let switches_to_get = resp.status == 303 ||
      (
        (resp.status == 301 || resp.status == 302) &&
        cur_meth == @http.Method::Post
      )
    let can_follow_body = match cur_body {
      @http.Body::Stream(_) => switches_to_get
      _ => true
    }
    if is_js_redirect_status(resp.status) &&
      redirects_done < max_redirects &&
      can_follow_body {
      match resp.headers.get("location") {
        Some(loc) if !loc.is_empty() => {
          let next_url = js_resolve_http_redirect_url(
            cur_url,
            loc.trim().to_owned(),
          )
          if next_url.is_empty() {
            match resp.body {
              @http.Body::Stream(s) => (s.cancel)("invalid_redirect_url")
              _ => ()
            }
            raise @runtime.RuntimeError::IoFailure(
              "HTTP redirect rejected at hop \{redirects_done + 1}: invalid or non-http(s) Location '\{loc}'",
            )
          }
          let decision = match hook {
            Some(h) => h(redirects_done + 1, cur_url, next_url)
            None => @runtime.RedirectDecision::Follow
          }
          match decision {
            @runtime.RedirectDecision::Follow => {
              match resp.body {
                @http.Body::Stream(s) => (s.cancel)("redirect_followed")
                _ => ()
              }
              if js_url_origin(cur_url) != js_url_origin(next_url) {
                cur_headers.remove("authorization")
                cur_headers.remove("cookie")
              }
              if switches_to_get {
                cur_meth = @http.Method::Get
                cur_body = @http.Body::Empty
                cur_headers.remove("content-type")
                cur_headers.remove("content-length")
                cur_headers.remove("transfer-encoding")
              }
              cur_url = next_url
              cur_headers = cur_headers.clone()
              redirects_done += 1
              continue
            }
            @runtime.RedirectDecision::Stop => return resp
            @runtime.RedirectDecision::Reject(reason) => {
              match resp.body {
                @http.Body::Stream(s) => (s.cancel)("redirect_rejected")
                _ => ()
              }
              raise @runtime.RuntimeError::IoFailure(
                "HTTP redirect rejected at hop \{redirects_done + 1} to \{next_url}: \{reason}",
              )
            }
            @runtime.RedirectDecision::.. => return resp
          }
        }
        _ => ()
      }
    }
    return resp
  }
}

///|
pub impl @runtime.HttpClient for FetchHttpClient with fn send(self, req) -> @http.Response raise @runtime.RuntimeError {
  self.send_impl(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(
      follow_redirects=self.follow_redirects,
    ),
  )
}

///|
pub impl @runtime.HttpClient for FetchHttpClient with fn send_no_redirect(
  self,
  req,
) -> @http.Response raise @runtime.RuntimeError {
  self.send_impl(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(follow_redirects=false),
  )
}

///|
pub impl @runtime.HttpClient for FetchHttpClient with fn send_with_options(
  self,
  req,
  options,
) -> @http.Response raise @runtime.RuntimeError {
  self.send_impl(req, options)
}
