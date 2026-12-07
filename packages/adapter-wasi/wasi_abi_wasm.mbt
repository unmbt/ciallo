///|
/// Real `--target wasm` WASI Preview 2 Component Model Canonical ABI bindings for:
/// - `wasi:clocks/wall-clock@0.2.0`
/// - `wasi:io/poll@0.2.0`
/// - `wasi:io/streams@0.2.0`
/// - `wasi:io/error@0.2.0`
/// - `wasi:http/types@0.2.0`
/// Plus linear-memory `cabi_realloc` allocator for Component Model lifting/lowering.

///|
extern "wasm" fn wasm_load8_u(ptr : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load8_u (local.get 0)))

///|
extern "wasm" fn wasm_store8(ptr : Int32, val : Int32) -> Unit =
  #|(func (param i32) (param i32) (i32.store8 (local.get 0) (local.get 1)))

///|
extern "wasm" fn wasm_load32(ptr : Int32) -> Int32 =
  #|(func (param i32) (result i32) (i32.load (local.get 0)))

///|
extern "wasm" fn wasm_store32(ptr : Int32, val : Int32) -> Unit =
  #|(func (param i32) (param i32) (i32.store (local.get 0) (local.get 1)))

///|
extern "wasm" fn wasm_load64(ptr : Int32) -> Int64 =
  #|(func (param i32) (result i64) (i64.load (local.get 0)))

///|
extern "wasm" fn wasm_memory_grow(pages : Int32) -> Int32 =
  #|(func (param i32) (result i32) (memory.grow (local.get 0)))

///|
extern "wasm" fn wasm_memory_copy(
  dst : Int32,
  src : Int32,
  len : Int32,
) -> Unit =
  #|(func (param i32) (param i32) (param i32) (memory.copy (local.get 0) (local.get 1) (local.get 2)))

///|
let cabi_arena_base : Ref[Int32] = { val: 0, }

///|
let cabi_arena_cursor : Ref[Int32] = { val: 0, }

///|
let cabi_arena_limit : Ref[Int32] = { val: 0, }

///|
fn cabi_scratch_save() -> (Int32, Int32) {
  (cabi_arena_cursor.val, cabi_arena_limit.val)
}

///|
fn cabi_scratch_restore(saved : (Int32, Int32)) -> Unit {
  if cabi_arena_limit.val == saved.1 {
    cabi_arena_cursor.val = saved.0
  } else {
    // A `memory.grow` created a new slab during this FFI call; rewind to its base for reuse.
    cabi_arena_cursor.val = cabi_arena_base.val
  }
}

///|
/// Canonical ABI `cabi_realloc` linear-memory allocator backed by dedicated `memory.grow` pages
/// (isolated from MoonBit's managed heap so host-lifted buffers never alias GC objects).
/// Bounds and alignment arithmetic run in `Int64` to prevent signed 32-bit wraparound.
pub fn cabi_realloc(
  old_ptr : Int32,
  old_size : Int32,
  align : Int32,
  new_size : Int32,
) -> Int32 {
  if new_size < 0 {
    abort("ciallo-wasi: cabi_realloc negative allocation size")
  }
  let eff_align : Int64 = if align <= 1 { 1L } else { align.to_int64() }
  if (eff_align & (eff_align - 1L)) != 0L || eff_align > 65536L {
    abort("ciallo-wasi: cabi_realloc invalid alignment")
  }
  let eff_size : Int64 = new_size.to_int64()
  if eff_size == 0L {
    return eff_align.to_int()
  }
  let max_addr : Int64 = 0x7FFF_FFFFL
  let mask : Int64 = eff_align - 1L
  let cur : Int64 = cabi_arena_cursor.val.to_int64() & 0xFFFF_FFFFL
  let lim : Int64 = cabi_arena_limit.val.to_int64() & 0xFFFF_FFFFL
  let mut aligned : Int64 = (cur + mask) & mask.lnot()
  if aligned == 0L || aligned + eff_size > lim {
    let needed : Int64 = eff_size + eff_align
    if needed <= 0L || needed > max_addr {
      abort("ciallo-wasi: cabi_realloc allocation size overflow")
    }
    let pages_i64 : Int64 = (needed + 65535L) / 65536L
    if pages_i64 <= 0L || pages_i64 > 32767L {
      abort("ciallo-wasi: cabi_realloc page count overflow")
    }
    let pages = pages_i64.to_int()
    let prev_pages = wasm_memory_grow(pages)
    if prev_pages < 0 {
      abort("ciallo-wasi: cabi_realloc out of linear memory")
    }
    let base : Int64 = prev_pages.to_int64() * 65536L
    let new_lim : Int64 = base + pages_i64 * 65536L
    if base < 0L || new_lim > max_addr {
      abort("ciallo-wasi: cabi_realloc linear memory address overflow")
    }
    cabi_arena_base.val = base.to_int()
    cabi_arena_cursor.val = base.to_int()
    cabi_arena_limit.val = new_lim.to_int()
    aligned = (base + mask) & mask.lnot()
  }
  let next_cursor : Int64 = aligned + eff_size
  if next_cursor > max_addr {
    abort("ciallo-wasi: cabi_realloc cursor overflow")
  }
  cabi_arena_cursor.val = next_cursor.to_int()
  let aligned_i32 = aligned.to_int()
  if old_ptr != 0 && old_size > 0 {
    let copy_len = if old_size < new_size { old_size } else { new_size }
    wasm_memory_copy(aligned_i32, old_ptr, copy_len)
  }
  aligned_i32
}

