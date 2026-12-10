///|
/// Native SQLite3 connection backed by the vendored public-domain `sqlite3.c` amalgamation.

///|
priv type RawSqliteDb

///|
priv type RawSqliteStmt

///|
#borrow(path_utf8, out_rc)
extern "c" fn c_sqlite_open(
  path_utf8 : Bytes,
  flags : Int32,
  out_rc : Ref[Int32],
) -> RawSqliteDb = "ciallo_sqlite_open"

///|
#borrow(db)
extern "c" fn c_sqlite_close(db : RawSqliteDb) -> Unit = "ciallo_sqlite_close"

///|
#borrow(db)
extern "c" fn c_sqlite_is_open(db : RawSqliteDb) -> Int32 = "ciallo_sqlite_is_open"

///|
#borrow(db, sql_utf8)
extern "c" fn c_sqlite_exec_simple(db : RawSqliteDb, sql_utf8 : Bytes) -> Int32 = "ciallo_sqlite_exec_simple"

///|
#borrow(db)
extern "c" fn c_sqlite_extended_errcode(db : RawSqliteDb) -> Int32 = "ciallo_sqlite_extended_errcode"

///|
#borrow(db)
extern "c" fn c_sqlite_errmsg(db : RawSqliteDb) -> Bytes = "ciallo_sqlite_errmsg"

///|
#borrow(db)
extern "c" fn c_sqlite_changes(db : RawSqliteDb) -> Int64 = "ciallo_sqlite_changes"

///|
#borrow(db)
extern "c" fn c_sqlite_last_insert_rowid(db : RawSqliteDb) -> Int64 = "ciallo_sqlite_last_insert_rowid"

///|
#borrow(db, sql_utf8, out_rc)
extern "c" fn c_sqlite_prepare(
  db : RawSqliteDb,
  sql_utf8 : Bytes,
  out_rc : Ref[Int32],
) -> RawSqliteStmt = "ciallo_sqlite_prepare"

///|
#borrow(stmt)
extern "c" fn c_sqlite_stmt_is_null(stmt : RawSqliteStmt) -> Int32 = "ciallo_sqlite_stmt_is_null"

///|
#borrow(stmt)
extern "c" fn c_sqlite_stmt_readonly(stmt : RawSqliteStmt) -> Int32 = "ciallo_sqlite_stmt_readonly"

///|
#borrow(stmt)
extern "c" fn c_sqlite_finalize(stmt : RawSqliteStmt) -> Unit = "ciallo_sqlite_finalize"

///|
#borrow(stmt)
extern "c" fn c_sqlite_reset(stmt : RawSqliteStmt) -> Int32 = "ciallo_sqlite_reset"

///|
#borrow(stmt)
extern "c" fn c_sqlite_reset_and_clear(stmt : RawSqliteStmt) -> Int32 = "ciallo_sqlite_reset_and_clear"

///|
#borrow(stmt)
extern "c" fn c_sqlite_bind_null(stmt : RawSqliteStmt, idx : Int32) -> Int32 = "ciallo_sqlite_bind_null"

///|
#borrow(stmt)
extern "c" fn c_sqlite_bind_int64(
  stmt : RawSqliteStmt,
  idx : Int32,
  v : Int64,
) -> Int32 = "ciallo_sqlite_bind_int64"

///|
#borrow(stmt)
extern "c" fn c_sqlite_bind_double(
  stmt : RawSqliteStmt,
  idx : Int32,
  v : Double,
) -> Int32 = "ciallo_sqlite_bind_double"

///|
#borrow(stmt, text_utf8)
extern "c" fn c_sqlite_bind_text(
  stmt : RawSqliteStmt,
  idx : Int32,
  text_utf8 : Bytes,
) -> Int32 = "ciallo_sqlite_bind_text"

