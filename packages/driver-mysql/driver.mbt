///|
/// MySQL 5.7 / 8.0 pooled connection, LRU prepared statement cache,
/// cancellation safety (`Lease::mark_tainted`), session-bound `GET_LOCK`, and `SqlDriver`/`SqlTx`.

///|
priv struct CachedMysqlStmt {
  stmt_id : UInt32
  num_params : Int32
}

///|
priv struct MysqlStmtLru {
  max_entries : Int32
  entries : Map[String, CachedMysqlStmt]
  order : Array[String]
}

///|
fn MysqlStmtLru::MysqlStmtLru(max_entries : Int32) -> MysqlStmtLru {
  { max_entries, entries: Map([]), order: [], }
}

///|
fn MysqlStmtLru::touch(self : MysqlStmtLru, sql : String) -> Unit {
  let mut idx = -1
  for i in 0..<self.order.length() {
    if self.order[i] == sql {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.order.remove(idx))
    self.order.push(sql)
  }
}

///|
fn MysqlStmtLru::get(self : MysqlStmtLru, sql : String) -> CachedMysqlStmt? {
  match self.entries.get(sql) {
    Some(e) => {
      self.touch(sql)
      Some(e)
    }
    None => None
  }
}

///|
fn MysqlStmtLru::put(
  self : MysqlStmtLru,
  sql : String,
  stmt : CachedMysqlStmt,
) -> UInt32? {
  if self.max_entries <= 0 {
    return None
  }
  if self.entries.contains(sql) {
    self.entries[sql] = stmt
    self.touch(sql)
    return None
  }
  let mut evicted : UInt32? = None
  if self.order.length() >= self.max_entries {
    let oldest = self.order.remove(0)
    match self.entries.get(oldest) {
      Some(old) => evicted = Some(old.stmt_id)
      None => ()
    }
    self.entries.remove(oldest)
  }
  self.entries[sql] = stmt
  self.order.push(sql)
  evicted
}

///|
fn MysqlStmtLru::clear(self : MysqlStmtLru) -> Unit {
  self.entries.clear()
  self.order.clear()
}

///|
/// Active MySQL 5.7/8.0 wire connection with per-connection LRU prepared statement cache.
pub struct MysqlConnection {
  priv transport : &MysqlTransport
  priv decoder : @proto.MysqlPacketDecoder
  priv stmt_cache : MysqlStmtLru
  priv mut connection_id : UInt32
  priv mut server_version : String
  priv mut capabilities : UInt32
  priv mut wire_synced : Bool
  priv mut closed : Bool
}

///|
pub fn MysqlConnection::connection_id(self : MysqlConnection) -> UInt32 {
  self.connection_id
}

///|
pub fn MysqlConnection::server_version(self : MysqlConnection) -> String {
  self.server_version
}

///|
pub fn MysqlConnection::is_closed(self : MysqlConnection) -> Bool {
  self.closed
}

///|
async fn MysqlConnection::recv_packet(
  self : MysqlConnection,
) -> (Bytes, Byte) raise @codec.DataError {
  for ;; {
    match self.decoder.next_packet() {
      Some(pkt) => return pkt
      None =>
        match self.transport.read_chunk() {
          Some(chunk) => self.decoder.feed(chunk[:])
          None =>
            raise @codec.DataError::ConnectionFailed(
              "MySQL server closed connection unexpectedly",
            )
        }
    }
  }
}

///|
async fn MysqlConnection::send_packet(
  self : MysqlConnection,
  payload : Bytes,
  seq : Byte,
) -> Byte raise @codec.DataError {
  let (wire, next_seq) = @proto.encode_packet(payload, seq)
  self.transport.write_all(wire)
  next_seq
}

///|
fn compute_auth_response(
  plugin : String,
  password : String,
  scramble : BytesView,
) -> Bytes raise @codec.DataError {
  match plugin {
    "caching_sha2_password" => @proto.caching_sha2_password(password, scramble)
    "mysql_native_password" => @proto.mysql_native_password(password, scramble)
    _ =>
      raise @codec.DataError::AuthFailed(
        "unsupported MySQL authentication plugin: \{plugin}",
      )
  }
}