///|
fn cabi_alloc(size : Int32, align : Int32) -> Int32 {
  cabi_realloc(0, 0, align, size)
}

///|
fn cabi_read_bytes(ptr : Int32, len : Int32) -> Bytes {
  if len <= 0 {
    return Bytes::make(0, b'\x00')
  }
  let buf : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    buf[i] = wasm_load8_u(ptr + i).to_byte()
  }
  Bytes::from_array(buf)
}

///|
fn cabi_read_string(ptr : Int32, len : Int32) -> String {
  let raw = cabi_read_bytes(ptr, len)
  @utf8.decode(raw[:]) catch {
    _ => ""
  }
}

///|
fn cabi_write_bytes(src : BytesView) -> (Int32, Int32) {
  let len = src.length()
  if len == 0 {
    return (cabi_alloc(1, 1), 0)
  }
  let ptr = cabi_alloc(len, 1)
  for i = 0; i < len; i = i + 1 {
    wasm_store8(ptr + i, src[i].to_int())
  }
  (ptr, len)
}

///|
fn cabi_write_string(s : String) -> (Int32, Int32) {
  let encoded = @utf8.encode(s)
  cabi_write_bytes(encoded[:])
}

///|
// ---- WASI Preview 2 Canonical ABI Imports ----

///|
#unsafe_skip_stub_check
fn wasi_wall_clock_now_ffi(retptr : Int32) -> Unit = "wasi:clocks/wall-clock@0.2.0" "now"

///|
#unsafe_skip_stub_check
fn wasi_random_get_bytes_ffi(len : Int64, retptr : Int32) -> Unit = "wasi:random/random@0.2.0" "get-random-bytes"

///|
#unsafe_skip_stub_check
fn wasi_pollable_block_ffi(handle : Int32) -> Unit = "wasi:io/poll@0.2.0" "[method]pollable.block"

///|
#unsafe_skip_stub_check
fn wasi_drop_pollable_ffi(handle : Int32) -> Unit = "wasi:io/poll@0.2.0" "[resource-drop]pollable"

///|
#unsafe_skip_stub_check
fn wasi_drop_io_error_ffi(handle : Int32) -> Unit = "wasi:io/error@0.2.0" "[resource-drop]error"

///|
#unsafe_skip_stub_check
fn wasi_input_stream_blocking_read_ffi(
  handle : Int32,
  len : Int64,
  retptr : Int32,
) -> Unit = "wasi:io/streams@0.2.0" "[method]input-stream.blocking-read"

///|
#unsafe_skip_stub_check
fn wasi_drop_input_stream_ffi(handle : Int32) -> Unit = "wasi:io/streams@0.2.0" "[resource-drop]input-stream"

///|
#unsafe_skip_stub_check
fn wasi_output_stream_check_write_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:io/streams@0.2.0" "[method]output-stream.check-write"

///|
#unsafe_skip_stub_check
fn wasi_output_stream_blocking_write_and_flush_ffi(
  handle : Int32,
  ptr : Int32,
  len : Int32,
  retptr : Int32,
) -> Unit = "wasi:io/streams@0.2.0" "[method]output-stream.blocking-write-and-flush"

///|
#unsafe_skip_stub_check
fn wasi_output_stream_subscribe_ffi(handle : Int32) -> Int32 = "wasi:io/streams@0.2.0" "[method]output-stream.subscribe"

///|
#unsafe_skip_stub_check
fn wasi_drop_output_stream_ffi(handle : Int32) -> Unit = "wasi:io/streams@0.2.0" "[resource-drop]output-stream"

///|
#unsafe_skip_stub_check
fn wasi_req_method_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]incoming-request.method"

///|
#unsafe_skip_stub_check
fn wasi_req_scheme_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]incoming-request.scheme"

///|
#unsafe_skip_stub_check
fn wasi_req_authority_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]incoming-request.authority"

