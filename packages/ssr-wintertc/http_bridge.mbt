///|
pub const MAX_SUBFETCH_BODY_BYTES : Int64 = 16_777_216L

///|
pub const MAX_TOTAL_SUBFETCH_BYTES_PER_RENDER : Int64 = 16_777_216L

///|
pub const MAX_SUBFETCHES_PER_BATCH : Int32 = 32

///|
pub const MAX_SUBFETCHES_PER_RENDER : Int32 = 128

///|
pub const MAX_TIMER_TICKS_PER_RENDER : Int32 = 256

///|
pub const MAX_INBOUND_BODY_BYTES : Int64 = 4_194_304L

///|
pub const INTERNAL_ORIGIN : String = "http://ciallo.internal"

///|
pub(all) struct PendingJsFetch {
  id : Int32
  meth : String
  url : String
  headers_json : String
  body_bytes : Bytes
}

///|
pub(all) enum SubFetchOutcome {
  Resolved(id~ : Int32, status~ : Int32, headers_json~ : String, body~ : Bytes)
  Rejected(id~ : Int32, message~ : String)
  FatalError(@ssr.SsrError)
}

///|
pub fn headers_to_json(headers : @http.Headers) -> String {
  let arr : Array[Json] = []
  for pair in headers.entries() {
    arr.push(Json::array([Json::string(pair.0), Json::string(pair.1)]))
  }
  Json::array(arr).stringify()
}

///|
pub fn is_hop_by_hop_response_header(name_lower : String) -> Bool {
  name_lower == "content-length" ||
  name_lower == "transfer-encoding" ||
  name_lower == "connection" ||
  name_lower == "keep-alive"
}

///|
pub fn parse_js_response_headers(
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
pub fn parse_js_request_headers(headers_json : String) -> @http.Headers {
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
pub fn build_js_request_url(req : @http.Request) -> String {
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
pub fn is_loopback_target(url : @url.Url) -> Bool {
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
pub fn compute_slice_budget(
  max_cpu_slice_ms : Int32,
  deadline_ms : Int64,
) -> Int32 {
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
pub async fn execute_single_subfetch(
  item : PendingJsFetch,
  ssr_ctx : @ssr.SsrRenderContext,
  allow_external_fetch~ : Bool,
  external_client : &@runtime.HttpClient?,
  per_fetch_byte_budget : Int64,
  engine_label~ : String = "WinterTC",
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
  } else if allow_external_fetch {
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
      message="External fetch is disabled for \{engine_label} SSR (set allow_external_fetch=true)",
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
pub async fn execute_fetches_concurrently(
  items : Array[PendingJsFetch],
  ssr_ctx : @ssr.SsrRenderContext,
  allow_external_fetch~ : Bool,
  external_client : &@runtime.HttpClient?,
  remaining_fetch_quota : Int32,
  remaining_byte_budget : Int64,
  engine_label~ : String = "WinterTC",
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
    remaining_byte_budget / allowed_count.to_int64()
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
        allow_external_fetch~,
        external_client,
        per_fetch_budget,
        engine_label~,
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
                item,
                ssr_ctx,
                allow_external_fetch~,
                external_client,
                per_fetch_budget,
                engine_label~,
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
