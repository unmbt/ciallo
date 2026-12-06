///|
priv struct StrictWasiHost {
  meth : @ciallo_wasi.WasiMethod
  authority : String
  path : String
  headers : Array[(String, String)]
  in_chunks : Array[@ciallo_wasi.WasiStreamRead]
  mut in_idx : Int32
  check_write_budgets : Array[Int64]
  mut budget_idx : Int32
  fail_incoming_stream : Bool
  fail_outgoing_body : Bool
  max_chunk_seen : Ref[Int32]
  written : Array[Bytes]
  events : Array[String]
  mut out_status : Int32
  mut out_err : @ciallo_wasi.WasiErrorCode?
}

///|
fn StrictWasiHost::new(
  meth~ : @ciallo_wasi.WasiMethod = @ciallo_wasi.WasiMethod::Get,
  authority~ : String = "wasi.test",
  path~ : String = "/test",
  headers~ : Array[(String, String)] = [],
  in_chunks~ : Array[@ciallo_wasi.WasiStreamRead] = [
    @ciallo_wasi.WasiStreamRead::Closed,
  ],
  check_write_budgets~ : Array[Int64] = [65536L],
  fail_incoming_stream~ : Bool = false,
  fail_outgoing_body~ : Bool = false,
) -> StrictWasiHost {
  {
    meth,
    authority,
    path,
    headers,
    in_chunks,
    in_idx: 0,
    check_write_budgets,
    budget_idx: 0,
    fail_incoming_stream,
    fail_outgoing_body,
    max_chunk_seen: Ref(0),
    written: [],
    events: [],
    out_status: 0,
    out_err: None,
  }
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn request_method(
  self,
  _req,
) -> @ciallo_wasi.WasiMethod raise @ciallo_wasi.WasiErrorCode {
  self.meth
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn request_scheme(
  _self,
  _req,
) -> @ciallo_wasi.WasiScheme raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiScheme::Https
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn request_authority(
  self,
  _req,
) -> String raise @ciallo_wasi.WasiErrorCode {
  self.authority
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn request_path_with_query(
  self,
  _req,
) -> String raise @ciallo_wasi.WasiErrorCode {
  self.path
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn request_headers(
  self,
  _req,
) -> @ciallo_wasi.WasiFields raise @ciallo_wasi.WasiErrorCode {
  let f = @ciallo_wasi.WasiFields::WasiFields()
  for h in self.headers {
    f.append_str(h.0, h.1)
  }
  f
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn request_consume_body(
  _self,
  _req,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(10)
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn incoming_body_stream(
  self,
  _body,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  if self.fail_incoming_stream {
    raise @ciallo_wasi.WasiErrorCode::HttpProtocolError
  }
  @ciallo_wasi.WasiHandle(11)
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn input_stream_blocking_read(
  self,
  _stream,
  _max_len,
) -> @ciallo_wasi.WasiStreamRead raise @ciallo_wasi.WasiErrorCode {
  if self.in_idx < self.in_chunks.length() {
    let r = self.in_chunks[self.in_idx]
    self.in_idx = self.in_idx + 1
    r
  } else {
    @ciallo_wasi.WasiStreamRead::Closed
  }
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn drop_input_stream(
  self,
  _stream,
) -> Unit {
  self.events.push("drop_input_stream")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn incoming_body_finish(
  self,
  _body,
) -> Unit {
  self.events.push("incoming_body_finish")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn drop_incoming_request(
  self,
  _req,
) -> Unit {
  self.events.push("drop_incoming_request")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn drop_incoming_body(
  self,
  _body,
) -> Unit {
  self.events.push("drop_incoming_body")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn new_outgoing_response(
  self,
  status,
  _headers,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  self.out_status = status
  @ciallo_wasi.WasiHandle(20)
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn outgoing_response_body(
  self,
  _resp,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  if self.fail_outgoing_body {
    raise @ciallo_wasi.WasiErrorCode::HttpProtocolError
  }
  @ciallo_wasi.WasiHandle(21)
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn drop_outgoing_response(
  self,
  _resp,
) -> Unit {
  self.events.push("drop_outgoing_response")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn response_outparam_set_ok(
  self,
  _outparam,
  _resp,
) -> Unit {
  self.events.push("outparam_ok")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn response_outparam_set_err(
  self,
  _outparam,
  err,
) -> Unit {
  self.out_err = Some(err)
  self.events.push("outparam_err")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn outgoing_body_write(
  _self,
  _body,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(22)
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn output_stream_check_write(
  self,
  _stream,
) -> Int64 raise @ciallo_wasi.WasiErrorCode {
  let idx = if self.budget_idx < self.check_write_budgets.length() {
    let i = self.budget_idx
    self.budget_idx = self.budget_idx + 1
    i
  } else {
    self.check_write_budgets.length() - 1
  }
  self.check_write_budgets[idx]
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn output_stream_blocking_write_and_flush(
  self,
  _stream,
  chunk,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  if chunk.length() > self.max_chunk_seen.val {
    self.max_chunk_seen.val = chunk.length()
  }
  if chunk.length() > 4096 {
    raise @ciallo_wasi.WasiErrorCode::HttpProtocolError
  }
  self.written.push(chunk.to_owned())
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn output_stream_subscribe(
  self,
  _stream,
) -> @ciallo_wasi.WasiHandle {
  self.events.push("subscribe")
  @ciallo_wasi.WasiHandle(30)
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn pollable_block(
  self,
  _pollable,
) -> Unit {
  self.events.push("pollable_block")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn drop_pollable(
  self,
  _pollable,
) -> Unit {
  self.events.push("drop_pollable")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn drop_output_stream(
  self,
  _stream,
) -> Unit {
  self.events.push("drop_output_stream")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn outgoing_body_finish(
  self,
  _body,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.events.push("outgoing_body_finish")
}

///|
impl @ciallo_wasi.WasiStreamHost for StrictWasiHost with fn drop_outgoing_body(
  self,
  _body,
) -> Unit {
  self.events.push("drop_outgoing_body")
}

///|
test "Canonical ABI discriminants match wasi:http/types@0.2.0" {
  assert_eq(
    @ciallo_wasi.wasi_error_to_abi_tag(
      @ciallo_wasi.WasiErrorCode::HttpRequestUriInvalid,
    ),
    19,
  )
  assert_eq(
    @ciallo_wasi.wasi_error_to_abi_tag(
      @ciallo_wasi.WasiErrorCode::HttpProtocolError,
    ),
    35,
  )
  assert_eq(
    @ciallo_wasi.wasi_error_to_abi_tag(
      @ciallo_wasi.WasiErrorCode::InternalError("boom"),
    ),
    38,
  )
  assert_true(@ciallo_wasi.wasi_status_is_valid(200))
  assert_false(@ciallo_wasi.wasi_status_is_valid(99))
  assert_false(@ciallo_wasi.wasi_status_is_valid(600))
  assert_true(@ciallo_wasi.wasi_stream_error_is_closed(1))
  assert_false(@ciallo_wasi.wasi_stream_error_is_closed(0))
}

///|
async test "WASI component bridge enforces 4096B write cap, poll loop, and resource drops on failures" {
  // 1. 10,000-byte response with 65536B check_write budget must still cap every write at <= 4096B
  let app = @core.App::App()
  let big_payload = Bytes::make(10_000, b'x')
  app.get("/big", _ctx => @http.Response::bytes(big_payload)) |> ignore
  let host = StrictWasiHost::new(
    path="/big",
    authority="",
    headers=[("host", "fallback.example")],
    check_write_budgets=[0L, 65536L],
  )
  @ciallo_wasi.handle_wasi_component_request(
    app,
    host,
    @ciallo_wasi.WasiHandle(1),
    @ciallo_wasi.WasiHandle(2),
  )
  assert_eq(host.out_status, 200)
  assert_true(host.max_chunk_seen.val <= 4096)
  let mut total_written = 0
  for c in host.written {
    total_written += c.length()
  }
  assert_eq(total_written, 10_000)
  assert_true(host.events.contains("drop_pollable"))
  assert_true(host.events.contains("outgoing_body_finish"))
  assert_true(host.events.contains("drop_incoming_request"))

  // 2. incoming_body_stream failure drops incoming_body & incoming_request
  let host_in_fail = StrictWasiHost::new(path="/big", fail_incoming_stream=true)
  @ciallo_wasi.handle_wasi_component_request(
    app,
    host_in_fail,
    @ciallo_wasi.WasiHandle(1),
    @ciallo_wasi.WasiHandle(2),
  )
  assert_true(host_in_fail.events.contains("drop_incoming_body"))
  assert_true(host_in_fail.events.contains("drop_incoming_request"))
  assert_true(host_in_fail.out_err is Some(_))

  // 3. outgoing_response_body failure drops outgoing_response
  let host_out_fail = StrictWasiHost::new(path="/big", fail_outgoing_body=true)
  @ciallo_wasi.handle_wasi_component_request(
    app,
    host_out_fail,
    @ciallo_wasi.WasiHandle(1),
    @ciallo_wasi.WasiHandle(2),
  )
  assert_true(host_out_fail.events.contains("drop_outgoing_response"))
  assert_true(host_out_fail.out_err is Some(_))
}

///|
async test "WASI component bridge aborts outgoing_body on mid-stream error and keeps duplex input open" {
  // 1. Mid-stream error must NOT call outgoing_body_finish and MUST drop outgoing_body
  let err_app = @core.App::App()
  err_app.get("/fail-stream", _ctx => {
    let sent = Ref(false)
    let stream = @http.ByteStream::ByteStream(
      next_chunk=() => {
        if !sent.val {
          sent.val = true
          Some(b"part1")
        } else {
          raise @ciallo_wasi.WasiErrorCode::HttpProtocolError
        }
      },
      cancel=_ => (),
    )
    @http.Response::Response(body=@http.Body::Stream(stream))
  })
  |> ignore
  let host_err = StrictWasiHost::new(path="/fail-stream")
  @ciallo_wasi.handle_wasi_component_request(
    err_app,
    host_err,
    @ciallo_wasi.WasiHandle(1),
    @ciallo_wasi.WasiHandle(2),
  )
  assert_false(host_err.events.contains("outgoing_body_finish"))
  assert_true(host_err.events.contains("drop_output_stream"))
  assert_true(host_err.events.contains("drop_outgoing_body"))

  // Buffered handler must also raise on mid-stream error instead of truncating to 200 OK
  let buffered_failed = try {
    ignore(
      @ciallo_wasi.handle_incoming_request(
        err_app,
        @ciallo_wasi.WasiIncomingRequest::WasiIncomingRequest(
          path_with_query="/fail-stream",
        ),
      ),
    )
    false
  } catch {
    @ciallo_wasi.WasiErrorCode::InternalError(_) => true
    _ => false
  }
  assert_true(buffered_failed)

  // 2. Duplex streaming: response stream reads req.body lazily after app.fetch returns
  let duplex_app = @core.App::App()
  duplex_app.post("/echo-duplex", ctx => {
    let req_body = ctx.request().body
    let stream = @http.ByteStream::ByteStream(
      next_chunk=() => {
        match req_body {
          @http.Body::Stream(s) => (s.next_chunk)()
          _ => None
        }
      },
      cancel=_ => (),
    )
    @http.Response::Response(body=@http.Body::Stream(stream))
  })
  |> ignore
  let host_duplex = StrictWasiHost::new(
    meth=@ciallo_wasi.WasiMethod::Post,
    path="/echo-duplex",
    in_chunks=[
      @ciallo_wasi.WasiStreamRead::Chunk(b""),
      @ciallo_wasi.WasiStreamRead::Chunk(b"hello-duplex"),
      @ciallo_wasi.WasiStreamRead::Closed,
    ],
  )
  @ciallo_wasi.handle_wasi_component_request(
    duplex_app,
    host_duplex,
    @ciallo_wasi.WasiHandle(1),
    @ciallo_wasi.WasiHandle(2),
  )
  assert_eq(host_duplex.written, [b"hello-duplex"])
  assert_true(host_duplex.events.contains("outgoing_body_finish"))
}
