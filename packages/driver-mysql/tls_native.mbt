///|
/// Native TLS upgrade helper over `moonbitlang/core/async/tls`.
priv struct NativeTlsHandle {
  tls : @tls.Tls
}

///|
async fn native_tls_upgrade(
  tcp : @socket.Tcp,
  host : String,
) -> NativeTlsHandle raise @codec.DataError {
  let tls = @tls.Tls::client(tcp, host~, sni=true) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "MySQL TLS handshake failed for \{host}: \{Repr(err)}",
      )
  }
  { tls, }
}

///|
async fn NativeTlsHandle::write(
  self : NativeTlsHandle,
  payload : Bytes,
) -> Unit raise @codec.DataError {
  self.tls.write(payload[:]) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "MySQL TLS write failed: \{Repr(err)}",
      )
  }
}

///|
async fn NativeTlsHandle::read(
  self : NativeTlsHandle,
) -> Bytes? raise @codec.DataError {
  self.tls.read() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "MySQL TLS read failed: \{Repr(err)}",
      )
  }
}

///|
fn NativeTlsHandle::close(self : NativeTlsHandle) -> Unit {
  self.tls.close()
}
