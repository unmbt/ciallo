///|
/// Production SQLite `SqlDriver` implementing `1 Writer + N Readers` WAL read/write split
/// (and unified single connection for `:memory:` databases).
pub struct SqliteDriver {
  priv writer_pool : @pool.Pool[SqliteConn]
  priv reader_pool : @pool.Pool[SqliteConn]?
  priv acquire_timeout_ms : Int32
  priv mut closed : Bool
  priv mut tx_lock_held : Bool
  priv tx_cond : @async.Cond
  priv mut shared_mem_conn : SqliteConn?
}

///|
/// Opens a SQLite driver configured with WAL mode, `synchronous = NORMAL`, `foreign_keys = ON`,
/// and `busy_timeout`. File-backed databases use `1 Writer + N Readers`; `:memory:` uses 1 shared connection.
pub async fn SqliteDriver::open(
  config : SqliteConfig,
) -> SqliteDriver raise @codec.DataError {
  let writer_cfg = @pool.PoolConfig::PoolConfig(
    max_connections=1,
    min_idle=1,
    acquire_timeout_ms=config.acquire_timeout_ms,
  )
  let shared_mem : SqliteConn? = if config.is_memory() {
    Some(open_sqlite_conn(config, false))
  } else {
    None
  }
  let writer_pool = @pool.Pool::Pool(
    config=writer_cfg,
    connect=() => open_sqlite_conn(config, false),
    health_check=c => c.is_healthy(),
    close=c => c.close(),
  )
  // Warm up writer connection first so file database is created and WAL pragma is applied
  // before any read-only reader connections open it.
  if !config.is_memory() {
    writer_pool.warm_up() catch {
      err => raise coerce_data_error(err)
    }
  }
  let reader_pool : @pool.Pool[SqliteConn]? = if config.is_memory() ||
    config.reader_pool_size <= 0 {
    None
  } else {
    let reader_cfg = @pool.PoolConfig::PoolConfig(
      max_connections=config.reader_pool_size,
      min_idle=1,
      acquire_timeout_ms=config.acquire_timeout_ms,
    )
    Some(
      @pool.Pool::Pool(
        config=reader_cfg,
        connect=() => open_sqlite_conn(config, true),
        health_check=c => c.is_healthy(),
        close=c => c.close(),
      ),
    )
  }
  {
    writer_pool,
    reader_pool,
    acquire_timeout_ms: config.acquire_timeout_ms,
    closed: false,
    tx_lock_held: false,
    tx_cond: @async.Cond::Cond(),
    shared_mem_conn: shared_mem,
  }
}

///|
/// Opens an in-memory SQLite database (`:memory:`) with `foreign_keys = ON`.
pub async fn SqliteDriver::open_memory() -> SqliteDriver raise @codec.DataError {
  SqliteDriver::open(SqliteConfig::in_memory())
}

///|
pub fn SqliteDriver::writer_stats(self : SqliteDriver) -> @pool.PoolStats {
  self.writer_pool.stats()
}

///|
pub fn SqliteDriver::reader_stats(self : SqliteDriver) -> @pool.PoolStats? {
  match self.reader_pool {
    Some(rp) => Some(rp.stats())
    None => None
  }
}

///|
/// Runs background pool maintenance (`min_idle` replenishment and idle expiry sweeping)
/// on the writer pool and (when enabled) reader pool until `SqliteDriver::close`.
pub async fn SqliteDriver::run_background(
  self : SqliteDriver,
  sweep_interval_ms~ : Int32 = 30000,
) -> Unit {
  if self.shared_mem_conn is Some(_) {
    return
  }
  match self.reader_pool {
    Some(rp) =>
      @async.with_task_group(group => {
        self.writer_pool.start_background(group, sweep_interval_ms~)
        rp.run_background(sweep_interval_ms~)
      }) catch {
        _ => ()
      }
    None => self.writer_pool.run_background(sweep_interval_ms~)
  }
}

///|
/// Spawns background pool maintenance for writer/reader pools inside `group`.
pub fn SqliteDriver::start_background(
  self : SqliteDriver,
  group : @async.TaskGroup,
  sweep_interval_ms~ : Int32 = 30000,
) -> Unit {
  if self.shared_mem_conn is Some(_) {
    return
  }
  self.writer_pool.start_background(group, sweep_interval_ms~)
  match self.reader_pool {
    Some(rp) => rp.start_background(group, sweep_interval_ms~)
    None => ()
  }
}

///|
pub async fn SqliteDriver::close(self : SqliteDriver) -> Unit {
  self.closed = true
  self.tx_cond.broadcast()
  match self.shared_mem_conn {
    Some(c) => {
      c.close()
      self.shared_mem_conn = None
    }
    None => ()
  }
  match self.reader_pool {
    Some(rp) => rp.close()
    None => ()
  }
  self.writer_pool.close()
}

