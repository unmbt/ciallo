///|
/// 防全表更新/删除保护拦截器（拦截缺少 WHERE 或恒真条件如 `1 = 1` 的危险写操作）
pub struct BlockAttackHook {}

///|
pub fn BlockAttackHook::BlockAttackHook() -> BlockAttackHook {
  BlockAttackHook::{ }
}

///|
fn write_tautology_code_unit(
  sb : StringBuilder,
  sql : String,
  i : Int32,
  len : Int32,
) -> Int32 {
  let cu = sql.code_unit_at(i).to_int()
  if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
    let low = sql.code_unit_at(i + 1).to_int()
    if low >= 0xDC00 && low <= 0xDFFF {
      let cp = 0x10000 + ((cu - 0xD800) << 10) + (low - 0xDC00)
      sb.write_char(cp.unsafe_to_char())
      return i + 2
    }
  }
  sb.write_char(cu.unsafe_to_char())
  i + 1
}

///|
fn is_ident_or_digit_cu(cu : UInt16) -> Bool {
  (cu >= 'a' && cu <= 'z') ||
  (cu >= 'A' && cu <= 'Z') ||
  (cu >= '0' && cu <= '9') ||
  cu == '_' ||
  cu == '$' ||
  cu >= 0x80
}

///|
fn strip_sql_comments_for_tautology(sql : String, mysql_esc : Bool) -> String {
  let len = sql.length()
  let sb = StringBuilder(capacity=len)
  let mut i = 0
  let mut in_single = false
  let mut in_double = false
  let mut in_backtick = false
  let mut exec_comment_depth = 0
  while i < len {
    let cu = sql.code_unit_at(i)
    let next_cu : UInt16? = if i + 1 < len {
      Some(sql.code_unit_at(i + 1))
    } else {
      None
    }
    if in_single {
      if mysql_esc && cu == '\\' && i + 1 < len {
        sb.write_char('\\')
        i = write_tautology_code_unit(sb, sql, i + 1, len)
      } else if cu == '\'' && next_cu == Some('\'') {
        sb.write_string("''")
        i += 2
      } else if cu == '\'' {
        sb.write_char('\'')
        in_single = false
        i += 1
      } else {
        i = write_tautology_code_unit(sb, sql, i, len)
      }
    } else if in_double {
      if mysql_esc && cu == '\\' && i + 1 < len {
        sb.write_char('\\')
        i = write_tautology_code_unit(sb, sql, i + 1, len)
      } else if cu == '"' && next_cu == Some('"') {
        sb.write_string("\"\"")
        i += 2
      } else if cu == '"' {
        sb.write_char('"')
        in_double = false
        i += 1
      } else {
        i = write_tautology_code_unit(sb, sql, i, len)
      }
    } else if in_backtick {
      if cu == '`' && next_cu == Some('`') {
        sb.write_string("``")
        i += 2
      } else if cu == '`' {
        sb.write_char('`')
        in_backtick = false
        i += 1
      } else {
        i = write_tautology_code_unit(sb, sql, i, len)
      }
    } else if cu == '\'' {
      in_single = true
      sb.write_char('\'')
      i += 1
    } else if cu == '"' {
      in_double = true
      sb.write_char('"')
      i += 1
    } else if cu == '`' {
      in_backtick = true
      sb.write_char('`')
      i += 1
    } else if (cu == '-' && next_cu == Some('-')) || (mysql_esc && cu == '#') {
      i += if cu == '#' { 1 } else { 2 }
      while i < len && sql.code_unit_at(i) != '\n' {
        i += 1
      }
      sb.write_char(' ')
    } else if cu == '/' && next_cu == Some('*') {
      if mysql_esc && i + 2 < len && sql.code_unit_at(i + 2) == '!' {
        // MySQL executable comment `/*!50000 ... */`: unwrap its SQL body.
        // Only consume a version prefix when 5-6 consecutive digits follow `/*!` (never `/*!1=1*/`).
        sb.write_char(' ')
        i += 3
        let mut d_end = i
        while d_end < len && d_end - i < 6 {
          let d = sql.code_unit_at(d_end)
          if d >= '0' && d <= '9' {
            d_end += 1
          } else {
            break
          }
        }
        if d_end - i >= 5 {
          i = d_end
        }
        sb.write_char(' ')
        exec_comment_depth += 1
      } else if !mysql_esc {
        // PostgreSQL supports nested `/* /* ... */ ... */` block comments
        let mut depth = 1
        i += 2
        while i < len && depth > 0 {
          if i + 1 < len &&
            sql.code_unit_at(i) == '/' &&
            sql.code_unit_at(i + 1) == '*' {
            depth += 1
            i += 2
          } else if i + 1 < len &&
            sql.code_unit_at(i) == '*' &&
            sql.code_unit_at(i + 1) == '/' {
            depth -= 1
            i += 2
          } else {
            i += 1
          }
        }
        sb.write_char(' ')
      } else {
        i += 2
        while i + 1 < len &&
              !(sql.code_unit_at(i) == '*' && sql.code_unit_at(i + 1) == '/') {
          i += 1
        }
        i = if i + 1 < len { i + 2 } else { len }
        sb.write_char(' ')
      }
    } else if exec_comment_depth > 0 && cu == '*' && next_cu == Some('/') {
      exec_comment_depth -= 1
      sb.write_char(' ')
      i += 2
    } else {
      i = write_tautology_code_unit(sb, sql, i, len)
    }
  }
  sb.to_string()
}

