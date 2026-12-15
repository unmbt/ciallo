///|
#derive(Debug, Eq)
pub(all) struct ExecResult {
  rows_affected : Int64
  last_insert_id : Int64?
}

///|
pub fn ExecResult::ExecResult(
  rows_affected~ : Int64 = 0L,
  last_insert_id? : Int64,
) -> ExecResult {
  { rows_affected, last_insert_id, }
}

///|
/// 统一异步 SQL 驱动契约（有状态驱动内部封装 Pool[Conn] + mark_tainted；D1 等无状态驱动直接执行）
pub(open) trait SqlDriver {
  fn dialect(Self) -> @dialect.DialectKind
  async fn query_rows(Self, sql : String, params : Array[@schema.SqlValue]) -> Array[
    @schema.SqlRow,
  ] raise @codec.DataError
  async fn execute(Self, sql : String, params : Array[@schema.SqlValue]) -> ExecResult raise @codec.DataError
  async fn begin_tx(Self) -> &SqlTx raise @codec.DataError
  async fn acquire_advisory_lock(Self, lock_id : Int64) -> (async () -> Unit) raise @codec.DataError = _
  fn max_bind_params(Self) -> Int32 = _
  /// Starts a transaction with SQLite `PRAGMA foreign_keys = OFF` executed on the
  /// exact same physical connection before `BEGIN` and restored to `ON` after `COMMIT`/`ROLLBACK`.
  async fn begin_tx_sqlite_no_fk(Self) -> &SqlTx raise @codec.DataError = _
  /// Runs optional detached pool maintenance (asynchronous `min_idle` replenishment and idle expiry sweeps).
  async fn run_background(Self) -> Unit = _
}

///|
impl SqlDriver with fn run_background(_self) -> Unit {
  ()
}

///|
impl SqlDriver with fn max_bind_params(self) -> Int32 {
  match self.dialect() {
    @dialect.DialectKind::Sqlite => 32766
    @dialect.DialectKind::Postgres => 32767
    @dialect.DialectKind::MySql => 65535
  }
}

///|
priv struct RestoreFkTx {
  inner : &SqlTx
  restore : async () -> Unit
  mut restored : Bool
}

///|
impl SqlTx for RestoreFkTx with fn dialect(self) -> @dialect.DialectKind {
  self.inner.dialect()
}

///|
impl SqlTx for RestoreFkTx with fn query_rows(self, sql, params) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  self.inner.query_rows(sql, params)
}

///|
impl SqlTx for RestoreFkTx with fn execute(self, sql, params) -> ExecResult raise @codec.DataError {
  self.inner.execute(sql, params)
}

///|
impl SqlTx for RestoreFkTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  self.inner.savepoint(name)
}

///|
impl SqlTx for RestoreFkTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  self.inner.release_savepoint(name)
}

///|
impl SqlTx for RestoreFkTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  self.inner.rollback_to_savepoint(name)
}

///|
impl SqlTx for RestoreFkTx with fn is_buffered_batch(self) -> Bool {
  self.inner.is_buffered_batch()
}

///|
impl SqlTx for RestoreFkTx with fn max_bind_params(self) -> Int32 {
  self.inner.max_bind_params()
}

///|
impl SqlTx for RestoreFkTx with fn commit(self) -> Unit raise @codec.DataError {
  defer (if !self.restored {
    self.restored = true
    @async.protect_from_cancel(() => (self.restore)()) catch {
      _ => ()
    }
  })
  self.inner.commit()
}

///|
impl SqlTx for RestoreFkTx with fn rollback(self) -> Unit raise @codec.DataError {
  defer (if !self.restored {
    self.restored = true
    @async.protect_from_cancel(() => (self.restore)()) catch {
      _ => ()
    }
  })
  self.inner.rollback()
}

///|
impl SqlDriver with fn begin_tx_sqlite_no_fk(self) -> &SqlTx raise @codec.DataError {
  if self.dialect() != @dialect.DialectKind::Sqlite {
    return self.begin_tx()
  }
  ignore(self.execute("PRAGMA foreign_keys = OFF;", []))
  let restore : async () -> Unit = () => {
    ignore(self.execute("PRAGMA foreign_keys = ON;", [])) catch {
      _ => ()
    }
  }
  errdefer (@async.protect_from_cancel(() => restore()) catch { _ => () })
  let inner = self.begin_tx()
  let wrapped : RestoreFkTx = { inner, restore, restored: false, }
  wrapped as &SqlTx
}