///|
async fn SqliteDriver::acquire_tx_lock(
  self : SqliteDriver,
) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::ConnectionFailed("SQLite driver is closed")
  }
  if !self.tx_lock_held {
    self.tx_lock_held = true
    return
  }
  let acquired = Ref(false)
  defer (if !acquired.val && !self.tx_lock_held { self.tx_cond.signal() })
  let start_ms = @async.now()
  let deadline_ms = if self.acquire_timeout_ms > 0 {
    start_ms + self.acquire_timeout_ms.to_int64()
  } else {
    0L
  }
  while self.tx_lock_held && !self.closed {
    if self.acquire_timeout_ms > 0 {
      let remaining_i64 = deadline_ms - @async.now()
      if remaining_i64 <= 0L {
        let elapsed = @async.now() - start_ms
        raise @codec.DataError::Timeout(
          op="sqlite_tx_lock",
          elapsed_ms=if elapsed < 0L { 0L } else { elapsed },
        )
      }
      let wait_ms : Int32 = if remaining_i64 > 2_147_483_647L {
        2_147_483_647
      } else {
        remaining_i64.to_int()
      }
      let waited = @async.with_timeout_opt(wait_ms, () => self.tx_cond.wait()) catch {
        err => raise coerce_data_error(err)
      }
      match waited {
        None => {
          let elapsed = @async.now() - start_ms
          raise @codec.DataError::Timeout(
            op="sqlite_tx_lock",
            elapsed_ms=if elapsed < 0L { 0L } else { elapsed },
          )
        }
        Some(_) => ()
      }
    } else {
      self.tx_cond.wait()
    }
  }
  if self.closed {
    raise @codec.DataError::ConnectionFailed("SQLite driver is closed")
  }
  self.tx_lock_held = true
  acquired.val = true
}

///|
fn SqliteDriver::release_tx_lock(self : SqliteDriver) -> Unit {
  self.tx_lock_held = false
  self.tx_cond.signal()
}

///|
fn coerce_data_error(err : Error) -> @codec.DataError {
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
    _ => @codec.DataError::ConnectionFailed("sqlite error: \{err}")
  }
}

///|
priv struct SqliteTx {
  driver : SqliteDriver
  conn : SqliteConn
  lease : @pool.Lease[SqliteConn]?
  restore_fk_on_close : Bool
  mut closed : Bool
}

///|
impl @driver.SqlTx for SqliteTx with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Sqlite
}

///|
impl @driver.SqlTx for SqliteTx with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.conn.query_rows(sql, params)
}

///|
impl @driver.SqlTx for SqliteTx with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.conn.execute(sql, params)
}

///|
impl @driver.SqlTx for SqliteTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_savepoint_name(name)
  ignore(self.conn.execute("SAVEPOINT \{safe}", []))
}

///|
impl @driver.SqlTx for SqliteTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_savepoint_name(name)
  ignore(self.conn.execute("RELEASE SAVEPOINT \{safe}", []))
}

///|
impl @driver.SqlTx for SqliteTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let safe = validate_savepoint_name(name)
  ignore(self.conn.execute("ROLLBACK TO SAVEPOINT \{safe}", []))
}

///|
impl @driver.SqlTx for SqliteTx with fn commit(self) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.closed = true
  let committed = Ref(false)
  defer {
    if !committed.val {
      @async.protect_from_cancel(() => ignore(self.conn.execute("ROLLBACK", []))) catch {
        _ =>
          match self.lease {
            Some(lease) => lease.mark_tainted()
            None => ()
          }
      }
    }
    if self.restore_fk_on_close {
      @async.protect_from_cancel(() => {
        ignore(self.conn.execute("PRAGMA foreign_keys = ON;", []))
      }) catch {
        _ =>
          match self.lease {
            Some(lease) => lease.mark_tainted()
            None => ()
          }
      }
    }
    match self.lease {
      Some(lease) => {
        let was_cancelled = @async.is_being_cancelled()
        if was_cancelled {
          lease.mark_tainted()
        }
        @async.protect_from_cancel(() => {
          self.driver.writer_pool.release(lease, skip_replenish=was_cancelled)
        }) catch {
          _ => ()
        }
      }
      None => ()
    }
    self.driver.release_tx_lock()
  }
  ignore(self.conn.execute("COMMIT", []))
  committed.val = true
}

///|
impl @driver.SqlTx for SqliteTx with fn rollback(self) -> Unit raise @codec.DataError {
  if self.closed {
    return
  }
  self.closed = true
  let rolled_back = Ref(false)
  defer {
    if !rolled_back.val {
      match self.lease {
        Some(lease) => lease.mark_tainted()
        None => ()
      }
    }
    if self.restore_fk_on_close {
      @async.protect_from_cancel(() => {
        ignore(self.conn.execute("PRAGMA foreign_keys = ON;", []))
      }) catch {
        _ =>
          match self.lease {
            Some(lease) => lease.mark_tainted()
            None => ()
          }
      }
    }
    match self.lease {
      Some(lease) => {
        let was_cancelled = @async.is_being_cancelled()
        if was_cancelled {
          lease.mark_tainted()
        }
        @async.protect_from_cancel(() => {
          self.driver.writer_pool.release(lease, skip_replenish=was_cancelled)
        }) catch {
          _ => ()
        }
      }
      None => ()
    }
    self.driver.release_tx_lock()
  }
  ignore(self.conn.execute("ROLLBACK", []))
  rolled_back.val = true
}

