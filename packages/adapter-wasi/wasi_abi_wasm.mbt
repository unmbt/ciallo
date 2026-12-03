///|
/// WASI Preview 2 Canonical ABI linear-memory layout helpers for `--target wasm`
/// (`wasi:http/types@0.2.0`, `wasi:io/streams@0.2.0`, `wasi:io/poll@0.2.0`).

///|
/// Canonical ABI discriminant constants for `wasi:http/types@0.2.0::method`.
pub fn wasi_method_from_abi_tag(tag : Int32, custom : String) -> WasiMethod {
  match tag {
    0 => WasiMethod::Get
    1 => WasiMethod::Head
    2 => WasiMethod::Post
    3 => WasiMethod::Put
    4 => WasiMethod::Delete
    5 => WasiMethod::Connect
    6 => WasiMethod::Options
    7 => WasiMethod::Trace
    8 => WasiMethod::Patch
    _ => WasiMethod::Other(custom)
  }
}

///|
/// Canonical ABI discriminant constants for `wasi:http/types@0.2.0::scheme`.
pub fn wasi_scheme_from_abi_tag(tag : Int32, custom : String) -> WasiScheme {
  match tag {
    0 => WasiScheme::Http
    1 => WasiScheme::Https
    _ => WasiScheme::Other(custom)
  }
}

///|
/// Canonical ABI error code discriminant mapping for `wasi:http/types@0.2.0::error-code`.
pub fn wasi_error_to_abi_tag(err : WasiErrorCode) -> Int32 {
  match err {
    WasiErrorCode::HttpRequestUriInvalid => 25
    WasiErrorCode::HttpProtocolError => 23
    WasiErrorCode::InternalError(_) => 35
    WasiErrorCode::.. => 35
  }
}

///|
/// Canonical ABI `wasi:io/streams@0.2.0::stream-error` discriminant decoding:
/// `0` = `last-operation-failed(error)`, `1` = `closed`.
pub fn wasi_stream_error_is_closed(tag : Int32) -> Bool {
  tag == 1
}

///|
/// Validates an HTTP status code for `wasi:http/types@0.2.0::outgoing-response.set-status-code` (`100..=599`).
pub fn wasi_status_is_valid(status : Int32) -> Bool {
  status >= 100 && status <= 599
}

///|
/// Encodes `WasiFields` into a flat `(name, value)` byte-array pair list matching
/// `wasi:http/types@0.2.0::fields.from-list` Canonical ABI inputs.
pub fn wasi_fields_to_abi_entries(
  fields : WasiFields,
) -> Array[(String, Bytes)] {
  fields.entries.copy()
}