///|
fn validate_mysql_ident(name : String) -> String raise @codec.DataError {
  if name.is_empty() {
    raise @codec.DataError::ProtocolError("empty MySQL savepoint name")
  }
  for ch in name {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_'
    if !ok {
      raise @codec.DataError::ProtocolError(
        "invalid MySQL savepoint identifier: \{name}",
      )
    }
  }
  name
}

///|
fn validate_mysql_timezone(tz : String) -> String raise @codec.DataError {
  if tz.is_empty() || tz.length() > 64 {
    raise @codec.DataError::ConnectionFailed("invalid MySQL timezone: \{tz}")
  }
  for ch in tz {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' ||
      ch == '/' ||
      ch == '+' ||
      ch == '-' ||
      ch == ':'
    if !ok {
      raise @codec.DataError::ConnectionFailed(
        "invalid characters in MySQL timezone: \{tz}",
      )
    }
  }
  tz
}

///|
fn strip_trailing_nul(b : Bytes) -> Bytes {
  if b.length() > 0 && b[b.length() - 1] == b'\x00' {
    b[0:b.length() - 1].to_owned()
  } else {
    b
  }
}

///|
fn encode_nul_password(password : String) -> Bytes {
  @proto.encode_utf8_nul(password)
}

///|
/// Performs the MySQL Handshake v10 + optional STARTTLS + Auth (`mysql_native_password` / `caching_sha2_password` / `AuthSwitchRequest`).
pub async fn MysqlConnection::handshake(
  transport : &MysqlTransport,
  config : MysqlConfig,
) -> MysqlConnection raise @codec.DataError {
  let conn : MysqlConnection = {
    transport,
    decoder: @proto.MysqlPacketDecoder::MysqlPacketDecoder(),
    stmt_cache: MysqlStmtLru::MysqlStmtLru(config.statement_cache_size),
    connection_id: 0U,
    server_version: "",
    capabilities: 0U,
    wire_synced: true,
    closed: false,
  }
  let (hs_payload, hs_seq) = conn.recv_packet()
  let hs = @proto.parse_handshake_v10(hs_payload)
  conn.connection_id = hs.connection_id
  conn.server_version = hs.server_version

  let mut client_caps = @proto.default_client_capabilities & hs.capability_flags
  // Always assert PROTOCOL_41 and SECURE_CONNECTION
  client_caps = client_caps |
    @proto.cap_protocol_41 |
    @proto.cap_secure_connection
  if !config.database.is_empty() {
    client_caps = client_caps | @proto.cap_connect_with_db
  }

  let charset_id = @proto.charset_id_for_name(config.charset)
  let mut next_seq : Byte = ((hs_seq.to_int() + 1) & 0xFF).to_byte()
  let server_supports_ssl = (hs.capability_flags & @proto.cap_ssl) != 0U
  match config.ssl_mode {
    SslMode::Disable => ()
    SslMode::Require =>
      if !server_supports_ssl {
        raise @codec.DataError::ConnectionFailed(
          "MySQL server does not advertise CLIENT_SSL (required by ssl_mode=Require)",
        )
      } else {
        client_caps = client_caps | @proto.cap_ssl
        let ssl_req = @proto.encode_ssl_request(
          capabilities=client_caps,
          charset=charset_id,
        )
        next_seq = conn.send_packet(ssl_req, next_seq)
        conn.transport.upgrade_tls(config.host)
      }
    SslMode::Prefer =>
      if server_supports_ssl {
        client_caps = client_caps | @proto.cap_ssl
        let ssl_req = @proto.encode_ssl_request(
          capabilities=client_caps,
          charset=charset_id,
        )
        next_seq = conn.send_packet(ssl_req, next_seq)
        conn.transport.upgrade_tls(config.host)
      }
  }
  conn.capabilities = client_caps

  let mut active_plugin = if hs.auth_plugin_name.is_empty() {
    "mysql_native_password"
  } else {
    hs.auth_plugin_name
  }
  let auth_resp = compute_auth_response(
    active_plugin,
    config.password,
    hs.scramble[:],
  )
  let hs_resp = @proto.encode_handshake_response41(
    user=config.user,
    auth_response=auth_resp,
    database=config.database,
    auth_plugin=active_plugin,
    capabilities=client_caps,
    charset=charset_id,
  )
  ignore(conn.send_packet(hs_resp, next_seq))

  // Auth exchange loop (bounded to 8 rounds; handles OK, ERR, AuthSwitchRequest 0xFE, and caching_sha2_password AuthMoreData 0x01)
  let mut authed = false
  for _ in 0..<8 {
    let (pkt, seq) = conn.recv_packet()
    if pkt.is_empty() {
      raise @codec.DataError::ProtocolError("empty MySQL auth response packet")
    }
    let reply_seq : Byte = ((seq.to_int() + 1) & 0xFF).to_byte()
    let tag = pkt[0]
    if tag == b'\x00' {
      ignore(@proto.parse_ok_packet(pkt))
      authed = true
      break
    } else if tag == b'\xff' {
      let err = @proto.parse_err_packet(pkt)
      raise @proto.map_mysql_error(err)
    } else if tag == b'\xfe' {
      // AuthSwitchRequest: 0xFE + plugin_name\0 + scramble_data
      let mut nul = 1
      while nul < pkt.length() && pkt[nul] != b'\x00' {
        nul += 1
      }
      if nul >= pkt.length() {
        raise @codec.DataError::ProtocolError(
          "malformed MySQL AuthSwitchRequest",
        )
      }
      let next_plugin = @proto.decode_utf8_lossy(pkt[1:nul])
      let next_scramble = if nul + 1 < pkt.length() {
        strip_trailing_nul(pkt[nul + 1:pkt.length()].to_owned())
      } else {
        b""
      }
      active_plugin = next_plugin
      let switch_resp = compute_auth_response(
        active_plugin,
        config.password,
        next_scramble[:],
      )
      ignore(conn.send_packet(switch_resp, reply_seq))
    } else if tag == b'\x01' && pkt.length() >= 2 {
      // caching_sha2_password AuthMoreData
      let sub = pkt[1]
      if sub == b'\x03' {
        // Fast auth success: server immediately follows with OK packet
        continue
      } else if sub == b'\x04' {
        // Full authentication requested
        if conn.transport.is_tls() {
          ignore(
            conn.send_packet(encode_nul_password(config.password), reply_seq),
          )
        } else {
          raise @codec.DataError::AuthFailed(
            "MySQL 8.0 caching_sha2_password full auth requires TLS (set ssl_mode=Prefer/Require or use mysql_native_password)",
          )
        }
      } else {
        raise @codec.DataError::ProtocolError(
          "unexpected MySQL AuthMoreData subtype 0x\{sub.to_int()}",
        )
      }
    } else {
      raise @codec.DataError::ProtocolError(
        "unexpected MySQL auth packet header 0x\{tag.to_int()}",
      )
    }
  }
  if !authed {
    raise @codec.DataError::ProtocolError(
      "MySQL authentication exceeded maximum handshake rounds",
    )
  }

  // Optional session timezone initialization (validated strictly to prevent SQL injection)
  match config.timezone {
    Some(tz) if !tz.is_empty() => {
      let safe_tz = validate_mysql_timezone(tz)
      ignore(conn.query_text("SET time_zone = '\{safe_tz}'"))
    }
    _ => ()
  }
  conn
}

