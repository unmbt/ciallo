///|
/// PostgreSQL v3 pooled connection, LRU prepared statement cache,
/// cancellation propagation (`CancelRequest` + `Lease::mark_tainted`), and `SqlDriver`/`SqlTx` implementation.

///|
priv struct CachedStmt {
  name : String
  fields : Array[@proto.FieldDesc]
  col_index : @orm_schema.ColumnIndex?
}

///|
fn StmtLruCache::evict(self : StmtLruCache, sql : String) -> Unit {
  self.entries.remove(sql)
  let mut idx = -1
  for i in 0..<self.order.length() {
    if self.order[i] == sql {
      idx = i
      break
    }
  }
  if idx >= 0 {
    ignore(self.order.remove(idx))
  }
}

///|
fn StmtLruCache::clear(self : StmtLruCache) -> Unit {
  self.entries.clear()
  self.order.clear()
}

///|
/// Per-connection LRU prepared statement cache.
priv struct StmtLruCache {
  max_entries : Int32
  entries : Map[String, CachedStmt]
  order : Array[String] // oldest at index 0, newest at end
  mut seq : Int32
}

///|
fn StmtLruCache::StmtLruCache(max_entries : Int32) -> StmtLruCache {
  { max_entries, entries: Map([]), order: [], seq: 0, }
}

