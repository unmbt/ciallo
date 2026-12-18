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