///|
#unsafe_skip_stub_check
fn wasi_req_path_with_query_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]incoming-request.path-with-query"

///|
#unsafe_skip_stub_check
fn wasi_req_headers_ffi(handle : Int32) -> Int32 = "wasi:http/types@0.2.0" "[method]incoming-request.headers"

///|
#unsafe_skip_stub_check
fn wasi_req_consume_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]incoming-request.consume"

///|
#unsafe_skip_stub_check
fn wasi_drop_incoming_request_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]incoming-request"

///|
#unsafe_skip_stub_check
fn wasi_incoming_body_stream_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]incoming-body.stream"

///|
#unsafe_skip_stub_check
fn wasi_incoming_body_finish_ffi(handle : Int32) -> Int32 = "wasi:http/types@0.2.0" "[static]incoming-body.finish"

///|
#unsafe_skip_stub_check
fn wasi_drop_incoming_body_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]incoming-body"

///|
#unsafe_skip_stub_check
fn wasi_drop_future_trailers_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]future-trailers"

///|
#unsafe_skip_stub_check
fn wasi_fields_from_list_ffi(ptr : Int32, len : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[static]fields.from-list"

///|
#unsafe_skip_stub_check
fn wasi_fields_entries_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]fields.entries"

///|
#unsafe_skip_stub_check
fn wasi_drop_fields_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]fields"

///|
#unsafe_skip_stub_check
fn wasi_new_outgoing_response_ffi(fields_handle : Int32) -> Int32 = "wasi:http/types@0.2.0" "[constructor]outgoing-response"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_response_set_status_ffi(
  handle : Int32,
  status : Int32,
) -> Int32 = "wasi:http/types@0.2.0" "[method]outgoing-response.set-status-code"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_response_body_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]outgoing-response.body"

///|
#unsafe_skip_stub_check
fn wasi_drop_outgoing_response_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]outgoing-response"

///|
#unsafe_skip_stub_check
fn wasi_response_outparam_set_ffi(
  param : Int32,
  is_err : Int32,
  resp_or_err_tag : Int32,
  p1 : Int32,
  p2 : Int64,
  p3 : Int32,
  p4 : Int32,
  p5 : Int32,
  p6 : Int32,
) -> Unit = "wasi:http/types@0.2.0" "[static]response-outparam.set"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_body_write_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]outgoing-body.write"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_body_finish_ffi(
  handle : Int32,
  has_trailers : Int32,
  trailers : Int32,
  retptr : Int32,
) -> Unit = "wasi:http/types@0.2.0" "[static]outgoing-body.finish"

///|
#unsafe_skip_stub_check
fn wasi_drop_outgoing_body_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]outgoing-body"

///|
#unsafe_skip_stub_check
fn wasi_new_outgoing_request_ffi(fields_handle : Int32) -> Int32 = "wasi:http/types@0.2.0" "[constructor]outgoing-request"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_request_set_method_ffi(
  handle : Int32,
  tag : Int32,
  ptr : Int32,
  len : Int32,
) -> Int32 = "wasi:http/types@0.2.0" "[method]outgoing-request.set-method"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_request_set_scheme_ffi(
  handle : Int32,
  has_scheme : Int32,
  tag : Int32,
  ptr : Int32,
  len : Int32,
) -> Int32 = "wasi:http/types@0.2.0" "[method]outgoing-request.set-scheme"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_request_set_authority_ffi(
  handle : Int32,
  has_authority : Int32,
  ptr : Int32,
  len : Int32,
) -> Int32 = "wasi:http/types@0.2.0" "[method]outgoing-request.set-authority"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_request_set_path_with_query_ffi(
  handle : Int32,
  has_path : Int32,
  ptr : Int32,
  len : Int32,
) -> Int32 = "wasi:http/types@0.2.0" "[method]outgoing-request.set-path-with-query"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_request_body_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]outgoing-request.body"

///|
#unsafe_skip_stub_check
fn wasi_drop_outgoing_request_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]outgoing-request"

///|
#unsafe_skip_stub_check
fn wasi_new_request_options_ffi() -> Int32 = "wasi:http/types@0.2.0" "[constructor]request-options"

///|
#unsafe_skip_stub_check
fn wasi_request_options_set_connect_timeout_ffi(
  handle : Int32,
  has_dur : Int32,
  dur_ns : Int64,
) -> Int32 = "wasi:http/types@0.2.0" "[method]request-options.set-connect-timeout"

///|
#unsafe_skip_stub_check
fn wasi_request_options_set_first_byte_timeout_ffi(
  handle : Int32,
  has_dur : Int32,
  dur_ns : Int64,
) -> Int32 = "wasi:http/types@0.2.0" "[method]request-options.set-first-byte-timeout"