///|
fn StmtLruCache::touch(self : StmtLruCache, sql : String) -> Unit {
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
fn StmtLruCache::get(self : StmtLruCache, sql : String) -> CachedStmt? {
  match self.entries.get(sql) {
    Some(entry) => {
      self.touch(sql)
      Some(entry)
    }
    None => None
  }
}

///|
fn StmtLruCache::next_name(self : StmtLruCache) -> String {
  self.seq += 1
  "ciallo_s_\{self.seq}"
}

///|
/// Inserts a prepared statement into the cache, returning any evicted statement name to close on the server.
fn StmtLruCache::put(
  self : StmtLruCache,
  sql : String,
  stmt : CachedStmt,
) -> String? {
  if self.max_entries <= 0 {
    return None
  }
  if self.entries.contains(sql) {
    self.entries[sql] = stmt
    self.touch(sql)
    return None
  }
  let mut evicted : String? = None
  if self.order.length() >= self.max_entries {
    let oldest_sql = self.order.remove(0)
    match self.entries.get(oldest_sql) {
      Some(old) => evicted = Some(old.name)
      None => ()
    }
    self.entries.remove(oldest_sql)
  }
  self.entries[sql] = stmt
  self.order.push(sql)
  evicted
}

///|
fn concat_frames(frames : Array[Bytes]) -> Bytes {
  let buf = Buffer()
  for f in frames {
    buf.write_bytesview(f[:])
  }
  buf.to_bytes()
}

///|
/// Active PostgreSQL wire-protocol v3 connection with LRU statement cache.
pub struct PgConnection {
  priv transport : &PgTransport
  priv decoder : @proto.PgDecoder
  priv stmt_cache : StmtLruCache
  priv mut process_id : Int32
  priv mut secret_key : Int32
  priv mut tx_status : Byte
  priv mut wire_synced : Bool
  priv mut closed : Bool
}

///|
async fn PgConnection::recv_message(
  self : PgConnection,
) -> @proto.BackendMessage raise @codec.DataError {
  for ;; {
    match self.decoder.next_message() {
      Some(msg) => return msg
      None =>
        match self.transport.read_chunk() {
          Some(chunk) => self.decoder.feed(chunk[:])
          None =>
            raise @codec.DataError::ConnectionFailed(
              "PostgreSQL server closed connection unexpectedly",
            )
        }
    }
  }
}

///|
/// Performs the PG v3 Startup + Authentication (Cleartext / SCRAM-SHA-256) handshake.
pub async fn PgConnection::handshake(
  transport : &PgTransport,
  config : PgConfig,
  scram_nonce? : String,
) -> PgConnection raise @codec.DataError {
  let conn : PgConnection = {
    transport,
    decoder: @proto.PgDecoder::PgDecoder(),
    stmt_cache: StmtLruCache::StmtLruCache(config.statement_cache_size),
    process_id: 0,
    secret_key: 0,
    tx_status: b'I',
    wire_synced: true,
    closed: false,
  }
  let startup = @proto.encode_startup(
    user=config.user,
    database=config.database,
    params=[("application_name", config.application_name)],
  )
  conn.transport.write_all(startup)
  let mut scram_client : @proto.ScramClient? = None
  let mut scram_verified = false
  for ;; {
    match conn.recv_message() {
      @proto.BackendMessage::Authentication(@proto.AuthRequest::Ok) =>
        if scram_client is Some(_) && !scram_verified {
          raise @codec.DataError::AuthFailed(
            "PostgreSQL server skipped SCRAM-SHA-256 server-final verification",
          )
        }
      @proto.BackendMessage::Authentication(
        @proto.AuthRequest::CleartextPassword,
      ) =>
        conn.transport.write_all(
          @proto.encode_password_message(config.password),
        )
      @proto.BackendMessage::Authentication(@proto.AuthRequest::Sasl(mechs)) => {
        let mut supports_scram = false
        for m in mechs {
          if m == "SCRAM-SHA-256" {
            supports_scram = true
            break
          }
        }
        if !supports_scram {
          raise @codec.DataError::AuthFailed(
            "PostgreSQL server does not advertise SCRAM-SHA-256",
          )
        }
        let nonce = match scram_nonce {
          Some(n) => n
          None => generate_scram_nonce()
        }
        let client = @proto.ScramClient::ScramClient(
          user=config.user,
          password=config.password,
          client_nonce=nonce,
        )
        let first = client.client_first_message()
        scram_client = Some(client)
        conn.transport.write_all(
          @proto.encode_sasl_initial_response("SCRAM-SHA-256", first[:]),
        )
      }
      @proto.BackendMessage::Authentication(
        @proto.AuthRequest::SaslContinue(data),
      ) =>
        match scram_client {
          Some(client) => {
            let final_msg = client.process_server_first(data[:])
            conn.transport.write_all(@proto.encode_sasl_response(final_msg[:]))
          }
          None =>
            raise @codec.DataError::AuthFailed(
              "unexpected SASLContinue without active SCRAM client",
            )
        }
      @proto.BackendMessage::Authentication(@proto.AuthRequest::SaslFinal(data)) =>
        match scram_client {
          Some(client) => {
            client.verify_server_final(data[:])
            scram_verified = true
          }
          None =>
            raise @codec.DataError::AuthFailed(
              "unexpected SASLFinal without active SCRAM client",
            )
        }
      @proto.BackendMessage::Authentication(@proto.AuthRequest::Md5Password(_)) =>
        raise @codec.DataError::AuthFailed(
          "MD5 authentication is deprecated; configure PostgreSQL with scram-sha-256",
        )
      @proto.BackendMessage::Authentication(@proto.AuthRequest::Unsupported(c)) =>
        raise @codec.DataError::AuthFailed(
          "unsupported PostgreSQL auth code: \{c}",
        )
      @proto.BackendMessage::BackendKeyData(process_id~, secret_key~) => {
        conn.process_id = process_id
        conn.secret_key = secret_key
      }
      @proto.BackendMessage::ParameterStatus(..) => ()
      @proto.BackendMessage::NoticeResponse(_) => ()
      @proto.BackendMessage::ReadyForQuery(status~) => {
        if scram_client is Some(_) && !scram_verified {
          raise @codec.DataError::AuthFailed(
            "PostgreSQL server reached ReadyForQuery without completing SCRAM-SHA-256 verification",
          )
        }
        conn.tx_status = status
        return conn
      }
      @proto.BackendMessage::ErrorResponse(err) =>
        raise @proto.map_pg_error(err)
      _ => ()
    }
  }
}

///|
pub fn PgConnection::backend_key(self : PgConnection) -> (Int32, Int32) {
  (self.process_id, self.secret_key)
}

///|
pub fn PgConnection::cached_statement_count(self : PgConnection) -> Int32 {
  self.stmt_cache.entries.length()
}

///|
pub async fn PgConnection::close(self : PgConnection) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  self.transport.write_all(@proto.encode_terminate()) catch {
    _ => ()
  }
  self.transport.close()
}