///|
fn MysqlConnection::deprecate_eof(self : MysqlConnection) -> Bool {
  (self.capabilities & @proto.cap_deprecate_eof) != 0U
}

///|
async fn MysqlConnection::read_resultset(
  self : MysqlConnection,
  first_pkt : Bytes,
  is_binary : Bool,
) -> (Array[@orm_schema.SqlRow], @driver.ExecResult) raise @codec.DataError {
  if first_pkt.is_empty() {
    raise @codec.DataError::ProtocolError("empty MySQL response packet")
  }
  let tag = first_pkt[0]
  if tag == b'\xff' {
    let mapped = @proto.map_mysql_error(@proto.parse_err_packet(first_pkt))
    self.wire_synced = true
    raise mapped
  }
  if tag == b'\x00' {
    let ok = @proto.parse_ok_packet(first_pkt)
    let last_id : Int64? = if ok.last_insert_id > 0UL {
      Some(ok.last_insert_id.reinterpret_as_int64())
    } else {
      None
    }
    return (
      [],
      @driver.ExecResult::ExecResult(
        rows_affected=ok.affected_rows.reinterpret_as_int64(),
        last_insert_id?=last_id,
      ),
    )
  }

  // Resultset: column_count followed by N ColumnDefinition41 packets
  let col_count = @proto.parse_resultset_column_count(first_pkt)
  let cols : Array[@proto.ColumnDefPacket] = Array(capacity=col_count)
  let col_names : Array[String] = Array(capacity=col_count)
  for _ in 0..<col_count {
    let (cpkt, _) = self.recv_packet()
    let col = @proto.parse_column_def(cpkt)
    col_names.push(col.name)
    cols.push(col)
  }
  if !self.deprecate_eof() {
    let (eof_pkt, _) = self.recv_packet()
    if !@proto.is_eof_packet(eof_pkt) {
      raise @codec.DataError::ProtocolError(
        "expected EOF packet after MySQL column definitions",
      )
    }
  }
  let col_index = @orm_schema.ColumnIndex::ColumnIndex(col_names)
  let rows : Array[@orm_schema.SqlRow] = []
  let dep_eof = self.deprecate_eof()
  for ;; {
    let (rpkt, _) = self.recv_packet()
    if rpkt.is_empty() {
      raise @codec.DataError::ProtocolError("empty MySQL row packet")
    }
    if rpkt[0] == b'\xff' {
      let mapped = @proto.map_mysql_error(@proto.parse_err_packet(rpkt))
      self.wire_synced = true
      raise mapped
    }
    if @proto.is_resultset_terminator(rpkt, deprecate_eof=dep_eof, is_binary~) {
      break
    }
    let vals = if is_binary {
      @proto.decode_binary_row(rpkt, cols)
    } else {
      @proto.decode_text_row(rpkt, cols)
    }
    rows.push(@orm_schema.SqlRow::with_index(col_index, vals))
  }
  (rows, @driver.ExecResult::ExecResult(rows_affected=rows.length().to_int64()))
}

