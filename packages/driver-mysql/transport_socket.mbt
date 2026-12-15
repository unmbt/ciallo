///|
/// Native & Wasm TCP socket transport with in-place STARTTLS upgrade (for MySQL `SSLRequest`).
priv struct TcpMysqlTransport {
  tcp : @socket.Tcp
  mut tls : NativeTlsHandle?
  mut closed : Bool
}

///|
impl MysqlTransport for TcpMysqlTransport with fn write_all(self, payload) -> Unit raise @codec.DataError {
  match self.tls {
    Some(h) => h.write(payload)
    None =>
      self.tcp.write(payload[:]) catch {
        err =>
          raise @codec.DataError::ConnectionFailed(
            "MySQL TCP write failed: \{Repr(err)}",
          )
      }
  }
}

///|
impl MysqlTransport for TcpMysqlTransport with fn read_chunk(self) -> Bytes? raise @codec.DataError {
  match self.tls {
    Some(h) => h.read()
    None =>
      self.tcp.read() catch {
        err =>
          raise @codec.DataError::ConnectionFailed(
            "MySQL TCP read failed: \{Repr(err)}",
          )
      }
  }
}

///|
impl MysqlTransport for TcpMysqlTransport with fn upgrade_tls(self, host) -> Unit raise @codec.DataError {
  if self.tls is Some(_) {
    return
  }
  let handle = native_tls_upgrade(self.tcp, host)
  self.tls = Some(handle)
}

///|
impl MysqlTransport for TcpMysqlTransport with fn is_tls(self) -> Bool {
  self.tls is Some(_)
}

///|
impl MysqlTransport for TcpMysqlTransport with fn close(self) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  defer {
    match self.tls {
      Some(h) => {
        self.tls = None
        h.close()
      }
      None => ()
    }
    self.tcp.close()
  }
  @async.pause()
}

///|
async fn open_default_mysql_transport(
  config : MysqlConfig,
) -> &MysqlTransport raise @codec.DataError {
  if config.host.is_empty() {
    raise @codec.DataError::ConnectionFailed("MySQL host must not be empty")
  }
  if config.port < 1 || config.port > 65535 {
    raise @codec.DataError::ConnectionFailed(
      "MySQL port out of range (1..65535): \{config.port}",
    )
  }
  let tcp = if config.connect_timeout_ms > 0 {
    @async.with_timeout(config.connect_timeout_ms, () => {
      @socket.Tcp::connect_to_host(config.host, port=config.port.to_uint16())
    }) catch {
      err =>
        raise @codec.DataError::ConnectionFailed(
          "failed to connect MySQL \{config.host}:\{config.port}: \{err}",
        )
    }
  } else {
    @socket.Tcp::connect_to_host(config.host, port=config.port.to_uint16()) catch {
      err =>
        raise @codec.DataError::ConnectionFailed(
          "failed to connect MySQL \{config.host}:\{config.port}: \{err}",
        )
    }
  }
  let t : TcpMysqlTransport = { tcp, tls: None, closed: false, }
  t as &MysqlTransport
}

///|
pub fn default_mysql_connector() -> MysqlConnector {
  MysqlConnector::MysqlConnector(open=open_default_mysql_transport)
}