///|
/// Runs a parameterized SQL query using PostgreSQL Extended Query Protocol with LRU prepared statement caching.
pub async fn PgConnection::run_extended(
  self : PgConnection,
  sql : String,
  params : Array[@orm_schema.SqlValue],
  retry_allowed~ : Bool = true,
) -> (Array[@orm_schema.SqlRow], Int64) raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("PostgreSQL connection is closed")
  }
  if !self.wire_synced {
    raise @codec.DataError::ConnectionFailed(
      "PostgreSQL connection wire protocol is desynchronized",
    )
  }
  if params.length() > @proto.pg_max_bind_params {
    raise @codec.DataError::ProtocolError(
      "PostgreSQL extended query supports at most \{@proto.pg_max_bind_params} bind parameters, got \{params.length()}",
    )
  }
  let encoded_params : Array[Bytes?] = params.map(@proto.encode_sql_param)
  let use_cache = self.stmt_cache.max_entries > 0
  let stmt_sql = if use_cache {
    @telemetry.strip_sql_commenter_traceparent(sql)
  } else {
    sql
  }
  let cached = if use_cache { self.stmt_cache.get(stmt_sql) } else { None }
  let frames : Array[Bytes] = []
  let mut active_fields : Array[@proto.FieldDesc] = []
  let mut active_col_index : @orm_schema.ColumnIndex? = None
  let mut preparing_name : String? = None
  let mut cache_hit = false
  match cached {
    Some(entry) => {
      cache_hit = true
      active_fields = entry.fields
      active_col_index = entry.col_index
      frames.push(
        @proto.encode_bind(
          portal_name="",
          stmt_name=entry.name,
          params=encoded_params,
        ),
      )
      frames.push(@proto.encode_execute(portal_name="", max_rows=0))
      frames.push(@proto.encode_sync())
    }
    None => {
      let stmt_name = if use_cache { self.stmt_cache.next_name() } else { "" }
      if use_cache {
        preparing_name = Some(stmt_name)
        // Evict before parsing if already at capacity
        if self.stmt_cache.order.length() >= self.stmt_cache.max_entries {
          let oldest_sql = self.stmt_cache.order.remove(0)
          match self.stmt_cache.entries.get(oldest_sql) {
            Some(old) =>
              frames.push(@proto.encode_close(target=b'S', name=old.name))
            None => ()
          }
          self.stmt_cache.entries.remove(oldest_sql)
        }
      }
      frames.push(@proto.encode_parse(stmt_name~, sql=stmt_sql))
      frames.push(@proto.encode_describe(target=b'S', name=stmt_name))
      frames.push(
        @proto.encode_bind(portal_name="", stmt_name~, params=encoded_params),
      )
      frames.push(@proto.encode_execute(portal_name="", max_rows=0))
      frames.push(@proto.encode_sync())
    }
  }
  self.wire_synced = false
  self.transport.write_all(concat_frames(frames))
  let rows : Array[@orm_schema.SqlRow] = []
  let mut rows_affected = 0L
  let mut first_err : @codec.DataError? = None
  let mut first_sqlstate : String? = None
  let mut saw_parse_complete = false
  let mut saw_row_desc = false
  for ;; {
    match self.recv_message() {
      @proto.BackendMessage::ParseComplete => saw_parse_complete = true
      @proto.BackendMessage::BindComplete => ()
      @proto.BackendMessage::CloseComplete => ()
      @proto.BackendMessage::ParameterDescription(_) => ()
      @proto.BackendMessage::NoData => {
        saw_row_desc = true
        active_fields = []
        active_col_index = None
      }
      @proto.BackendMessage::RowDescription(fields) => {
        saw_row_desc = true
        active_fields = fields
        let cols : Array[String] = Array(capacity=fields.length())
        for f in fields {
          cols.push(f.name)
        }
        active_col_index = Some(@orm_schema.ColumnIndex::ColumnIndex(cols))
      }
      @proto.BackendMessage::DataRow(cells) =>
        if first_err is None {
          let col_index = match active_col_index {
            Some(ci) => ci
            None => {
              let cols : Array[String] = Array(capacity=active_fields.length())
              for f in active_fields {
                cols.push(f.name)
              }
              let ci = @orm_schema.ColumnIndex::ColumnIndex(cols)
              active_col_index = Some(ci)
              ci
            }
          }
          let row = @proto.decode_sql_row_indexed(
            active_fields, col_index, cells,
          ) catch {
            e => {
              first_err = Some(e)
              @orm_schema.SqlRow::SqlRow(columns=[], values=[])
            }
          }
          if first_err is None {
            rows.push(row)
          }
        }
      @proto.BackendMessage::CommandComplete(tag) =>
        rows_affected = @proto.parse_command_complete_rows(tag)
      @proto.BackendMessage::EmptyQueryResponse => ()
      @proto.BackendMessage::NoticeResponse(_) => ()
      @proto.BackendMessage::ErrorResponse(err) =>
        if first_err is None {
          first_sqlstate = Some(err.code)
          first_err = Some(@proto.map_pg_error(err))
        }
      @proto.BackendMessage::ReadyForQuery(status~) => {
        self.tx_status = status
        self.wire_synced = true
        break
      }
      _ => ()
    }
  }
  if !cache_hit {
    match preparing_name {
      Some(name) =>
        if saw_row_desc {
          ignore(
            self.stmt_cache.put(stmt_sql, {
              name,
              fields: active_fields,
              col_index: active_col_index,
            }),
          )
        } else if saw_parse_complete {
          // Parse succeeded on server before Bind/Describe failed; close statement so it does not leak.
          let cleanup = concat_frames([
            @proto.encode_close(target=b'S', name~),
            @proto.encode_sync(),
          ])
          self.wire_synced = false
          self.transport.write_all(cleanup) catch {
            _ => ()
          }
          for ;; {
            let next_msg : @proto.BackendMessage? = Some(self.recv_message()) catch {
              _ => None
            }
            match next_msg {
              Some(@proto.BackendMessage::ReadyForQuery(status~)) => {
                self.tx_status = status
                self.wire_synced = true
                break
              }
              Some(_) => ()
              None => break
            }
          }
        }
      None => ()
    }
  } else if retry_allowed {
    // Evict stale prepared statement on 26000 (invalid_sql_statement_name, e.g. PgBouncer session swap)
    // or 0A000 (cached plan must not change result type after DDL), and retry once if outside aborted tx.
    match first_sqlstate {
      Some("26000") => {
        self.stmt_cache.clear()
        if self.tx_status == b'I' && self.wire_synced {
          return self.run_extended(sql, params, retry_allowed=false)
        }
      }
      Some("0A000") => {
        let evicted_name = match self.stmt_cache.get(stmt_sql) {
          Some(entry) => Some(entry.name)
          None => None
        }
        self.stmt_cache.evict(stmt_sql)
        if self.tx_status == b'I' && self.wire_synced {
          match evicted_name {
            Some(name) if !name.is_empty() => {
              // Close the invalidated named prepared statement on the PG backend before re-preparing
              self.wire_synced = false
              self.transport.write_all(
                concat_frames([
                  @proto.encode_close(target=b'S', name~),
                  @proto.encode_sync(),
                ]),
              )
              for ;; {
                match self.recv_message() {
                  @proto.BackendMessage::ReadyForQuery(status~) => {
                    self.tx_status = status
                    self.wire_synced = true
                    break
                  }
                  _ => ()
                }
              }
            }
            _ => ()
          }
          return self.run_extended(sql, params, retry_allowed=false)
        }
      }
      _ => ()
    }
  }
  match first_err {
    Some(err) => raise err
    None => (rows, rows_affected)
  }
}