///|
/// Executes a parameterless SQL statement via `COM_QUERY` (text protocol).
pub async fn MysqlConnection::query_text(
  self : MysqlConnection,
  sql : String,
) -> (Array[@orm_schema.SqlRow], @driver.ExecResult) raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("MySQL connection is closed")
  }
  if !self.wire_synced {
    raise @codec.DataError::ConnectionFailed(
      "MySQL connection wire state desynchronized",
    )
  }
  self.wire_synced = false
  ignore(self.send_packet(@proto.encode_com_query(sql), b'\x00'))
  let (first, _) = self.recv_packet()
  let res = self.read_resultset(first, false)
  self.wire_synced = true
  res
}

///|
async fn MysqlConnection::prepare_stmt(
  self : MysqlConnection,
  sql : String,
) -> CachedMysqlStmt raise @codec.DataError {
  if !self.wire_synced {
    raise @codec.DataError::ConnectionFailed(
      "MySQL connection wire state desynchronized",
    )
  }
  let cache_sql = if self.stmt_cache.max_entries > 0 {
    @telemetry.strip_sql_commenter_traceparent(sql)
  } else {
    sql
  }
  match self.stmt_cache.get(cache_sql) {
    Some(cached) => return cached
    None => ()
  }
  self.wire_synced = false
  ignore(self.send_packet(@proto.encode_com_stmt_prepare(cache_sql), b'\x00'))
  let (pkt, _) = self.recv_packet()
  if pkt.is_empty() {
    raise @codec.DataError::ProtocolError("empty COM_STMT_PREPARE response")
  }
  if pkt[0] == b'\xff' {
    self.wire_synced = true
    raise @proto.map_mysql_error(@proto.parse_err_packet(pkt))
  }
  let ok = @proto.parse_stmt_prepare_ok(pkt)
  // Drain parameter definitions (+ optional EOF)
  if ok.num_params > 0 {
    for _ in 0..<ok.num_params {
      ignore(self.recv_packet())
    }
    if !self.deprecate_eof() {
      ignore(self.recv_packet())
    }
  }
  // Drain column definitions (+ optional EOF)
  if ok.num_columns > 0 {
    for _ in 0..<ok.num_columns {
      ignore(self.recv_packet())
    }
    if !self.deprecate_eof() {
      ignore(self.recv_packet())
    }
  }
  self.wire_synced = true
  let entry : CachedMysqlStmt = {
    stmt_id: ok.stmt_id,
    num_params: ok.num_params,
  }
  match self.stmt_cache.put(cache_sql, entry) {
    Some(evicted_id) => {
      // Best-effort fire-and-forget COM_STMT_CLOSE (no server response);
      // clear wire_synced before write so any transport failure taints the connection.
      self.wire_synced = false
      let ok = try {
        ignore(
          self.send_packet(@proto.encode_com_stmt_close(evicted_id), b'\x00'),
        )
        true
      } catch {
        _ => false
      }
      if ok {
        self.wire_synced = true
      }
    }
    None => ()
  }
  entry
}

