///|
/// 闭包式数据库事务句柄（支持嵌套 SAVEPOINT 与异常/取消自动回滚）
pub struct DbTx {
  priv raw : &@driver.SqlTx
  priv hooks : Array[&QueryHook]
  priv telemetry : @telemetry.TelemetryConfig
  priv default_ctx : QueryContext
  priv sp_seq : Ref[Int32]
  priv mut closed : Bool
}

///|
pub fn DbTx::with_context(self : DbTx, ctx : QueryContext) -> DbTx {
  { ..self, default_ctx: ctx, }
}

///|
/// Returns a lightweight `DbTx` view with `skip_audit = true` on its default `QueryContext`.
pub fn DbTx::without_audit(self : DbTx) -> DbTx {
  { ..self, default_ctx: { ..self.default_ctx, skip_audit: true, }, }
}

///|
/// Returns a lightweight `DbTx` view with all `QueryHook`s bypassed.
pub fn DbTx::without_hooks(self : DbTx) -> DbTx {
  { ..self, hooks: [], }
}

///|
pub fn DbTx::dialect(self : DbTx) -> @dialect.DialectKind {
  self.raw.dialect()
}

///|
pub impl @driver.SqlExecutor for DbTx with fn dialect(self) -> @dialect.DialectKind {
  self.raw.dialect()
}

///|
pub impl @driver.SqlExecutor for DbTx with fn max_bind_params(self) -> Int32 {
  self.raw.max_bind_params()
}

///|
pub impl @driver.SqlExecutor for DbTx with fn exec_query_rows(
  self,
  sql,
  params,
  loc,
) -> Array[@schema.SqlRow] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let final_sql = decorate_sql(sql, self.telemetry, self.default_ctx, loc)
  let start_ms = @async.now()
  let outcome : Result[Array[@schema.SqlRow], @codec.DataError] = Ok(
    self.raw.query_rows(final_sql, params),
  ) catch {
    e => Err(e)
  }
  match outcome {
    Ok(rows) => {
      emit_span(
        self.telemetry,
        final_sql,
        start_ms,
        true,
        None,
        self.default_ctx,
        loc,
      )
      rows
    }
    Err(e) => {
      emit_span(
        self.telemetry,
        final_sql,
        start_ms,
        false,
        Some(e),
        self.default_ctx,
        loc,
      )
      raise e
    }
  }
}

///|
pub impl @driver.SqlExecutor for DbTx with fn exec_mutate(
  self,
  sql,
  params,
  loc,
) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let final_sql = decorate_sql(sql, self.telemetry, self.default_ctx, loc)
  let start_ms = @async.now()
  let outcome : Result[@driver.ExecResult, @codec.DataError] = Ok(
    self.raw.execute(final_sql, params),
  ) catch {
    e => Err(e)
  }
  match outcome {
    Ok(res) => {
      emit_span(
        self.telemetry,
        final_sql,
        start_ms,
        true,
        None,
        self.default_ctx,
        loc,
      )
      res
    }
    Err(e) => {
      emit_span(
        self.telemetry,
        final_sql,
        start_ms,
        false,
        Some(e),
        self.default_ctx,
        loc,
      )
      raise e
    }
  }
}

///|
pub impl @driver.SqlExecutor for DbTx with fn exec_select_ast(self, ast, loc) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  let rewritten = run_select_hooks(self.hooks, ast, self.default_ctx)
  let compiled = @dialect.compile_select(self.raw.dialect(), rewritten)
  self.exec_query_rows(compiled.sql, compiled.params, loc)
}

///|
pub impl @driver.SqlExecutor for DbTx with fn exec_insert_ast(self, ast, loc) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  check_mysql_returning_unsupported(self.raw.dialect(), ast.returning, "INSERT")
  let rewritten = run_insert_hooks(self.hooks, ast, self.default_ctx)
  exec_rewritten_insert_chunked(self, self.raw.dialect(), rewritten, loc)
}

