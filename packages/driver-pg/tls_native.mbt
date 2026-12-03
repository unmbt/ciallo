///|
/// Native TLS socket wrapper over `moonbitlang/core/async/tls`.
priv struct TlsPgTransport {
  tls : @tls.Tls
}

///|
impl PgTransport for TlsPgTransport with fn write_all(self, payload) -> Unit raise @codec.DataError {
  self.tls.write(payload[:]) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "PG TLS write failed: \{Repr(err)}",
      )
  }
}

///|
impl PgTransport for TlsPgTransport with fn read_chunk(self) -> Bytes? raise @codec.DataError {
  self.tls.read() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "PG TLS read failed: \{Repr(err)}",
      )
  }
}

///|
impl PgTransport for TlsPgTransport with fn close(self) -> Unit {
  @async.pause()
  self.tls.close()
}

///|
async fn upgrade_tcp_to_tls(
  tcp : @socket.Tcp,
  host : String,
) -> &PgTransport raise @codec.DataError {
  let tls_conn = @tls.Tls::client(tcp, host~, sni=true) catch {
    err => {
      tcp.close()
      raise @codec.DataError::ConnectionFailed(
        "PG TLS handshake failed for \{host}: \{Repr(err)}",
      )
    }
  }
  let t : TlsPgTransport = { tls: tls_conn, }
  t as &PgTransport
}
