///|
/// WASI Preview 2 (`wasi:http/outgoing-handler@0.2.0`, `wasi:http/types@0.2.0`,
/// `wasi:io/streams@0.2.0`, `wasi:io/poll@0.2.0`) outbound HTTP client.

///|
const MAX_WASI_FUTURE_POLLS : Int32 = 1024

///|
/// Host operations for `wasi:http/outgoing-handler@0.2.0` + `wasi:http/types@0.2.0`
/// outbound requests and incoming responses.
/// Production Wasm components use `WasiComponentAbiHost`; unit tests can implement a mock.
pub(open) trait WasiOutgoingHost {
  fn new_outgoing_request(Self, headers : WasiFields) -> WasiHandle raise WasiErrorCode
  fn outgoing_request_set_method(Self, req : WasiHandle, meth : WasiMethod) -> Unit raise WasiErrorCode
  fn outgoing_request_set_scheme(Self, req : WasiHandle, scheme : WasiScheme) -> Unit raise WasiErrorCode
  fn outgoing_request_set_authority(Self, req : WasiHandle, authority : String) -> Unit raise WasiErrorCode
  fn outgoing_request_set_path_with_query(
    Self,
    req : WasiHandle,
    path_with_query : String,
  ) -> Unit raise WasiErrorCode
  fn outgoing_request_body(Self, req : WasiHandle) -> WasiHandle raise WasiErrorCode
  fn drop_outgoing_request(Self, req : WasiHandle) -> Unit
  fn new_request_options(
    Self,
    connect_timeout_ns : Int64?,
    first_byte_timeout_ns : Int64?,
    between_bytes_timeout_ns : Int64?,
  ) -> WasiHandle raise WasiErrorCode
  fn drop_request_options(Self, opts : WasiHandle) -> Unit
  fn outgoing_handler_handle(Self, req : WasiHandle, opts : WasiHandle?) -> WasiHandle raise WasiErrorCode
  fn future_incoming_response_subscribe(Self, future_resp : WasiHandle) -> WasiHandle
  fn future_incoming_response_get(Self, future_resp : WasiHandle) -> WasiFutureResponseState
  fn drop_future_incoming_response(Self, future_resp : WasiHandle) -> Unit
  fn incoming_response_status(Self, resp : WasiHandle) -> Int32
  fn incoming_response_headers(Self, resp : WasiHandle) -> WasiFields raise WasiErrorCode
  fn incoming_response_consume(Self, resp : WasiHandle) -> WasiHandle raise WasiErrorCode
  fn drop_incoming_response(Self, resp : WasiHandle) -> Unit
  // Shared stream/poll primitives (matching WasiStreamHost)
  fn outgoing_body_write(Self, body : WasiHandle) -> WasiHandle raise WasiErrorCode
  fn output_stream_check_write(Self, stream : WasiHandle) -> Int64 raise WasiErrorCode
  fn output_stream_blocking_write_and_flush(
    Self,
    stream : WasiHandle,
    chunk : BytesView,
  ) -> Unit raise WasiErrorCode
  fn output_stream_subscribe(Self, stream : WasiHandle) -> WasiHandle
  fn pollable_block(Self, pollable : WasiHandle) -> Unit
  fn drop_pollable(Self, pollable : WasiHandle) -> Unit
  fn drop_output_stream(Self, stream : WasiHandle) -> Unit
  fn outgoing_body_finish(Self, body : WasiHandle) -> Unit raise WasiErrorCode
  fn drop_outgoing_body(Self, body : WasiHandle) -> Unit
  fn incoming_body_stream(Self, body : WasiHandle) -> WasiHandle raise WasiErrorCode
  fn input_stream_blocking_read(Self, stream : WasiHandle, max_len : Int64) -> WasiStreamRead raise WasiErrorCode
  fn drop_input_stream(Self, stream : WasiHandle) -> Unit
  fn incoming_body_finish(Self, body : WasiHandle) -> Unit
  fn drop_incoming_body(Self, body : WasiHandle) -> Unit
}

///|
/// `@runtime.HttpClient` implementation backed by `wasi:http/outgoing-handler@0.2.0` + `wasi:io/poll@0.2.0`.
/// Supports streaming request/response bodies and WASI `request-options` timeouts.
///
/// `send_with_options` honors `total_timeout_ms` (overrides connect/first-byte timeouts),
/// `idle_read_timeout_ms` (overrides `between-bytes-timeout`), `max_response_bytes`,
/// `stream_response`, and `decompress` (`false` adds `accept-encoding: identity` if absent).
/// Because `wasi:http/outgoing-handler@0.2.0` is a single-hop transport that does not auto-follow
/// redirects, `send_no_redirect` returns 3xx responses directly without following `Location`.
pub struct WasiHttpClient {
  host : &WasiOutgoingHost
  connect_timeout_ms : Int32?
  first_byte_timeout_ms : Int32?
  between_bytes_timeout_ms : Int32?
  read_chunk_bytes : Int64
}

