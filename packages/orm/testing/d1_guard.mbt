///|
const D1_MAX_BIND_PARAMS : Int32 = 100

///|
fn check_d1_bind_params(
  params : Array[@orm_schema.SqlValue],
) -> Unit raise @codec.DataError {
  if params.length() > D1_MAX_BIND_PARAMS {
    raise @codec.DataError::BackendError(
      code="D1_MAX_BIND_PARAMS_EXCEEDED",
      message="Cloudflare D1 allows at most \{D1_MAX_BIND_PARAMS} bound parameters per SQL statement, got \{params.length()}",
    )
  }
}

///|
/// Strips leading whitespace and SQL comments (`-- ...` and `/* ... */`), verifies
/// the first statement is a single read-only query (`SELECT`/`VALUES`/`EXPLAIN`/`WITH`),
/// rejects multi-statement batches (`; ...`) outside strings/comments/identifiers,
/// and rejects mutating keywords (`INSERT`/`UPDATE`/`DELETE`/`RETURNING`/...) inside `WITH` CTEs.
fn is_d1_guard_read_only_sql(sql : StringView) -> Bool {
  let s = sql.to_owned()
  let len = s.length()
  let mut i = 0
  while i < len {
    let cu = s.code_unit_at(i)
    if cu == ' ' || cu == '\t' || cu == '\r' || cu == '\n' {
      i += 1
    } else if cu == '-' && i + 1 < len && s.code_unit_at(i + 1) == '-' {
      i += 2
      while i < len && s.code_unit_at(i) != '\n' {
        i += 1
      }
    } else if cu == '/' && i + 1 < len && s.code_unit_at(i + 1) == '*' {
      i += 2
      let mut closed = false
      while i + 1 < len {
        if s.code_unit_at(i) == '*' && s.code_unit_at(i + 1) == '/' {
          i += 2
          closed = true
          break
        }
        i += 1
      }
      if !closed {
        return false
      }
    } else {
      break
    }
  }
  let start = i
  while i < len {
    let cu = s.code_unit_at(i)
    let is_ident = (cu >= 'a' && cu <= 'z') ||
      (cu >= 'A' && cu <= 'Z') ||
      (cu >= '0' && cu <= '9') ||
      cu == '_'
    if !is_ident {
      break
    }
    i += 1
  }
  if i == start {
    return false
  }
  let kw = s[start:i].to_upper()
  if kw != "SELECT" && kw != "VALUES" && kw != "EXPLAIN" && kw != "WITH" {
    return false
  }
  let check_write_keywords = kw == "WITH"
  let mut in_single = false
  let mut in_double = false
  let mut in_backtick = false
  let mut in_bracket = false
  let mut in_line_comment = false
  let mut in_block_comment = false
  let mut saw_semicolon = false
  while i < len {
    let cu = s.code_unit_at(i)
    let next_cu : UInt16? = if i + 1 < len {
      Some(s.code_unit_at(i + 1))
    } else {
      None
    }
    if in_line_comment {
      if cu == '\n' {
        in_line_comment = false
      }
      i += 1
    } else if in_block_comment {
      if cu == '*' && next_cu == Some('/') {
        in_block_comment = false
        i += 2
      } else {
        i += 1
      }
    } else if in_single {
      if cu == '\'' {
        if next_cu == Some('\'') {
          i += 2
        } else {
          in_single = false
          i += 1
        }
      } else {
        i += 1
      }
    } else if in_double {
      if cu == '"' {
        if next_cu == Some('"') {
          i += 2
        } else {
          in_double = false
          i += 1
        }
      } else {
        i += 1
      }
    } else if in_backtick {
      if cu == '`' {
        if next_cu == Some('`') {
          i += 2
        } else {
          in_backtick = false
          i += 1
        }
      } else {
        i += 1
      }
    } else if in_bracket {
      if cu == ']' {
        in_bracket = false
      }
      i += 1
    } else if cu == '-' && next_cu == Some('-') {
      in_line_comment = true
      i += 2
    } else if cu == '/' && next_cu == Some('*') {
      in_block_comment = true
      i += 2
    } else if saw_semicolon {
      if cu == ' ' || cu == '\t' || cu == '\r' || cu == '\n' || cu == ';' {
        i += 1
      } else {
        return false
      }
    } else if cu == '\'' {
      in_single = true
      i += 1
    } else if cu == '"' {
      in_double = true
      i += 1
    } else if cu == '`' {
      in_backtick = true
      i += 1
    } else if cu == '[' {
      in_bracket = true
      i += 1
    } else if cu == ';' {
      saw_semicolon = true
      i += 1
    } else if check_write_keywords &&
      ((cu >= 'A' && cu <= 'Z') || (cu >= 'a' && cu <= 'z') || cu == '_') {
      let w_start = i
      while i < len {
        let wc = s.code_unit_at(i)
        if (wc >= 'A' && wc <= 'Z') ||
          (wc >= 'a' && wc <= 'z') ||
          (wc >= '0' && wc <= '9') ||
          wc == '_' {
          i += 1
        } else {
          break
        }
      }
      match s[w_start:i].to_upper() {
        "INSERT"
        | "UPDATE"
        | "DELETE"
        | "REPLACE"
        | "RETURNING"
        | "CREATE"
        | "DROP"
        | "ALTER"
        | "ATTACH"
        | "DETACH"
        | "VACUUM"
        | "REINDEX"
        | "PRAGMA" => return false
        _ => ()
      }
    } else {
      i += 1
    }
  }
  !in_block_comment && !in_single && !in_double && !in_backtick && !in_bracket
}

