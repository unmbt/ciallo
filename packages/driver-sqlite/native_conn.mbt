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
extern "c" fn c_sqlite_finalize(stmt : RawSqliteStmt) -> Unit = "ciallo_sqlite_finalize"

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
const SQLITE_ROW : Int32 = 100

///|
const SQLITE_DONE : Int32 = 101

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
priv struct SqliteConn {
  raw : RawSqliteDb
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
fn exec_pragma(raw : RawSqliteDb, sql : String) -> Unit raise @codec.DataError {
  let rc = c_sqlite_exec_simple(raw, @utf8.encode(sql))
  if rc != SQLITE_OK {
    raise last_error(raw, rc)
  }
}

///|
async fn open_sqlite_conn(
  config : SqliteConfig,
  read_only : Bool,
) -> SqliteConn raise @codec.DataError {
  @async.pause()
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
  if config.busy_timeout_ms > 0 {
    exec_pragma(raw, "PRAGMA busy_timeout = \{config.busy_timeout_ms};")
  }
  if config.foreign_keys {
    exec_pragma(raw, "PRAGMA foreign_keys = ON;")
  }
  if !read_only && !config.is_memory() {
    if config.wal_mode {
      exec_pragma(raw, "PRAGMA journal_mode = WAL;")
    }
    if !config.synchronous.is_empty() {
      exec_pragma(raw, "PRAGMA synchronous = \{config.synchronous};")
    }
  }
  { raw, closed: false, }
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
  let rc_ref = Ref(0)
  let stmt = c_sqlite_prepare(self.raw, @utf8.encode(sql), rc_ref)
  if rc_ref.val != SQLITE_OK {
    raise last_error(self.raw, rc_ref.val)
  }
  defer c_sqlite_finalize(stmt)
  if c_sqlite_stmt_is_null(stmt) != 0 {
    return []
  }
  bind_sqlite_params(self.raw, stmt, params)
  let col_count = c_sqlite_column_count(stmt)
  let col_names : Array[String] = []
  for c in 0..<col_count {
    let name = @utf8.decode(c_sqlite_column_name(stmt, c)[:]) catch {
      _ => "col_\{c}"
    }
    col_names.push(name)
  }
  let col_index = @orm_schema.ColumnIndex::ColumnIndex(col_names)
  let rows : Array[@orm_schema.SqlRow] = []
  for ;; {
    let step_rc = c_sqlite_step(stmt)
    if step_rc == SQLITE_ROW {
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
  let rc_ref = Ref(0)
  let stmt = c_sqlite_prepare(self.raw, @utf8.encode(sql), rc_ref)
  if rc_ref.val != SQLITE_OK {
    raise last_error(self.raw, rc_ref.val)
  }
  defer c_sqlite_finalize(stmt)
  if c_sqlite_stmt_is_null(stmt) != 0 {
    return @driver.ExecResult::ExecResult(rows_affected=0L)
  }
  bind_sqlite_params(self.raw, stmt, params)
  for ;; {
    let step_rc = c_sqlite_step(stmt)
    if step_rc == SQLITE_ROW {
      continue
    } else if step_rc == SQLITE_DONE {
      break
    } else {
      raise last_error(self.raw, c_sqlite_extended_errcode(self.raw))
    }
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
    c_sqlite_close(self.raw)
  }
}