///|
pub impl @driver.SqlExecutor for DbTx with fn exec_update_ast(self, ast, loc) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  check_mysql_returning_unsupported(self.raw.dialect(), ast.returning, "UPDATE")
  let rewritten = run_update_hooks(self.hooks, ast, self.default_ctx)
  if self.raw.is_buffered_batch() && rewritten.expected_version is Some(_) {
    raise @codec.DataError::BackendError(
      code="D1_OPTIMISTIC_LOCK_IN_BATCH_UNSUPPORTED",
      message="Optimistic locking requires immediate rows_affected feedback and cannot run inside a buffered batch transaction",
    )
  }
  let compiled = @dialect.compile_update(self.raw.dialect(), rewritten)
  let res = self.exec_mutate(compiled.sql, compiled.params, loc)
  match (rewritten.version_col, rewritten.expected_version) {
    (Some(_), Some(expected)) =>
      if res.rows_affected == 0L {
        raise @codec.DataError::OptimisticLockConflict(
          entity=rewritten.table,
          expected_version=expected,
        )
      }
    _ => ()
  }
  res
}

///|
pub impl @driver.SqlExecutor for DbTx with fn exec_delete_ast(self, ast, loc) -> @driver.ExecResult raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  check_mysql_returning_unsupported(self.raw.dialect(), ast.returning, "DELETE")
  match run_delete_hooks(self.hooks, ast, self.default_ctx) {
    KeepDelete(del_ast) => {
      let compiled = @dialect.compile_delete(self.raw.dialect(), del_ast)
      self.exec_mutate(compiled.sql, compiled.params, loc)
    }
    RewriteToSoftUpdate(upd_ast) => {
      let compiled = @dialect.compile_update(self.raw.dialect(), upd_ast)
      self.exec_mutate(compiled.sql, compiled.params, loc)
    }
  }
}

///|
pub extend DbTx with @driver.SqlExecutor::{
  exec_query_rows,
  exec_mutate,
  exec_select_ast,
  exec_insert_ast,
  exec_update_ast,
  exec_delete_ast,
}