///|
#borrow(stmt, blob)
extern "c" fn c_sqlite_bind_blob(
  stmt : RawSqliteStmt,
  idx : Int32,
  blob : Bytes,
) -> Int32 = "ciallo_sqlite_bind_blob"

///|
#borrow(stmt)
extern "c" fn c_sqlite_step(stmt : RawSqliteStmt) -> Int32 = "ciallo_sqlite_step"

///|
#borrow(stmt)
extern "c" fn c_sqlite_column_count(stmt : RawSqliteStmt) -> Int32 = "ciallo_sqlite_column_count"

///|
#borrow(stmt)
extern "c" fn c_sqlite_column_name(stmt : RawSqliteStmt, col : Int32) -> Bytes = "ciallo_sqlite_column_name"

///|
#borrow(stmt)
extern "c" fn c_sqlite_column_type(stmt : RawSqliteStmt, col : Int32) -> Int32 = "ciallo_sqlite_column_type"

///|
#borrow(stmt)
extern "c" fn c_sqlite_column_int64(stmt : RawSqliteStmt, col : Int32) -> Int64 = "ciallo_sqlite_column_int64"

///|
#borrow(stmt)
extern "c" fn c_sqlite_column_double(
  stmt : RawSqliteStmt,
  col : Int32,
) -> Double = "ciallo_sqlite_column_double"

///|
#borrow(stmt)
extern "c" fn c_sqlite_column_bytes(stmt : RawSqliteStmt, col : Int32) -> Bytes = "ciallo_sqlite_column_bytes"

///|
const SQLITE_OK : Int32 = 0

///|
const SQLITE_BUSY : Int32 = 5

///|
const SQLITE_LOCKED : Int32 = 6

///|
const SQLITE_ROW : Int32 = 100

///|
const SQLITE_DONE : Int32 = 101

///|
const STMT_CACHE_CAPACITY : Int32 = 64

///|
const SQLITE_OPEN_READONLY : Int32 = 0x00000001

///|
const SQLITE_OPEN_READWRITE : Int32 = 0x00000002

///|
const SQLITE_OPEN_CREATE : Int32 = 0x00000004

///|
const SQLITE_OPEN_URI : Int32 = 0x00000040

///|
const SQLITE_OPEN_FULLMUTEX : Int32 = 0x00010000

///|
const SQLITE_INTEGER : Int32 = 1

///|
const SQLITE_FLOAT : Int32 = 2

///|
const SQLITE_TEXT : Int32 = 3

///|
const SQLITE_BLOB : Int32 = 4

///|
priv struct CachedStmt {
  stmt : RawSqliteStmt
  last_used : Int64
}

///|
priv struct SqliteStmtCache {
  capacity : Int32
  entries : Map[String, CachedStmt]
  mut tick : Int64
}

///|
fn SqliteStmtCache::new(
  capacity~ : Int32 = STMT_CACHE_CAPACITY,
) -> SqliteStmtCache {
  { capacity, entries: Map([]), tick: 0L, }
}

///|
fn SqliteStmtCache::take(
  self : SqliteStmtCache,
  sql : String,
) -> RawSqliteStmt? {
  match self.entries.get(sql) {
    Some(entry) => {
      self.entries.remove(sql)
      Some(entry.stmt)
    }
    None => None
  }
}

///|
fn SqliteStmtCache::put(
  self : SqliteStmtCache,
  sql : String,
  stmt : RawSqliteStmt,
) -> Unit {
  if self.capacity <= 0 {
    c_sqlite_finalize(stmt)
    return
  }
  ignore(c_sqlite_reset_and_clear(stmt))
  match self.entries.get(sql) {
    Some(old) => {
      c_sqlite_finalize(old.stmt)
      self.entries.remove(sql)
    }
    None =>
      if self.entries.length() >= self.capacity {
        let mut victim_key : String? = None
        let mut victim_tick = 9223372036854775807L
        self.entries.each((k, v) => {
          if v.last_used < victim_tick {
            victim_tick = v.last_used
            victim_key = Some(k)
          }
        })
        match victim_key {
          Some(k) => {
            match self.entries.get(k) {
              Some(v) => c_sqlite_finalize(v.stmt)
              None => ()
            }
            self.entries.remove(k)
          }
          None => ()
        }
      }
  }
  self.tick += 1L
  self.entries[sql] = { stmt, last_used: self.tick, }
}