///|
/// Executes a SQL query or mutation. Uses `COM_QUERY` when `params` is empty,
/// and cached `COM_STMT_PREPARE` + `COM_STMT_EXECUTE` (binary protocol) when `params` is non-empty.
pub async fn MysqlConnection::exec_sql(
  self : MysqlConnection,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> (Array[@orm_schema.SqlRow], @driver.ExecResult) raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("MySQL connection is closed")
  }
  if !self.wire_synced {
    raise @codec.DataError::ConnectionFailed(
      "MySQL connection wire state desynchronized",
    )
  }
  if params.is_empty() {
    return self.query_text(sql)
  }
  let stmt = self.prepare_stmt(sql)
  let should_close_ephemeral = self.stmt_cache.max_entries <= 0
  defer (if should_close_ephemeral && self.wire_synced && !self.closed {
    self.wire_synced = false
    let ok = @async.protect_from_cancel(() => {
      try {
        ignore(
          self.send_packet(@proto.encode_com_stmt_close(stmt.stmt_id), b'\x00'),
        )
        true
      } catch {
        _ => false
      }
    }) catch {
      _ => false
    }
    if ok {
      self.wire_synced = true
    }
  })
  if !self.wire_synced {
    raise @codec.DataError::ConnectionFailed(
      "MySQL connection wire state desynchronized after statement cache eviction",
    )
  }
  if stmt.num_params != params.length() {
    raise @codec.DataError::ProtocolError(
      "MySQL prepared statement parameter count mismatch: expected \{stmt.num_params}, got \{params.length()}",
    )
  }
  self.wire_synced = false
  ignore(
    self.send_packet(
      @proto.encode_com_stmt_execute(stmt.stmt_id, params),
      b'\x00',
    ),
  )
  let (first, _) = self.recv_packet()
  let res = self.read_resultset(first, true)
  self.wire_synced = true
  res
}

///|
pub async fn MysqlConnection::ping(
  self : MysqlConnection,
) -> Bool raise @codec.DataError {
  if self.closed || !self.wire_synced {
    return false
  }
  self.wire_synced = false
  ignore(self.send_packet(@proto.encode_com_ping(), b'\x00'))
  let (pkt, _) = self.recv_packet()
  self.wire_synced = true
  !pkt.is_empty() && pkt[0] == b'\x00'
}

///|
pub async fn MysqlConnection::close(self : MysqlConnection) -> Unit noraise {
  if self.closed {
    return
  }
  self.closed = true
  self.stmt_cache.clear()
  defer (@async.protect_from_cancel(() => self.transport.close()) catch {
    _ => ()
  })
  if self.wire_synced {
    ignore(
      @async.protect_from_cancel(() => {
        ignore(self.send_packet(@proto.encode_com_quit(), b'\x00')) catch {
          _ => ()
        }
      }),
    ) catch {
      _ => ()
    }
  }
}

///|
/// Pooled MySQL 5.7 / 8.0 `SqlDriver` with connection health checks, cancellation tainting,
/// per-connection LRU prepared statement cache, transactions/SAVEPOINT, and session-bound `GET_LOCK`.
pub struct MysqlDriver {
  priv config : MysqlConfig
  priv connector : MysqlConnector
  priv pool : @pool.Pool[MysqlConnection]
}

