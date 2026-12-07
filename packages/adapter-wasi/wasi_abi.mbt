///|
/// Pure WASI Preview 2 Canonical ABI discriminant & layout helpers (available across native, js, and wasm).
/// Matches `wasi:http/types@0.2.0`, `wasi:io/streams@0.2.0`, and `wasi:io/poll@0.2.0`.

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
/// Canonical ABI discriminant constants for `wasi:http/types@0.2.0::method` (reverse mapping).
pub fn wasi_method_to_abi_tag(meth : WasiMethod) -> (Int32, String) {
  match meth {
    WasiMethod::Get => (0, "")
    WasiMethod::Head => (1, "")
    WasiMethod::Post => (2, "")
    WasiMethod::Put => (3, "")
    WasiMethod::Delete => (4, "")
    WasiMethod::Connect => (5, "")
    WasiMethod::Options => (6, "")
    WasiMethod::Trace => (7, "")
    WasiMethod::Patch => (8, "")
    WasiMethod::Other(custom) => (9, custom)
    WasiMethod::.. => (9, "GET")
  }
}

///|
/// Canonical ABI discriminant constants for `wasi:http/types@0.2.0::scheme` (reverse mapping).
pub fn wasi_scheme_to_abi_tag(scheme : WasiScheme) -> (Int32, String) {
  match scheme {
    WasiScheme::Http => (0, "")
    WasiScheme::Https => (1, "")
    WasiScheme::Other(custom) => (2, custom)
  }
}

///|
/// Canonical ABI error code discriminant mapping for `wasi:http/types@0.2.0::error-code` (39 variants, 0..=38):
/// - `0` = `DNS-timeout`
/// - `8` = `connection-timeout`, `9` = `connection-read-timeout`, `10` = `connection-write-timeout`
/// - `19` = `HTTP-request-URI-invalid`
/// - `33` = `HTTP-response-timeout`
/// - `35` = `HTTP-protocol-error`
/// - `38` = `internal-error(option<string>)`
pub fn wasi_error_to_abi_tag(err : WasiErrorCode) -> Int32 {
  match err {
    WasiErrorCode::ConnectionTimeout => 8
    WasiErrorCode::HttpRequestUriInvalid => 19
    WasiErrorCode::HttpProtocolError => 35
    WasiErrorCode::InternalError(_) => 38
    WasiErrorCode::.. => 38
  }
}

///|
/// Decodes a `wasi:http/types@0.2.0::error-code` discriminant tag (0..=38) into `WasiErrorCode`.
pub fn wasi_error_from_abi_tag(tag : Int32) -> WasiErrorCode {
  match tag {
    0 | 8 | 9 | 10 | 33 => WasiErrorCode::ConnectionTimeout
    19 => WasiErrorCode::HttpRequestUriInvalid
    35 => WasiErrorCode::HttpProtocolError
    _ => WasiErrorCode::InternalError("wasi:http error-code tag \{tag}")
  }
}

///|
/// Installs `wasi:random/random@0.2.0#get-random-bytes` as the host CSPRNG entropy source
/// for `@ciallo_id` and `@security` on Wasm targets (no-op on Native and JS targets).
pub fn install_wasi_random() -> Unit {
  @ciallo_id.set_wasm_entropy_source(() => wasi_get_random_bytes(44))
  @security.set_wasm_entropy_source(wasi_get_random_bytes)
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