///|
fn SqliteStmtCache::clear_and_finalize(self : SqliteStmtCache) -> Unit {
  self.entries.each((_k, v) => c_sqlite_finalize(v.stmt))
  self.entries.clear()
}

///|
fn is_sqlite_busy(rc : Int32) -> Bool {
  let primary = rc & 0xFF
  primary == SQLITE_BUSY || primary == SQLITE_LOCKED
}

///|
fn next_busy_backoff_ms(attempt : Int32) -> Int32 {
  match attempt {
    0 => 1
    1 => 2
    2 => 5
    _ => 10
  }
}

///|
fn leading_sql_keyword_upper(sql : String) -> String {
  let trimmed = strip_leading_sql_comments(sql[:])
  let len = trimmed.length()
  let mut end = 0
  while end < len {
    let c = trimmed.code_unit_at(end).to_int()
    if (c >= 65 && c <= 90) || (c >= 97 && c <= 122) {
      end += 1
    } else {
      break
    }
  }
  if end == 0 {
    ""
  } else {
    trimmed[:end].to_owned().to_upper()
  }
}

///|
fn should_cache_stmt(sql : String) -> Bool {
  let kw = leading_sql_keyword_upper(sql)
  if kw.is_empty() {
    return false
  }
  !(kw == "CREATE" ||
  kw == "DROP" ||
  kw == "ALTER" ||
  kw == "PRAGMA" ||
  kw == "VACUUM" ||
  kw == "ATTACH" ||
  kw == "DETACH")
}

///|
fn is_schema_mutating_ddl(sql : String) -> Bool {
  let kw = leading_sql_keyword_upper(sql)
  kw == "CREATE" ||
  kw == "DROP" ||
  kw == "ALTER" ||
  kw == "ATTACH" ||
  kw == "DETACH"
}

///|
priv struct SqliteConn {
  raw : RawSqliteDb
  read_only : Bool
  busy_timeout_ms : Int32
  stmt_cache : SqliteStmtCache
  mut closed : Bool
}

///|
fn last_error(raw : RawSqliteDb, fallback_code : Int32) -> @codec.DataError {
  let code = if fallback_code != 0 {
    fallback_code
  } else {
    c_sqlite_extended_errcode(raw)
  }
  let msg = @utf8.decode(c_sqlite_errmsg(raw)[:]) catch { _ => "sqlite error" }
  map_sqlite_error(code, msg)
}

///|
async fn busy_backoff_or_timeout(
  start_ms : Int64,
  deadline_ms : Int64,
  attempt : Ref[Int32],
) -> Unit raise @codec.DataError {
  let now = @async.now()
  if now >= deadline_ms {
    raise @codec.DataError::Timeout(op="sqlite_busy", elapsed_ms=now - start_ms)
  }
  let step_ms = next_busy_backoff_ms(attempt.val)
  let rem_ms = deadline_ms - now
  let sleep_ms = if rem_ms < step_ms.to_int64() {
    let r = rem_ms.to_int()
    if r <= 0 {
      1
    } else {
      r
    }
  } else {
    step_ms
  }
  attempt.val = attempt.val + 1
  @async.sleep(sleep_ms)
}

