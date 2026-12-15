///|
/// Pluggable MySQL byte-stream transport abstraction.
/// Native uses `core/async/socket` + `core/async/tls`, JS uses dynamic `import("node:net")`/`node:tls`,
/// and tests may inject `MockMysqlTransport`.
pub(open) trait MysqlTransport {
  async fn write_all(Self, payload : Bytes) -> Unit raise @codec.DataError
  async fn read_chunk(Self) -> Bytes? raise @codec.DataError
  async fn upgrade_tls(Self, host : String) -> Unit raise @codec.DataError
  fn is_tls(Self) -> Bool
  async fn close(Self) -> Unit
}

///|
/// Transport factory used by `MysqlDriver`.
pub struct MysqlConnector {
  open : async (MysqlConfig) -> &MysqlTransport raise @codec.DataError
}

///|
pub fn MysqlConnector::MysqlConnector(
  open~ : async (MysqlConfig) -> &MysqlTransport raise @codec.DataError,
) -> MysqlConnector {
  { open, }
}

///|
/// Deterministic in-memory mock transport for unit testing MySQL 5.7/8.0 handshakes,
/// prepared statement caching, transactions, advisory locks, and error mapping.
pub struct MockMysqlTransport {
  priv written : Array[Bytes]
  priv responses : Array[Bytes]
  priv mut responder : ((Bytes) -> Array[Bytes])?
  priv mut read_idx : Int32
  priv mut tls_active : Bool
  priv mut closed : Bool
}

///|
pub fn MockMysqlTransport::MockMysqlTransport(
  responses~ : Array[Bytes] = [],
  responder? : (Bytes) -> Array[Bytes],
) -> MockMysqlTransport {
  {
    written: [],
    responses,
    responder,
    read_idx: 0,
    tls_active: false,
    closed: false,
  }
}

///|
pub fn MockMysqlTransport::written_frames(
  self : MockMysqlTransport,
) -> Array[Bytes] {
  self.written.copy()
}

///|
pub fn MockMysqlTransport::is_closed(self : MockMysqlTransport) -> Bool {
  self.closed
}

///|
pub fn MockMysqlTransport::push_response(
  self : MockMysqlTransport,
  chunk : Bytes,
) -> Unit {
  self.responses.push(chunk)
}

///|
pub fn MockMysqlTransport::set_responder(
  self : MockMysqlTransport,
  f : (Bytes) -> Array[Bytes],
) -> Unit {
  self.responder = Some(f)
}

///|
pub impl MysqlTransport for MockMysqlTransport with fn write_all(self, payload) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("mock MySQL transport closed")
  }
  self.written.push(payload)
  match self.responder {
    Some(f) =>
      for resp in f(payload) {
        self.responses.push(resp)
      }
    None => ()
  }
}

///|
pub impl MysqlTransport for MockMysqlTransport with fn read_chunk(self) -> Bytes? raise @codec.DataError {
  @async.pause()
  if self.read_idx < self.responses.length() {
    let chunk = self.responses[self.read_idx]
    self.read_idx += 1
    Some(chunk)
  } else {
    None
  }
}

///|
pub impl MysqlTransport for MockMysqlTransport with fn upgrade_tls(self, _host) -> Unit raise @codec.DataError {
  @async.pause()
  self.tls_active = true
}

///|
pub impl MysqlTransport for MockMysqlTransport with fn is_tls(self) -> Bool {
  self.tls_active
}

///|
pub impl MysqlTransport for MockMysqlTransport with fn close(self) -> Unit {
  @async.pause()
  self.closed = true
}
