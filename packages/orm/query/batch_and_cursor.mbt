///|
/// Returns the maximum bind parameter count per statement for `dialect`:
/// - SQLite: 32,766 (`SQLITE_MAX_VARIABLE_NUMBER`)
/// - PostgreSQL / MySQL: 65,535
pub fn dialect_max_params(dialect : @dialect.DialectKind) -> Int32 {
  match dialect {
    @dialect.DialectKind::Sqlite => 32766
    @dialect.DialectKind::Postgres | @dialect.DialectKind::MySql => 65535
  }
}

///|
/// Computes the safe row batch size for multi-row `INSERT` given `col_count` and dialect parameter caps.
pub fn effective_insert_batch_size(
  dialect : @dialect.DialectKind,
  col_count : Int32,
  requested~ : Int32 = 500,
) -> Int32 {
  let req = if requested < 1 { 1 } else { requested }
  let cols = if col_count < 1 { 1 } else { col_count }
  let max_rows = dialect_max_params(dialect) / cols
  let cap = if max_rows < 1 { 1 } else { max_rows }
  if req < cap {
    req
  } else {
    cap
  }
}

///|
/// Splits `items` into contiguous chunks sized to fit within a driver's `max_bind_params`
/// statement limit after reserving `reserve` bind slots for other parameters in the same query.
/// Always enforces a minimum chunk size of `1` and returns `[]` for empty input.
pub fn[T] chunk_by_bind_limit(
  items : Array[T],
  max_bind_params~ : Int32,
  reserve~ : Int32 = 0,
) -> Array[Array[T]] {
  if items.is_empty() {
    return []
  }
  let eff_reserve = if reserve < 0 { 0 } else { reserve }
  let step = if max_bind_params <= 1 || eff_reserve >= max_bind_params {
    1
  } else {
    max_bind_params - eff_reserve
  }
  let total = items.length()
  let out : Array[Array[T]] = []
  let mut offset = 0
  while offset < total {
    let remaining = total - offset
    let take = if step < remaining { step } else { remaining }
    let end = offset + take
    let chunk : Array[T] = Array(capacity=take)
    for i in offset..<end {
      chunk.push(items[i])
    }
    out.push(chunk)
    offset = end
  }
  out
}

///|
/// Generates a comma-separated SQL placeholder list for `IN (...)` clauses across dialects:
/// - SQLite / MySQL: `"?, ?, ?"`
/// - PostgreSQL: `"$1, $2, $3"` (starting at `start_index`, clamped to `>= 1`)
/// Returns `""` when `count <= 0`.
pub fn sql_placeholders(
  count : Int32,
  dialect~ : @dialect.DialectKind = @dialect.DialectKind::Sqlite,
  start_index~ : Int32 = 1,
) -> String {
  if count <= 0 {
    return ""
  }
  let sb = StringBuilder()
  match dialect {
    @dialect.DialectKind::Postgres => {
      let base = (if start_index < 1 { 1 } else { start_index }).to_int64()
      for i in 0..<count {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_char('$')
        sb.write_string((base + i.to_int64()).to_string())
      }
    }
    @dialect.DialectKind::Sqlite | @dialect.DialectKind::MySql =>
      for i in 0..<count {
        if i > 0 {
          sb.write_string(", ")
        }
        sb.write_char('?')
      }
  }
  sb.to_string()
}

///|
fn sanitize_named_param_prefix(prefix : String) -> String {
  if prefix.is_empty() {
    return "in_"
  }
  let sb = StringBuilder()
  let mut first = true
  for ch in prefix {
    let c = ch.to_int()
    let is_alpha = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || ch == '_'
    let is_digit = c >= 48 && c <= 57
    if first {
      if is_alpha {
        sb.write_char(ch)
      } else if is_digit {
        sb.write_string("in_")
        sb.write_char(ch)
      } else {
        sb.write_char('_')
      }
      first = false
    } else if is_alpha || is_digit {
      sb.write_char(ch)
    } else {
      sb.write_char('_')
    }
  }
  let out = sb.to_string()
  if out.is_empty() {
    "in_"
  } else {
    out
  }
}