///|
async fn exec_pragma(
  raw : RawSqliteDb,
  sql : String,
  busy_timeout_ms : Int32,
) -> Unit raise @codec.DataError {
  let sql_utf8 = @utf8.encode(sql)
  let start_ms = @async.now()
  let deadline_ms = if busy_timeout_ms > 0 {
    start_ms + busy_timeout_ms.to_int64()
  } else {
    start_ms
  }
  let attempt : Ref[Int32] = { val: 0, }
  for ;; {
    let rc = c_sqlite_exec_simple(raw, sql_utf8)
    if rc == SQLITE_OK {
      return
    }
    if is_sqlite_busy(rc) {
      busy_backoff_or_timeout(start_ms, deadline_ms, attempt)
      continue
    }
    raise last_error(raw, rc)
  }
}

///|
async fn open_sqlite_conn(
  config : SqliteConfig,
  read_only : Bool,
) -> SqliteConn raise @codec.DataError {
  @async.pause()
  if !read_only && !config.is_memory() && config.create_parent_dirs {
    match sqlite_parent_dir(config.path) {
      Some(parent) =>
        @fs.mkdir(parent, permission=0o755, recursive=true, allow_existing=true) catch {
          err =>
            raise @codec.DataError::ConnectionFailed(
              "failed to create parent directory '\{parent}' for sqlite database '\{config.path}': \{err}",
            )
        }
      None => ()
    }
  }
  let flags = if read_only && !config.is_memory() {
    SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_FULLMUTEX
  } else {
    SQLITE_OPEN_READWRITE |
    SQLITE_OPEN_CREATE |
    SQLITE_OPEN_URI |
    SQLITE_OPEN_FULLMUTEX
  }
  let rc_ref = Ref(0)
  let raw = c_sqlite_open(@utf8.encode(config.path), flags, rc_ref)
  if rc_ref.val != SQLITE_OK || c_sqlite_is_open(raw) == 0 {
    raise map_sqlite_error(
      rc_ref.val,
      "failed to open sqlite database '\{config.path}'",
    )
  }
  errdefer c_sqlite_close(raw)
  // Disable C-level blocking usleep busy handler; busy waits are driven cooperatively
  // in MoonBit via `@async.sleep` so the Native async event loop never stalls.
  exec_pragma(raw, "PRAGMA busy_timeout = 0;", config.busy_timeout_ms)
  if config.foreign_keys {
    exec_pragma(raw, "PRAGMA foreign_keys = ON;", config.busy_timeout_ms)
  }
  if !read_only && !config.is_memory() {
    if config.wal_mode {
      exec_pragma(raw, "PRAGMA journal_mode = WAL;", config.busy_timeout_ms)
    }
    if !config.synchronous.is_empty() {
      exec_pragma(
        raw,
        "PRAGMA synchronous = \{config.synchronous};",
        config.busy_timeout_ms,
      )
    }
  }
  {
    raw,
    read_only: read_only && !config.is_memory(),
    busy_timeout_ms: config.busy_timeout_ms,
    stmt_cache: SqliteStmtCache::new(),
    closed: false,
  }
}

///|
async fn SqliteConn::prepare_stmt(
  self : SqliteConn,
  sql : String,
  start_ms : Int64,
  deadline_ms : Int64,
  attempt : Ref[Int32],
) -> (RawSqliteStmt, Bool) raise @codec.DataError {
  match self.stmt_cache.take(sql) {
    Some(cached) => return (cached, true)
    None => ()
  }
  let sql_utf8 = @utf8.encode(sql)
  for ;; {
    let rc_ref = Ref(0)
    let stmt = c_sqlite_prepare(self.raw, sql_utf8, rc_ref)
    if rc_ref.val == SQLITE_OK {
      let cacheable = c_sqlite_stmt_is_null(stmt) == 0 && should_cache_stmt(sql)
      return (stmt, cacheable)
    }
    if is_sqlite_busy(rc_ref.val) {
      busy_backoff_or_timeout(start_ms, deadline_ms, attempt)
      if self.closed {
        raise @codec.DataError::ConnectionFailed("sqlite connection is closed")
      }
      continue
    }
    raise last_error(self.raw, rc_ref.val)
  }
}