///|
pub impl @driver.SqlDriver for SqliteDriver with fn dialect(_self) -> @dialect.DialectKind {
  @dialect.DialectKind::Sqlite
}

///|
pub impl @driver.SqlDriver for SqliteDriver with fn query_rows(
  self,
  sql,
  params,
) -> Array[@orm_schema.SqlRow] raise @codec.DataError {
  match self.shared_mem_conn {
    Some(conn) => {
      self.acquire_tx_lock()
      defer self.release_tx_lock()
      conn.query_rows(sql, params)
    }
    None =>
      if is_read_only_sql(sql) {
        match self.reader_pool {
          Some(rp) =>
            rp.with_conn(lease => lease.conn().query_rows(sql, params)) catch {
              err => raise coerce_data_error(err)
            }
          None => {
            self.acquire_tx_lock()
            defer self.release_tx_lock()
            self.writer_pool.with_conn(lease => {
              lease.conn().query_rows(sql, params)
            }) catch {
              err => raise coerce_data_error(err)
            }
          }
        }
      } else {
        self.acquire_tx_lock()
        defer self.release_tx_lock()
        self.writer_pool.with_conn(lease => lease.conn().query_rows(sql, params)) catch {
          err => raise coerce_data_error(err)
        }
      }
  }
}

///|
pub impl @driver.SqlDriver for SqliteDriver with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  self.acquire_tx_lock()
  defer self.release_tx_lock()
  match self.shared_mem_conn {
    Some(conn) => conn.execute(sql, params)
    None =>
      self.writer_pool.with_conn(lease => lease.conn().execute(sql, params)) catch {
        err => raise coerce_data_error(err)
      }
  }
}

///|
async fn SqliteDriver::begin_tx_internal(
  self : SqliteDriver,
  disable_fk : Bool,
) -> &@driver.SqlTx raise @codec.DataError {
  self.acquire_tx_lock()
  errdefer self.release_tx_lock()
  match self.shared_mem_conn {
    Some(conn) => {
      if disable_fk {
        ignore(conn.execute("PRAGMA foreign_keys = OFF;", []))
      }
      errdefer (if disable_fk {
        @async.protect_from_cancel(() => {
          ignore(conn.execute("PRAGMA foreign_keys = ON;", []))
        }) catch {
          _ => ()
        }
      })
      ignore(conn.execute("BEGIN IMMEDIATE", []))
      let tx : SqliteTx = {
        driver: self,
        conn,
        lease: None,
        restore_fk_on_close: disable_fk,
        closed: false,
      }
      tx as &@driver.SqlTx
    }
    None => {
      let lease = self.writer_pool.acquire() catch {
        err => raise coerce_data_error(err)
      }
      let mut handed_off = false
      defer (if !handed_off {
        let was_cancelled = @async.is_being_cancelled()
        if was_cancelled {
          lease.mark_tainted()
        }
        @async.protect_from_cancel(() => {
          if disable_fk {
            ignore(lease.conn().execute("PRAGMA foreign_keys = ON;", [])) catch {
              _ => lease.mark_tainted()
            }
          }
          self.writer_pool.release(lease, skip_replenish=was_cancelled)
        }) catch {
          _ => ()
        }
      })
      let conn = lease.conn()
      if disable_fk {
        ignore(conn.execute("PRAGMA foreign_keys = OFF;", []))
      }
      ignore(conn.execute("BEGIN IMMEDIATE", []))
      handed_off = true
      let tx : SqliteTx = {
        driver: self,
        conn,
        lease: Some(lease),
        restore_fk_on_close: disable_fk,
        closed: false,
      }
      tx as &@driver.SqlTx
    }
  }
}

///|
pub impl @driver.SqlDriver for SqliteDriver with fn begin_tx(self) -> &@driver.SqlTx raise @codec.DataError {
  self.begin_tx_internal(false)
}

///|
/// DATA-05: Executes `PRAGMA foreign_keys = OFF` and `BEGIN IMMEDIATE` on the
/// exact same physical writer connection under `tx_lock`, restoring `ON` on close.
pub impl @driver.SqlDriver for SqliteDriver with fn begin_tx_sqlite_no_fk(self) -> &@driver.SqlTx raise @codec.DataError {
  self.begin_tx_internal(true)
}

///|
pub impl @driver.SqlDriver for SqliteDriver with fn run_background(self) -> Unit {
  SqliteDriver::run_background(self)
}