///|
/// Converts a typed array of values implementing `ToSqlValue` into `Array[SqlValue]`.
pub fn[T : @schema.ToSqlValue] to_sql_values(
  values : Array[T],
) -> Array[@schema.SqlValue] {
  let out : Array[@schema.SqlValue] = Array(capacity=values.length())
  for v in values {
    out.push(@schema.ToSqlValue::to_sql_value(v))
  }
  out
}

///|
/// Expands a typed list of values into a named SQL `IN (...)` placeholder list and matching
/// named parameter array (`(":in_1, :in_2, ...", [("in_1", ...), ("in_2", ...)])`) ready for
/// `raw_query` / `raw_exec` / `expand_named_sql` across SQLite (`?`) and Postgres (`$N`).
/// Returns `("", [])` for empty input.
pub fn[T : @schema.ToSqlValue] named_in_params(
  prefix~ : String = "in_",
  values : Array[T],
  start_index~ : Int32 = 1,
) -> (String, Array[(String, @schema.SqlValue)]) {
  if values.is_empty() {
    return ("", [])
  }
  let safe_prefix = sanitize_named_param_prefix(prefix)
  let base = (if start_index < 1 { 1 } else { start_index }).to_int64()
  let sb = StringBuilder()
  let params : Array[(String, @schema.SqlValue)] = Array(
    capacity=values.length(),
  )
  for i in 0..<values.length() {
    if i > 0 {
      sb.write_string(", ")
    }
    let name = "\{safe_prefix}\{base + i.to_int64()}"
    sb.write_char(':')
    sb.write_string(name)
    params.push((name, @schema.ToSqlValue::to_sql_value(values[i])))
  }
  (sb.to_string(), params)
}

///|
/// Single-pass chunked `IN (...)` helper combining `chunk_by_bind_limit` and `named_in_params`
/// without allocating intermediate value chunks. Each returned tuple `(placeholders, params)`
/// fits within `max_bind_params - reserve` bind slots (minimum 1 per chunk).
pub fn[T : @schema.ToSqlValue] named_in_chunks(
  items : Array[T],
  max_bind_params~ : Int32,
  reserve~ : Int32 = 0,
  prefix~ : String = "in_",
  start_index~ : Int32 = 1,
) -> Array[(String, Array[(String, @schema.SqlValue)])] {
  if items.is_empty() {
    return []
  }
  let safe_prefix = sanitize_named_param_prefix(prefix)
  let base = (if start_index < 1 { 1 } else { start_index }).to_int64()
  let eff_reserve = if reserve < 0 { 0 } else { reserve }
  let step = if max_bind_params <= 1 || eff_reserve >= max_bind_params {
    1
  } else {
    max_bind_params - eff_reserve
  }
  let total = items.length()
  let out : Array[(String, Array[(String, @schema.SqlValue)])] = []
  let mut offset = 0
  while offset < total {
    let remaining = total - offset
    let take = if step < remaining { step } else { remaining }
    let sb = StringBuilder()
    let params : Array[(String, @schema.SqlValue)] = Array(capacity=take)
    for i in 0..<take {
      if i > 0 {
        sb.write_string(", ")
      }
      let name = "\{safe_prefix}\{base + i.to_int64()}"
      sb.write_char(':')
      sb.write_string(name)
      params.push((name, @schema.ToSqlValue::to_sql_value(items[offset + i])))
    }
    out.push((sb.to_string(), params))
    offset += take
  }
  out
}