///|
fn strip_outer_parens(raw : String, mysql_esc : Bool) -> String {
  let mut s = raw.trim().to_owned()
  while s.length() >= 2 && s.has_prefix("(") && s.has_suffix(")") {
    let mut depth = 0
    let mut wraps_all = true
    let mut in_single = false
    let mut in_double = false
    let mut in_backtick = false
    let len = s.length()
    let mut i = 0
    while i < len {
      let cu = s.code_unit_at(i)
      if in_single {
        if mysql_esc && cu == '\\' && i + 1 < len {
          i += 2
          continue
        }
        if cu == '\'' {
          if i + 1 < len && s.code_unit_at(i + 1) == '\'' {
            i += 2
            continue
          }
          in_single = false
        }
        i += 1
      } else if in_double {
        if mysql_esc && cu == '\\' && i + 1 < len {
          i += 2
          continue
        }
        if cu == '"' {
          if i + 1 < len && s.code_unit_at(i + 1) == '"' {
            i += 2
            continue
          }
          in_double = false
        }
        i += 1
      } else if in_backtick {
        if cu == '`' {
          if i + 1 < len && s.code_unit_at(i + 1) == '`' {
            i += 2
            continue
          }
          in_backtick = false
        }
        i += 1
      } else if cu == '\'' {
        in_single = true
        i += 1
      } else if cu == '"' {
        in_double = true
        i += 1
      } else if cu == '`' {
        in_backtick = true
        i += 1
      } else if cu == '(' {
        depth += 1
        i += 1
      } else if cu == ')' {
        depth -= 1
        if depth == 0 && i < len - 1 {
          wraps_all = false
          break
        }
        i += 1
      } else {
        i += 1
      }
    }
    if wraps_all && depth == 0 && !in_single && !in_double && !in_backtick {
      s = s[1:len - 1].trim().to_owned()
    } else {
      break
    }
  }
  s
}

