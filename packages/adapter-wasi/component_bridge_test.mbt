///|
priv struct MockComponentHost {
  meth : @ciallo_wasi.WasiMethod
  path : String
  in_chunks : Array[Bytes]
  mut in_idx : Int32
  mut status : Int32
  out_headers : @ciallo_wasi.WasiFields
  out_chunks : Array[Bytes]
  mut finished : Bool
  mut err : @ciallo_wasi.WasiErrorCode?
  write_budget : Int64
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn request_method(
  self,
  _req,
) -> @ciallo_wasi.WasiMethod raise @ciallo_wasi.WasiErrorCode {
  self.meth
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn request_scheme(
  _self,
  _req,
) -> @ciallo_wasi.WasiScheme raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiScheme::Https
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn request_authority(
  _self,
  _req,
) -> String raise @ciallo_wasi.WasiErrorCode {
  "edge.example.com"
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn request_path_with_query(
  self,
  _req,
) -> String raise @ciallo_wasi.WasiErrorCode {
  self.path
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn request_headers(
  _self,
  _req,
) -> @ciallo_wasi.WasiFields raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiFields::WasiFields()
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn request_consume_body(
  _self,
  _req,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(10)
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn incoming_body_stream(
  _self,
  _body,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(11)
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn input_stream_blocking_read(
  self,
  _stream,
  _max_len,
) -> @ciallo_wasi.WasiStreamRead raise @ciallo_wasi.WasiErrorCode {
  if self.in_idx < self.in_chunks.length() {
    let c = self.in_chunks[self.in_idx]
    self.in_idx += 1
    @ciallo_wasi.WasiStreamRead::Chunk(c)
  } else {
    @ciallo_wasi.WasiStreamRead::Closed
  }
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn drop_input_stream(
  _self,
  _stream,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn incoming_body_finish(
  _self,
  _body,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn new_outgoing_response(
  self,
  status,
  headers,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  self.status = status
  for pair in headers.entries() {
    self.out_headers.append(pair.0, pair.1)
  }
  @ciallo_wasi.WasiHandle(20)
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn outgoing_response_body(
  _self,
  _resp,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(21)
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn response_outparam_set_ok(
  _self,
  _outparam,
  _resp,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn response_outparam_set_err(
  self,
  _outparam,
  err,
) -> Unit {
  self.err = Some(err)
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn outgoing_body_write(
  _self,
  _body,
) -> @ciallo_wasi.WasiHandle raise @ciallo_wasi.WasiErrorCode {
  @ciallo_wasi.WasiHandle(22)
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn output_stream_check_write(
  self,
  _stream,
) -> Int64 raise @ciallo_wasi.WasiErrorCode {
  self.write_budget
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn output_stream_blocking_write_and_flush(
  self,
  _stream,
  chunk,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.out_chunks.push(chunk.to_owned())
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn output_stream_subscribe(
  _self,
  _stream,
) -> @ciallo_wasi.WasiHandle {
  @ciallo_wasi.WasiHandle(30)
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn pollable_block(
  _self,
  _pollable,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn drop_pollable(
  _self,
  _pollable,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn drop_output_stream(
  _self,
  _stream,
) -> Unit {
  ()
}

///|
impl @ciallo_wasi.WasiStreamHost for MockComponentHost with fn outgoing_body_finish(
  self,
  _body,
) -> Unit raise @ciallo_wasi.WasiErrorCode {
  self.finished = true
}

///|
async test "handle_wasi_component_request streams incoming body and chunked SSE outgoing body" {
  let app = @core.App::App().post("/echo-stream", ctx => {
    let body = ctx.text()
    let i = Ref(0)
    @http.Response::sse_events(() => {
      let idx = i.val
      i.val += 1
      if idx == 0 {
        Some(@http.SseEvent::SseEvent(data="hello:\{body}"))
      } else if idx == 1 {
        Some(@http.SseEvent::SseEvent(data="done"))
      } else {
        None
      }
    })
  })
  let host : MockComponentHost = {
    meth: @ciallo_wasi.WasiMethod::Post,
    path: "/echo-stream",
    in_chunks: [@utf8.encode("wasi-"), @utf8.encode("p2")],
    in_idx: 0,
    status: 0,
    out_headers: @ciallo_wasi.WasiFields::WasiFields(),
    out_chunks: [],
    finished: false,
    err: None,
    write_budget: 8L,
  }
  @ciallo_wasi.handle_wasi_component_request(
    app,
    host as &@ciallo_wasi.WasiStreamHost,
    @ciallo_wasi.WasiHandle(1),
    @ciallo_wasi.WasiHandle(2),
  )
  inspect(host.status, content="200")
  inspect(host.finished, content="true")
  inspect(host.err is None, content="true")
  // Budget=8 forces multi-chunk writes for SSE payload
  inspect(host.out_chunks.length() > 2, content="true")
  let buf = Buffer()
  for c in host.out_chunks {
    buf.write_bytesview(c[:])
  }
  let full = @utf8.decode(buf.to_bytes()[:])
  inspect(full.contains("data: hello:wasi-p2"), content="true")
  inspect(full.contains("data: done"), content="true")
}