///|
impl SqlDriver with fn acquire_advisory_lock(self, lock_id) -> (async () -> Unit) raise @codec.DataError {
  match self.dialect() {
    @dialect.DialectKind::Postgres => {
      ignore(
        self.query_rows("SELECT pg_advisory_lock($1::bigint)", [
          @schema.SqlValue::Int64(lock_id),
        ]),
      )
      () => {
        ignore(
          self.query_rows("SELECT pg_advisory_unlock($1::bigint)", [
            @schema.SqlValue::Int64(lock_id),
          ]),
        ) catch {
          _ => ()
        }
      }
    }
    @dialect.DialectKind::MySql => {
      let lock_name = "ciallo_lock_\{lock_id}"
      let rows = self.query_rows("SELECT GET_LOCK(?, 30)", [
        @schema.SqlValue::Text(lock_name),
      ])
      let acquired = if rows.is_empty() || rows[0].values.is_empty() {
        false
      } else {
        match rows[0].values[0] {
          @schema.SqlValue::Int64(1L)
          | @schema.SqlValue::Int32(1)
          | @schema.SqlValue::Text("1") => true
          _ => false
        }
      }
      if !acquired {
        raise @codec.DataError::Timeout(
          op="mysql GET_LOCK(\{lock_name})",
          elapsed_ms=30_000L,
        )
      }
      () => {
        ignore(
          self.query_rows("SELECT RELEASE_LOCK(?)", [
            @schema.SqlValue::Text(lock_name),
          ]),
        ) catch {
          _ => ()
        }
      }
    }
    _ => () => ()
  }
}

///|
/// 统一事务契约（支持嵌套 SAVEPOINT）
pub(open) trait SqlTx {
  fn dialect(Self) -> @dialect.DialectKind
  async fn query_rows(Self, sql : String, params : Array[@schema.SqlValue]) -> Array[
    @schema.SqlRow,
  ] raise @codec.DataError
  async fn execute(Self, sql : String, params : Array[@schema.SqlValue]) -> ExecResult raise @codec.DataError
  async fn savepoint(Self, name : String) -> Unit raise @codec.DataError
  async fn release_savepoint(Self, name : String) -> Unit raise @codec.DataError
  async fn rollback_to_savepoint(Self, name : String) -> Unit raise @codec.DataError
  async fn commit(Self) -> Unit raise @codec.DataError
  async fn rollback(Self) -> Unit raise @codec.DataError
  fn is_buffered_batch(Self) -> Bool = _
  fn max_bind_params(Self) -> Int32 = _
}

///|
impl SqlTx with fn is_buffered_batch(_self) -> Bool {
  false
}

///|
impl SqlTx with fn max_bind_params(self) -> Int32 {
  match self.dialect() {
    @dialect.DialectKind::Sqlite => 32766
    @dialect.DialectKind::Postgres => 32767
    @dialect.DialectKind::MySql => 65535
  }
}

///|
/// 统一 SQL 执行器抽象（Db 与 DbTx 均实现此 Trait，供 UserQueries[E]、SelectBuilder 与 preload 无缝走统一 QueryHook 管道）
pub(open) trait SqlExecutor {
  fn dialect(Self) -> @dialect.DialectKind
  async fn exec_query_rows(
    Self,
    sql : String,
    params : Array[@schema.SqlValue],
    loc : SourceLoc,
  ) -> Array[@schema.SqlRow] raise @codec.DataError
  async fn exec_mutate(
    Self,
    sql : String,
    params : Array[@schema.SqlValue],
    loc : SourceLoc,
  ) -> ExecResult raise @codec.DataError
  async fn exec_select_ast(Self, ast : @ast.SelectAst, loc : SourceLoc) -> Array[
    @schema.SqlRow,
  ] raise @codec.DataError = _
  async fn exec_insert_ast(Self, ast : @ast.InsertAst, loc : SourceLoc) -> ExecResult raise @codec.DataError = _
  async fn exec_update_ast(Self, ast : @ast.UpdateAst, loc : SourceLoc) -> ExecResult raise @codec.DataError = _
  async fn exec_delete_ast(Self, ast : @ast.DeleteAst, loc : SourceLoc) -> ExecResult raise @codec.DataError = _
  fn max_bind_params(Self) -> Int32 = _
}

///|
impl SqlExecutor with fn max_bind_params(self) -> Int32 {
  match self.dialect() {
    @dialect.DialectKind::Sqlite => 32766
    @dialect.DialectKind::Postgres => 32767
    @dialect.DialectKind::MySql => 65535
  }
}

///|
impl SqlExecutor with fn exec_select_ast(self, ast, loc) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  let compiled = @dialect.compile_select(self.dialect(), ast)
  self.exec_query_rows(compiled.sql, compiled.params, loc)
}