///|
#unsafe_skip_stub_check
fn wasi_request_options_set_between_bytes_timeout_ffi(
  handle : Int32,
  has_dur : Int32,
  dur_ns : Int64,
) -> Int32 = "wasi:http/types@0.2.0" "[method]request-options.set-between-bytes-timeout"

///|
#unsafe_skip_stub_check
fn wasi_drop_request_options_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]request-options"

///|
#unsafe_skip_stub_check
fn wasi_outgoing_handler_handle_ffi(
  req_handle : Int32,
  has_opts : Int32,
  opts_handle : Int32,
  retptr : Int32,
) -> Unit = "wasi:http/outgoing-handler@0.2.0" "handle"

///|
#unsafe_skip_stub_check
fn wasi_future_incoming_response_subscribe_ffi(handle : Int32) -> Int32 = "wasi:http/types@0.2.0" "[method]future-incoming-response.subscribe"

///|
#unsafe_skip_stub_check
fn wasi_future_incoming_response_get_ffi(
  handle : Int32,
  retptr : Int32,
) -> Unit = "wasi:http/types@0.2.0" "[method]future-incoming-response.get"

///|
#unsafe_skip_stub_check
fn wasi_drop_future_incoming_response_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]future-incoming-response"

///|
#unsafe_skip_stub_check
fn wasi_incoming_response_status_ffi(handle : Int32) -> Int32 = "wasi:http/types@0.2.0" "[method]incoming-response.status"

///|
#unsafe_skip_stub_check
fn wasi_incoming_response_headers_ffi(handle : Int32) -> Int32 = "wasi:http/types@0.2.0" "[method]incoming-response.headers"

///|
#unsafe_skip_stub_check
fn wasi_incoming_response_consume_ffi(handle : Int32, retptr : Int32) -> Unit = "wasi:http/types@0.2.0" "[method]incoming-response.consume"

///|
#unsafe_skip_stub_check
fn wasi_drop_incoming_response_ffi(handle : Int32) -> Unit = "wasi:http/types@0.2.0" "[resource-drop]incoming-response"

///|
/// Reads `len` cryptographically secure random bytes from `wasi:random/random@0.2.0#get-random-bytes`.
pub fn wasi_get_random_bytes(len : Int32) -> Bytes {
  if len <= 0 {
    return Bytes::make(0, b'\x00')
  }
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(8, 4)
  wasi_random_get_bytes_ffi(len.to_int64(), retptr)
  cabi_read_bytes(wasm_load32(retptr), wasm_load32(retptr + 4))
}

///|
/// Reads current wall-clock time in milliseconds since Unix epoch from `wasi:clocks/wall-clock@0.2.0::now`.
pub fn wasi_wall_clock_now_ms() -> Int64 {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(16, 8)
  wasi_wall_clock_now_ffi(retptr)
  let secs = wasm_load64(retptr)
  let nanos = wasm_load32(retptr + 8).to_int64() & 0xFFFF_FFFFL
  secs * 1000L + nanos / 1_000_000L
}

///|
/// Installs `wasi:clocks/wall-clock@0.2.0::now` into `@runtime.SystemClock` so Ciallo apps running
/// inside Wasmtime/Spin get real wall-clock timestamps without any `moonrun`-specific host imports.
pub fn install_wasi_wall_clock() -> Unit {
  @runtime.set_wasm_clock_provider(wasi_wall_clock_now_ms)
}

///|
/// Production `--target wasm` implementation of `WasiStreamHost` backed directly by
/// `wasi:http/types@0.2.0`, `wasi:io/streams@0.2.0`, and `wasi:io/poll@0.2.0` Canonical ABI imports.
pub struct WasiComponentAbiHost {}

