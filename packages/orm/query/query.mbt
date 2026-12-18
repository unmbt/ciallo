///|
/// 单次查询上下文（承载 W3C traceparent、租户 ID、审计操作者与钩子开关）
#derive(Debug, Eq)
pub(all) struct QueryContext {
  traceparent : String?
  tenant_id : String?
  actor_id : String?
  route : String?
  now_micros : Int64?
  skip_soft_delete : Bool
  skip_tenant : Bool
}

///|
/// Constructs a `QueryContext`.
/// Both `now_micros` and `now_ms` may supply a deterministic timestamp for hooks
/// (`SoftDeleteHook`, `AuditHook`); when both are passed, `now_micros` takes
/// precedence (higher precision). Otherwise `now_ms` is converted via `now_ms * 1000L`.
pub fn QueryContext::QueryContext(
  traceparent? : String,
  tenant_id? : String,
  actor_id? : String,
  route? : String,
  now_micros? : Int64,
  now_ms? : Int64,
  skip_soft_delete~ : Bool = false,
  skip_tenant~ : Bool = false,
) -> QueryContext {
  let resolved_now_micros = match now_micros {
    Some(us) => Some(us)
    None =>
      match now_ms {
        Some(ms) => Some(ms * 1000L)
        None => None
      }
  }
  {
    traceparent,
    tenant_id,
    actor_id,
    route,
    now_micros: resolved_now_micros,
    skip_soft_delete,
    skip_tenant,
  }
}

///|
#derive(Debug, Eq)
pub(all) enum DeleteRewrite {
  KeepDelete(@ast.DeleteAst)
  RewriteToSoftUpdate(@ast.UpdateAst)
}

///|
/// 查询拦截器契约（支持 SoftDelete / Tenant / Audit / 乐观锁等企业级横切能力）
pub(open) trait QueryHook {
  fn on_before_select(Self, ast : @ast.SelectAst, ctx : QueryContext) -> @ast.SelectAst raise @codec.DataError = _
  fn on_before_insert(Self, ast : @ast.InsertAst, ctx : QueryContext) -> @ast.InsertAst raise @codec.DataError = _
  fn on_before_update(Self, ast : @ast.UpdateAst, ctx : QueryContext) -> @ast.UpdateAst raise @codec.DataError = _
  fn on_before_delete(Self, ast : @ast.DeleteAst, ctx : QueryContext) -> DeleteRewrite raise @codec.DataError = _
  fn on_before_soft_delete(Self, ast : @ast.UpdateAst, ctx : QueryContext) -> @ast.UpdateAst raise @codec.DataError = _
}

///|
impl QueryHook with fn on_before_select(_self, ast, _ctx) -> @ast.SelectAst raise @codec.DataError {
  ast
}

///|
impl QueryHook with fn on_before_insert(_self, ast, _ctx) -> @ast.InsertAst raise @codec.DataError {
  ast
}

///|
impl QueryHook with fn on_before_update(_self, ast, _ctx) -> @ast.UpdateAst raise @codec.DataError {
  ast
}

///|
impl QueryHook with fn on_before_delete(_self, ast, _ctx) -> DeleteRewrite raise @codec.DataError {
  DeleteRewrite::KeepDelete(ast)
}

///|
impl QueryHook with fn on_before_soft_delete(_self, ast, _ctx) -> @ast.UpdateAst raise @codec.DataError {
  ast
}

///|
/// 数据库句柄（封装 SqlDriver、QueryHook 链与 TelemetryConfig）
pub struct Db {
  priv driver : &@driver.SqlDriver
  priv hooks : Array[&QueryHook]
  priv telemetry : @telemetry.TelemetryConfig
  priv default_ctx : QueryContext
}

///|
pub fn Db::Db(
  driver : &@driver.SqlDriver,
  hooks~ : Array[&QueryHook] = [],
  telemetry~ : @telemetry.TelemetryConfig = @telemetry.TelemetryConfig::TelemetryConfig(),
  default_ctx~ : QueryContext = QueryContext::QueryContext(),
) -> Db {
  { driver, hooks: hooks.copy(), telemetry, default_ctx, }
}

///|
pub fn Db::with_context(self : Db, ctx : QueryContext) -> Db {
  { ..self, default_ctx: ctx, }
}

///|
pub fn Db::dialect(self : Db) -> @dialect.DialectKind {
  self.driver.dialect()
}

///|
pub fn Db::hooks(self : Db) -> Array[&QueryHook] {
  self.hooks.copy()
}

///|
pub fn Db::telemetry(self : Db) -> @telemetry.TelemetryConfig {
  self.telemetry
}

///|
pub fn Db::default_context(self : Db) -> QueryContext {
  self.default_ctx
}

///|
/// Runs background pool maintenance on the underlying `SqlDriver` (async `min_idle` replenishment & idle sweeps).
pub async fn Db::run_background(self : Db) -> Unit {
  self.driver.run_background()
}

///|
fn extract_sql_op(sql : String) -> String {
  let trimmed = sql.trim()
  let sb = StringBuilder()
  for ch in trimmed {
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      break
    }
    sb.write_char(ch)
  }
  let word = sb.to_string()
  if word.is_empty() {
    "SQL"
  } else {
    word
  }
}