///|
pub fn MysqlDriver::with_connector(
  config : MysqlConfig,
  connector : MysqlConnector,
) -> MysqlDriver {
  let connect : async () -> MysqlConnection raise @codec.DataError = () => {
    let transport = (connector.open)(config)
    errdefer (@async.protect_from_cancel(() => transport.close()) catch {
      _ => ()
    })
    MysqlConnection::handshake(transport, config)
  }
  let health_check : async (MysqlConnection) -> Bool = conn => {
    if conn.is_closed() || !conn.wire_synced {
      false
    } else {
      conn.ping() catch {
        _ => false
      }
    }
  }
  let close_conn : async (MysqlConnection) -> Unit = conn => conn.close()
  let pool = @pool.Pool::Pool(
    config=config.pool,
    connect~,
    health_check~,
    close=close_conn,
  )
  { config, connector, pool, }
}

///|
pub fn MysqlDriver::MysqlDriver(config : MysqlConfig) -> MysqlDriver {
  MysqlDriver::with_connector(config, default_mysql_connector())
}

///|
pub fn MysqlDriver::from_url(
  dsn : StringView,
) -> MysqlDriver raise @codec.DataError {
  MysqlDriver::MysqlDriver(MysqlConfig::from_url(dsn))
}

///|
pub fn MysqlDriver::config(self : MysqlDriver) -> MysqlConfig {
  self.config
}

///|
pub async fn MysqlDriver::close(self : MysqlDriver) -> Unit {
  self.pool.close()
}

///|
async fn MysqlDriver::run_on_pooled(
  self : MysqlDriver,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> (Array[@orm_schema.SqlRow], @driver.ExecResult) raise @codec.DataError {
  let lease = self.pool.acquire()
  defer {
    if !lease.conn().wire_synced || @async.is_being_cancelled() {
      lease.mark_tainted()
    }
    @async.protect_from_cancel(() => self.pool.release(lease)) catch {
      _ => ()
    }
  }
  lease.conn().exec_sql(sql, params)
}

///|
priv struct MysqlTx {
  pool : @pool.Pool[MysqlConnection]
  lease : @pool.Lease[MysqlConnection]
  mut closed : Bool
}

///|
impl @driver.SqlTx for MysqlTx with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::MySql
}

///|
impl @driver.SqlTx for MysqlTx with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  defer (if !self.lease.conn().wire_synced || @async.is_being_cancelled() {
    self.lease.mark_tainted()
  })
  let (rows, _) = self.lease.conn().exec_sql(sql, params)
  rows
}

///|
impl @driver.SqlTx for MysqlTx with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  defer (if !self.lease.conn().wire_synced || @async.is_being_cancelled() {
    self.lease.mark_tainted()
  })
  let (_, res) = self.lease.conn().exec_sql(sql, params)
  res
}

///|
impl @driver.SqlTx for MysqlTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  defer (if !self.lease.conn().wire_synced || @async.is_being_cancelled() {
    self.lease.mark_tainted()
  })
  let safe = validate_mysql_ident(name)
  ignore(self.lease.conn().query_text("SAVEPOINT `\{safe}`"))
}

///|
impl @driver.SqlTx for MysqlTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  defer (if !self.lease.conn().wire_synced || @async.is_being_cancelled() {
    self.lease.mark_tainted()
  })
  let safe = validate_mysql_ident(name)
  ignore(self.lease.conn().query_text("RELEASE SAVEPOINT `\{safe}`"))
}

///|
impl @driver.SqlTx for MysqlTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  defer (if !self.lease.conn().wire_synced || @async.is_being_cancelled() {
    self.lease.mark_tainted()
  })
  let safe = validate_mysql_ident(name)
  ignore(self.lease.conn().query_text("ROLLBACK TO SAVEPOINT `\{safe}`"))
}