///|
pub fn WasiHttpClient::WasiHttpClient(
  host~ : &WasiOutgoingHost,
  connect_timeout_ms? : Int32,
  first_byte_timeout_ms? : Int32,
  between_bytes_timeout_ms? : Int32,
  read_chunk_bytes~ : Int64 = 16384L,
) -> WasiHttpClient {
  {
    host,
    connect_timeout_ms,
    first_byte_timeout_ms,
    between_bytes_timeout_ms,
    read_chunk_bytes: if read_chunk_bytes <= 0L {
      16384L
    } else {
      read_chunk_bytes
    },
  }
}

///|
/// Creates a production `WasiHttpClient` wired directly to `WasiComponentAbiHost`
/// (`wasi:http/outgoing-handler@0.2.0` + `wasi:io/poll@0.2.0`).
pub fn WasiHttpClient::component_default(
  connect_timeout_ms? : Int32,
  first_byte_timeout_ms? : Int32,
  between_bytes_timeout_ms? : Int32,
  read_chunk_bytes~ : Int64 = 16384L,
) -> WasiHttpClient {
  WasiHttpClient::WasiHttpClient(
    host=WasiComponentAbiHost::WasiComponentAbiHost(),
    connect_timeout_ms?,
    first_byte_timeout_ms?,
    between_bytes_timeout_ms?,
    read_chunk_bytes~,
  )
}

///|
fn wasi_err_to_runtime_error(err : WasiErrorCode) -> @runtime.RuntimeError {
  match err {
    WasiErrorCode::ConnectionTimeout =>
      @runtime.RuntimeError::Timeout("WASI outgoing HTTP request timed out")
    WasiErrorCode::HttpRequestUriInvalid =>
      @runtime.RuntimeError::IoFailure("WASI outgoing HTTP invalid request URI")
    WasiErrorCode::HttpProtocolError =>
      @runtime.RuntimeError::IoFailure("WASI outgoing HTTP protocol error")
    WasiErrorCode::InternalError(msg) =>
      @runtime.RuntimeError::IoFailure("WASI outgoing HTTP error: \{msg}")
    WasiErrorCode::.. =>
      @runtime.RuntimeError::IoFailure("WASI outgoing HTTP error")
  }
}

///|
fn webstd_method_to_wasi(meth : @http.Method) -> WasiMethod {
  match meth {
    @http.Method::Get => WasiMethod::Get
    @http.Method::Head => WasiMethod::Head
    @http.Method::Post => WasiMethod::Post
    @http.Method::Put => WasiMethod::Put
    @http.Method::Delete => WasiMethod::Delete
    @http.Method::Connect => WasiMethod::Connect
    @http.Method::Options => WasiMethod::Options
    @http.Method::Trace => WasiMethod::Trace
    @http.Method::Patch => WasiMethod::Patch
    @http.Method::Custom(s) => WasiMethod::Other(s)
  }
}

///|
fn webstd_scheme_to_wasi(scheme : String) -> WasiScheme {
  match scheme.to_lower() {
    "http" => WasiScheme::Http
    "https" => WasiScheme::Https
    "" => WasiScheme::Https
    other => WasiScheme::Other(other)
  }
}

///|
fn ms_to_ns_opt(ms_opt : Int32?) -> Int64? {
  match ms_opt {
    Some(ms) if ms > 0 => Some(ms.to_int64() * 1_000_000L)
    _ => None
  }
}

///|
fn write_chunked_outgoing(
  host : &WasiOutgoingHost,
  out_stream : WasiHandle,
  data : BytesView,
) -> Unit raise WasiErrorCode {
  let mut offset = 0
  let total = data.length()
  while offset < total {
    let mut budget = host.output_stream_check_write(out_stream)
    let mut zero_polls : Int32 = 0
    while budget <= 0L {
      if zero_polls >= MAX_WASI_ZERO_BUDGET_POLLS {
        raise WasiErrorCode::HttpProtocolError
      }
      let pollable = host.output_stream_subscribe(out_stream)
      defer host.drop_pollable(pollable)
      host.pollable_block(pollable)
      budget = host.output_stream_check_write(out_stream)
      zero_polls = zero_polls + 1
    }
    let capped_budget = if budget > MAX_WASI_BLOCKING_WRITE_BYTES {
      MAX_WASI_BLOCKING_WRITE_BYTES
    } else {
      budget
    }
    let remaining = (total - offset).to_int64()
    let to_write = if capped_budget < remaining {
      capped_budget.to_int()
    } else {
      total - offset
    }
    let end = offset + to_write
    host.output_stream_blocking_write_and_flush(out_stream, data[offset:end])
    offset = end
  }
}