///|
/// Runs a simple SQL command and returns the `CommandComplete` tag (e.g. `"COMMIT"`, `"ROLLBACK"`).
async fn PgConnection::run_simple_tag(
  self : PgConnection,
  sql : String,
) -> String raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("PostgreSQL connection is closed")
  }
  if !self.wire_synced {
    raise @codec.DataError::ConnectionFailed(
      "PostgreSQL connection wire protocol is desynchronized",
    )
  }
  self.wire_synced = false
  self.transport.write_all(@proto.encode_simple_query(sql))
  let mut first_err : @codec.DataError? = None
  let mut last_tag = ""
  for ;; {
    match self.recv_message() {
      @proto.BackendMessage::CommandComplete(tag) => last_tag = tag
      @proto.BackendMessage::ErrorResponse(err) =>
        if first_err is None {
          first_err = Some(@proto.map_pg_error(err))
        }
      @proto.BackendMessage::ReadyForQuery(status~) => {
        self.tx_status = status
        self.wire_synced = true
        break
      }
      _ => ()
    }
  }
  match first_err {
    Some(err) => raise err
    None => last_tag
  }
}

///|
/// Runs a simple SQL command (e.g., `BEGIN`, `COMMIT`, `ROLLBACK`, `SAVEPOINT`).
pub async fn PgConnection::run_simple(
  self : PgConnection,
  sql : String,
) -> Unit raise @codec.DataError {
  ignore(self.run_simple_tag(sql))
}