///|
/// Batch multi-row `INSERT` / `UPSERT` (`ON CONFLICT`) executor working over any `SqlExecutor` (`Db` or `DbTx`).
/// Automatically splits rows into dialect-safe parameter chunks (SQLite 32,766 / PG 65,535).
#callsite(autofill(loc))
pub async fn[E : @driver.SqlExecutor] insert_many_exec(
  exec : E,
  table~ : String,
  columns~ : Array[String],
  rows~ : Array[Array[@schema.SqlValue]],
  batch_size~ : Int32 = 500,
  tenant_col? : String,
  on_conflict? : @ast.OnConflict,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  if rows.is_empty() {
    return @driver.ExecResult::ExecResult(rows_affected=0L)
  }
  if columns.is_empty() {
    raise @codec.DataError::DecodeFailed(
      field="columns",
      message="insert_many requires at least one column",
    )
  }
  for idx in 0..<rows.length() {
    if rows[idx].length() != columns.length() {
      raise @codec.DataError::DecodeFailed(
        field="rows",
        message="row \{idx} has \{rows[idx].length()} values, expected \{columns.length()}",
      )
    }
  }
  let eff_cols = columns.length() + (if tenant_col is Some(_) { 1 } else { 0 })
  let req_step = if batch_size < 1 { 1 } else { batch_size }
  let driver_cap = exec.max_bind_params() /
    (if eff_cols < 1 { 1 } else { eff_cols })
  let cap = if driver_cap < 1 { 1 } else { driver_cap }
  let step = if req_step < cap { req_step } else { cap }
  let mut total_affected = 0L
  let mut last_id : Int64? = None
  let total_rows = rows.length()
  let mut offset = 0
  while offset < total_rows {
    let end = if offset + step < total_rows {
      offset + step
    } else {
      total_rows
    }
    let chunk : Array[Array[@schema.SqlValue]] = Array(capacity=end - offset)
    for i in offset..<end {
      chunk.push(rows[i])
    }
    let ast = @ast.InsertAst::InsertAst(
      table~,
      columns~,
      values=chunk,
      tenant_col?,
      on_conflict?,
    )
    let res = exec.exec_insert_ast(ast, loc)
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
/// Builds an `@ast.OnConflict` clause from conflict columns, optional partial-index predicate,
/// and update columns (`update_cols=[]` -> `DO NOTHING`, non-empty -> `DO UPDATE SET col = EXCLUDED.col`).
pub fn build_on_conflict(
  conflict_cols : Array[String],
  update_cols~ : Array[String] = [],
  target_where? : @ast.Expr,
) -> @ast.OnConflict {
  let action = if update_cols.is_empty() {
    @ast.ConflictAction::DoNothing
  } else {
    @ast.ConflictAction::DoUpdate(set_columns=update_cols.copy())
  }
  { target_columns: conflict_cols.copy(), target_where, action, }
}

///|
#callsite(autofill(loc))
pub async fn Db::insert_many(
  self : Db,
  table~ : String,
  columns~ : Array[String],
  rows~ : Array[Array[@schema.SqlValue]],
  batch_size~ : Int32 = 500,
  tenant_col? : String,
  on_conflict? : @ast.OnConflict,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  insert_many_exec(
    self.with_context(eff_ctx),
    table~,
    columns~,
    rows~,
    batch_size~,
    tenant_col?,
    on_conflict?,
    loc~,
  )
}

///|
#callsite(autofill(loc))
pub async fn DbTx::insert_many(
  self : DbTx,
  table~ : String,
  columns~ : Array[String],
  rows~ : Array[Array[@schema.SqlValue]],
  batch_size~ : Int32 = 500,
  tenant_col? : String,
  on_conflict? : @ast.OnConflict,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  insert_many_exec(
    self.with_context(eff_ctx),
    table~,
    columns~,
    rows~,
    batch_size~,
    tenant_col?,
    on_conflict?,
    loc~,
  )
}

///|
#callsite(autofill(loc))
pub async fn Db::upsert(
  self : Db,
  table~ : String,
  columns~ : Array[String],
  rows~ : Array[Array[@schema.SqlValue]],
  conflict_cols~ : Array[String],
  update_cols~ : Array[String] = [],
  batch_size~ : Int32 = 500,
  tenant_col? : String,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let on_conflict = build_on_conflict(conflict_cols, update_cols~)
  self.insert_many(
    table~,
    columns~,
    rows~,
    batch_size~,
    tenant_col?,
    on_conflict~,
    ctx?,
    loc~,
  )
}

///|
#callsite(autofill(loc))
pub async fn DbTx::upsert(
  self : DbTx,
  table~ : String,
  columns~ : Array[String],
  rows~ : Array[Array[@schema.SqlValue]],
  conflict_cols~ : Array[String],
  update_cols~ : Array[String] = [],
  batch_size~ : Int32 = 500,
  tenant_col? : String,
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @driver.ExecResult raise @codec.DataError {
  let on_conflict = build_on_conflict(conflict_cols, update_cols~)
  self.insert_many(
    table~,
    columns~,
    rows~,
    batch_size~,
    tenant_col?,
    on_conflict~,
    ctx?,
    loc~,
  )
}

// ======================== Composite Key Cursor Pagination ========================

///|
/// One column + sort direction in a composite keyset cursor (e.g. `(created_at DESC, id DESC)`).
#derive(Debug, Eq)
pub(all) struct CursorKeySpec {
  column : String
  dir : @ast.SortDir
}

///|
pub fn CursorKeySpec::CursorKeySpec(
  column~ : String,
  dir~ : @ast.SortDir = @ast.SortDir::Asc,
) -> CursorKeySpec {
  { column, dir, }
}

///|
fn sql_value_to_cursor_json(v : @schema.SqlValue) -> Json {
  match v {
    Null => Json::array([Json::string("n")])
    Bool(b) => Json::array([Json::string("b"), Json::boolean(b)])
    Int32(i) => Json::array([Json::string("i32"), Json::number(i.to_double())])
    Int64(i) => Json::array([Json::string("i64"), Json::string(i.to_string())])
    Double(d) => Json::array([Json::string("f64"), Json::number(d)])
    Text(s) => Json::array([Json::string("s"), Json::string(s)])
    Bytes(b) =>
      Json::array([
        Json::string("bin"),
        Json::string(@crypto.base64url_encode(b[:])),
      ])
    Json(j) => Json::array([Json::string("j"), j])
  }
}

///|
fn cursor_json_to_sql_value(
  j : Json,
) -> @schema.SqlValue raise @codec.DataError {
  match j {
    Array(arr) if !arr.is_empty() =>
      match arr[0] {
        String("n") => @schema.SqlValue::Null
        String("b") if arr.length() == 2 =>
          match arr[1] {
            True => @schema.SqlValue::Bool(true)
            False => @schema.SqlValue::Bool(false)
            _ =>
              raise @codec.DataError::DecodeFailed(
                field="cursor",
                message="invalid bool in composite cursor",
              )
          }
        String("i32") if arr.length() == 2 =>
          match arr[1] {
            Number(n, ..) => {
              if n.is_nan() ||
                n.is_inf() ||
                n < -2147483648.0 ||
                n > 2147483647.0 {
                raise @codec.DataError::DecodeFailed(
                  field="cursor",
                  message="i32 out of range in composite cursor",
                )
              }
              let i = n.to_int()
              if i.to_double() != n {
                raise @codec.DataError::DecodeFailed(
                  field="cursor",
                  message="non-integer i32 in composite cursor",
                )
              }
              @schema.SqlValue::Int32(i)
            }
            _ =>
              raise @codec.DataError::DecodeFailed(
                field="cursor",
                message="invalid i32 in composite cursor",
              )
          }
        String("i64") if arr.length() == 2 =>
          match arr[1] {
            String(s) => {
              let v = @string.parse_int64(s) catch {
                _ =>
                  raise @codec.DataError::DecodeFailed(
                    field="cursor",
                    message="invalid i64 in composite cursor",
                  )
              }
              @schema.SqlValue::Int64(v)
            }
            _ =>
              raise @codec.DataError::DecodeFailed(
                field="cursor",
                message="invalid i64 in composite cursor",
              )
          }
        String("f64") if arr.length() == 2 =>
          match arr[1] {
            Number(n, ..) if !n.is_nan() && !n.is_inf() =>
              @schema.SqlValue::Double(n)
            _ =>
              raise @codec.DataError::DecodeFailed(
                field="cursor",
                message="invalid f64 in composite cursor",
              )
          }
        String("s") if arr.length() == 2 =>
          match arr[1] {
            String(s) => @schema.SqlValue::Text(s)
            _ =>
              raise @codec.DataError::DecodeFailed(
                field="cursor",
                message="invalid text in composite cursor",
              )
          }
        String("bin") if arr.length() == 2 =>
          match arr[1] {
            String(s) => {
              let b = @crypto.base64url_decode(s[:]) catch {
                _ =>
                  raise @codec.DataError::DecodeFailed(
                    field="cursor",
                    message="invalid bytes in composite cursor",
                  )
              }
              @schema.SqlValue::Bytes(b)
            }
            _ =>
              raise @codec.DataError::DecodeFailed(
                field="cursor",
                message="invalid bytes in composite cursor",
              )
          }
        String("j") if arr.length() == 2 => @schema.SqlValue::Json(arr[1])
        _ =>
          raise @codec.DataError::DecodeFailed(
            field="cursor",
            message="unknown tag in composite cursor",
          )
      }
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="cursor",
        message="malformed composite cursor item",
      )
  }
}

///|
/// Encodes a tuple of typed `SqlValue` cursor keys into an opaque URL-safe Base64 token.
pub fn encode_composite_cursor(values : Array[@schema.SqlValue]) -> String {
  let payload = Json::array(values.map(sql_value_to_cursor_json)).stringify()
  @crypto.base64url_encode(@utf8.encode(payload)[:])
}

///|
/// Decodes an opaque composite cursor token produced by `encode_composite_cursor`.
pub fn decode_composite_cursor(
  cursor : StringView,
) -> Array[@schema.SqlValue] raise @codec.DataError {
  let raw = @crypto.base64url_decode(cursor) catch {
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="cursor",
        message="invalid base64url in composite cursor",
      )
  }
  let text = @utf8.decode(raw[:]) catch {
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="cursor",
        message="invalid UTF-8 in composite cursor",
      )
  }
  let parsed = @json.parse(text) catch {
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="cursor",
        message="invalid JSON in composite cursor",
      )
  }
  match parsed {
    Array(items) => {
      let out : Array[@schema.SqlValue] = Array(capacity=items.length())
      for item in items {
        out.push(cursor_json_to_sql_value(item))
      }
      out
    }
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="cursor",
        message="composite cursor must be a JSON array",
      )
  }
}