///|
fn bind_sqlite_params(
  raw : RawSqliteDb,
  stmt : RawSqliteStmt,
  params : Array[@orm_schema.SqlValue],
) -> Unit raise @codec.DataError {
  for i in 0..<params.length() {
    let idx = i + 1
    let rc = match params[i] {
      @orm_schema.SqlValue::Null => c_sqlite_bind_null(stmt, idx)
      @orm_schema.SqlValue::Bool(b) =>
        c_sqlite_bind_int64(stmt, idx, if b { 1L } else { 0L })
      @orm_schema.SqlValue::Int32(n) =>
        c_sqlite_bind_int64(stmt, idx, n.to_int64())
      @orm_schema.SqlValue::Int64(n) => c_sqlite_bind_int64(stmt, idx, n)
      @orm_schema.SqlValue::Double(d) => c_sqlite_bind_double(stmt, idx, d)
      @orm_schema.SqlValue::Text(s) =>
        c_sqlite_bind_text(stmt, idx, @utf8.encode(s))
      @orm_schema.SqlValue::Bytes(b) => c_sqlite_bind_blob(stmt, idx, b)
      @orm_schema.SqlValue::Json(j) =>
        c_sqlite_bind_text(stmt, idx, @utf8.encode(j.stringify()))
    }
    if rc != SQLITE_OK {
      raise last_error(raw, rc)
    }
  }
}

///|
async fn SqliteConn::query_rows(
  self : SqliteConn,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> Array[@orm_schema.SqlRow] raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::ConnectionFailed("sqlite connection is closed")
  }
  let start_ms = @async.now()
  let deadline_ms = if self.busy_timeout_ms > 0 {
    start_ms + self.busy_timeout_ms.to_int64()
  } else {
    start_ms
  }
  let attempt : Ref[Int32] = { val: 0, }
  let stmt_sql = @telemetry.strip_sql_commenter_traceparent(sql)
  let (stmt, cacheable) = self.prepare_stmt(
    stmt_sql, start_ms, deadline_ms, attempt,
  )
  defer (if cacheable && !self.closed && !@async.is_being_cancelled() {
    self.stmt_cache.put(stmt_sql, stmt)
  } else {
    c_sqlite_finalize(stmt)
  })
  if c_sqlite_stmt_is_null(stmt) != 0 {
    return []
  }
  if self.read_only && c_sqlite_stmt_readonly(stmt) == 0 {
    raise @codec.DataError::BackendError(
      code="SQLITE_READONLY",
      message="cannot execute write statement on read-only SQLite connection",
    )
  }
  bind_sqlite_params(self.raw, stmt, params)
  // Lazily inspect column metadata on the first SQLITE_ROW so any automatic
  // SQLITE_SCHEMA reprepare (e.g. SELECT * after ALTER TABLE) completes first.
  let mut col_count = 0
  let mut col_index_opt : @orm_schema.ColumnIndex? = None
  let rows : Array[@orm_schema.SqlRow] = []
  for ;; {
    let step_rc = c_sqlite_step(stmt)
    if step_rc == SQLITE_ROW {
      let col_index = match col_index_opt {
        Some(ci) => ci
        None => {
          col_count = c_sqlite_column_count(stmt)
          let col_names : Array[String] = Array(capacity=col_count)
          for c in 0..<col_count {
            let name = @utf8.decode(c_sqlite_column_name(stmt, c)[:]) catch {
              _ => "col_\{c}"
            }
            col_names.push(name)
          }
          let ci = @orm_schema.ColumnIndex::ColumnIndex(col_names)
          col_index_opt = Some(ci)
          ci
        }
      }
      let vals : Array[@orm_schema.SqlValue] = Array(capacity=col_count)
      for c in 0..<col_count {
        let col_type = c_sqlite_column_type(stmt, c)
        let val : @orm_schema.SqlValue = match col_type {
          SQLITE_INTEGER =>
            @orm_schema.SqlValue::Int64(c_sqlite_column_int64(stmt, c))
          SQLITE_FLOAT =>
            @orm_schema.SqlValue::Double(c_sqlite_column_double(stmt, c))
          SQLITE_TEXT => {
            let raw_b = c_sqlite_column_bytes(stmt, c)
            let s = @utf8.decode(raw_b[:]) catch { _ => "" }
            @orm_schema.SqlValue::Text(s)
          }
          SQLITE_BLOB =>
            @orm_schema.SqlValue::Bytes(c_sqlite_column_bytes(stmt, c))
          _ => @orm_schema.SqlValue::Null
        }
        vals.push(val)
      }
      rows.push(@orm_schema.SqlRow::with_index(col_index, vals))
    } else if step_rc == SQLITE_DONE {
      break
    } else if is_sqlite_busy(step_rc) && rows.is_empty() {
      ignore(c_sqlite_reset(stmt))
      busy_backoff_or_timeout(start_ms, deadline_ms, attempt)
      if self.closed {
        raise @codec.DataError::ConnectionFailed("sqlite connection is closed")
      }
    } else {
      raise last_error(self.raw, c_sqlite_extended_errcode(self.raw))
    }
  }
  rows
}