///|
fn validate_pg_ident(name : String) -> String raise @codec.DataError {
  if name.is_empty() {
    raise @codec.DataError::ProtocolError("empty savepoint name")
  }
  for ch in name {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_'
    if !ok {
      raise @codec.DataError::ProtocolError(
        "invalid savepoint identifier: \{name}",
      )
    }
  }
  name
}

///|
/// Pooled PostgreSQL v3 `SqlDriver` with LRU prepared statement caching and cancellation propagation.
pub struct PgDriver {
  priv config : PgConfig
  priv connector : PgConnector
  priv pool : @pool.Pool[PgConnection]
}

///|
/// Creates a `PgDriver` using the platform's default socket connector.
pub fn PgDriver::PgDriver(config : PgConfig) -> PgDriver {
  PgDriver::with_connector(config, default_pg_connector())
}

///|
/// Creates a `PgDriver` from a `postgres://` / `postgresql://` DSN URL.
pub fn PgDriver::from_url(dsn : StringView) -> PgDriver raise @codec.DataError {
  PgDriver::PgDriver(PgConfig::from_url(dsn))
}

///|
fn coerce_pg_data_error(err : Error) -> @codec.DataError {
  match err {
    @codec.DataError::ConnectionFailed(_) as e => e
    @codec.DataError::PoolExhausted(..) as e => e
    @codec.DataError::Timeout(..) as e => e
    @codec.DataError::ProtocolError(_) as e => e
    @codec.DataError::AuthFailed(_) as e => e
    @codec.DataError::DecodeFailed(..) as e => e
    @codec.DataError::NotFound(..) as e => e
    @codec.DataError::UniqueViolation(..) as e => e
    @codec.DataError::ForeignKeyViolation(..) as e => e
    @codec.DataError::SerializationFailure(..) as e => e
    @codec.DataError::OptimisticLockConflict(..) as e => e
    @codec.DataError::TxAlreadyClosed as e => e
    @codec.DataError::BackendError(..) as e => e
    _ => @codec.DataError::ConnectionFailed("PG execution aborted: \{err}")
  }
}

///|
/// Creates a `PgDriver` with a custom `PgConnector` (for testing or custom TLS/Unix-socket transports).
pub fn PgDriver::with_connector(
  config : PgConfig,
  connector : PgConnector,
) -> PgDriver {
  let open_fn = connector.open
  let pool = @pool.Pool::Pool(
    config=config.pool,
    connect=() => {
      let transport = open_fn(config)
      errdefer (@async.protect_from_cancel(() => transport.close()) catch {
        _ => ()
      })
      PgConnection::handshake(transport, config)
    },
    health_check=conn => {
      !conn.closed && conn.wire_synced && conn.tx_status == b'I'
    },
    close=conn => conn.close(),
  )
  { config, connector, pool, }
}

///|
pub fn PgDriver::pool_stats(self : PgDriver) -> @pool.PoolStats {
  self.pool.stats()
}

///|
/// Runs background connection-pool maintenance (`min_idle` replenishment and idle expiry sweeping).
pub async fn PgDriver::run_background(
  self : PgDriver,
  sweep_interval_ms~ : Int32 = 30000,
) -> Unit {
  self.pool.run_background(sweep_interval_ms~)
}