///|
impl SqlExecutor with fn exec_insert_ast(self, ast, loc) -> ExecResult raise @codec.DataError {
  let compiled = @dialect.compile_insert(self.dialect(), ast)
  self.exec_mutate(compiled.sql, compiled.params, loc)
}

///|
impl SqlExecutor with fn exec_update_ast(self, ast, loc) -> ExecResult raise @codec.DataError {
  let compiled = @dialect.compile_update(self.dialect(), ast)
  self.exec_mutate(compiled.sql, compiled.params, loc)
}

///|
impl SqlExecutor with fn exec_delete_ast(self, ast, loc) -> ExecResult raise @codec.DataError {
  let compiled = @dialect.compile_delete(self.dialect(), ast)
  self.exec_mutate(compiled.sql, compiled.params, loc)
}

///|
#derive(Debug, Eq)
pub(all) struct RecordedQuery {
  sql : String
  params : Array[@schema.SqlValue]
  is_exec : Bool
}

///|
pub type MockQueryHandler = (
  String,
  Array[@schema.SqlValue],
  Map[String, Array[@schema.SqlRow]],
) -> Array[@schema.SqlRow] raise @codec.DataError

///|
pub type MockExecHandler = (
  String,
  Array[@schema.SqlValue],
  Map[String, Array[@schema.SqlRow]],
) -> ExecResult raise @codec.DataError

///|
fn clone_tables(
  src : Map[String, Array[@schema.SqlRow]],
) -> Map[String, Array[@schema.SqlRow]] {
  let out : Map[String, Array[@schema.SqlRow]] = Map([])
  src.each((k, rows) => out[k] = rows.copy())
  out
}

///|
/// 高保真内存 Mock 驱动：支持 FIFO 脚本、动态回调、SQL 审计记录以及事务/SAVEPOINT 快照回滚
pub struct MemoryMockDriver {
  priv dialect_kind : @dialect.DialectKind
  priv recorded : Array[RecordedQuery]
  priv tx_log : Array[String]
  priv query_queue : Array[Array[@schema.SqlRow]]
  priv exec_queue : Array[ExecResult]
  priv mut query_handler : MockQueryHandler?
  priv mut exec_handler : MockExecHandler?
  priv mut tables : Map[String, Array[@schema.SqlRow]]
}

///|
pub fn MemoryMockDriver::MemoryMockDriver(
  dialect~ : @dialect.DialectKind = @dialect.DialectKind::Postgres,
) -> MemoryMockDriver {
  {
    dialect_kind: dialect,
    recorded: [],
    tx_log: [],
    query_queue: [],
    exec_queue: [],
    query_handler: None,
    exec_handler: None,
    tables: Map([]),
  }
}

///|
pub fn MemoryMockDriver::push_query_result(
  self : MemoryMockDriver,
  rows : Array[@schema.SqlRow],
) -> Unit {
  self.query_queue.push(rows)
}

///|
pub fn MemoryMockDriver::push_exec_result(
  self : MemoryMockDriver,
  res : ExecResult,
) -> Unit {
  self.exec_queue.push(res)
}

///|
pub fn MemoryMockDriver::set_query_handler(
  self : MemoryMockDriver,
  handler : MockQueryHandler,
) -> Unit {
  self.query_handler = Some(handler)
}

///|
pub fn MemoryMockDriver::set_exec_handler(
  self : MemoryMockDriver,
  handler : MockExecHandler,
) -> Unit {
  self.exec_handler = Some(handler)
}

///|
pub fn MemoryMockDriver::recorded_queries(
  self : MemoryMockDriver,
) -> Array[RecordedQuery] {
  self.recorded.copy()
}

///|
pub fn MemoryMockDriver::clear_recorded(self : MemoryMockDriver) -> Unit {
  self.recorded.clear()
}

///|
pub fn MemoryMockDriver::tx_events(self : MemoryMockDriver) -> Array[String] {
  self.tx_log.copy()
}

///|
pub fn MemoryMockDriver::table_rows(
  self : MemoryMockDriver,
  table : String,
) -> Array[@schema.SqlRow] {
  match self.tables.get(table) {
    Some(rows) => rows.copy()
    None => []
  }
}

///|
pub fn MemoryMockDriver::set_table_rows(
  self : MemoryMockDriver,
  table : String,
  rows : Array[@schema.SqlRow],
) -> Unit {
  self.tables[table] = rows.copy()
}

