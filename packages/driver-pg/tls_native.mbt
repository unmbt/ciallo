///|
/// Native TLS socket wrapper over `moonbitlang/core/async/tls`.
/// Retains the underlying `@socket.Tcp` handle so `close()` closes TLS strictly before TCP.
priv struct TlsPgTransport {
  tcp : @socket.Tcp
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
  // Always close TLS strictly BEFORE underlying TCP socket, even under sticky cancellation.
  defer {
    self.tls.close()
    self.tcp.close()
  }
  @async.pause()
}

///|
async fn upgrade_tcp_to_tls(
  tcp : @socket.Tcp,
  host : String,
) -> &PgTransport raise @codec.DataError {
  errdefer tcp.close()
  let tls_conn = @tls.Tls::client(tcp, host~, sni=true) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "PG TLS handshake failed for \{host}: \{Repr(err)}",
      )
  }
  let t : TlsPgTransport = { tcp, tls: tls_conn, }
  t as &PgTransport
}