///|
impl @driver.SqlTx for MysqlTx with fn commit(self) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.closed = true
  let mut committed = false
  defer {
    if !committed ||
      !self.lease.conn().wire_synced ||
      @async.is_being_cancelled() {
      self.lease.mark_tainted()
    }
    @async.protect_from_cancel(() => self.pool.release(self.lease)) catch {
      _ => ()
    }
  }
  ignore(self.lease.conn().query_text("COMMIT"))
  committed = true
}

///|
impl @driver.SqlTx for MysqlTx with fn rollback(self) -> Unit raise @codec.DataError {
  if self.closed {
    return
  }
  self.closed = true
  let mut clean = false
  defer {
    if !clean || !self.lease.conn().wire_synced || @async.is_being_cancelled() {
      self.lease.mark_tainted()
    }
    @async.protect_from_cancel(() => self.pool.release(self.lease)) catch {
      _ => ()
    }
  }
  if self.lease.conn().wire_synced && !self.lease.conn().closed {
    ignore(self.lease.conn().query_text("ROLLBACK"))
    clean = true
  }
}

///|
pub impl @driver.SqlDriver for MysqlDriver with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::MySql
}

///|
pub impl @driver.SqlDriver for MysqlDriver with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  let (rows, _) = self.run_on_pooled(sql, params)
  rows
}

///|
pub impl @driver.SqlDriver for MysqlDriver with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  let (_, res) = self.run_on_pooled(sql, params)
  res
}

///|
pub impl @driver.SqlDriver for MysqlDriver with fn begin_tx(self) -> &@driver.SqlTx raise @codec.DataError {
  let lease = self.pool.acquire()
  errdefer {
    lease.mark_tainted()
    @async.protect_from_cancel(() => self.pool.release(lease)) catch {
      _ => ()
    }
  }
  ignore(lease.conn().query_text("START TRANSACTION"))
  let tx : MysqlTx = { pool: self.pool, lease, closed: false, }
  tx as &@driver.SqlTx
}

///|
/// Acquires a session-scoped MySQL advisory lock (`GET_LOCK`) on a dedicated connection
/// (isolated from `self.pool` so pooled drivers with `max_connections=1` never self-deadlock
/// and `RELEASE_LOCK` is guaranteed to run on the exact same physical MySQL session).
pub impl @driver.SqlDriver for MysqlDriver with fn acquire_advisory_lock(
  self,
  lock_id,
) -> (async () -> Unit) raise @codec.DataError {
  let transport = (self.connector.open)(self.config)
  let conn = {
    errdefer (@async.protect_from_cancel(() => transport.close()) catch {
      _ => ()
    })
    MysqlConnection::handshake(transport, self.config)
  }
  errdefer (@async.protect_from_cancel(() => conn.close()) catch { _ => () })
  let lock_name = "ciallo_lock_\{lock_id}"
  let (rows, _) = conn.exec_sql("SELECT GET_LOCK(?, 30)", [
    @orm_schema.SqlValue::Text(lock_name),
  ])
  let acquired = if rows.is_empty() || rows[0].values.is_empty() {
    false
  } else {
    match rows[0].values[0] {
      @orm_schema.SqlValue::Int64(1L)
      | @orm_schema.SqlValue::Int32(1)
      | @orm_schema.SqlValue::Text("1") => true
      _ => false
    }
  }
  if !acquired {
    raise @codec.DataError::Timeout(
      op="mysql GET_LOCK(\{lock_name})",
      elapsed_ms=30_000L,
    )
  }
  let released = Ref(false)
  () => {
    if released.val {
      return
    }
    released.val = true
    @async.protect_from_cancel(() => {
      defer (@async.protect_from_cancel(() => conn.close()) catch { _ => () })
      ignore(
        conn.exec_sql("SELECT RELEASE_LOCK(?)", [
          @orm_schema.SqlValue::Text(lock_name),
        ]),
      ) catch {
        _ => ()
      }
    }) catch {
      _ => ()
    }
  }
}

///|
pub impl @driver.SqlDriver for MysqlDriver with fn run_background(self) -> Unit {
  self.pool.run_background()
}

///|
pub extend MysqlDriver with @driver.SqlDriver::{
  dialect,
  query_rows,
  execute,
  begin_tx,
  acquire_advisory_lock,
  max_bind_params,
  run_background,
}