///|
/// Builds a dialect-portable lexicographic keyset `WHERE` predicate for multi-column cursors
/// supporting mixed `Asc` / `Desc` sort orders:
/// `(c0 > v0) OR (c0 = v0 AND c1 < v1) OR ...`
pub fn composite_keyset_where(
  table~ : String,
  keys~ : Array[CursorKeySpec],
  cursor_values~ : Array[@schema.SqlValue],
) -> @ast.Expr? raise @codec.DataError {
  if keys.is_empty() {
    return None
  }
  if keys.length() != cursor_values.length() {
    raise @codec.DataError::DecodeFailed(
      field="cursor",
      message="composite cursor length (\{cursor_values.length()}) does not match key count (\{keys.length()})",
    )
  }
  for idx in 0..<cursor_values.length() {
    match cursor_values[idx] {
      @schema.SqlValue::Null =>
        raise @codec.DataError::DecodeFailed(
          field="cursor",
          message="NULL value at key index \{idx} ('\{keys[idx].column}') is not supported in composite keyset cursors",
        )
      _ => ()
    }
  }
  let branches : Array[@ast.Expr] = []
  for i in 0..<keys.length() {
    let parts : Array[@ast.Expr] = []
    for j in 0..<i {
      parts.push(
        @ast.Expr::Binary(
          left=@ast.Expr::Column(table~, name=keys[j].column),
          op=@ast.BinaryOp::Eq,
          right=@ast.Expr::Param(cursor_values[j]),
        ),
      )
    }
    let cmp_op = match keys[i].dir {
      @ast.SortDir::Asc => @ast.BinaryOp::Gt
      @ast.SortDir::Desc => @ast.BinaryOp::Lt
    }
    parts.push(
      @ast.Expr::Binary(
        left=@ast.Expr::Column(table~, name=keys[i].column),
        op=cmp_op,
        right=@ast.Expr::Param(cursor_values[i]),
      ),
    )
    if parts.length() == 1 {
      branches.push(parts[0])
    } else {
      branches.push(@ast.Expr::And(parts))
    }
  }
  if branches.length() == 1 {
    Some(branches[0])
  } else {
    Some(@ast.Expr::Or(branches))
  }
}

