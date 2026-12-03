///|
/// Native & Wasm TCP socket transport + PG `CancelRequest` out-of-band sender.
priv struct TcpPgTransport {
  tcp : @socket.Tcp
}

///|
impl PgTransport for TcpPgTransport with fn write_all(self, payload) -> Unit raise @codec.DataError {
  self.tcp.write(payload[:]) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "PG TCP write failed: \{Repr(err)}",
      )
  }
}

///|
impl PgTransport for TcpPgTransport with fn read_chunk(self) -> Bytes? raise @codec.DataError {
  self.tcp.read() catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "PG TCP read failed: \{Repr(err)}",
      )
  }
}

///|
impl PgTransport for TcpPgTransport with fn close(self) -> Unit {
  @async.pause()
  self.tcp.close()
}

///|
async fn open_default_pg_transport(
  config : PgConfig,
) -> &PgTransport raise @codec.DataError {
  let tcp = @async.with_timeout(config.connect_timeout_ms, () => {
    @socket.Tcp::connect_to_host(config.host, port=config.port.to_uint16())
  }) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "failed to connect PostgreSQL \{config.host}:\{config.port}: \{err}",
      )
  }
  match config.ssl_mode {
    SslMode::Disable => {
      let t : TcpPgTransport = { tcp, }
      t as &PgTransport
    }
    SslMode::Prefer | SslMode::Require => {
      tcp.write(@proto.encode_ssl_request()[:]) catch {
        err => {
          tcp.close()
          raise @codec.DataError::ConnectionFailed(
            "PG SSLRequest write failed: \{Repr(err)}",
          )
        }
      }
      let reply = tcp.read_exactly(1) catch {
        err => {
          tcp.close()
          raise @codec.DataError::ConnectionFailed(
            "PG SSLRequest response failed: \{Repr(err)}",
          )
        }
      }
      if reply[0] == b'S' {
        upgrade_tcp_to_tls(tcp, config.host)
      } else if config.ssl_mode == SslMode::Require {
        tcp.close()
        raise @codec.DataError::ConnectionFailed(
          "PostgreSQL server rejected required SSL/TLS connection",
        )
      } else {
        let t : TcpPgTransport = { tcp, }
        t as &PgTransport
      }
    }
  }
}

///|
/// Sends an out-of-band PostgreSQL `CancelRequest` (80877102) on a short-lived socket.
async fn send_default_cancel_request(
  config : PgConfig,
  process_id : Int32,
  secret_key : Int32,
) -> Unit {
  try {
    let tcp = @async.with_timeout(config.cancel_timeout_ms, () => {
      @socket.Tcp::connect_to_host(config.host, port=config.port.to_uint16())
    })
    defer tcp.close()
    let packet = @proto.encode_cancel_request(process_id~, secret_key~)
    @async.with_timeout(config.cancel_timeout_ms, () => tcp.write(packet[:]))
  } catch {
    _ => ()
  }
}

///|
pub fn default_pg_connector() -> PgConnector {
  PgConnector::PgConnector(
    open=open_default_pg_transport,
    cancel=send_default_cancel_request,
  )
}
