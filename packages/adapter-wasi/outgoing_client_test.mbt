///|
struct MockWasiOutgoingHost {
  mut captured_meth : @ciallo_wasi.WasiMethod?
  mut captured_scheme : @ciallo_wasi.WasiScheme?
  mut captured_authority : String?
  mut captured_path_with_query : String?
  mut captured_headers : @ciallo_wasi.WasiFields?
  captured_body : Array[Bytes]
  mut captured_connect_ns : Int64?
  mut captured_first_byte_ns : Int64?
  mut captured_between_bytes_ns : Int64?
  mut pending_polls_before_ready : Int32
  mut poll_calls : Int32
  response_status : Int32
  response_headers : @ciallo_wasi.WasiFields
  response_chunks : Array[Bytes]
  mut response_chunk_idx : Int32
  fail_future_err : @ciallo_wasi.WasiErrorCode?
  mut dropped_future : Bool
  mut dropped_in_resp : Bool
  mut dropped_in_stream : Bool
  mut finished_in_body : Bool
  mut dropped_in_body : Bool
  mut dropped_out_stream : Bool
  mut finished_out_body : Bool
}

///|
fn MockWasiOutgoingHost::new(
  status~ : Int32 = 200,
  response_headers~ : @ciallo_wasi.WasiFields = @ciallo_wasi.WasiFields::WasiFields(),
  response_chunks~ : Array[Bytes] = [],
  pending_polls~ : Int32 = 1,
  fail_future_err? : @ciallo_wasi.WasiErrorCode,
) -> MockWasiOutgoingHost {
  {
    captured_meth: None,
    captured_scheme: None,
    captured_authority: None,
    captured_path_with_query: None,
    captured_headers: None,
    captured_body: [],
    captured_connect_ns: None,
    captured_first_byte_ns: None,
    captured_between_bytes_ns: None,
    pending_polls_before_ready: pending_polls,
    poll_calls: 0,
    response_status: status,
    response_headers,
    response_chunks,
    response_chunk_idx: 0,
    fail_future_err,
    dropped_future: false,
    dropped_in_resp: false,
    dropped_in_stream: false,
    finished_in_body: false,
    dropped_in_body: false,
    dropped_out_stream: false,
    finished_out_body: false,
  }
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn new_outgoing_request(
  self,
  headers,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  self.captured_headers = Some(headers)
  @ciallo_wasi.WasiHandle(10)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_request_set_method(
  self,
  _req,
  meth,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.captured_meth = Some(meth)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_request_set_scheme(
  self,
  _req,
  scheme,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.captured_scheme = Some(scheme)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_request_set_authority(
  self,
  _req,
  authority,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.captured_authority = Some(authority)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_request_set_path_with_query(
  self,
  _req,
  path_with_query,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.captured_path_with_query = Some(path_with_query)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_request_body(
  _self,
  _req,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(11)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_outgoing_request(
  _self,
  _req,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn new_request_options(
  self,
  connect_ns,
  first_byte_ns,
  between_bytes_ns,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  self.captured_connect_ns = connect_ns
  self.captured_first_byte_ns = first_byte_ns
  self.captured_between_bytes_ns = between_bytes_ns
  @ciallo_wasi.WasiHandle(12)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_request_options(
  _self,
  _opts,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_handler_handle(
  _self,
  _req,
  _opts,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(13)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn future_incoming_response_subscribe(
  _self,
  _future_resp,
) -> @ciallo_wasi.WasiHandle {
  @ciallo_wasi.WasiHandle(14)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn future_incoming_response_get(
  self,
  _future_resp,
) -> @ciallo_wasi.WasiFutureResponseState {
  if self.pending_polls_before_ready > 0 {
    self.pending_polls_before_ready = self.pending_polls_before_ready - 1
    return @ciallo_wasi.WasiFutureResponseState::Pending
  }
  match self.fail_future_err {
    Some(e) => @ciallo_wasi.WasiFutureResponseState::ReadyErr(e)
    None =>
      @ciallo_wasi.WasiFutureResponseState::ReadyOk(@ciallo_wasi.WasiHandle(15))
  }
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_future_incoming_response(
  self,
  _future_resp,
) -> Unit {
  self.dropped_future = true
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn incoming_response_status(
  self,
  _resp,
) -> Int32 {
  self.response_status
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn incoming_response_headers(
  self,
  _resp,
) -> @ciallo_wasi.WasiFields raise @ciallo_wasi.WasiErrorCode {
  self.response_headers
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn incoming_response_consume(
  _self,
  _resp,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(16)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_incoming_response(
  self,
  _resp,
) -> Unit {
  self.dropped_in_resp = true
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_body_write(
  _self,
  _body,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(17)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn output_stream_check_write(
  _self,
  _stream,
) -> Int64 raise @ciallo_wasi.WasiErrorCode {
  4096L
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn output_stream_blocking_write_and_flush(
  self,
  _stream,
  chunk,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.captured_body.push(chunk.to_owned())
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn output_stream_subscribe(
  _self,
  _stream,
) -> @ciallo_wasi.WasiHandle {
  @ciallo_wasi.WasiHandle(18)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn pollable_block(
  self,
  _pollable,
) -> Unit {
  self.poll_calls = self.poll_calls + 1
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_pollable(
  _self,
  _pollable,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_output_stream(
  self,
  _stream,
) -> Unit {
  self.dropped_out_stream = true
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn outgoing_body_finish(
  self,
  _body,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.finished_out_body = true
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_outgoing_body(
  _self,
  _body,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn incoming_body_stream(
  _self,
  _body,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(19)
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn input_stream_blocking_read(
  self,
  _stream,
  _max_len,
) -> @ciallo_wasi.WasiStreamRead raise @ciallo_wasi.WasiErrorCode {
  if self.response_chunk_idx < self.response_chunks.length() {
    let c = self.response_chunks[self.response_chunk_idx]
    self.response_chunk_idx = self.response_chunk_idx + 1
    @ciallo_wasi.WasiStreamRead::Chunk(c)
  } else {
    @ciallo_wasi.WasiStreamRead::Closed
  }
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_input_stream(
  self,
  _stream,
) -> Unit {
  self.dropped_in_stream = true
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn incoming_body_finish(
  self,
  _body,
) -> Unit {
  self.finished_in_body = true
}

///|
impl @ciallo_wasi.WasiOutgoingHost for MockWasiOutgoingHost with fn drop_incoming_body(
  self,
  _body,
) -> Unit {
  self.dropped_in_body = true
}

///|
async test "WasiHttpClient streams request/response bodies, polls future, configures timeouts, and cleans up handles" {
  let resp_hdrs = @ciallo_wasi.WasiFields::WasiFields()
  resp_hdrs.append_str("content-type", "text/plain")
  resp_hdrs.append_str("x-upstream", "wasi-p2")
  let mock = MockWasiOutgoingHost::new(
    status=201,
    response_headers=resp_hdrs,
    response_chunks=[b"hello ", b"wasi-http"],
    pending_polls=2,
  )
  let client = @ciallo_wasi.WasiHttpClient::WasiHttpClient(
    host=mock,
    connect_timeout_ms=1500,
    first_byte_timeout_ms=3000,
    between_bytes_timeout_ms=500,
  )
  let req_hdrs = @http.Headers::Headers(entries=[
    ("content-type", "application/json"),
    ("x-trace", "abc"),
  ])
  let req = @http.Request::Request(
    meth=@http.Method::Post,
    url="https://api.example.com:8443/v1/items?limit=5",
    headers=req_hdrs,
    body=@http.Body::Stream(@http.ByteStream::from_chunks([b"{\"a\":", b"1}"])),
  )
  let resp = @runtime.HttpClient::send(client, req)
  assert_eq(resp.status, 201)
  assert_eq(resp.headers.get("x-upstream"), Some("wasi-p2"))
  assert_eq(mock.captured_meth, Some(@ciallo_wasi.WasiMethod::Post))
  assert_eq(mock.captured_scheme, Some(@ciallo_wasi.WasiScheme::Https))
  assert_eq(mock.captured_authority, Some("api.example.com:8443"))
  assert_eq(mock.captured_path_with_query, Some("/v1/items?limit=5"))
  match mock.captured_headers {
    Some(h) => assert_eq(h.get_all("x-trace"), [b"abc"])
    None => fail("expected captured request headers")
  }
  assert_eq(mock.captured_connect_ns, Some(1_500_000_000L))
  assert_eq(mock.captured_first_byte_ns, Some(3_000_000_000L))
  assert_eq(mock.captured_between_bytes_ns, Some(500_000_000L))
  assert_eq(mock.poll_calls, 2)
  assert_true(mock.dropped_out_stream)
  assert_true(mock.finished_out_body)
  assert_true(mock.dropped_future)
  assert_true(mock.dropped_in_resp)
  assert_eq(mock.captured_body, [b"{\"a\":", b"1}"])

  // Streaming response body reads lazily and closes WASI handles on EOF
  assert_false(mock.finished_in_body)
  let body_text = resp.body.read_all_text()
  assert_eq(body_text, "hello wasi-http")
  assert_true(mock.dropped_in_stream)
  assert_true(mock.finished_in_body)
}

///|
async test "WasiHttpClient maps WASI timeout error-code to RuntimeError::Timeout and verifies ABI tag helpers" {
  assert_eq(
    @ciallo_wasi.wasi_error_to_abi_tag(
      @ciallo_wasi.WasiErrorCode::ConnectionTimeout,
    ),
    8,
  )
  for tag in [0, 8, 9, 10, 33] {
    assert_eq(
      @ciallo_wasi.wasi_error_from_abi_tag(tag),
      @ciallo_wasi.WasiErrorCode::ConnectionTimeout,
    )
  }
  assert_true(
    @ciallo_wasi.wasi_error_from_abi_tag(5) !=
    @ciallo_wasi.WasiErrorCode::ConnectionTimeout,
  )
  assert_true(
    @ciallo_wasi.wasi_error_from_abi_tag(7) !=
    @ciallo_wasi.WasiErrorCode::ConnectionTimeout,
  )
  assert_eq(
    @ciallo_wasi.wasi_method_to_abi_tag(@ciallo_wasi.WasiMethod::Patch),
    (8, ""),
  )
  assert_eq(
    @ciallo_wasi.wasi_scheme_to_abi_tag(@ciallo_wasi.WasiScheme::Https),
    (1, ""),
  )

  let mock = MockWasiOutgoingHost::new(
    pending_polls=0,
    fail_future_err=@ciallo_wasi.WasiErrorCode::ConnectionTimeout,
  )
  let client = @ciallo_wasi.WasiHttpClient::WasiHttpClient(
    host=mock,
    connect_timeout_ms=100,
  )
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="https://slow.example.com/ping",
  )
  let got_timeout = try {
    ignore(@runtime.HttpClient::send(client, req))
    false
  } catch {
    @runtime.RuntimeError::Timeout(_) => true
    _ => false
  }
  assert_true(got_timeout)
  assert_true(mock.dropped_future)

  // Cancelling a streaming response body early drops incoming-body without calling finish
  let cancel_mock = MockWasiOutgoingHost::new(
    status=200,
    response_chunks=[b"chunk1", b"chunk2"],
    pending_polls=0,
  )
  let cancel_client = @ciallo_wasi.WasiHttpClient::WasiHttpClient(
    host=cancel_mock,
  )
  let cancel_resp = @runtime.HttpClient::send(
    cancel_client,
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://stream.example.com/events",
    ),
  )
  match cancel_resp.body {
    @http.Body::Stream(s) => {
      assert_eq((s.next_chunk)(), Some(b"chunk1"))
      (s.cancel)("abort")
    }
    _ => fail("expected streaming body")
  }
  assert_true(cancel_mock.dropped_in_stream)
  assert_true(cancel_mock.dropped_in_body)
  assert_false(cancel_mock.finished_in_body)
}

///|
async test "WasiHttpClient send_with_options and send_no_redirect honor timeouts, decompress, buffering, and max_response_bytes" {
  // 1. Buffered send_with_options overrides timeouts and adds accept-encoding: identity when decompress=false
  let mock1 = MockWasiOutgoingHost::new(
    status=200,
    response_chunks=[b"abc", b"def"],
    pending_polls=0,
  )
  let client1 = @ciallo_wasi.WasiHttpClient::WasiHttpClient(
    host=mock1,
    connect_timeout_ms=5000,
    first_byte_timeout_ms=5000,
    between_bytes_timeout_ms=5000,
  )
  let resp1 = @runtime.HttpClient::send_with_options(
    client1,
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://opts.example.com/data",
    ),
    @runtime.HttpSendOptions::HttpSendOptions(
      stream_response=false,
      total_timeout_ms=1200,
      idle_read_timeout_ms=300,
      max_response_bytes=16L,
      decompress=false,
    ),
  )
  assert_eq(resp1.status, 200)
  assert_eq(mock1.captured_connect_ns, Some(1_200_000_000L))
  assert_eq(mock1.captured_first_byte_ns, Some(1_200_000_000L))
  assert_eq(mock1.captured_between_bytes_ns, Some(300_000_000L))
  match mock1.captured_headers {
    Some(h) => assert_eq(h.get_all("accept-encoding"), [b"identity"])
    None => fail("expected captured headers")
  }
  // Buffered eagerly into Body::Bytes and finished WASI body handles
  assert_true(resp1.body is @http.Body::Bytes(_))
  assert_eq(resp1.body.read_all_text(), "abcdef")
  assert_true(mock1.finished_in_body)

  // 2. Buffered max_response_bytes raises RuntimeError::IoFailure and cleans up handles
  let mock2 = MockWasiOutgoingHost::new(
    status=200,
    response_chunks=[b"1234", b"5678"],
    pending_polls=0,
  )
  let client2 = @ciallo_wasi.WasiHttpClient::WasiHttpClient(host=mock2)
  let hit_buf_limit = try {
    ignore(
      @runtime.HttpClient::send_with_options(
        client2,
        @http.Request::Request(
          meth=@http.Method::Get,
          url="https://opts.example.com/big",
        ),
        @runtime.HttpSendOptions::HttpSendOptions(
          stream_response=false,
          max_response_bytes=5L,
        ),
      ),
    )
    false
  } catch {
    @runtime.RuntimeError::IoFailure(msg) => msg.contains("max_response_bytes")
    _ => false
  }
  assert_true(hit_buf_limit)
  assert_true(mock2.dropped_in_stream)
  assert_true(mock2.dropped_in_body)

  // 3. Streaming max_response_bytes raises StreamError::PayloadTooLarge on read
  let mock3 = MockWasiOutgoingHost::new(
    status=200,
    response_chunks=[b"1234", b"5678"],
    pending_polls=0,
  )
  let client3 = @ciallo_wasi.WasiHttpClient::WasiHttpClient(host=mock3)
  let resp3 = @runtime.HttpClient::send_with_options(
    client3,
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://opts.example.com/big-stream",
    ),
    @runtime.HttpSendOptions::HttpSendOptions(
      stream_response=true,
      max_response_bytes=5L,
    ),
  )
  let hit_stream_limit = try {
    ignore(resp3.body.read_all_bytes())
    false
  } catch {
    @http.StreamError::PayloadTooLarge(5L) => true
    _ => false
  }
  assert_true(hit_stream_limit)
  assert_true(mock3.dropped_in_stream)
  assert_true(mock3.dropped_in_body)

  // 4. send_no_redirect returns 302 response directly
  let redir_hdrs = @ciallo_wasi.WasiFields::WasiFields()
  redir_hdrs.append_str("location", "https://opts.example.com/next")
  let mock4 = MockWasiOutgoingHost::new(
    status=302,
    response_headers=redir_hdrs,
    pending_polls=0,
  )
  let client4 = @ciallo_wasi.WasiHttpClient::WasiHttpClient(host=mock4)
  let resp4 = @runtime.HttpClient::send_no_redirect(
    client4,
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://opts.example.com/old",
    ),
  )
  assert_eq(resp4.status, 302)
  assert_eq(
    resp4.headers.get("location"),
    Some("https://opts.example.com/next"),
  )
}
