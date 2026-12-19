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
  skip_audit : Bool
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
  skip_audit~ : Bool = false,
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
    skip_audit,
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
/// Returns a lightweight `Db` view with `skip_audit = true` on its default `QueryContext`
/// so `AuditHook` skips injecting `created_at`/`updated_at`/`created_by`/`updated_by`.
pub fn Db::without_audit(self : Db) -> Db {
  { ..self, default_ctx: { ..self.default_ctx, skip_audit: true, }, }
}

///|
/// Returns a lightweight `Db` view with all `QueryHook`s bypassed.
pub fn Db::without_hooks(self : Db) -> Db {
  { ..self, hooks: [], }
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