///|
/// Spawns background connection-pool maintenance inside `group` (stops automatically on `PgDriver::close`).
pub fn PgDriver::start_background(
  self : PgDriver,
  group : @async.TaskGroup,
  sweep_interval_ms~ : Int32 = 30000,
) -> Unit {
  self.pool.start_background(group, sweep_interval_ms~)
}

///|
pub async fn PgDriver::close(self : PgDriver) -> Unit {
  self.pool.close()
}

///|
async fn PgDriver::fire_cancel(self : PgDriver, conn : PgConnection) -> Unit {
  let (pid, secret) = conn.backend_key()
  if pid != 0 {
    let cancel_fn = self.connector.cancel
    let cfg = self.config
    // Always run out-of-band cancel in an unshielded child task with bounded timeout
    @async.with_task_group(group => {
      group.spawn_bg(allow_failure=true, () => {
        ignore(
          @async.with_timeout_opt(cfg.cancel_timeout_ms, () => {
            cancel_fn(cfg, pid, secret)
          }),
        )
      })
    })
  }
}

///|
async fn PgDriver::exec_pooled(
  self : PgDriver,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> (Array[@orm_schema.SqlRow], Int64) raise @codec.DataError {
  self.pool.with_conn(lease => {
    let conn = lease.conn()
    let completed = Ref(false)
    defer (if !completed.val && !conn.wire_synced {
      lease.mark_tainted()
      @async.protect_from_cancel(() => self.fire_cancel(conn)) catch {
        _ => ()
      }
    })
    let res = conn.run_extended(sql, params)
    completed.val = true
    res
  }) catch {
    err => raise coerce_pg_data_error(err)
  }
}

///|
priv struct PgTx {
  driver : PgDriver
  lease : @pool.Lease[PgConnection]
  mut closed : Bool
}

///|
impl @driver.SqlTx for PgTx with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Postgres
}

///|
impl @driver.SqlTx for PgTx with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let conn = self.lease.conn()
  let completed = Ref(false)
  defer (if !completed.val && !conn.wire_synced {
    self.lease.mark_tainted()
    @async.protect_from_cancel(() => self.driver.fire_cancel(conn)) catch {
      _ => ()
    }
  })
  let (rows, _) = conn.run_extended(sql, params)
  completed.val = true
  rows
}

///|
impl @driver.SqlTx for PgTx with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let conn = self.lease.conn()
  let completed = Ref(false)
  defer (if !completed.val && !conn.wire_synced {
    self.lease.mark_tainted()
    @async.protect_from_cancel(() => self.driver.fire_cancel(conn)) catch {
      _ => ()
    }
  })
  let (_, affected) = conn.run_extended(sql, params)
  completed.val = true
  @driver.ExecResult::ExecResult(rows_affected=affected)
}

///|
impl @driver.SqlTx for PgTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_pg_ident(name)
  self.lease.conn().run_simple("SAVEPOINT \{safe}")
}

///|
impl @driver.SqlTx for PgTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_pg_ident(name)
  self.lease.conn().run_simple("RELEASE SAVEPOINT \{safe}")
}

///|
impl @driver.SqlTx for PgTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_pg_ident(name)
  self.lease.conn().run_simple("ROLLBACK TO SAVEPOINT \{safe}")
}

///|
impl @driver.SqlTx for PgTx with fn commit(self) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.closed = true
  let conn = self.lease.conn()
  defer {
    let was_cancelled = @async.is_being_cancelled()
    if was_cancelled ||
      !conn.wire_synced ||
      conn.closed ||
      conn.tx_status != b'I' {
      self.lease.mark_tainted()
    }
    @async.protect_from_cancel(() => {
      self.driver.pool.release(self.lease, skip_replenish=was_cancelled)
    }) catch {
      _ => ()
    }
  }
  // DATA-03: Fail fast if wire is desynchronized or closed before attempting COMMIT
  if !conn.wire_synced || conn.closed {
    self.lease.mark_tainted()
    raise @codec.DataError::ConnectionFailed(
      "cannot commit PostgreSQL transaction: connection wire protocol is desynchronized or closed",
    )
  }
  // DATA-03: Never allow silent false-success commit when PostgreSQL is in 25P02 aborted state
  if conn.tx_status == b'E' {
    ignore(conn.run_simple_tag("ROLLBACK")) catch {
      _ => self.lease.mark_tainted()
    }
    raise @codec.DataError::BackendError(
      code="25P02",
      message="cannot commit aborted PostgreSQL transaction (current transaction is aborted, rolled back)",
    )
  }
  let tag = conn.run_simple_tag("COMMIT")
  if tag.to_upper().has_prefix("ROLLBACK") {
    raise @codec.DataError::BackendError(
      code="25P02",
      message="PostgreSQL rolled back aborted transaction on COMMIT",
    )
  }
}