///|
fn decorate_sql(
  sql : String,
  telemetry : @telemetry.TelemetryConfig,
  ctx : QueryContext,
  loc : SourceLoc,
) -> String {
  if !telemetry.sql_commenter {
    return sql
  }
  @telemetry.inject_sql_commenter(
    sql,
    traceparent?=ctx.traceparent,
    source_loc=loc.to_string(),
    route?=ctx.route,
  )
}

///|
fn emit_span(
  telemetry : @telemetry.TelemetryConfig,
  sql : String,
  start_ms : Int64,
  ok : Bool,
  err : @codec.DataError?,
  ctx : QueryContext,
  loc : SourceLoc,
) -> Unit {
  let elapsed_ms = @async.now() - start_ms
  let dur_micros = if elapsed_ms >= 0L { elapsed_ms * 1000L } else { 0L }
  let span : @telemetry.QuerySpan = {
    system: "sql",
    operation: extract_sql_op(sql),
    statement: sql,
    duration_micros: dur_micros,
    ok,
    error_summary: err.map(e => e.summary()),
    source_loc: loc.to_string(),
    traceparent: ctx.traceparent,
  }
  telemetry.emit(span)
}

///|
pub impl @driver.SqlExecutor for Db with fn dialect(self) -> @dialect.DialectKind {
  self.driver.dialect()
}

///|
pub impl @driver.SqlExecutor for Db with fn max_bind_params(self) -> Int32 {
  self.driver.max_bind_params()
}