///|
pub fn DbTx::hooks(self : DbTx) -> Array[&QueryHook] {
  self.hooks.copy()
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::find_all(
  self : DbTx,
  ast : @ast.SelectAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  let rows = self.with_context(eff_ctx).exec_select_ast(ast, loc)
  let out : Array[T] = []
  for r in rows {
    out.push(@schema.FromRow::from_row(r))
  }
  out
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::find_one(
  self : DbTx,
  ast : @ast.SelectAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> T? raise @codec.DataError {
  let limited : @ast.SelectAst = { ..ast, limit: Some(1), }
  let rows : Array[T] = self.find_all(limited, ctx?, loc~)
  if rows.is_empty() {
    None
  } else {
    Some(rows[0])
  }
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::find_page(
  self : DbTx,
  ast : @ast.SelectAst,
  page~ : Int32 = 1,
  page_size~ : Int32 = 20,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @ciallo_schema.Page[T] raise @codec.DataError {
  let eff_page = if page < 1 { 1 } else { page }
  let eff_size = if page_size < 1 { 1 } else { page_size }
  let offset_i32 = compute_page_offset(eff_page, eff_size)
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  let rewritten = run_select_hooks(self.hooks, ast, eff_ctx)
  let count_sql = compile_count_query(self.raw.dialect(), rewritten)
  let count_rows = self
    .with_context(eff_ctx)
    .exec_query_rows(count_sql.sql, count_sql.params, loc)
  let total : Int64 = if count_rows.is_empty() {
    0L
  } else {
    count_rows[0].decode_at(0)
  }
  let page_ast : @ast.SelectAst = {
    ..ast,
    limit: Some(eff_size),
    offset: Some(offset_i32),
  }
  let items : Array[T] = self.find_all(page_ast, ctx=eff_ctx, loc~)
  { items, total, page: eff_page, page_size: eff_size, }
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::find_cursor_page(
  self : DbTx,
  ast : @ast.SelectAst,
  limit~ : Int32 = 20,
  extract_cursor~ : (T) -> String,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @ciallo_schema.CursorPage[T] raise @codec.DataError {
  let eff_limit = if limit < 1 {
    1
  } else if limit > 2147483646 {
    2147483646
  } else {
    limit
  }
  let page_ast : @ast.SelectAst = { ..ast, limit: Some(eff_limit + 1), }
  let fetched : Array[T] = self.find_all(page_ast, ctx?, loc~)
  let has_more = fetched.length() > eff_limit
  let items : Array[T] = []
  let take = if has_more { eff_limit } else { fetched.length() }
  for i in 0..<take {
    items.push(fetched[i])
  }
  let next_cursor : String? = if has_more && !items.is_empty() {
    Some(extract_cursor(items[items.length() - 1]))
  } else {
    None
  }
  { items, next_cursor, has_more, }
}

///|
#callsite(autofill(loc))
pub async fn DbTx::insert(
  self : DbTx,
  ast : @ast.InsertAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  self.with_context(eff_ctx).exec_insert_ast(ast, loc)
}

///|
#callsite(autofill(loc))
pub async fn DbTx::update(
  self : DbTx,
  ast : @ast.UpdateAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  self.with_context(eff_ctx).exec_update_ast(ast, loc)
}

///|
#callsite(autofill(loc))
pub async fn DbTx::delete(
  self : DbTx,
  ast : @ast.DeleteAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  self.with_context(eff_ctx).exec_delete_ast(ast, loc)
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::insert_returning(
  self : DbTx,
  ast : @ast.InsertAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  if self.raw.dialect() == @dialect.DialectKind::MySql {
    raise @codec.DataError::QueryRejected(
      "MySQL does not support INSERT ... RETURNING; use insert() with ExecResult.last_insert_id or follow-up SELECT",
    )
  }
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  let with_ret : @ast.InsertAst = if ast.returning.is_empty() {
    { ..ast, returning: ["*"], }
  } else {
    ast
  }
  let rewritten = run_insert_hooks(self.hooks, with_ret, eff_ctx)
  let compiled = @dialect.compile_insert(self.raw.dialect(), rewritten)
  let rows = self
    .with_context(eff_ctx)
    .exec_query_rows(compiled.sql, compiled.params, loc)
  let out : Array[T] = Array(capacity=rows.length())
  for r in rows {
    out.push(@schema.FromRow::from_row(r))
  }
  out
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::update_returning(
  self : DbTx,
  ast : @ast.UpdateAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  if self.raw.dialect() == @dialect.DialectKind::MySql {
    raise @codec.DataError::QueryRejected(
      "MySQL does not support UPDATE ... RETURNING; use update() followed by SELECT",
    )
  }
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  let with_ret : @ast.UpdateAst = if ast.returning.is_empty() {
    { ..ast, returning: ["*"], }
  } else {
    ast
  }
  let rewritten = run_update_hooks(self.hooks, with_ret, eff_ctx)
  let compiled = @dialect.compile_update(self.raw.dialect(), rewritten)
  let rows = self
    .with_context(eff_ctx)
    .exec_query_rows(compiled.sql, compiled.params, loc)
  match (rewritten.version_col, rewritten.expected_version) {
    (Some(_), Some(expected)) =>
      if rows.is_empty() {
        raise @codec.DataError::OptimisticLockConflict(
          entity=rewritten.table,
          expected_version=expected,
        )
      }
    _ => ()
  }
  let out : Array[T] = Array(capacity=rows.length())
  for r in rows {
    out.push(@schema.FromRow::from_row(r))
  }
  out
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::delete_returning(
  self : DbTx,
  ast : @ast.DeleteAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  if self.raw.dialect() == @dialect.DialectKind::MySql {
    raise @codec.DataError::QueryRejected(
      "MySQL does not support DELETE ... RETURNING; query rows before delete() in a transaction",
    )
  }
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  let with_ret : @ast.DeleteAst = if ast.returning.is_empty() {
    { ..ast, returning: ["*"], }
  } else {
    ast
  }
  let compiled = match run_delete_hooks(self.hooks, with_ret, eff_ctx) {
    KeepDelete(del_ast) => @dialect.compile_delete(self.raw.dialect(), del_ast)
    RewriteToSoftUpdate(upd_ast) => {
      let upd_ret : @ast.UpdateAst = if upd_ast.returning.is_empty() {
        { ..upd_ast, returning: with_ret.returning, }
      } else {
        upd_ast
      }
      @dialect.compile_update(self.raw.dialect(), upd_ret)
    }
  }
  let rows = self
    .with_context(eff_ctx)
    .exec_query_rows(compiled.sql, compiled.params, loc)
  let out : Array[T] = Array(capacity=rows.length())
  for r in rows {
    out.push(@schema.FromRow::from_row(r))
  }
  out
}

///|
/// 顶层闭包事务：正常返回自动 COMMIT，任意异常或取消通过 defer + protect_from_cancel 强制 ROLLBACK
#callsite(autofill(loc))
pub async fn[R] Db::transaction(
  self : Db,
  loc~ : SourceLoc,
  body : async (DbTx) -> R,
) -> R {
  ignore(loc)
  let raw_tx = self.driver.begin_tx()
  let tx : DbTx = {
    raw: raw_tx,
    hooks: self.hooks.copy(),
    telemetry: self.telemetry,
    default_ctx: self.default_ctx,
    sp_seq: { val: 0, },
    closed: false,
  }
  let mut committed = false
  defer (if !committed {
    tx.closed = true
    @async.protect_from_cancel(() => raw_tx.rollback()) catch {
      _ => ()
    }
  })
  let res = body(tx)
  tx.closed = true
  raw_tx.commit()
  committed = true
  res
}

///|
/// 嵌套闭包事务：自动生成单调 SAVEPOINT sp_N，异常或取消时局部回滚而不破坏外层事务
#callsite(autofill(loc))
pub async fn[R] DbTx::transaction(
  self : DbTx,
  loc~ : SourceLoc,
  body : async (DbTx) -> R,
) -> R {
  ignore(loc)
  if self.closed {
    raise @codec.DataError::TxAlreadyClosed
  }
  self.sp_seq.val = self.sp_seq.val + 1
  let sp_name = "sp_\{self.sp_seq.val}"
  self.raw.savepoint(sp_name)
  let mut released = false
  defer (if !released {
    @async.protect_from_cancel(() => self.raw.rollback_to_savepoint(sp_name)) catch {
      _ => ()
    }
  })
  let res = body(self)
  self.raw.release_savepoint(sp_name)
  released = true
  res
}

///|
priv struct SavepointProxyTx {
  outer : &@driver.SqlTx
  sp_name : String
  parent_closed : Ref[Bool]
  mutex : @async.Semaphore
  mut finished : Bool
}

///|
fn SavepointProxyTx::ensure_open(
  self : SavepointProxyTx,
) -> Unit raise @codec.DataError {
  if self.finished || self.parent_closed.val {
    raise @codec.DataError::TxAlreadyClosed
  }
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn dialect(self) -> @dialect.DialectKind {
  self.outer.dialect()
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn query_rows(self, sql, params) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  self.outer.query_rows(sql, params)
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn execute(self, sql, params) -> @driver.ExecResult raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  self.outer.execute(sql, params)
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn savepoint(self, name) -> Unit raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  self.outer.savepoint(name)
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn release_savepoint(self, name) -> Unit raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  self.outer.release_savepoint(name)
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn rollback_to_savepoint(
  self,
  name,
) -> Unit raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  self.outer.rollback_to_savepoint(name)
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn commit(self) -> Unit raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  self.outer.release_savepoint(self.sp_name)
  self.finished = true
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn rollback(self) -> Unit raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  if self.finished || self.parent_closed.val {
    return
  }
  self.finished = true
  self.outer.rollback_to_savepoint(self.sp_name)
  self.outer.release_savepoint(self.sp_name) catch {
    _ => ()
  }
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn is_buffered_batch(self) -> Bool {
  self.outer.is_buffered_batch()
}

///|
impl @driver.SqlTx for SavepointProxyTx with fn max_bind_params(self) -> Int32 {
  self.outer.max_bind_params()
}

///|
priv struct SavepointProxyDriver {
  outer : &@driver.SqlTx
  sp_seq : Ref[Int32]
  closed : Ref[Bool]
  mutex : @async.Semaphore
}

///|
fn SavepointProxyDriver::ensure_open(
  self : SavepointProxyDriver,
) -> Unit raise @codec.DataError {
  if self.closed.val {
    raise @codec.DataError::TxAlreadyClosed
  }
}

///|
impl @driver.SqlDriver for SavepointProxyDriver with fn dialect(self) -> @dialect.DialectKind {
  self.outer.dialect()
}

///|
impl @driver.SqlDriver for SavepointProxyDriver with fn query_rows(
  self,
  sql,
  params,
) -> Array[@schema.SqlRow] raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  if self.outer.dialect() == @dialect.DialectKind::Postgres {
    self.sp_seq.val = self.sp_seq.val + 1
    let sp = "ciallo_rb_stmt_\{self.sp_seq.val}"
    self.outer.savepoint(sp)
    let mut completed = false
    defer (if !completed {
      @async.protect_from_cancel(() => {
        self.outer.rollback_to_savepoint(sp) catch {
          _ => ()
        }
        self.outer.release_savepoint(sp) catch {
          _ => ()
        }
      }) catch {
        _ => ()
      }
    })
    let rows = self.outer.query_rows(sql, params)
    self.outer.release_savepoint(sp)
    completed = true
    rows
  } else {
    self.outer.query_rows(sql, params)
  }
}

///|
impl @driver.SqlDriver for SavepointProxyDriver with fn execute(
  self,
  sql,
  params,
) -> @driver.ExecResult raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  if self.outer.dialect() == @dialect.DialectKind::Postgres {
    self.sp_seq.val = self.sp_seq.val + 1
    let sp = "ciallo_rb_stmt_\{self.sp_seq.val}"
    self.outer.savepoint(sp)
    let mut completed = false
    defer (if !completed {
      @async.protect_from_cancel(() => {
        self.outer.rollback_to_savepoint(sp) catch {
          _ => ()
        }
        self.outer.release_savepoint(sp) catch {
          _ => ()
        }
      }) catch {
        _ => ()
      }
    })
    let res = self.outer.execute(sql, params)
    self.outer.release_savepoint(sp)
    completed = true
    res
  } else {
    self.outer.execute(sql, params)
  }
}

///|
impl @driver.SqlDriver for SavepointProxyDriver with fn begin_tx(self) -> &@driver.SqlTx raise @codec.DataError {
  self.mutex.acquire()
  defer self.mutex.release()
  self.ensure_open()
  self.sp_seq.val = self.sp_seq.val + 1
  let sp_name = "ciallo_rb_sp_\{self.sp_seq.val}"
  self.outer.savepoint(sp_name)
  SavepointProxyTx::{
    outer: self.outer,
    sp_name,
    parent_closed: self.closed,
    mutex: self.mutex,
    finished: false,
  }
}

///|
impl @driver.SqlDriver for SavepointProxyDriver with fn max_bind_params(self) -> Int32 {
  self.outer.max_bind_params()
}

///|
/// Single-connection `SAVEPOINT` proxy `Db` fixture for full HTTP `App` integration tests:
/// every query and nested `Db::transaction` executed inside `body` runs on the same outer
/// transaction (mapping `begin_tx` -> `SAVEPOINT`), and the entire outer transaction is
/// unconditionally rolled back via `defer + protect_from_cancel` upon exit.
#callsite(autofill(loc))
pub async fn[R] Db::with_rollback_db(
  self : Db,
  loc~ : SourceLoc,
  body : async (Db) -> R,
) -> R {
  ignore(loc)
  let raw_tx = self.driver.begin_tx()
  let closed : Ref[Bool] = { val: false, }
  let mutex = @async.Semaphore::Semaphore(1)
  let proxy : SavepointProxyDriver = {
    outer: raw_tx,
    sp_seq: { val: 0, },
    closed,
    mutex,
  }
  let scoped_db = Db::Db(
    proxy,
    hooks=self.hooks.copy(),
    telemetry=self.telemetry,
    default_ctx=self.default_ctx,
  )
  defer {
    closed.val = true
    @async.protect_from_cancel(() => {
      mutex.acquire()
      defer mutex.release()
      raw_tx.rollback()
    }) catch {
      _ => ()
    }
  }
  body(scoped_db)
}

///|
/// 供测试框架（如 ciallo-orm/testing::with_rollback_tx）使用的受控强制回滚事务入口
#callsite(autofill(loc))
pub async fn[R] Db::transaction_rollback_only(
  self : Db,
  loc~ : SourceLoc,
  body : async (DbTx) -> R,
) -> R {
  ignore(loc)
  let raw_tx = self.driver.begin_tx()
  let tx : DbTx = {
    raw: raw_tx,
    hooks: self.hooks.copy(),
    telemetry: self.telemetry,
    default_ctx: self.default_ctx,
    sp_seq: { val: 0, },
    closed: false,
  }
  defer {
    tx.closed = true
    @async.protect_from_cancel(() => raw_tx.rollback()) catch {
      _ => ()
    }
  }
  body(tx)
}