///|
async fn SqliteConn::execute(
  self : SqliteConn,
  sql : String,
  params : Array[@orm_schema.SqlValue],
) -> @driver.ExecResult raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::ConnectionFailed("sqlite connection is closed")
  }
  let start_ms = @async.now()
  let deadline_ms = if self.busy_timeout_ms > 0 {
    start_ms + self.busy_timeout_ms.to_int64()
  } else {
    start_ms
  }
  let attempt : Ref[Int32] = { val: 0, }
  let stmt_sql = @telemetry.strip_sql_commenter_traceparent(sql)
  let (stmt, cacheable) = self.prepare_stmt(
    stmt_sql, start_ms, deadline_ms, attempt,
  )
  defer (if cacheable && !self.closed && !@async.is_being_cancelled() {
    self.stmt_cache.put(stmt_sql, stmt)
  } else {
    c_sqlite_finalize(stmt)
  })
  if c_sqlite_stmt_is_null(stmt) != 0 {
    return @driver.ExecResult::ExecResult(rows_affected=0L)
  }
  bind_sqlite_params(self.raw, stmt, params)
  let mut saw_row = false
  for ;; {
    let step_rc = c_sqlite_step(stmt)
    if step_rc == SQLITE_ROW {
      saw_row = true
      continue
    } else if step_rc == SQLITE_DONE {
      break
    } else if is_sqlite_busy(step_rc) && !saw_row {
      ignore(c_sqlite_reset(stmt))
      busy_backoff_or_timeout(start_ms, deadline_ms, attempt)
      if self.closed {
        raise @codec.DataError::ConnectionFailed("sqlite connection is closed")
      }
    } else {
      raise last_error(self.raw, c_sqlite_extended_errcode(self.raw))
    }
  }
  if !cacheable && is_schema_mutating_ddl(stmt_sql) {
    self.stmt_cache.clear_and_finalize()
  }
  let changes = c_sqlite_changes(self.raw)
  let last_id = c_sqlite_last_insert_rowid(self.raw)
  @driver.ExecResult::ExecResult(
    rows_affected=changes,
    last_insert_id?=if last_id > 0L { Some(last_id) } else { None },
  )
}

///|
fn SqliteConn::is_healthy(self : SqliteConn) -> Bool {
  !self.closed && c_sqlite_is_open(self.raw) != 0
}

///|
fn SqliteConn::close(self : SqliteConn) -> Unit {
  if !self.closed {
    self.closed = true
    self.stmt_cache.clear_and_finalize()
    c_sqlite_close(self.raw)
  }
}