///|
pub impl @driver.SqlExecutor for Db with fn exec_query_rows(
  self,
  sql,
  params,
  loc,
) -> Array[@schema.SqlRow] raise @codec.DataError {
  let final_sql = decorate_sql(sql, self.telemetry, self.default_ctx, loc)
  let start_ms = @async.now()
  let outcome : Result[Array[@schema.SqlRow], @codec.DataError] = Ok(
    self.driver.query_rows(final_sql, params),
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
pub impl @driver.SqlExecutor for Db with fn exec_mutate(self, sql, params, loc) -> @driver.ExecResult raise @codec.DataError {
  let final_sql = decorate_sql(sql, self.telemetry, self.default_ctx, loc)
  let start_ms = @async.now()
  let outcome : Result[@driver.ExecResult, @codec.DataError] = Ok(
    self.driver.execute(final_sql, params),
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
pub impl @driver.SqlExecutor for Db with fn exec_select_ast(self, ast, loc) -> Array[
  @schema.SqlRow,
] raise @codec.DataError {
  let rewritten = run_select_hooks(self.hooks, ast, self.default_ctx)
  let compiled = @dialect.compile_select(self.driver.dialect(), rewritten)
  self.exec_query_rows(compiled.sql, compiled.params, loc)
}

///|
async fn[E : @driver.SqlExecutor] exec_rewritten_insert_chunked(
  exec : E,
  dialect : @dialect.DialectKind,
  rewritten : @ast.InsertAst,
  loc : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let col_count = rewritten.columns.length()
  let row_count = rewritten.values.length()
  let max_params = exec.max_bind_params()
  if row_count <= 1 ||
    col_count <= 0 ||
    max_params <= 0 ||
    row_count <= max_params / col_count {
    let compiled = @dialect.compile_insert(dialect, rewritten)
    return exec.exec_mutate(compiled.sql, compiled.params, loc)
  }
  let max_rows = max_params / col_count
  let step = if max_rows < 1 { 1 } else { max_rows }
  let mut total_affected = 0L
  let mut last_id : Int64? = None
  let mut offset = 0
  while offset < row_count {
    let end = if offset + step < row_count { offset + step } else { row_count }
    let chunk : Array[Array[@schema.SqlValue]] = Array(capacity=end - offset)
    for i in offset..<end {
      chunk.push(rewritten.values[i])
    }
    let chunk_ast = { ..rewritten, values: chunk, }
    let compiled = @dialect.compile_insert(dialect, chunk_ast)
    let res = exec.exec_mutate(compiled.sql, compiled.params, loc)
    total_affected = total_affected + res.rows_affected
    if res.last_insert_id is Some(_) {
      last_id = res.last_insert_id
    }
    offset = end
  }
  @driver.ExecResult::ExecResult(
    rows_affected=total_affected,
    last_insert_id?=last_id,
  )
}

///|
fn check_mysql_returning_unsupported(
  dialect : @dialect.DialectKind,
  returning : Array[String],
  op : String,
) -> Unit raise @codec.DataError {
  if dialect == @dialect.DialectKind::MySql && !returning.is_empty() {
    raise @codec.DataError::QueryRejected(
      "MySQL does not support \{op} ... RETURNING; clear returning columns or use ExecResult.last_insert_id / follow-up SELECT",
    )
  }
}

///|
pub impl @driver.SqlExecutor for Db with fn exec_insert_ast(self, ast, loc) -> @driver.ExecResult raise @codec.DataError {
  check_mysql_returning_unsupported(
    self.driver.dialect(),
    ast.returning,
    "INSERT",
  )
  let rewritten = run_insert_hooks(self.hooks, ast, self.default_ctx)
  exec_rewritten_insert_chunked(self, self.driver.dialect(), rewritten, loc)
}

///|
pub impl @driver.SqlExecutor for Db with fn exec_update_ast(self, ast, loc) -> @driver.ExecResult raise @codec.DataError {
  check_mysql_returning_unsupported(
    self.driver.dialect(),
    ast.returning,
    "UPDATE",
  )
  let rewritten = run_update_hooks(self.hooks, ast, self.default_ctx)
  let compiled = @dialect.compile_update(self.driver.dialect(), rewritten)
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
pub impl @driver.SqlExecutor for Db with fn exec_delete_ast(self, ast, loc) -> @driver.ExecResult raise @codec.DataError {
  check_mysql_returning_unsupported(
    self.driver.dialect(),
    ast.returning,
    "DELETE",
  )
  match run_delete_hooks(self.hooks, ast, self.default_ctx) {
    KeepDelete(del_ast) => {
      let compiled = @dialect.compile_delete(self.driver.dialect(), del_ast)
      self.exec_mutate(compiled.sql, compiled.params, loc)
    }
    RewriteToSoftUpdate(upd_ast) => {
      let compiled = @dialect.compile_update(self.driver.dialect(), upd_ast)
      self.exec_mutate(compiled.sql, compiled.params, loc)
    }
  }
}

///|
pub extend Db with @driver.SqlExecutor::{
  exec_query_rows,
  exec_mutate,
  exec_select_ast,
  exec_insert_ast,
  exec_update_ast,
  exec_delete_ast,
}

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

///|
fn run_select_hooks(
  hooks : Array[&QueryHook],
  ast : @ast.SelectAst,
  ctx : QueryContext,
) -> @ast.SelectAst raise @codec.DataError {
  let mut cur = ast
  for h in hooks {
    cur = h.on_before_select(cur, ctx)
  }
  cur
}

///|
fn run_insert_hooks(
  hooks : Array[&QueryHook],
  ast : @ast.InsertAst,
  ctx : QueryContext,
) -> @ast.InsertAst raise @codec.DataError {
  let mut cur = ast
  for h in hooks {
    cur = h.on_before_insert(cur, ctx)
  }
  cur
}

///|
fn run_update_hooks(
  hooks : Array[&QueryHook],
  ast : @ast.UpdateAst,
  ctx : QueryContext,
) -> @ast.UpdateAst raise @codec.DataError {
  let mut cur = ast
  for h in hooks {
    cur = h.on_before_update(cur, ctx)
  }
  cur
}

///|
fn run_delete_hooks(
  hooks : Array[&QueryHook],
  ast : @ast.DeleteAst,
  ctx : QueryContext,
) -> DeleteRewrite raise @codec.DataError {
  let mut cur = ast
  let mut soft_upd : @ast.UpdateAst? = None
  for h in hooks {
    match h.on_before_delete(cur, ctx) {
      KeepDelete(next) => cur = next
      RewriteToSoftUpdate(upd) => {
        cur = { ..cur, where_clause: upd.where_clause, }
        soft_upd = Some(upd)
      }
    }
  }
  match soft_upd {
    Some(upd) => {
      let mut merged : @ast.UpdateAst = {
        ..upd,
        where_clause: cur.where_clause,
      }
      for h in hooks {
        merged = h.on_before_soft_delete(merged, ctx)
      }
      RewriteToSoftUpdate(merged)
    }
    None => KeepDelete(cur)
  }
}

///|
fn compute_page_offset(
  eff_page : Int32,
  eff_size : Int32,
) -> Int32 raise @codec.DataError {
  let offset_i64 = (eff_page.to_int64() - 1L) * eff_size.to_int64()
  if offset_i64 < 0L || offset_i64 > 2147483647L {
    raise @codec.DataError::DecodeFailed(
      field="page",
      message="page offset overflows Int32 range",
    )
  }
  offset_i64.to_int()
}

///|
fn compile_count_query(
  dialect : @dialect.DialectKind,
  rewritten : @ast.SelectAst,
) -> @dialect.CompiledSql {
  if rewritten.distinct ||
    !rewritten.group_by.is_empty() ||
    rewritten.having is Some(_) {
    let inner_ast : @ast.SelectAst = {
      ..rewritten,
      order_by: [],
      limit: None,
      offset: None,
      lock_mode: None,
    }
    let inner = @dialect.compile_select(dialect, inner_ast)
    {
      sql: "SELECT COUNT(*) FROM (\{inner.sql}) AS _ciallo_cnt",
      params: inner.params,
    }
  } else {
    let count_ast : @ast.SelectAst = {
      ..rewritten,
      columns: [
        {
          expr: @ast.Expr::Agg(func=@ast.AggFunc::Count, expr=None),
          alias_: None,
        },
      ],
      order_by: [],
      limit: None,
      offset: None,
      lock_mode: None,
    }
    @dialect.compile_select(dialect, count_ast)
  }
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] Db::find_all(
  self : Db,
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
pub async fn[T : @schema.FromRow] Db::find_one(
  self : Db,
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
pub async fn[T : @schema.FromRow] Db::find_page(
  self : Db,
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
  let count_sql = compile_count_query(self.driver.dialect(), rewritten)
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
pub async fn[T : @schema.FromRow] Db::find_cursor_page(
  self : Db,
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
pub async fn Db::insert(
  self : Db,
  ast : @ast.InsertAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  self.with_context(eff_ctx).exec_insert_ast(ast, loc)
}

///|
#callsite(autofill(loc))
pub async fn Db::update(
  self : Db,
  ast : @ast.UpdateAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  check_mysql_returning_unsupported(
    self.driver.dialect(),
    ast.returning,
    "UPDATE",
  )
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  let rewritten = run_update_hooks(self.hooks, ast, eff_ctx)
  let compiled = @dialect.compile_update(self.driver.dialect(), rewritten)
  let res = self
    .with_context(eff_ctx)
    .exec_mutate(compiled.sql, compiled.params, loc)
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
#callsite(autofill(loc))
pub async fn Db::delete(
  self : Db,
  ast : @ast.DeleteAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  check_mysql_returning_unsupported(
    self.driver.dialect(),
    ast.returning,
    "DELETE",
  )
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  match run_delete_hooks(self.hooks, ast, eff_ctx) {
    KeepDelete(del_ast) => {
      let compiled = @dialect.compile_delete(self.driver.dialect(), del_ast)
      self.with_context(eff_ctx).exec_mutate(compiled.sql, compiled.params, loc)
    }
    RewriteToSoftUpdate(upd_ast) => {
      let compiled = @dialect.compile_update(self.driver.dialect(), upd_ast)
      self.with_context(eff_ctx).exec_mutate(compiled.sql, compiled.params, loc)
    }
  }
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] Db::insert_returning(
  self : Db,
  ast : @ast.InsertAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  if self.driver.dialect() == @dialect.DialectKind::MySql {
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
  let compiled = @dialect.compile_insert(self.driver.dialect(), rewritten)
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
pub async fn[T : @schema.FromRow] Db::update_returning(
  self : Db,
  ast : @ast.UpdateAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  if self.driver.dialect() == @dialect.DialectKind::MySql {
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
  let compiled = @dialect.compile_update(self.driver.dialect(), rewritten)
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
pub async fn[T : @schema.FromRow] Db::delete_returning(
  self : Db,
  ast : @ast.DeleteAst,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  if self.driver.dialect() == @dialect.DialectKind::MySql {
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
    KeepDelete(del_ast) =>
      @dialect.compile_delete(self.driver.dialect(), del_ast)
    RewriteToSoftUpdate(upd_ast) => {
      let upd_ret : @ast.UpdateAst = if upd_ast.returning.is_empty() {
        { ..upd_ast, returning: with_ret.returning, }
      } else {
        upd_ast
      }
      @dialect.compile_update(self.driver.dialect(), upd_ret)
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
/// 轨道 B：Drizzle 风格管道式查询构建与 1/2/3 元组投影
pub struct SelectBuilder1[A] {
  priv ast : @ast.SelectAst
  priv _phantom : A?
}

///|
pub struct SelectBuilder2[A, B] {
  priv ast : @ast.SelectAst
  priv _phantom : (A?, B?)
}

///|
pub struct SelectBuilder3[A, B, C] {
  priv ast : @ast.SelectAst
  priv _phantom : (A?, B?, C?)
}

///|
pub fn[A] select1(a : @ast.Projection[A]) -> SelectBuilder1[A] {
  {
    ast: @ast.SelectAst::SelectAst(from_table="", columns=[
      { expr: a.expr, alias_: a.alias_, },
    ]),
    _phantom: None,
  }
}

///|
pub fn[A, B] select2(
  a : @ast.Projection[A],
  b : @ast.Projection[B],
) -> SelectBuilder2[A, B] {
  {
    ast: @ast.SelectAst::SelectAst(from_table="", columns=[
      { expr: a.expr, alias_: a.alias_, },
      { expr: b.expr, alias_: b.alias_, },
    ]),
    _phantom: (None, None),
  }
}

///|
pub fn[A, B, C] select3(
  a : @ast.Projection[A],
  b : @ast.Projection[B],
  c : @ast.Projection[C],
) -> SelectBuilder3[A, B, C] {
  {
    ast: @ast.SelectAst::SelectAst(from_table="", columns=[
      { expr: a.expr, alias_: a.alias_, },
      { expr: b.expr, alias_: b.alias_, },
      { expr: c.expr, alias_: c.alias_, },
    ]),
    _phantom: (None, None, None),
  }
}

///|
pub fn[A, T] SelectBuilder1::from(
  self : SelectBuilder1[A],
  table : @ast.TableRef[T],
) -> SelectBuilder1[A] {
  {
    ..self,
    ast: {
      ..self.ast,
      from_table: table.name,
      from_alias: table.alias_,
      soft_delete_col: table.soft_delete_col,
      tenant_col: table.tenant_col,
    },
  }
}

///|
pub fn[A] SelectBuilder1::where_(
  self : SelectBuilder1[A],
  cond : @ast.Expr,
) -> SelectBuilder1[A] {
  let merged = match self.ast.where_clause {
    Some(prev) => Some(prev.and_(cond))
    None => Some(cond)
  }
  { ..self, ast: { ..self.ast, where_clause: merged, }, }
}

///|
pub fn[A] SelectBuilder1::order_by(
  self : SelectBuilder1[A],
  order : @ast.OrderBy,
) -> SelectBuilder1[A] {
  let next = self.ast.order_by.copy()
  next.push(order)
  { ..self, ast: { ..self.ast, order_by: next, }, }
}

///|
pub fn[A] SelectBuilder1::limit(
  self : SelectBuilder1[A],
  n : Int32,
) -> SelectBuilder1[A] {
  { ..self, ast: { ..self.ast, limit: Some(n), }, }
}

///|
pub fn[A] SelectBuilder1::offset(
  self : SelectBuilder1[A],
  n : Int32,
) -> SelectBuilder1[A] {
  { ..self, ast: { ..self.ast, offset: Some(n), }, }
}

///|
#callsite(autofill(loc))
pub async fn[E : @driver.SqlExecutor, A : @schema.FromSqlValue] SelectBuilder1::all(
  self : SelectBuilder1[A],
  exec : E,
  loc~ : SourceLoc,
) -> Array[A] raise @codec.DataError {
  let rows = exec.exec_select_ast(self.ast, loc)
  let out : Array[A] = []
  for r in rows {
    out.push(r.decode_at(0))
  }
  out
}

///|
pub fn[A, B, T] SelectBuilder2::from(
  self : SelectBuilder2[A, B],
  table : @ast.TableRef[T],
) -> SelectBuilder2[A, B] {
  {
    ..self,
    ast: {
      ..self.ast,
      from_table: table.name,
      from_alias: table.alias_,
      soft_delete_col: table.soft_delete_col,
      tenant_col: table.tenant_col,
    },
  }
}

///|
pub fn[A, B, T] SelectBuilder2::join(
  self : SelectBuilder2[A, B],
  kind~ : @ast.JoinKind = @ast.JoinKind::Inner,
  table : @ast.TableRef[T],
  on~ : @ast.Expr,
) -> SelectBuilder2[A, B] {
  let next = self.ast.joins.copy()
  let join_index = next.length()
  next.push({ kind, table: table.name, alias_: table.alias_, on, })
  let next_metas = self.ast.join_metas.copy()
  if table.soft_delete_col is Some(_) || table.tenant_col is Some(_) {
    next_metas.push({
      join_index,
      soft_delete_col: table.soft_delete_col,
      tenant_col: table.tenant_col,
    })
  }
  { ..self, ast: { ..self.ast, joins: next, join_metas: next_metas, }, }
}

///|
pub fn[A, B] SelectBuilder2::where_(
  self : SelectBuilder2[A, B],
  cond : @ast.Expr,
) -> SelectBuilder2[A, B] {
  let merged = match self.ast.where_clause {
    Some(prev) => Some(prev.and_(cond))
    None => Some(cond)
  }
  { ..self, ast: { ..self.ast, where_clause: merged, }, }
}

///|
pub fn[A, B] SelectBuilder2::group_by(
  self : SelectBuilder2[A, B],
  expr : @ast.Expr,
) -> SelectBuilder2[A, B] {
  let next = self.ast.group_by.copy()
  next.push(expr)
  { ..self, ast: { ..self.ast, group_by: next, }, }
}

///|
pub fn[A, B] SelectBuilder2::order_by(
  self : SelectBuilder2[A, B],
  order : @ast.OrderBy,
) -> SelectBuilder2[A, B] {
  let next = self.ast.order_by.copy()
  next.push(order)
  { ..self, ast: { ..self.ast, order_by: next, }, }
}

///|
pub fn[A, B] SelectBuilder2::limit(
  self : SelectBuilder2[A, B],
  n : Int32,
) -> SelectBuilder2[A, B] {
  { ..self, ast: { ..self.ast, limit: Some(n), }, }
}

///|
#callsite(autofill(loc))
pub async fn[
  E : @driver.SqlExecutor,
  A : @schema.FromSqlValue,
  B : @schema.FromSqlValue,
] SelectBuilder2::all(
  self : SelectBuilder2[A, B],
  exec : E,
  loc~ : SourceLoc,
) -> Array[(A, B)] raise @codec.DataError {
  let rows = exec.exec_select_ast(self.ast, loc)
  let out : Array[(A, B)] = []
  for r in rows {
    let a : A = r.decode_at(0)
    let b : B = r.decode_at(1)
    out.push((a, b))
  }
  out
}

///|
pub fn[A, B, C, T] SelectBuilder3::from(
  self : SelectBuilder3[A, B, C],
  table : @ast.TableRef[T],
) -> SelectBuilder3[A, B, C] {
  {
    ..self,
    ast: {
      ..self.ast,
      from_table: table.name,
      from_alias: table.alias_,
      soft_delete_col: table.soft_delete_col,
      tenant_col: table.tenant_col,
    },
  }
}

///|
pub fn[A, B, C, T] SelectBuilder3::join(
  self : SelectBuilder3[A, B, C],
  kind~ : @ast.JoinKind = @ast.JoinKind::Inner,
  table : @ast.TableRef[T],
  on~ : @ast.Expr,
) -> SelectBuilder3[A, B, C] {
  let next = self.ast.joins.copy()
  let join_index = next.length()
  next.push({ kind, table: table.name, alias_: table.alias_, on, })
  let next_metas = self.ast.join_metas.copy()
  if table.soft_delete_col is Some(_) || table.tenant_col is Some(_) {
    next_metas.push({
      join_index,
      soft_delete_col: table.soft_delete_col,
      tenant_col: table.tenant_col,
    })
  }
  { ..self, ast: { ..self.ast, joins: next, join_metas: next_metas, }, }
}

///|
pub fn[A, B, C] SelectBuilder3::where_(
  self : SelectBuilder3[A, B, C],
  cond : @ast.Expr,
) -> SelectBuilder3[A, B, C] {
  let merged = match self.ast.where_clause {
    Some(prev) => Some(prev.and_(cond))
    None => Some(cond)
  }
  { ..self, ast: { ..self.ast, where_clause: merged, }, }
}

///|
pub fn[A, B, C] SelectBuilder3::limit(
  self : SelectBuilder3[A, B, C],
  n : Int32,
) -> SelectBuilder3[A, B, C] {
  { ..self, ast: { ..self.ast, limit: Some(n), }, }
}

///|
#callsite(autofill(loc))
pub async fn[
  E : @driver.SqlExecutor,
  A : @schema.FromSqlValue,
  B : @schema.FromSqlValue,
  C : @schema.FromSqlValue,
] SelectBuilder3::all(
  self : SelectBuilder3[A, B, C],
  exec : E,
  loc~ : SourceLoc,
) -> Array[(A, B, C)] raise @codec.DataError {
  let rows = exec.exec_select_ast(self.ast, loc)
  let out : Array[(A, B, C)] = []
  for r in rows {
    let a : A = r.decode_at(0)
    let b : B = r.decode_at(1)
    let c : C = r.decode_at(2)
    out.push((a, b, c))
  }
  out
}

///|
fn is_ident_start(c : Int32) -> Bool {
  (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
}

///|
fn is_ident_cont(c : Int32) -> Bool {
  is_ident_start(c) || (c >= 48 && c <= 57)
}

///|
/// 安全展开 :param 命名参数（跳过单引号字符串字面量、:: 类型强转与注释，杜绝注入）
fn write_named_sql_code_unit(
  sb : StringBuilder,
  sql : String,
  i : Int32,
  len : Int32,
) -> Int32 {
  let cu = sql.code_unit_at(i).to_int()
  if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
    let lo = sql.code_unit_at(i + 1).to_int()
    if lo >= 0xDC00 && lo <= 0xDFFF {
      sb.write_string(sql[i:i + 2].to_owned())
      return i + 2
    }
  }
  sb.write_char(cu.unsafe_to_char())
  i + 1
}

///|
fn parse_dollar_quote_tag(sql : String, start : Int32, len : Int32) -> String? {
  // Matches `$$` or `$tag$` where tag starts with [A-Za-z_] and continues with [A-Za-z0-9_]
  if start + 1 >= len || sql.code_unit_at(start).to_int() != 36 {
    return None
  }
  let next = sql.code_unit_at(start + 1).to_int()
  if next == 36 {
    return Some("$$")
  }
  if !is_ident_start(next) {
    return None
  }
  let mut j = start + 2
  while j < len && is_ident_cont(sql.code_unit_at(j).to_int()) {
    j = j + 1
  }
  if j < len && sql.code_unit_at(j).to_int() == 36 {
    Some(sql[start:j + 1].to_owned())
  } else {
    None
  }
}

///|
fn matches_slice_at(sql : String, pos : Int32, target : String) -> Bool {
  let tlen = target.length()
  if pos + tlen > sql.length() {
    return false
  }
  for k in 0..<tlen {
    if sql.code_unit_at(pos + k) != target.code_unit_at(k) {
      return false
    }
  }
  true
}

///|
fn is_ascii_ws(ch : Int32) -> Bool {
  ch == 32 || ch == 9 || ch == 10 || ch == 13
}

///|
fn is_expr_end_char(ch : Int32) -> Bool {
  is_ident_cont(ch) || ch == 41 || ch == 93 || ch == 39 || ch == 34 // alnum, _, ), ], ', "
}

///|
fn is_sql_expr_keyword(word : String) -> Bool {
  match word {
    "THEN"
    | "ELSE"
    | "WHEN"
    | "CASE"
    | "AND"
    | "OR"
    | "NOT"
    | "LIKE"
    | "ILIKE"
    | "SIMILAR"
    | "IN"
    | "IS"
    | "BETWEEN"
    | "WHERE"
    | "HAVING"
    | "ON"
    | "AS"
    | "FROM"
    | "SELECT"
    | "LIMIT"
    | "OFFSET"
    | "DISTINCT"
    | "INTERVAL"
    | "CAST"
    | "RETURN"
    | "VALUES"
    | "SET"
    | "INTO"
    | "TO"
    | "BY"
    | "OVER"
    | "PARTITION"
    | "ORDER"
    | "GROUP"
    | "UNION"
    | "INTERSECT"
    | "EXCEPT"
    | "ALL"
    | "ANY"
    | "SOME"
    | "EXISTS"
    | "USING"
    | "JOIN"
    | "LEFT"
    | "RIGHT"
    | "INNER"
    | "OUTER"
    | "CROSS"
    | "FULL"
    | "NATURAL" => true
    _ => false
  }
}

///|
pub fn expand_named_sql(
  dialect : @dialect.DialectKind,
  sql : String,
  params : Array[(String, @schema.SqlValue)],
) -> @dialect.CompiledSql raise @codec.DataError {
  let lookup : Map[String, @schema.SqlValue] = Map([])
  for pair in params {
    lookup[pair.0] = pair.1
  }
  let sb = StringBuilder()
  let bound : Array[@schema.SqlValue] = []
  let len = sql.length()
  let mut i = 0
  let mut in_single_quote = false
  let mut in_double_quote = false
  let mut in_backtick = false
  let mut dollar_tag : String? = None
  let mut in_line_comment = false
  let mut block_comment_depth = 0
  let bracket_paren_depths : Array[Int32] = []
  let mut prev_char = 0
  let mut prev_non_ws = 0
  let mut cur_word_start : Int32 = -1
  let mut last_word = ""
  while i < len {
    let ch = sql.code_unit_at(i).to_int()
    if in_line_comment {
      i = write_named_sql_code_unit(sb, sql, i, len)
      if ch == 10 {
        in_line_comment = false
        prev_char = 10
      }
      continue
    }
    if block_comment_depth > 0 {
      if dialect == @dialect.DialectKind::Postgres &&
        ch == 47 &&
        i + 1 < len &&
        sql.code_unit_at(i + 1).to_int() == 42 {
        sb.write_string("/*")
        block_comment_depth = block_comment_depth + 1
        i = i + 2
      } else if ch == 42 &&
        i + 1 < len &&
        sql.code_unit_at(i + 1).to_int() == 47 {
        sb.write_string("*/")
        block_comment_depth = block_comment_depth - 1
        if block_comment_depth == 0 {
          prev_char = 32
        }
        i = i + 2
      } else {
        i = write_named_sql_code_unit(sb, sql, i, len)
      }
      continue
    }
    match dollar_tag {
      Some(tag) => {
        if ch == 36 && matches_slice_at(sql, i, tag) {
          sb.write_string(tag)
          i = i + tag.length()
          dollar_tag = None
          prev_char = 36
          prev_non_ws = 36
          last_word = ""
        } else {
          i = write_named_sql_code_unit(sb, sql, i, len)
        }
        continue
      }
      None => ()
    }
    if in_single_quote {
      if dialect == @dialect.DialectKind::MySql && ch == 92 && i + 1 < len {
        sb.write_char('\\')
        i = write_named_sql_code_unit(sb, sql, i + 1, len)
      } else if ch == 39 {
        sb.write_char('\'')
        if i + 1 < len && sql.code_unit_at(i + 1).to_int() == 39 {
          sb.write_char('\'')
          i = i + 2
        } else {
          in_single_quote = false
          prev_char = 39
          prev_non_ws = 39
          last_word = ""
          i = i + 1
        }
      } else {
        i = write_named_sql_code_unit(sb, sql, i, len)
      }
      continue
    }
    if in_double_quote {
      if dialect == @dialect.DialectKind::MySql && ch == 92 && i + 1 < len {
        sb.write_char('\\')
        i = write_named_sql_code_unit(sb, sql, i + 1, len)
      } else if ch == 34 {
        sb.write_char('"')
        if i + 1 < len && sql.code_unit_at(i + 1).to_int() == 34 {
          sb.write_char('"')
          i = i + 2
        } else {
          in_double_quote = false
          prev_char = 34
          prev_non_ws = 34
          last_word = ""
          i = i + 1
        }
      } else {
        i = write_named_sql_code_unit(sb, sql, i, len)
      }
      continue
    }
    if in_backtick {
      if ch == 96 {
        sb.write_char('`')
        if i + 1 < len && sql.code_unit_at(i + 1).to_int() == 96 {
          sb.write_char('`')
          i = i + 2
        } else {
          in_backtick = false
          prev_char = 96
          prev_non_ws = 96
          last_word = ""
          i = i + 1
        }
      } else {
        i = write_named_sql_code_unit(sb, sql, i, len)
      }
      continue
    }
    // Flush current ASCII word token if this character terminates it
    if cur_word_start >= 0 && !is_ident_cont(ch) {
      last_word = sql[cur_word_start:i].to_upper().to_owned()
      cur_word_start = -1
    }
    if ch == 39 {
      in_single_quote = true
      sb.write_char('\'')
      i = i + 1
      continue
    }
    if ch == 34 {
      in_double_quote = true
      sb.write_char('"')
      i = i + 1
      continue
    }
    if ch == 96 {
      in_backtick = true
      sb.write_char('`')
      i = i + 1
      continue
    }
    if dialect == @dialect.DialectKind::Postgres &&
      ch == 36 &&
      !is_ident_cont(prev_char) &&
      prev_char != 36 {
      match parse_dollar_quote_tag(sql, i, len) {
        Some(tag) => {
          dollar_tag = Some(tag)
          sb.write_string(tag)
          i = i + tag.length()
          continue
        }
        None => ()
      }
    }
    if ch == 45 && i + 1 < len && sql.code_unit_at(i + 1).to_int() == 45 {
      in_line_comment = true
      sb.write_string("--")
      i = i + 2
      continue
    }
    if dialect == @dialect.DialectKind::MySql && ch == 35 {
      in_line_comment = true
      sb.write_char('#')
      i = i + 1
      continue
    }
    if ch == 47 && i + 1 < len && sql.code_unit_at(i + 1).to_int() == 42 {
      block_comment_depth = 1
      sb.write_string("/*")
      i = i + 2
      continue
    }
    if ch == 91 {
      bracket_paren_depths.push(0)
    } else if ch == 93 && !bracket_paren_depths.is_empty() {
      ignore(bracket_paren_depths.pop())
    } else if ch == 40 && !bracket_paren_depths.is_empty() {
      let top = bracket_paren_depths.length() - 1
      bracket_paren_depths[top] = bracket_paren_depths[top] + 1
    } else if ch == 41 && !bracket_paren_depths.is_empty() {
      let top = bracket_paren_depths.length() - 1
      if bracket_paren_depths[top] > 0 {
        bracket_paren_depths[top] = bracket_paren_depths[top] - 1
      }
    }
    if ch == 58 {
      // Skip Postgres :: cast operator
      if i + 1 < len && sql.code_unit_at(i + 1).to_int() == 58 {
        sb.write_string("::")
        prev_char = 58
        prev_non_ws = 58
        last_word = ""
        i = i + 2
        continue
      }
      // Skip PG array slice separator `arr[1:end_idx]`, `arr[start:end_idx]`, or `arr[1 :end_idx]`
      // while allowing named params inside nested `(...)` or after SQL keywords (`THEN`, `ELSE`, `LIKE`, `NOT`, etc.).
      let in_direct_bracket = dialect == @dialect.DialectKind::Postgres &&
        !bracket_paren_depths.is_empty() &&
        bracket_paren_depths[bracket_paren_depths.length() - 1] == 0
      let is_array_slice_after_expr = is_expr_end_char(prev_char) ||
        (
          in_direct_bracket &&
          is_expr_end_char(prev_non_ws) &&
          !is_sql_expr_keyword(last_word)
        )
      if !is_array_slice_after_expr &&
        i + 1 < len &&
        is_ident_start(sql.code_unit_at(i + 1).to_int()) {
        let mut j = i + 1
        while j < len && is_ident_cont(sql.code_unit_at(j).to_int()) {
          j = j + 1
        }
        let name = sql[i + 1:j].to_owned()
        match lookup.get(name) {
          Some(val) => {
            bound.push(val)
            match dialect {
              @dialect.DialectKind::Postgres => {
                let idx = bound.length()
                sb.write_string("$\{idx}")
              }
              @dialect.DialectKind::Sqlite | @dialect.DialectKind::MySql =>
                sb.write_char('?')
            }
            prev_char = 120
            prev_non_ws = 120
            last_word = ""
            i = j
            continue
          }
          None =>
            if in_direct_bracket && prev_non_ws == 91 {
              // Leading PG array slice `arr[:end_idx]` when `end_idx` is a SQL identifier, not a bound parameter
              sb.write_char(':')
              prev_char = 58
              prev_non_ws = 58
              last_word = ""
              i = i + 1
              continue
            } else {
              raise @codec.DataError::BackendError(
                code="MISSING_SQL_PARAM",
                message="missing named SQL parameter ':\{name}'",
              )
            }
        }
      }
    }
    if cur_word_start < 0 && is_ident_cont(ch) {
      cur_word_start = i
    } else if !is_ascii_ws(ch) && !is_ident_cont(ch) {
      last_word = ""
    }
    let next_i = write_named_sql_code_unit(sb, sql, i, len)
    prev_char = ch
    if !is_ascii_ws(ch) {
      prev_non_ws = ch
    }
    i = next_i
  }
  { sql: sb.to_string(), params: bound, }
}

///|
/// 轨道 C：sqlc 风格参数化原生 SQL 查询（支持 :name 命名参数安全展开）。
///
/// **WARNING**：`raw_query` 直接执行原生 SQL，**不会经过 `QueryHook`**（包括
/// `SoftDeleteHook`、`TenantHook`、`AuditHook` 与 `BlockAttackHook`）。
/// 如需自动应用软删除、多租户隔离、审计字段或防全表写保护，请优先使用
/// `Db::find_all` / `find_one` / `find_page` 配合 `orm/ast` 查询 DSL。
#callsite(autofill(loc))
pub async fn[E : @driver.SqlExecutor, T : @schema.FromRow] raw_query(
  exec : E,
  sql : String,
  params~ : Array[(String, @schema.SqlValue)] = [],
  loc~ : SourceLoc,
) -> Array[T] raise @codec.DataError {
  let compiled = expand_named_sql(exec.dialect(), sql, params)
  let rows = exec.exec_query_rows(compiled.sql, compiled.params, loc)
  let out : Array[T] = []
  for r in rows {
    out.push(@schema.FromRow::from_row(r))
  }
  out
}

///|
/// 轨道 C：参数化原生 SQL 变更执行。
///
/// **WARNING**：`raw_exec` 直接执行原生 SQL，**不会经过 `QueryHook`**（包括
/// `SoftDeleteHook`、`TenantHook`、`AuditHook` 与 `BlockAttackHook`）。
/// 如需自动应用软删除、多租户隔离、审计字段或防全表写保护，请优先使用
/// `Db::insert` / `update` / `delete` 配合 `orm/ast` 查询 DSL。
#callsite(autofill(loc))
pub async fn[E : @driver.SqlExecutor] raw_exec(
  exec : E,
  sql : String,
  params~ : Array[(String, @schema.SqlValue)] = [],
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let compiled = expand_named_sql(exec.dialect(), sql, params)
  exec.exec_mutate(compiled.sql, compiled.params, loc)
}