///|
fn split_top_level_or(sql : String, mysql_esc : Bool) -> Array[String] {
  let out : Array[String] = []
  let len = sql.length()
  let mut depth = 0
  let mut in_single = false
  let mut in_double = false
  let mut in_backtick = false
  let mut start = 0
  let mut i = 0
  while i < len {
    let cu = sql.code_unit_at(i)
    if in_single {
      if mysql_esc && cu == '\\' && i + 1 < len {
        i += 2
      } else if cu == '\'' {
        if i + 1 < len && sql.code_unit_at(i + 1) == '\'' {
          i += 2
        } else {
          in_single = false
          i += 1
        }
      } else {
        i += 1
      }
    } else if in_double {
      if mysql_esc && cu == '\\' && i + 1 < len {
        i += 2
      } else if cu == '"' {
        if i + 1 < len && sql.code_unit_at(i + 1) == '"' {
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
        if i + 1 < len && sql.code_unit_at(i + 1) == '`' {
          i += 2
        } else {
          in_backtick = false
          i += 1
        }
      } else {
        i += 1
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
    } else if cu == '(' {
      depth += 1
      i += 1
    } else if cu == ')' {
      if depth > 0 {
        depth -= 1
      }
      i += 1
    } else if depth == 0 && i + 2 <= len {
      let c0 = sql.code_unit_at(i)
      let c1 = sql.code_unit_at(i + 1)
      let is_or = (c0 == 'o' || c0 == 'O') && (c1 == 'r' || c1 == 'R')
      let prev_ok = i == 0 || !is_ident_or_digit_cu(sql.code_unit_at(i - 1))
      let next_ok = i + 2 == len ||
        !is_ident_or_digit_cu(sql.code_unit_at(i + 2))
      if is_or && prev_ok && next_ok {
        out.push(sql[start:i].trim().to_owned())
        start = i + 2
        i += 2
      } else {
        i += 1
      }
    } else {
      i += 1
    }
  }
  out.push(sql[start:len].trim().to_owned())
  out
}

///|
/// Strips whitespace and lowercases SQL outside `'...'`, `"..."`, and `` `...` `` quotes
/// while preserving exact characters (including spaces and case) inside quotes.
fn compact_sql_preserve_quotes(s : String, mysql_esc : Bool) -> String {
  let sb = StringBuilder()
  let chars = s.to_array()
  let len = chars.length()
  let mut in_single = false
  let mut in_double = false
  let mut in_backtick = false
  let mut i = 0
  while i < len {
    let ch = chars[i]
    if in_single {
      if mysql_esc && ch == '\\' && i + 1 < len {
        sb.write_char('\\')
        sb.write_char(chars[i + 1])
        i += 2
        continue
      }
      sb.write_char(ch)
      if ch == '\'' {
        if i + 1 < len && chars[i + 1] == '\'' {
          sb.write_char('\'')
          i += 2
          continue
        }
        in_single = false
      }
      i += 1
    } else if in_double {
      if mysql_esc && ch == '\\' && i + 1 < len {
        sb.write_char('\\')
        sb.write_char(chars[i + 1])
        i += 2
        continue
      }
      sb.write_char(ch)
      if ch == '"' {
        if i + 1 < len && chars[i + 1] == '"' {
          sb.write_char('"')
          i += 2
          continue
        }
        in_double = false
      }
      i += 1
    } else if in_backtick {
      sb.write_char(ch)
      if ch == '`' {
        if i + 1 < len && chars[i + 1] == '`' {
          sb.write_char('`')
          i += 2
          continue
        }
        in_backtick = false
      }
      i += 1
    } else if ch == '\'' {
      in_single = true
      sb.write_char('\'')
      i += 1
    } else if ch == '"' {
      in_double = true
      sb.write_char('"')
      i += 1
    } else if ch == '`' {
      in_backtick = true
      sb.write_char('`')
      i += 1
    } else if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {
      i += 1
    } else if ch >= 'A' && ch <= 'Z' {
      sb.write_char((ch.to_int() + 32).unsafe_to_char())
      i += 1
    } else {
      sb.write_char(ch)
      i += 1
    }
  }
  sb.to_string()
}

///|
/// Finds the first comparison operator (`<>`, `!=`, `<=`, `>=`, `<`, `>`, `=`) outside quotes.
fn find_top_level_cmp_op(
  s : String,
  mysql_esc : Bool,
) -> (Int32, @ast.BinaryOp, Int32)? {
  let len = s.length()
  let mut in_single = false
  let mut in_double = false
  let mut in_backtick = false
  let mut i = 0
  while i < len {
    let cu = s.code_unit_at(i)
    if in_single {
      if mysql_esc && cu == '\\' && i + 1 < len {
        i += 2
        continue
      }
      if cu == '\'' {
        if i + 1 < len && s.code_unit_at(i + 1) == '\'' {
          i += 2
          continue
        }
        in_single = false
      }
      i += 1
    } else if in_double {
      if mysql_esc && cu == '\\' && i + 1 < len {
        i += 2
        continue
      }
      if cu == '"' {
        if i + 1 < len && s.code_unit_at(i + 1) == '"' {
          i += 2
          continue
        }
        in_double = false
      }
      i += 1
    } else if in_backtick {
      if cu == '`' {
        if i + 1 < len && s.code_unit_at(i + 1) == '`' {
          i += 2
          continue
        }
        in_backtick = false
      }
      i += 1
    } else if cu == '\'' {
      in_single = true
      i += 1
    } else if cu == '"' {
      in_double = true
      i += 1
    } else if cu == '`' {
      in_backtick = true
      i += 1
    } else if cu == '<' &&
      i + 2 < len &&
      s.code_unit_at(i + 1) == '=' &&
      s.code_unit_at(i + 2) == '>' {
      return Some((i, @ast.BinaryOp::Eq, 3))
    } else if cu == '<' && i + 1 < len && s.code_unit_at(i + 1) == '>' {
      return Some((i, @ast.BinaryOp::Ne, 2))
    } else if cu == '!' && i + 1 < len && s.code_unit_at(i + 1) == '=' {
      return Some((i, @ast.BinaryOp::Ne, 2))
    } else if cu == '<' && i + 1 < len && s.code_unit_at(i + 1) == '=' {
      return Some((i, @ast.BinaryOp::Lte, 2))
    } else if cu == '>' && i + 1 < len && s.code_unit_at(i + 1) == '=' {
      return Some((i, @ast.BinaryOp::Gte, 2))
    } else if cu == '<' {
      return Some((i, @ast.BinaryOp::Lt, 1))
    } else if cu == '>' {
      return Some((i, @ast.BinaryOp::Gt, 1))
    } else if cu == '=' {
      return Some((i, @ast.BinaryOp::Eq, 1))
    } else {
      i += 1
    }
  }
  None
}

///|
fn parse_raw_literal(raw : String, mysql_esc : Bool) -> @schema.SqlValue? {
  let s = strip_outer_parens(raw, mysql_esc)
  if s.is_empty() {
    return None
  }
  if s.length() >= 2 && s.has_prefix("'") && s.has_suffix("'") {
    let chars = s.to_array()
    let end = chars.length() - 1
    let sb = StringBuilder()
    let mut i = 1
    while i < end {
      let ch = chars[i]
      if mysql_esc && ch == '\\' {
        if i + 1 < end {
          let next_ch = chars[i + 1]
          match next_ch {
            '0' => sb.write_char('\u0000')
            'b' => sb.write_char('\b')
            'n' => sb.write_char('\n')
            'r' => sb.write_char('\r')
            't' => sb.write_char('\t')
            'Z' => sb.write_char('\u001a')
            '%' | '_' => {
              sb.write_char('\\')
              sb.write_char(next_ch)
            }
            _ => sb.write_char(next_ch)
          }
          i += 2
          continue
        } else {
          return None
        }
      }
      if ch == '\'' {
        if i + 1 < end && chars[i + 1] == '\'' {
          sb.write_char('\'')
          i += 2
        } else {
          return None
        }
      } else {
        sb.write_char(ch)
        i += 1
      }
    }
    return Some(@schema.SqlValue::Text(sb.to_string()))
  }
  let mut idx = 0
  if (s.code_unit_at(0) == '-' || s.code_unit_at(0) == '+') && s.length() > 1 {
    idx = 1
  }
  for i in idx..<s.length() {
    let cu = s.code_unit_at(i)
    if cu < '0' || cu > '9' {
      return None
    }
  }
  try {
    let v = @string.parse_int64(s)
    Some(@schema.SqlValue::Int64(v))
  } catch {
    _ => None
  }
}

///|
fn strip_leading_not(clean : String) -> String? {
  if clean.length() <= 3 {
    return None
  }
  let c0 = clean.code_unit_at(0)
  let c1 = clean.code_unit_at(1)
  let c2 = clean.code_unit_at(2)
  let is_not = (c0 == 'n' || c0 == 'N') &&
    (c1 == 'o' || c1 == 'O') &&
    (c2 == 't' || c2 == 'T')
  if is_not && !is_ident_or_digit_cu(clean.code_unit_at(3)) {
    Some(clean[3:].trim().to_owned())
  } else {
    None
  }
}

///|
fn is_raw_contradiction_clause_mode(raw : String, mysql_esc : Bool) -> Bool {
  let clean = strip_outer_parens(
    strip_sql_comments_for_tautology(raw, mysql_esc),
    mysql_esc,
  )
  let parts = split_top_level_or(clean, mysql_esc)
  if parts.length() > 1 {
    return parts.iter().all(p => is_raw_contradiction_clause_mode(p, mysql_esc))
  }
  match strip_leading_not(clean) {
    Some(rest) => return is_raw_tautology_clause_mode(rest, mysql_esc)
    None => ()
  }
  let compact = compact_sql_preserve_quotes(clean, mysql_esc)
  if compact == "false" {
    return true
  }
  match find_top_level_cmp_op(compact, mysql_esc) {
    Some((idx, op, op_len)) => {
      let lhs = compact[:idx].to_owned()
      let rhs = compact[idx + op_len:].to_owned()
      match
        (parse_raw_literal(lhs, mysql_esc), parse_raw_literal(rhs, mysql_esc)) {
        (Some(a), Some(b)) => return eval_const_cmp(a, op, b) == Some(false)
        _ => ()
      }
    }
    None => ()
  }
  false
}

///|
fn is_raw_tautology_clause_mode(raw : String, mysql_esc : Bool) -> Bool {
  let clean = strip_outer_parens(
    strip_sql_comments_for_tautology(raw, mysql_esc),
    mysql_esc,
  )
  let parts = split_top_level_or(clean, mysql_esc)
  if parts.length() > 1 {
    return parts.iter().any(p => is_raw_tautology_clause_mode(p, mysql_esc))
  }
  match strip_leading_not(clean) {
    Some(rest) => return is_raw_contradiction_clause_mode(rest, mysql_esc)
    None => ()
  }
  let compact = compact_sql_preserve_quotes(clean, mysql_esc)
  if compact == "true" {
    return true
  }
  // Check typed literal comparisons outside quotes (supports <=>, =, <>, !=, <, <=, >, >=)
  match find_top_level_cmp_op(compact, mysql_esc) {
    Some((idx, op, op_len)) => {
      let lhs = compact[:idx].to_owned()
      let rhs = compact[idx + op_len:].to_owned()
      match
        (parse_raw_literal(lhs, mysql_esc), parse_raw_literal(rhs, mysql_esc)) {
        (Some(a), Some(b)) => return eval_const_cmp(a, op, b) == Some(true)
        _ => ()
      }
    }
    None => ()
  }
  false
}

///|
fn is_raw_tautology_clause(raw : String) -> Bool {
  is_raw_tautology_clause_mode(raw, false) ||
  is_raw_tautology_clause_mode(raw, true)
}

///|
fn eval_const_cmp(
  a : @schema.SqlValue,
  op : @ast.BinaryOp,
  b : @schema.SqlValue,
) -> Bool? {
  let exact_i64_double_limit = 9007199254740992L
  match (a, b) {
    (@schema.SqlValue::Null, _) | (_, @schema.SqlValue::Null) => None
    _ =>
      match op {
        @ast.BinaryOp::Eq | @ast.BinaryOp::Ne => {
          let eq_opt : Bool? = match (a, b) {
            (@schema.SqlValue::Int32(x), @schema.SqlValue::Int32(y)) =>
              Some(x == y)
            (@schema.SqlValue::Int64(x), @schema.SqlValue::Int64(y)) =>
              Some(x == y)
            (@schema.SqlValue::Int32(x), @schema.SqlValue::Int64(y)) =>
              Some(x.to_int64() == y)
            (@schema.SqlValue::Int64(x), @schema.SqlValue::Int32(y)) =>
              Some(x == y.to_int64())
            (@schema.SqlValue::Double(x), @schema.SqlValue::Double(y)) =>
              if x.is_nan() || y.is_nan() {
                None
              } else {
                Some(x == y)
              }
            (@schema.SqlValue::Int32(x), @schema.SqlValue::Double(y)) =>
              if y.is_nan() {
                None
              } else {
                Some(x.to_double() == y)
              }
            (@schema.SqlValue::Double(x), @schema.SqlValue::Int32(y)) =>
              if x.is_nan() {
                None
              } else {
                Some(x == y.to_double())
              }
            (@schema.SqlValue::Int64(x), @schema.SqlValue::Double(y)) =>
              if y.is_nan() ||
                x < -exact_i64_double_limit ||
                x > exact_i64_double_limit {
                None
              } else {
                Some(x.to_double() == y)
              }
            (@schema.SqlValue::Double(x), @schema.SqlValue::Int64(y)) =>
              if x.is_nan() ||
                y < -exact_i64_double_limit ||
                y > exact_i64_double_limit {
                None
              } else {
                Some(x == y.to_double())
              }
            (@schema.SqlValue::Bool(x), @schema.SqlValue::Bool(y)) =>
              Some(x == y)
            (@schema.SqlValue::Text(x), @schema.SqlValue::Text(y)) =>
              Some(x == y)
            (@schema.SqlValue::Bytes(x), @schema.SqlValue::Bytes(y)) =>
              Some(x == y)
            (@schema.SqlValue::Json(x), @schema.SqlValue::Json(y)) =>
              Some(x == y)
            _ => None
          }
          match (op, eq_opt) {
            (@ast.BinaryOp::Eq, Some(v)) => Some(v)
            (@ast.BinaryOp::Ne, Some(v)) => Some(!v)
            _ => None
          }
        }
        @ast.BinaryOp::Lt
        | @ast.BinaryOp::Lte
        | @ast.BinaryOp::Gt
        | @ast.BinaryOp::Gte => {
          let ord : Int32? = match (a, b) {
            (@schema.SqlValue::Int32(x), @schema.SqlValue::Int32(y)) =>
              Some(x.compare(y))
            (@schema.SqlValue::Int64(x), @schema.SqlValue::Int64(y)) =>
              Some(x.compare(y))
            (@schema.SqlValue::Int32(x), @schema.SqlValue::Int64(y)) =>
              Some(x.to_int64().compare(y))
            (@schema.SqlValue::Int64(x), @schema.SqlValue::Int32(y)) =>
              Some(x.compare(y.to_int64()))
            (@schema.SqlValue::Double(x), @schema.SqlValue::Double(y)) =>
              if x.is_nan() || y.is_nan() {
                None
              } else {
                Some(x.compare(y))
              }
            (@schema.SqlValue::Int32(x), @schema.SqlValue::Double(y)) =>
              if y.is_nan() {
                None
              } else {
                Some(x.to_double().compare(y))
              }
            (@schema.SqlValue::Double(x), @schema.SqlValue::Int32(y)) =>
              if x.is_nan() {
                None
              } else {
                Some(x.compare(y.to_double()))
              }
            (@schema.SqlValue::Int64(x), @schema.SqlValue::Double(y)) =>
              if y.is_nan() ||
                x < -exact_i64_double_limit ||
                x > exact_i64_double_limit {
                None
              } else {
                Some(x.to_double().compare(y))
              }
            (@schema.SqlValue::Double(x), @schema.SqlValue::Int64(y)) =>
              if x.is_nan() ||
                y < -exact_i64_double_limit ||
                y > exact_i64_double_limit {
                None
              } else {
                Some(x.compare(y.to_double()))
              }
            (@schema.SqlValue::Text(x), @schema.SqlValue::Text(y)) =>
              Some(x.compare(y))
            _ => None
          }
          match ord {
            Some(c) =>
              match op {
                @ast.BinaryOp::Lt => Some(c < 0)
                @ast.BinaryOp::Lte => Some(c <= 0)
                @ast.BinaryOp::Gt => Some(c > 0)
                @ast.BinaryOp::Gte => Some(c >= 0)
                _ => None
              }
            None => None
          }
        }
        _ => None
      }
  }
}

///|
fn is_contradiction_expr(expr : @ast.Expr) -> Bool {
  match expr {
    @ast.Expr::Param(@schema.SqlValue::Bool(false)) => true
    @ast.Expr::Or(items) =>
      if items.is_empty() {
        true
      } else {
        items.iter().all(item => is_contradiction_expr(item))
      }
    @ast.Expr::And(items) =>
      items.iter().any(item => is_contradiction_expr(item))
    @ast.Expr::Not(inner) => is_tautology_expr(inner)
    @ast.Expr::Binary(left=@ast.Expr::Param(a), op~, right=@ast.Expr::Param(b)) =>
      eval_const_cmp(a, op, b) == Some(false)
    @ast.Expr::InList(values~, negated=false, ..) => values.is_empty()
    @ast.Expr::Raw(sql~, params~) =>
      if !params.is_empty() {
        false
      } else {
        is_raw_contradiction_clause_mode(sql, false) ||
        is_raw_contradiction_clause_mode(sql, true)
      }
    _ => false
  }
}

///|
fn is_tautology_expr(expr : @ast.Expr) -> Bool {
  match expr {
    @ast.Expr::Param(@schema.SqlValue::Bool(true)) => true
    @ast.Expr::And(items) =>
      if items.is_empty() {
        true
      } else {
        items.iter().all(item => is_tautology_expr(item))
      }
    @ast.Expr::Or(items) => items.iter().any(item => is_tautology_expr(item))
    @ast.Expr::Not(inner) => is_contradiction_expr(inner)
    @ast.Expr::Binary(left=@ast.Expr::Param(a), op~, right=@ast.Expr::Param(b)) =>
      eval_const_cmp(a, op, b) == Some(true)
    @ast.Expr::Binary(
      left=@ast.Expr::Column(table=t1, name=n1),
      op=@ast.BinaryOp::Eq,
      right=@ast.Expr::Column(table=t2, name=n2),
    ) => t1 == t2 && n1 == n2
    @ast.Expr::InList(values~, negated=true, ..) => values.is_empty()
    @ast.Expr::Raw(sql~, ..) => is_raw_tautology_clause(sql)
    _ => false
  }
}

///|
pub impl QueryHook for BlockAttackHook with fn on_before_update(
  _self,
  ast,
  _ctx,
) -> @ast.UpdateAst raise @codec.DataError {
  match ast.where_clause {
    None =>
      raise @codec.DataError::QueryRejected(
        "full-table update blocked on table '\{ast.table}' (missing WHERE clause)",
      )
    Some(w) =>
      if is_tautology_expr(w) {
        raise @codec.DataError::QueryRejected(
          "full-table update blocked on table '\{ast.table}' (tautological WHERE clause)",
        )
      }
  }
  ast
}

///|
pub impl QueryHook for BlockAttackHook with fn on_before_delete(
  _self,
  ast,
  _ctx,
) -> DeleteRewrite raise @codec.DataError {
  match ast.where_clause {
    None =>
      raise @codec.DataError::QueryRejected(
        "full-table delete blocked on table '\{ast.table}' (missing WHERE clause)",
      )
    Some(w) =>
      if is_tautology_expr(w) {
        raise @codec.DataError::QueryRejected(
          "full-table delete blocked on table '\{ast.table}' (tautological WHERE clause)",
        )
      }
  }
  KeepDelete(ast)
}
