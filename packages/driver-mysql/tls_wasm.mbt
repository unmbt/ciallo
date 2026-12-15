///|
/// Wasm target TLS stub (use ssl_mode=Disable or inject a host connector on wasm).
priv struct NativeTlsHandle {
  _unused : Unit
}

///|
async fn native_tls_upgrade(
  _tcp : @socket.Tcp,
  host : String,
) -> NativeTlsHandle raise @codec.DataError {
  @async.pause()
  let _ : NativeTlsHandle = { _unused: (), }
  raise @codec.DataError::ConnectionFailed(
    "MySQL TLS upgrade is not supported on wasm target for \{host}; set ssl_mode=Disable or use MysqlDriver::with_connector",
  )
}

///|
async fn NativeTlsHandle::write(
  _self : NativeTlsHandle,
  _payload : Bytes,
) -> Unit raise @codec.DataError {
  @async.pause()
  raise @codec.DataError::ConnectionFailed("MySQL TLS unavailable on wasm")
}

///|
async fn NativeTlsHandle::read(
  _self : NativeTlsHandle,
) -> Bytes? raise @codec.DataError {
  @async.pause()
  raise @codec.DataError::ConnectionFailed("MySQL TLS unavailable on wasm")
}

///|
fn NativeTlsHandle::close(_self : NativeTlsHandle) -> Unit {
  ()
}