///|
/// Local test wrapper driver that enforces Cloudflare D1 runtime constraints
/// (`max_bind_params == 100`, buffered-batch transactions, no write/RETURNING queries
/// inside transactions, no interactive reads after uncommitted writes, watermark-based
/// savepoint rollback, and atomic replay on commit) on top of any `SqlDriver`
/// (e.g. `SqliteDriver::open_memory()` or `MemoryMockDriver`).
pub struct D1GuardDriver {
  priv inner : &@orm_driver.SqlDriver
}

///|
pub fn D1GuardDriver::D1GuardDriver(
  inner : &@orm_driver.SqlDriver,
) -> D1GuardDriver {
  { inner, }
}

///|
priv struct D1GuardTx {
  inner : &@orm_driver.SqlDriver
  disable_fk : Bool
  mut closed : Bool
  staged : Array[(String, Array[@orm_schema.SqlValue])]
  savepoints : Array[(String, Int32)]
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn dialect(self) -> @orm_dialect.DialectKind {
  self.inner.dialect()
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn max_bind_params(_self) -> Int32 {
  D1_MAX_BIND_PARAMS
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn is_buffered_batch(_self) -> Bool {
  true
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn query_rows(self, sql, params) -> Array[
  @orm_schema.SqlRow,
] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  check_d1_bind_params(params)
  if !is_d1_guard_read_only_sql(sql[:]) {
    raise @codec.DataError::BackendError(
      code="D1_WRITE_QUERY_IN_TX_UNSUPPORTED",
      message="Cloudflare D1 buffered batch transactions forbid executing write/RETURNING queries via query_rows; use execute() so writes stay atomic and rollback-safe",
    )
  }
  if !self.staged.is_empty() {
    raise @codec.DataError::BackendError(
      code="D1_INTERACTIVE_TX_UNSUPPORTED",
      message="Cloudflare D1 does not support interactive reads after uncommitted writes in a transaction; use an atomic write batch or Durable Object SQLite",
    )
  }
  self.inner.query_rows(sql, params)
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn execute(self, sql, params) -> @orm_driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  check_d1_bind_params(params)
  self.staged.push((sql, params.copy()))
  @orm_driver.ExecResult::ExecResult(rows_affected=0L)
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.savepoints.push((name, self.staged.length()))
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let mut idx = self.savepoints.length() - 1
  while idx >= 0 {
    if self.savepoints[idx].0 == name {
      while self.savepoints.length() > idx {
        ignore(self.savepoints.pop())
      }
      return
    }
    idx -= 1
  }
  raise @codec.DataError::BackendError(
    code="D1_NO_SUCH_SAVEPOINT",
    message="no such savepoint: \{name}",
  )
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let mut idx = self.savepoints.length() - 1
  while idx >= 0 {
    if self.savepoints[idx].0 == name {
      let watermark = self.savepoints[idx].1
      while self.staged.length() > watermark {
        ignore(self.staged.pop())
      }
      while self.savepoints.length() > idx + 1 {
        ignore(self.savepoints.pop())
      }
      return
    }
    idx -= 1
  }
  raise @codec.DataError::BackendError(
    code="D1_NO_SUCH_SAVEPOINT",
    message="no such savepoint: \{name}",
  )
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn commit(self) -> Unit raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.closed = true
  let batch = self.staged.copy()
  self.staged.clear()
  self.savepoints.clear()
  if batch.is_empty() {
    return
  }
  let real_tx = if self.disable_fk {
    self.inner.begin_tx_sqlite_no_fk()
  } else {
    self.inner.begin_tx()
  }
  let committed = Ref(false)
  defer (if !committed.val {
    @async.protect_from_cancel(() => real_tx.rollback()) catch {
      _ => ()
    }
  })
  for item in batch {
    ignore(real_tx.execute(item.0, item.1))
  }
  real_tx.commit()
  committed.val = true
}

///|
impl @orm_driver.SqlTx for D1GuardTx with fn rollback(self) -> Unit raise @codec.DataError {
  if self.closed {
    return
  }
  self.closed = true
  self.staged.clear()
  self.savepoints.clear()
}

///|
pub impl @orm_driver.SqlDriver for D1GuardDriver with fn dialect(self) -> @orm_dialect.DialectKind {
  self.inner.dialect()
}

///|
pub impl @orm_driver.SqlDriver for D1GuardDriver with fn max_bind_params(_self) -> Int32 {
  D1_MAX_BIND_PARAMS
}

///|
pub impl @orm_driver.SqlDriver for D1GuardDriver with fn query_rows(
  self,
  sql,
  params,
) -> Array[@orm_schema.SqlRow] raise @codec.DataError {
  check_d1_bind_params(params)
  self.inner.query_rows(sql, params)
}

///|
pub impl @orm_driver.SqlDriver for D1GuardDriver with fn execute(
  self,
  sql,
  params,
) -> @orm_driver.ExecResult raise @codec.DataError {
  check_d1_bind_params(params)
  self.inner.execute(sql, params)
}

///|
pub impl @orm_driver.SqlDriver for D1GuardDriver with fn begin_tx(self) -> &@orm_driver.SqlTx raise @codec.DataError {
  let tx : D1GuardTx = {
    inner: self.inner,
    disable_fk: false,
    closed: false,
    staged: [],
    savepoints: [],
  }
  tx as &@orm_driver.SqlTx
}

///|
pub impl @orm_driver.SqlDriver for D1GuardDriver with fn begin_tx_sqlite_no_fk(
  self,
) -> &@orm_driver.SqlTx raise @codec.DataError {
  let tx : D1GuardTx = {
    inner: self.inner,
    disable_fk: true,
    closed: false,
    staged: [],
    savepoints: [],
  }
  tx as &@orm_driver.SqlTx
}

///|
pub impl @orm_driver.SqlDriver for D1GuardDriver with fn run_background(self) -> Unit {
  self.inner.run_background()
}