///|
fn MemoryMockDriver::run_query_on(
  self : MemoryMockDriver,
  sql : String,
  params : Array[@schema.SqlValue],
  target_tables : Map[String, Array[@schema.SqlRow]],
) -> Array[@schema.SqlRow] raise @codec.DataError {
  self.recorded.push({ sql, params: params.copy(), is_exec: false, })
  if !self.query_queue.is_empty() {
    let first = self.query_queue[0]
    let rest : Array[Array[@schema.SqlRow]] = []
    for i in 1..<self.query_queue.length() {
      rest.push(self.query_queue[i])
    }
    self.query_queue.clear()
    for item in rest {
      self.query_queue.push(item)
    }
    return first
  }
  match self.query_handler {
    Some(h) => h(sql, params, target_tables)
    None => []
  }
}

///|
fn MemoryMockDriver::run_exec_on(
  self : MemoryMockDriver,
  sql : String,
  params : Array[@schema.SqlValue],
  target_tables : Map[String, Array[@schema.SqlRow]],
) -> ExecResult raise @codec.DataError {
  self.recorded.push({ sql, params: params.copy(), is_exec: true, })
  if !self.exec_queue.is_empty() {
    let first = self.exec_queue[0]
    let rest : Array[ExecResult] = []
    for i in 1..<self.exec_queue.length() {
      rest.push(self.exec_queue[i])
    }
    self.exec_queue.clear()
    for item in rest {
      self.exec_queue.push(item)
    }
    return first
  }
  match self.exec_handler {
    Some(h) => h(sql, params, target_tables)
    None => ExecResult::ExecResult(rows_affected=1L)
  }
}

///|
priv struct MockTx {
  parent : MemoryMockDriver
  mut closed : Bool
  mut staging : Map[String, Array[@schema.SqlRow]]
  savepoints : Array[(String, Map[String, Array[@schema.SqlRow]])]
}

///|
impl SqlTx for MockTx with fn dialect(self) -> @dialect.DialectKind {
  self.parent.dialect_kind
}

///|
impl SqlTx for MockTx with fn query_rows(self, sql, params) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.parent.run_query_on(sql, params, self.staging)
}

///|
impl SqlTx for MockTx with fn execute(self, sql, params) -> ExecResult raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.parent.run_exec_on(sql, params, self.staging)
}

///|
impl SqlTx for MockTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.parent.tx_log.push("SAVEPOINT \{name}")
  self.savepoints.push((name, clone_tables(self.staging)))
}

///|
impl SqlTx for MockTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.parent.tx_log.push("RELEASE SAVEPOINT \{name}")
  let mut idx = self.savepoints.length() - 1
  while idx >= 0 {
    if self.savepoints[idx].0 == name {
      while self.savepoints.length() > idx {
        ignore(self.savepoints.pop())
      }
      return
    }
    idx = idx - 1
  }
}

///|
impl SqlTx for MockTx with fn rollback_to_savepoint(self, name) -> Unit raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.parent.tx_log.push("ROLLBACK TO SAVEPOINT \{name}")
  let mut idx = self.savepoints.length() - 1
  while idx >= 0 {
    if self.savepoints[idx].0 == name {
      self.staging = clone_tables(self.savepoints[idx].1)
      while self.savepoints.length() > idx {
        ignore(self.savepoints.pop())
      }
      return
    }
    idx = idx - 1
  }
}

///|
impl SqlTx for MockTx with fn commit(self) -> Unit raise @codec.DataError {
  @async.pause()
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.closed = true
  self.parent.tables = clone_tables(self.staging)
  self.parent.tx_log.push("COMMIT")
}

///|
impl SqlTx for MockTx with fn rollback(self) -> Unit raise @codec.DataError {
  @async.pause()
  if self.closed {
    return
  }
  self.closed = true
  self.parent.tx_log.push("ROLLBACK")
}

///|
pub impl SqlDriver for MemoryMockDriver with fn dialect(self) -> @dialect.DialectKind {
  self.dialect_kind
}

///|
pub impl SqlDriver for MemoryMockDriver with fn query_rows(self, sql, params) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  @async.pause()
  self.run_query_on(sql, params, self.tables)
}

///|
pub impl SqlDriver for MemoryMockDriver with fn execute(self, sql, params) -> ExecResult raise @codec.DataError {
  @async.pause()
  self.run_exec_on(sql, params, self.tables)
}

///|
pub impl SqlDriver for MemoryMockDriver with fn begin_tx(self) -> &SqlTx raise @codec.DataError {
  @async.pause()
  self.tx_log.push("BEGIN")
  let tx : MockTx = {
    parent: self,
    closed: false,
    staging: clone_tables(self.tables),
    savepoints: [],
  }
  tx as &SqlTx
}