///|
/// Executes composite-key keyset pagination over any `SqlExecutor` (`Db` or `DbTx`),
/// automatically applying `composite_keyset_where` + `ORDER BY` + `LIMIT + 1` lookahead.
#callsite(autofill(loc))
pub async fn[E : @driver.SqlExecutor, T : @schema.FromRow] find_composite_cursor_page_exec(
  exec : E,
  ast : @ast.SelectAst,
  keys~ : Array[CursorKeySpec],
  after_cursor? : String,
  limit~ : Int32 = 20,
  extract_cursor_values~ : (T) -> Array[@schema.SqlValue],
  loc~ : SourceLoc,
) -> @ciallo_schema.CursorPage[T] raise @codec.DataError {
  let eff_limit = if limit < 1 {
    1
  } else if limit > 2147483646 {
    2147483646
  } else {
    limit
  }
  let eff_table = match ast.from_alias {
    Some(a) => a
    None => ast.from_table
  }
  let keyset_cond : @ast.Expr? = match after_cursor {
    Some(tok) if !tok.is_empty() => {
      let vals = decode_composite_cursor(tok[:])
      composite_keyset_where(table=eff_table, keys~, cursor_values=vals)
    }
    _ => None
  }
  let merged_where : @ast.Expr? = match (ast.where_clause, keyset_cond) {
    (Some(w), Some(k)) => Some(w.and_(k))
    (Some(w), None) => Some(w)
    (None, Some(k)) => Some(k)
    (None, None) => None
  }
  // Always align ORDER BY with `keys` when non-empty so keyset WHERE and sort order cannot diverge
  let eff_order : Array[@ast.OrderBy] = if keys.is_empty() {
    ast.order_by
  } else {
    keys.map(k => @ast.OrderBy::{
      expr: @ast.Expr::Column(table=eff_table, name=k.column),
      dir: k.dir,
    })
  }
  let page_ast : @ast.SelectAst = {
    ..ast,
    where_clause: merged_where,
    order_by: eff_order,
    limit: Some(eff_limit + 1),
  }
  let rows = exec.exec_select_ast(page_ast, loc)
  let has_more = rows.length() > eff_limit
  let take = if has_more { eff_limit } else { rows.length() }
  let items : Array[T] = Array(capacity=take)
  for i in 0..<take {
    items.push(@schema.FromRow::from_row(rows[i]))
  }
  let next_cursor : String? = if has_more && !items.is_empty() {
    let vals = extract_cursor_values(items[items.length() - 1])
    Some(encode_composite_cursor(vals))
  } else {
    None
  }
  { items, next_cursor, has_more, }
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] Db::find_composite_cursor_page(
  self : Db,
  ast : @ast.SelectAst,
  keys~ : Array[CursorKeySpec],
  after_cursor? : String,
  limit~ : Int32 = 20,
  extract_cursor_values~ : (T) -> Array[@schema.SqlValue],
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @ciallo_schema.CursorPage[T] raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  find_composite_cursor_page_exec(
    self.with_context(eff_ctx),
    ast,
    keys~,
    after_cursor?,
    limit~,
    extract_cursor_values~,
    loc~,
  )
}

///|
#callsite(autofill(loc))
pub async fn[T : @schema.FromRow] DbTx::find_composite_cursor_page(
  self : DbTx,
  ast : @ast.SelectAst,
  keys~ : Array[CursorKeySpec],
  after_cursor? : String,
  limit~ : Int32 = 20,
  extract_cursor_values~ : (T) -> Array[@schema.SqlValue],
  ctx? : QueryContext,
  loc~ : SourceLoc,
) -> @ciallo_schema.CursorPage[T] raise @codec.DataError {
  let eff_ctx = ctx.unwrap_or(self.default_ctx)
  find_composite_cursor_page_exec(
    self.with_context(eff_ctx),
    ast,
    keys~,
    after_cursor?,
    limit~,
    extract_cursor_values~,
    loc~,
  )
}