///|
pub fn WasiComponentAbiHost::WasiComponentAbiHost() -> WasiComponentAbiHost {
  WasiComponentAbiHost::{ }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_method(
  _self,
  req,
) -> WasiMethod raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(16, 4)
  wasi_req_method_ffi(req.0, retptr)
  let tag = wasm_load8_u(retptr)
  if tag == 9 {
    let custom = cabi_read_string(
      wasm_load32(retptr + 4),
      wasm_load32(retptr + 8),
    )
    wasi_method_from_abi_tag(tag, custom)
  } else {
    wasi_method_from_abi_tag(tag, "")
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_scheme(
  _self,
  req,
) -> WasiScheme raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(16, 4)
  wasi_req_scheme_ffi(req.0, retptr)
  if wasm_load8_u(retptr) == 0 {
    return WasiScheme::Http
  }
  let tag = wasm_load8_u(retptr + 4)
  if tag == 2 {
    let custom = cabi_read_string(
      wasm_load32(retptr + 8),
      wasm_load32(retptr + 12),
    )
    wasi_scheme_from_abi_tag(tag, custom)
  } else {
    wasi_scheme_from_abi_tag(tag, "")
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_authority(
  _self,
  req,
) -> String raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(16, 4)
  wasi_req_authority_ffi(req.0, retptr)
  if wasm_load8_u(retptr) == 0 {
    ""
  } else {
    cabi_read_string(wasm_load32(retptr + 4), wasm_load32(retptr + 8))
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_path_with_query(
  _self,
  req,
) -> String raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(16, 4)
  wasi_req_path_with_query_ffi(req.0, retptr)
  if wasm_load8_u(retptr) == 0 {
    "/"
  } else {
    cabi_read_string(wasm_load32(retptr + 4), wasm_load32(retptr + 8))
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_headers(
  _self,
  req,
) -> WasiFields raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let fields_handle = wasi_req_headers_ffi(req.0)
  defer wasi_drop_fields_ffi(fields_handle)
  let retptr = cabi_alloc(8, 4)
  wasi_fields_entries_ffi(fields_handle, retptr)
  let list_ptr = wasm_load32(retptr)
  let list_len = wasm_load32(retptr + 4)
  let fields = WasiFields::WasiFields()
  for i = 0; i < list_len; i = i + 1 {
    let base = list_ptr + i * 16
    let name = cabi_read_string(wasm_load32(base), wasm_load32(base + 4))
    let val = cabi_read_bytes(wasm_load32(base + 8), wasm_load32(base + 12))
    fields.append(name, val)
  }
  fields
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn request_consume_body(
  _self,
  req,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(8, 4)
  wasi_req_consume_ffi(req.0, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  WasiHandle(wasm_load32(retptr + 4))
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn incoming_body_stream(
  _self,
  body,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(8, 4)
  wasi_incoming_body_stream_ffi(body.0, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  WasiHandle(wasm_load32(retptr + 4))
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn input_stream_blocking_read(
  _self,
  stream,
  max_len,
) -> WasiStreamRead raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(16, 4)
  wasi_input_stream_blocking_read_ffi(stream.0, max_len, retptr)
  if wasm_load8_u(retptr) == 0 {
    let chunk = cabi_read_bytes(
      wasm_load32(retptr + 4),
      wasm_load32(retptr + 8),
    )
    WasiStreamRead::Chunk(chunk)
  } else {
    let err_tag = wasm_load8_u(retptr + 4)
    if wasi_stream_error_is_closed(err_tag) {
      WasiStreamRead::Closed
    } else {
      let io_err_handle = wasm_load32(retptr + 8)
      if io_err_handle != 0 {
        wasi_drop_io_error_ffi(io_err_handle)
      }
      raise WasiErrorCode::HttpProtocolError
    }
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_input_stream(
  _self,
  stream,
) -> Unit {
  wasi_drop_input_stream_ffi(stream.0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn incoming_body_finish(
  _self,
  body,
) -> Unit {
  let trailers = wasi_incoming_body_finish_ffi(body.0)
  wasi_drop_future_trailers_ffi(trailers)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_incoming_request(
  _self,
  req,
) -> Unit {
  wasi_drop_incoming_request_ffi(req.0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_incoming_body(
  _self,
  body,
) -> Unit {
  wasi_drop_incoming_body_ffi(body.0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn new_outgoing_response(
  _self,
  status,
  headers,
) -> WasiHandle raise WasiErrorCode {
  if !wasi_status_is_valid(status) {
    raise WasiErrorCode::InternalError("invalid HTTP status code: \{status}")
  }
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let entries = wasi_fields_to_abi_entries(headers)
  let count = entries.length()
  let list_ptr = if count == 0 {
    cabi_alloc(1, 4)
  } else {
    cabi_alloc(count * 16, 4)
  }
  for i = 0; i < count; i = i + 1 {
    let (name, val) = entries[i]
    let (nptr, nlen) = cabi_write_string(name)
    let (vptr, vlen) = cabi_write_bytes(val[:])
    let base = list_ptr + i * 16
    wasm_store32(base, nptr)
    wasm_store32(base + 4, nlen)
    wasm_store32(base + 8, vptr)
    wasm_store32(base + 12, vlen)
  }
  let retptr = cabi_alloc(16, 4)
  wasi_fields_from_list_ffi(list_ptr, count, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  let fields_handle = wasm_load32(retptr + 4)
  let resp_handle = wasi_new_outgoing_response_ffi(fields_handle)
  if wasi_outgoing_response_set_status_ffi(resp_handle, status) != 0 {
    wasi_drop_outgoing_response_ffi(resp_handle)
    raise WasiErrorCode::InternalError("failed to set WASI status code")
  }
  WasiHandle(resp_handle)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn outgoing_response_body(
  _self,
  resp,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(8, 4)
  wasi_outgoing_response_body_ffi(resp.0, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  WasiHandle(wasm_load32(retptr + 4))
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_outgoing_response(
  _self,
  resp,
) -> Unit {
  wasi_drop_outgoing_response_ffi(resp.0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn response_outparam_set_ok(
  _self,
  outparam,
  resp,
) -> Unit {
  wasi_response_outparam_set_ffi(outparam.0, 0, resp.0, 0, 0L, 0, 0, 0, 0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn response_outparam_set_err(
  _self,
  outparam,
  err,
) -> Unit {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let tag = wasi_error_to_abi_tag(err)
  match err {
    WasiErrorCode::InternalError(msg) => {
      let (ptr, len) = cabi_write_string(msg)
      wasi_response_outparam_set_ffi(
        outparam.0,
        1,
        tag,
        1,
        ptr.to_int64() & 0xFFFF_FFFFL,
        len,
        0,
        0,
        0,
      )
    }
    _ => wasi_response_outparam_set_ffi(outparam.0, 1, tag, 0, 0L, 0, 0, 0, 0)
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn outgoing_body_write(
  _self,
  body,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(8, 4)
  wasi_outgoing_body_write_ffi(body.0, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  WasiHandle(wasm_load32(retptr + 4))
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn output_stream_check_write(
  _self,
  stream,
) -> Int64 raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  // `result<u64, stream-error>`: align=8, tag u8 at +0, payload union at +8 (`u64` or `stream-error` {u8 tag at +8, u32 handle at +12})
  let retptr = cabi_alloc(16, 8)
  wasi_output_stream_check_write_ffi(stream.0, retptr)
  if wasm_load8_u(retptr) != 0 {
    let err_tag = wasm_load8_u(retptr + 8)
    if !wasi_stream_error_is_closed(err_tag) {
      let io_err_handle = wasm_load32(retptr + 12)
      if io_err_handle != 0 {
        wasi_drop_io_error_ffi(io_err_handle)
      }
    }
    raise WasiErrorCode::HttpProtocolError
  }
  wasm_load64(retptr + 8)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn output_stream_blocking_write_and_flush(
  _self,
  stream,
  chunk,
) -> Unit raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let (ptr, len) = cabi_write_bytes(chunk)
  let retptr = cabi_alloc(16, 4)
  wasi_output_stream_blocking_write_and_flush_ffi(stream.0, ptr, len, retptr)
  if wasm_load8_u(retptr) != 0 {
    let err_tag = wasm_load8_u(retptr + 4)
    if !wasi_stream_error_is_closed(err_tag) {
      let io_err_handle = wasm_load32(retptr + 8)
      if io_err_handle != 0 {
        wasi_drop_io_error_ffi(io_err_handle)
      }
    }
    raise WasiErrorCode::HttpProtocolError
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn output_stream_subscribe(
  _self,
  stream,
) -> WasiHandle {
  WasiHandle(wasi_output_stream_subscribe_ffi(stream.0))
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn pollable_block(
  _self,
  pollable,
) -> Unit {
  wasi_pollable_block_ffi(pollable.0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_pollable(
  _self,
  pollable,
) -> Unit {
  wasi_drop_pollable_ffi(pollable.0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_output_stream(
  _self,
  stream,
) -> Unit {
  wasi_drop_output_stream_ffi(stream.0)
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn outgoing_body_finish(
  _self,
  body,
) -> Unit raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  // `result<_, error-code>`: align=8, tag u8 at +0, `error-code` payload (32B, align=8) at +8 -> 40 bytes total
  let retptr = cabi_alloc(40, 8)
  wasi_outgoing_body_finish_ffi(body.0, 0, 0, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise wasi_error_from_abi_tag(wasm_load8_u(retptr + 8))
  }
}

///|
pub impl WasiStreamHost for WasiComponentAbiHost with fn drop_outgoing_body(
  _self,
  body,
) -> Unit {
  wasi_drop_outgoing_body_ffi(body.0)
}

///|
fn cabi_fields_from_wasi(headers : WasiFields) -> Int32 raise WasiErrorCode {
  let entries = wasi_fields_to_abi_entries(headers)
  let count = entries.length()
  let list_ptr = if count == 0 {
    cabi_alloc(1, 4)
  } else {
    cabi_alloc(count * 16, 4)
  }
  for i = 0; i < count; i = i + 1 {
    let (name, val) = entries[i]
    let (nptr, nlen) = cabi_write_string(name)
    let (vptr, vlen) = cabi_write_bytes(val[:])
    let base = list_ptr + i * 16
    wasm_store32(base, nptr)
    wasm_store32(base + 4, nlen)
    wasm_store32(base + 8, vptr)
    wasm_store32(base + 12, vlen)
  }
  let retptr = cabi_alloc(16, 4)
  wasi_fields_from_list_ffi(list_ptr, count, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  wasm_load32(retptr + 4)
}

///|
fn cabi_read_fields_handle(fields_handle : Int32) -> WasiFields {
  defer wasi_drop_fields_ffi(fields_handle)
  let retptr = cabi_alloc(8, 4)
  wasi_fields_entries_ffi(fields_handle, retptr)
  let list_ptr = wasm_load32(retptr)
  let list_len = wasm_load32(retptr + 4)
  let fields = WasiFields::WasiFields()
  for i = 0; i < list_len; i = i + 1 {
    let base = list_ptr + i * 16
    let name = cabi_read_string(wasm_load32(base), wasm_load32(base + 4))
    let val = cabi_read_bytes(wasm_load32(base + 8), wasm_load32(base + 12))
    fields.append(name, val)
  }
  fields
}

///|
/// Decodes `option<result<result<incoming-response, error-code>, _>>` from a 56-byte align-8 Canonical ABI buffer.
fn cabi_decode_future_response_state(retptr : Int32) -> WasiFutureResponseState {
  if wasm_load8_u(retptr) == 0 {
    return WasiFutureResponseState::Pending
  }
  if wasm_load8_u(retptr + 8) != 0 {
    return WasiFutureResponseState::AlreadyConsumed
  }
  if wasm_load8_u(retptr + 16) == 0 {
    WasiFutureResponseState::ReadyOk(WasiHandle(wasm_load32(retptr + 24)))
  } else {
    let err_tag = wasm_load8_u(retptr + 24)
    WasiFutureResponseState::ReadyErr(wasi_error_from_abi_tag(err_tag))
  }
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn new_outgoing_request(
  _self,
  headers,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let fields_handle = cabi_fields_from_wasi(headers)
  WasiHandle(wasi_new_outgoing_request_ffi(fields_handle))
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_method(
  _self,
  req,
  meth,
) -> Unit raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let (tag, custom) = wasi_method_to_abi_tag(meth)
  let (ptr, len) = if tag == 9 { cabi_write_string(custom) } else { (0, 0) }
  if wasi_outgoing_request_set_method_ffi(req.0, tag, ptr, len) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_scheme(
  _self,
  req,
  scheme,
) -> Unit raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let (tag, custom) = wasi_scheme_to_abi_tag(scheme)
  let (ptr, len) = if tag == 2 { cabi_write_string(custom) } else { (0, 0) }
  if wasi_outgoing_request_set_scheme_ffi(req.0, 1, tag, ptr, len) != 0 {
    raise WasiErrorCode::HttpRequestUriInvalid
  }
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_authority(
  _self,
  req,
  authority,
) -> Unit raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let (ptr, len) = cabi_write_string(authority)
  if wasi_outgoing_request_set_authority_ffi(req.0, 1, ptr, len) != 0 {
    raise WasiErrorCode::HttpRequestUriInvalid
  }
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_set_path_with_query(
  _self,
  req,
  path_with_query,
) -> Unit raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let (ptr, len) = cabi_write_string(path_with_query)
  if wasi_outgoing_request_set_path_with_query_ffi(req.0, 1, ptr, len) != 0 {
    raise WasiErrorCode::HttpRequestUriInvalid
  }
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_request_body(
  _self,
  req,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(8, 4)
  wasi_outgoing_request_body_ffi(req.0, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  WasiHandle(wasm_load32(retptr + 4))
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_outgoing_request(
  _self,
  req,
) -> Unit {
  wasi_drop_outgoing_request_ffi(req.0)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn new_request_options(
  _self,
  connect_timeout_ns,
  first_byte_timeout_ns,
  between_bytes_timeout_ns,
) -> WasiHandle raise WasiErrorCode {
  let handle = wasi_new_request_options_ffi()
  let mut ok = true
  match connect_timeout_ns {
    Some(ns) =>
      if wasi_request_options_set_connect_timeout_ffi(handle, 1, ns) != 0 {
        ok = false
      }
    None => ()
  }
  if ok {
    match first_byte_timeout_ns {
      Some(ns) =>
        if wasi_request_options_set_first_byte_timeout_ffi(handle, 1, ns) != 0 {
          ok = false
        }
      None => ()
    }
  }
  if ok {
    match between_bytes_timeout_ns {
      Some(ns) =>
        if wasi_request_options_set_between_bytes_timeout_ffi(handle, 1, ns) !=
          0 {
          ok = false
        }
      None => ()
    }
  }
  if !ok {
    wasi_drop_request_options_ffi(handle)
    raise WasiErrorCode::InternalError(
      "failed to configure WASI request-options",
    )
  }
  WasiHandle(handle)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_request_options(
  _self,
  opts,
) -> Unit {
  wasi_drop_request_options_ffi(opts.0)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_handler_handle(
  _self,
  req,
  opts,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  // `result<future-incoming-response, error-code>`: align=8, tag u8 at +0, payload at +8 (32B) -> 40 bytes
  let retptr = cabi_alloc(40, 8)
  let (has_opts, opts_h) = match opts {
    Some(h) => (1, h.0)
    None => (0, 0)
  }
  wasi_outgoing_handler_handle_ffi(req.0, has_opts, opts_h, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise wasi_error_from_abi_tag(wasm_load8_u(retptr + 8))
  }
  WasiHandle(wasm_load32(retptr + 8))
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn future_incoming_response_subscribe(
  _self,
  future_resp,
) -> WasiHandle {
  WasiHandle(wasi_future_incoming_response_subscribe_ffi(future_resp.0))
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn future_incoming_response_get(
  _self,
  future_resp,
) -> WasiFutureResponseState {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  // `option<result<result<incoming-response, error-code>, _>>`: align=8, 56 bytes
  let retptr = cabi_alloc(56, 8)
  wasi_future_incoming_response_get_ffi(future_resp.0, retptr)
  cabi_decode_future_response_state(retptr)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_future_incoming_response(
  _self,
  future_resp,
) -> Unit {
  wasi_drop_future_incoming_response_ffi(future_resp.0)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_response_status(
  _self,
  resp,
) -> Int32 {
  wasi_incoming_response_status_ffi(resp.0)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_response_headers(
  _self,
  resp,
) -> WasiFields raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  cabi_read_fields_handle(wasi_incoming_response_headers_ffi(resp.0))
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_response_consume(
  _self,
  resp,
) -> WasiHandle raise WasiErrorCode {
  let saved = cabi_scratch_save()
  defer cabi_scratch_restore(saved)
  let retptr = cabi_alloc(8, 4)
  wasi_incoming_response_consume_ffi(resp.0, retptr)
  if wasm_load8_u(retptr) != 0 {
    raise WasiErrorCode::HttpProtocolError
  }
  WasiHandle(wasm_load32(retptr + 4))
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_incoming_response(
  _self,
  resp,
) -> Unit {
  wasi_drop_incoming_response_ffi(resp.0)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_body_write(
  self,
  body,
) -> WasiHandle raise WasiErrorCode {
  WasiStreamHost::outgoing_body_write(self, body)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn output_stream_check_write(
  self,
  stream,
) -> Int64 raise WasiErrorCode {
  WasiStreamHost::output_stream_check_write(self, stream)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn output_stream_blocking_write_and_flush(
  self,
  stream,
  chunk,
) -> Unit raise WasiErrorCode {
  WasiStreamHost::output_stream_blocking_write_and_flush(self, stream, chunk)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn output_stream_subscribe(
  self,
  stream,
) -> WasiHandle {
  WasiStreamHost::output_stream_subscribe(self, stream)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn pollable_block(
  self,
  pollable,
) -> Unit {
  WasiStreamHost::pollable_block(self, pollable)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_pollable(
  self,
  pollable,
) -> Unit {
  WasiStreamHost::drop_pollable(self, pollable)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_output_stream(
  self,
  stream,
) -> Unit {
  WasiStreamHost::drop_output_stream(self, stream)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn outgoing_body_finish(
  self,
  body,
) -> Unit raise WasiErrorCode {
  WasiStreamHost::outgoing_body_finish(self, body)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_outgoing_body(
  self,
  body,
) -> Unit {
  WasiStreamHost::drop_outgoing_body(self, body)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_body_stream(
  self,
  body,
) -> WasiHandle raise WasiErrorCode {
  WasiStreamHost::incoming_body_stream(self, body)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn input_stream_blocking_read(
  self,
  stream,
  max_len,
) -> WasiStreamRead raise WasiErrorCode {
  WasiStreamHost::input_stream_blocking_read(self, stream, max_len)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_input_stream(
  self,
  stream,
) -> Unit {
  WasiStreamHost::drop_input_stream(self, stream)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn incoming_body_finish(
  self,
  body,
) -> Unit {
  WasiStreamHost::incoming_body_finish(self, body)
}

///|
pub impl WasiOutgoingHost for WasiComponentAbiHost with fn drop_incoming_body(
  self,
  body,
) -> Unit {
  WasiStreamHost::drop_incoming_body(self, body)
}
