///|
/// Non-Wasm parity stubs for `WasiComponentAbiHost` and `install_wasi_wall_clock`.

///|
pub struct WasiComponentAbiHost {}

///|
pub fn WasiComponentAbiHost::WasiComponentAbiHost() -> WasiComponentAbiHost {
  WasiComponentAbiHost::{ }
}

///|
/// Installs the `wasi:clocks/wall-clock@0.2.0` provider into `@runtime.SystemClock`.
/// No-op on Native and JS targets where native/JS wall clocks are already used.
pub fn install_wasi_wall_clock() -> Unit {
  ()
}

///|
/// Non-Wasm stub for `wasi:random/random@0.2.0#get-random-bytes` (OS/Web Crypto CSPRNG is used on Native/JS).
pub fn wasi_get_random_bytes(_len : Int32) -> Bytes {
  Bytes::make(0, b'\x00')
}

///|
fn nonwasm_unsupported() -> WasiErrorCode {
  WasiErrorCode::InternalError(
    "WasiComponentAbiHost is only available on --target wasm",
  )
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_method(
  _self,
  _req,
) -> WasiMethod raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_scheme(
  _self,
  _req,
) -> WasiScheme raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_authority(
  _self,
  _req,
) -> String raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_path_with_query(
  _self,
  _req,
) -> String raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_headers(
  _self,
  _req,
) -> WasiFields raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_consume_body(
  _self,
  _req,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn incoming_body_stream(
  _self,
  _body,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn input_stream_blocking_read(
  _self,
  _stream,
  _max_len,
) -> WasiStreamRead raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_input_stream(
  _self,
  _stream,
) -> Unit {
  ()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn incoming_body_finish(
  _self,
  _body,
) -> Unit {
  ()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn new_outgoing_response(
  _self,
  _status,
  _headers,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn outgoing_response_body(
  _self,
  _resp,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn response_outparam_set_ok(
  _self,
  _outparam,
  _resp,
) -> Unit {
  ()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn response_outparam_set_err(
  _self,
  _outparam,
  _err,
) -> Unit {
  ()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn outgoing_body_write(
  _self,
  _body,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn output_stream_check_write(
  _self,
  _stream,
) -> Int64 raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn output_stream_blocking_write_and_flush(
  _self,
  _stream,
  _chunk,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn output_stream_subscribe(
  _self,
  _stream,
) -> WasiHandle {
  WasiHandle(0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn pollable_block(
  _self,
  _pollable,
) -> Unit {
  ()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_pollable(
  _self,
  _pollable,
) -> Unit {
  ()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_output_stream(
  _self,
  _stream,
) -> Unit {
  ()
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn outgoing_body_finish(
  _self,
  _body,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn new_outgoing_request(
  _self,
  _headers,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_method(
  _self,
  _req,
  _meth,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_scheme(
  _self,
  _req,
  _scheme,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_authority(
  _self,
  _req,
  _authority,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_path_with_query(
  _self,
  _req,
  _path_with_query,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_body(
  _self,
  _req,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_outgoing_request(
  _self,
  _req,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn new_request_options(
  _self,
  _connect_timeout_ns,
  _first_byte_timeout_ns,
  _between_bytes_timeout_ns,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_request_options(
  _self,
  _opts,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_handler_handle(
  _self,
  _req,
  _opts,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn future_incoming_response_subscribe(
  _self,
  _future_resp,
) -> WasiHandle {
  WasiHandle(0)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn future_incoming_response_get(
  _self,
  _future_resp,
) -> WasiFutureResponseState {
  WasiFutureResponseState::ReadyErr(nonwasm_unsupported())
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_future_incoming_response(
  _self,
  _future_resp,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_response_status(
  _self,
  _resp,
) -> Int32 {
  0
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_response_headers(
  _self,
  _resp,
) -> WasiFields raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_response_consume(
  _self,
  _resp,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_incoming_response(
  _self,
  _resp,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_body_write(
  _self,
  _body,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn output_stream_check_write(
  _self,
  _stream,
) -> Int64 raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn output_stream_blocking_write_and_flush(
  _self,
  _stream,
  _chunk,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn output_stream_subscribe(
  _self,
  _stream,
) -> WasiHandle {
  WasiHandle(0)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn pollable_block(
  _self,
  _pollable,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_pollable(
  _self,
  _pollable,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_output_stream(
  _self,
  _stream,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_body_finish(
  _self,
  _body,
) -> Unit raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_outgoing_body(
  _self,
  _body,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_body_stream(
  _self,
  _body,
) -> WasiHandle raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn input_stream_blocking_read(
  _self,
  _stream,
  _max_len,
) -> WasiStreamRead raise WasiErrorCode {
  raise nonwasm_unsupported()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_input_stream(
  _self,
  _stream,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_body_finish(
  _self,
  _body,
) -> Unit {
  ()
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_incoming_body(
  _self,
  _body,
) -> Unit {
  ()
}