///|
async fn WasiHttpClient::send_impl(
  self : WasiHttpClient,
  req : @http.Request,
  stream_response~ : Bool,
  total_timeout_ms~ : Int32?,
  idle_read_timeout_ms~ : Int32?,
  max_response_bytes~ : Int64?,
  decompress~ : Bool,
) -> @http.Response raise @runtime.RuntimeError {
  let host = self.host
  let authority = if !req.url.host.is_empty() {
    req.url.host
  } else {
    match req.headers.get("host") {
      Some(h) if !h.is_empty() => h
      _ =>
        raise @runtime.RuntimeError::IoFailure(
          "WasiHttpClient requires an absolute URL with host/authority",
        )
    }
  }
  let path_with_query = {
    let p = if req.url.path.is_empty() { "/" } else { req.url.path }
    if req.url.raw_query.is_empty() {
      p
    } else {
      "\{p}?\{req.url.raw_query}"
    }
  }
  // Build WASI fields (skip forbidden hop-by-hop headers rejected by WASI HTTP P2 host)
  let fields = WasiFields::WasiFields()
  let mut has_accept_encoding = false
  for pair in req.headers.entries() {
    let low = pair.0.to_lower()
    if low == "accept-encoding" {
      has_accept_encoding = true
    }
    if low == "host" ||
      low == "transfer-encoding" ||
      low == "connection" ||
      low == "keep-alive" ||
      low == "upgrade" ||
      low == "proxy-connection" ||
      low == "http2-settings" {
      continue
    }
    fields.append_str(pair.0[:], pair.1[:])
  }
  if !decompress && !has_accept_encoding {
    fields.append_str("accept-encoding", "identity")
  }
  let out_req = host.new_outgoing_request(fields) catch {
    err => raise wasi_err_to_runtime_error(err)
  }
  let req_consumed = Ref(false)
  defer (if !req_consumed.val { host.drop_outgoing_request(out_req) })

  host.outgoing_request_set_method(out_req, webstd_method_to_wasi(req.meth)) catch {
    err => raise wasi_err_to_runtime_error(err)
  }
  host.outgoing_request_set_scheme(
    out_req,
    webstd_scheme_to_wasi(req.url.scheme),
  ) catch {
    err => raise wasi_err_to_runtime_error(err)
  }
  host.outgoing_request_set_authority(out_req, authority) catch {
    err => raise wasi_err_to_runtime_error(err)
  }
  host.outgoing_request_set_path_with_query(out_req, path_with_query) catch {
    err => raise wasi_err_to_runtime_error(err)
  }

  let has_body = !req.body.is_empty()
  let out_body_opt : WasiHandle? = if has_body {
    let bh = host.outgoing_request_body(out_req) catch {
      err => raise wasi_err_to_runtime_error(err)
    }
    Some(bh)
  } else {
    None
  }
  let body_finished = Ref(false)
  defer (match out_body_opt {
    Some(bh) if !body_finished.val => host.drop_outgoing_body(bh)
    _ => ()
  })

  let eff_connect_ms = match total_timeout_ms {
    Some(ms) if ms > 0 => Some(ms)
    _ => self.connect_timeout_ms
  }
  let eff_first_byte_ms = match total_timeout_ms {
    Some(ms) if ms > 0 => Some(ms)
    _ => self.first_byte_timeout_ms
  }
  let eff_between_ms = match idle_read_timeout_ms {
    Some(ms) if ms > 0 => Some(ms)
    _ => self.between_bytes_timeout_ms
  }
  let c_ns = ms_to_ns_opt(eff_connect_ms)
  let fb_ns = ms_to_ns_opt(eff_first_byte_ms)
  let bb_ns = ms_to_ns_opt(eff_between_ms)
  let opts_opt : WasiHandle? = if c_ns is Some(_) ||
    fb_ns is Some(_) ||
    bb_ns is Some(_) {
    let oh = host.new_request_options(c_ns, fb_ns, bb_ns) catch {
      err => raise wasi_err_to_runtime_error(err)
    }
    Some(oh)
  } else {
    None
  }
  let opts_consumed = Ref(false)
  defer (match opts_opt {
    Some(oh) if !opts_consumed.val => host.drop_request_options(oh)
    _ => ()
  })

  // `outgoing-handler.handle` takes ownership of `out_req` and `opts`
  req_consumed.val = true
  opts_consumed.val = true
  let future_resp = host.outgoing_handler_handle(out_req, opts_opt) catch {
    err => raise wasi_err_to_runtime_error(err)
  }
  defer host.drop_future_incoming_response(future_resp)

  // Stream request body chunks if present
  match out_body_opt {
    Some(out_body) => {
      let out_stream = host.outgoing_body_write(out_body) catch {
        err => raise wasi_err_to_runtime_error(err)
      }
      let stream_dropped = Ref(false)
      defer (if !stream_dropped.val { host.drop_output_stream(out_stream) })
      match req.body {
        @http.Body::Empty => ()
        @http.Body::Bytes(b) =>
          write_chunked_outgoing(host, out_stream, b[:]) catch {
            err => raise wasi_err_to_runtime_error(err)
          }
        @http.Body::Text(s) => {
          let encoded = @utf8.encode(s)
          write_chunked_outgoing(host, out_stream, encoded[:]) catch {
            err => raise wasi_err_to_runtime_error(err)
          }
        }
        @http.Body::Stream(src) => {
          let mut src_done = false
          defer (if !src_done { (src.cancel)("wasi_outgoing_write_aborted") })
          for ;; {
            let chunk_opt = (src.next_chunk)() catch {
              err =>
                raise @runtime.RuntimeError::IoFailure(
                  "WASI outgoing request stream read error: \{err}",
                )
            }
            match chunk_opt {
              Some(chunk) =>
                if !chunk.is_empty() {
                  write_chunked_outgoing(host, out_stream, chunk[:]) catch {
                    err => raise wasi_err_to_runtime_error(err)
                  }
                }
              None => {
                src_done = true
                break
              }
            }
          }
        }
      }
      stream_dropped.val = true
      host.drop_output_stream(out_stream)
      body_finished.val = true
      host.outgoing_body_finish(out_body) catch {
        err => raise wasi_err_to_runtime_error(err)
      }
    }
    None => ()
  }

  // Poll `future-incoming-response` via `wasi:io/poll@0.2.0`
  let mut resp_handle_opt : WasiHandle? = None
  let mut polls : Int32 = 0
  while resp_handle_opt is None {
    match host.future_incoming_response_get(future_resp) {
      WasiFutureResponseState::Pending => {
        if polls >= MAX_WASI_FUTURE_POLLS {
          raise @runtime.RuntimeError::Timeout(
            "WASI outgoing HTTP poll limit exceeded",
          )
        }
        let pollable = host.future_incoming_response_subscribe(future_resp)
        defer host.drop_pollable(pollable)
        host.pollable_block(pollable)
        polls = polls + 1
      }
      WasiFutureResponseState::ReadyOk(h) => resp_handle_opt = Some(h)
      WasiFutureResponseState::ReadyErr(err) =>
        raise wasi_err_to_runtime_error(err)
      WasiFutureResponseState::AlreadyConsumed =>
        raise @runtime.RuntimeError::IoFailure(
          "WASI future-incoming-response already consumed",
        )
      WasiFutureResponseState::.. =>
        raise @runtime.RuntimeError::IoFailure(
          "WASI future-incoming-response unknown state",
        )
    }
  }
  let in_resp = match resp_handle_opt {
    Some(h) => h
    None =>
      raise @runtime.RuntimeError::IoFailure(
        "WASI incoming-response missing after poll",
      )
  }
  defer host.drop_incoming_response(in_resp)

  let status = host.incoming_response_status(in_resp)
  let raw_headers = host.incoming_response_headers(in_resp) catch {
    err => raise wasi_err_to_runtime_error(err)
  }
  let headers = @http.Headers::Headers()
  for pair in raw_headers.entries {
    let val = @utf8.decode(pair.1[:]) catch { _ => "" }
    headers.append(pair.0, val)
  }

  let body : @http.Body = if req.meth == @http.Method::Head ||
    is_empty_body_status(status) {
    @http.Body::Empty
  } else {
    let in_body = host.incoming_response_consume(in_resp) catch {
      err => raise wasi_err_to_runtime_error(err)
    }
    let chunk_size = self.read_chunk_bytes
    let stream_opt : Ref[WasiHandle?] = { val: None, }
    let closed : Ref[Bool] = { val: false, }
    let cleanup = (eof : Bool) => {
      if !closed.val {
        closed.val = true
        match stream_opt.val {
          Some(sh) => {
            stream_opt.val = None
            host.drop_input_stream(sh)
          }
          None => ()
        }
        if eof {
          host.incoming_body_finish(in_body)
        } else {
          host.drop_incoming_body(in_body)
        }
      }
    }
    if stream_response {
      let total_read : Ref[Int64] = { val: 0L, }
      let byte_stream = @http.ByteStream::ByteStream(
        next_chunk=() => {
          if closed.val {
            return None
          }
          let sh = match stream_opt.val {
            Some(h) => h
            None => {
              let h = host.incoming_body_stream(in_body) catch {
                err => {
                  cleanup(false)
                  raise @http.StreamError::StreamReadError(
                    "WASI incoming-body.stream failed: \{Repr(err)}",
                  )
                }
              }
              stream_opt.val = Some(h)
              h
            }
          }
          for ;; {
            let read_res = host.input_stream_blocking_read(sh, chunk_size) catch {
              err => {
                cleanup(false)
                raise @http.StreamError::StreamReadError(
                  "WASI input-stream.blocking-read failed: \{Repr(err)}",
                )
              }
            }
            match read_res {
              WasiStreamRead::Chunk(chunk) =>
                if !chunk.is_empty() {
                  total_read.val = total_read.val + chunk.length().to_int64()
                  match max_response_bytes {
                    Some(limit) if limit > 0L && total_read.val > limit => {
                      cleanup(false)
                      raise @http.StreamError::PayloadTooLarge(limit)
                    }
                    _ => ()
                  }
                  return Some(chunk)
                }
              WasiStreamRead::Closed => {
                cleanup(true)
                return None
              }
              WasiStreamRead::.. => {
                cleanup(false)
                return None
              }
            }
          }
        },
        cancel=_reason => cleanup(false),
      )
      @http.Body::Stream(byte_stream)
    } else {
      defer cleanup(false)
      let sh = host.incoming_body_stream(in_body) catch {
        err => raise wasi_err_to_runtime_error(err)
      }
      stream_opt.val = Some(sh)
      let buf = Buffer()
      let mut total : Int64 = 0L
      for ;; {
        let read_res = host.input_stream_blocking_read(sh, chunk_size) catch {
          err => raise wasi_err_to_runtime_error(err)
        }
        match read_res {
          WasiStreamRead::Chunk(chunk) =>
            if !chunk.is_empty() {
              total += chunk.length().to_int64()
              match max_response_bytes {
                Some(limit) if limit > 0L && total > limit =>
                  raise @runtime.RuntimeError::IoFailure(
                    "WASI HTTP response exceeded max_response_bytes (\{limit})",
                  )
                _ => ()
              }
              buf.write_bytesview(chunk[:])
            }
          WasiStreamRead::Closed => {
            cleanup(true)
            break
          }
          WasiStreamRead::.. => {
            cleanup(false)
            break
          }
        }
      }
      let bytes = buf.to_bytes()
      if bytes.is_empty() {
        @http.Body::Empty
      } else {
        @http.Body::Bytes(bytes)
      }
    }
  }

  @http.Response::Response(status~, headers~, body~)
}

///|
pub impl @runtime.HttpClient for WasiHttpClient with fn send(self, req) -> @http.Response raise @runtime.RuntimeError {
  self.send_impl(
    req,
    stream_response=true,
    total_timeout_ms=None,
    idle_read_timeout_ms=None,
    max_response_bytes=None,
    decompress=true,
  )
}

///|
pub impl @runtime.HttpClient for WasiHttpClient with fn send_no_redirect(
  self,
  req,
) -> @http.Response raise @runtime.RuntimeError {
  self.send_impl(
    req,
    stream_response=true,
    total_timeout_ms=None,
    idle_read_timeout_ms=None,
    max_response_bytes=None,
    decompress=true,
  )
}

///|
pub impl @runtime.HttpClient for WasiHttpClient with fn send_with_options(
  self,
  req,
  options,
) -> @http.Response raise @runtime.RuntimeError {
  self.send_impl(
    req,
    stream_response=options.stream_response,
    total_timeout_ms=options.total_timeout_ms,
    idle_read_timeout_ms=options.idle_read_timeout_ms,
    max_response_bytes=options.max_response_bytes,
    decompress=options.decompress,
  )
}