///|
impl @driver.SqlTx for PgTx with fn rollback(self) -> Unit raise @codec.DataError {
  if self.closed {
    return
  }
  self.closed = true
  let conn = self.lease.conn()
  defer {
    let was_cancelled = @async.is_being_cancelled()
    if was_cancelled ||
      !conn.wire_synced ||
      conn.closed ||
      conn.tx_status != b'I' {
      self.lease.mark_tainted()
    }
    @async.protect_from_cancel(() => {
      self.driver.pool.release(self.lease, skip_replenish=was_cancelled)
    }) catch {
      _ => ()
    }
  }
  if !conn.wire_synced || conn.closed {
    self.lease.mark_tainted()
    return
  }
  conn.run_simple("ROLLBACK")
}

///|
pub impl @driver.SqlDriver for PgDriver with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Postgres
}

///|
pub impl @driver.SqlDriver for PgDriver with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  let (rows, _) = self.exec_pooled(sql, params)
  rows
}

///|
pub impl @driver.SqlDriver for PgDriver with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  let (_, affected) = self.exec_pooled(sql, params)
  @driver.ExecResult::ExecResult(rows_affected=affected)
}

///|
/// DATA-03: Leases a pooled connection from `self.pool` so transactions reuse
/// TCP+TLS+SCRAM handshakes and prepared statements while honoring `max_connections`.
pub impl @driver.SqlDriver for PgDriver with fn begin_tx(self) -> &@driver.SqlTx raise @codec.DataError {
  let lease = self.pool.acquire() catch {
    err => raise coerce_pg_data_error(err)
  }
  let conn = lease.conn()
  let handed_off = Ref(false)
  defer (if !handed_off.val {
    let was_cancelled = @async.is_being_cancelled()
    lease.mark_tainted()
    @async.protect_from_cancel(() => {
      self.pool.release(lease, skip_replenish=was_cancelled)
    }) catch {
      _ => ()
    }
  })
  conn.run_simple("BEGIN")
  handed_off.val = true
  let tx : PgTx = { driver: self, lease, closed: false, }
  tx as &@driver.SqlTx
}

///|
/// Acquires a PostgreSQL session-level advisory lock on a dedicated connection
/// (isolated from `self.pool` and `tx_slot` so pooled drivers with `max_connections=1`
/// never deadlock and unlock always runs on the exact same backend session).
pub impl @driver.SqlDriver for PgDriver with fn acquire_advisory_lock(
  self,
  lock_id,
) -> (async () -> Unit) raise @codec.DataError {
  let transport = (self.connector.open)(self.config)
  let conn = {
    errdefer (@async.protect_from_cancel(() => transport.close()) catch {
      _ => ()
    })
    PgConnection::handshake(transport, self.config)
  }
  errdefer (@async.protect_from_cancel(() => conn.close()) catch { _ => () })
  ignore(
    conn.run_extended("SELECT pg_advisory_lock($1::bigint)", [
      @orm_schema.SqlValue::Int64(lock_id),
    ]),
  )
  let released = Ref(false)
  () => {
    if released.val {
      return
    }
    released.val = true
    @async.protect_from_cancel(() => {
      defer (@async.protect_from_cancel(() => conn.close()) catch { _ => () })
      ignore(
        conn.run_extended("SELECT pg_advisory_unlock($1::bigint)", [
          @orm_schema.SqlValue::Int64(lock_id),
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
pub impl @driver.SqlDriver for PgDriver with fn run_background(self) -> Unit {
  self.pool.run_background()
}
