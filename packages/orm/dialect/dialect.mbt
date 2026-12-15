///|
#derive(Debug, Eq, Hash)
pub(all) enum DialectKind {
  Postgres
  MySql
  Sqlite
}

///|
/// 参数化 SQL 编译结果（所有动态值严格收集进 params，永不拼接原始值字符串）
#derive(Debug, Eq)
pub(all) struct CompiledSql {
  sql : String
  params : Array[@schema.SqlValue]
}

///|
priv struct Compiler {
  dialect : DialectKind
  buf : StringBuilder
  params : Array[@schema.SqlValue]
}

///|
fn Compiler::new(dialect : DialectKind) -> Compiler {
  { dialect, buf: StringBuilder(), params: [], }
}

///|
fn Compiler::write_ident(self : Compiler, ident : String) -> Unit {
  if ident == "*" {
    self.buf.write_char('*')
    return
  }
  match self.dialect {
    MySql => {
      self.buf.write_char('`')
      for ch in ident {
        if ch == '`' {
          self.buf.write_string("``")
        } else {
          self.buf.write_char(ch)
        }
      }
      self.buf.write_char('`')
    }
    Postgres | Sqlite => {
      self.buf.write_char('"')
      for ch in ident {
        if ch == '"' {
          self.buf.write_string("\"\"")
        } else {
          self.buf.write_char(ch)
        }
      }
      self.buf.write_char('"')
    }
  }
}

///|
fn Compiler::push_param(self : Compiler, value : @schema.SqlValue) -> Unit {
  self.params.push(value)
  match self.dialect {
    Postgres => {
      let idx = self.params.length()
      self.buf.write_string("$\{idx}")
    }
    Sqlite | MySql => self.buf.write_char('?')
  }
}

///|
priv enum RawSqlState {
  Normal
  SingleQuote
  EscapeSingleQuote
  DoubleQuote
  Backtick
  LineComment
  BlockComment(Int32)
  DollarQuote(String)
}

///|
fn is_sql_ident_cu(cu : UInt16) -> Bool {
  (cu >= 'a' && cu <= 'z') ||
  (cu >= 'A' && cu <= 'Z') ||
  (cu >= '0' && cu <= '9') ||
  cu == '_' ||
  cu == '$' ||
  cu >= 0x80
}

///|
fn parse_pg_dollar_tag(sql : String, start : Int32, len : Int32) -> String? {
  if start >= len || sql.code_unit_at(start) != '$' {
    return None
  }
  if start > 0 && is_sql_ident_cu(sql.code_unit_at(start - 1)) {
    return None
  }
  let mut j = start + 1
  if j < len && sql.code_unit_at(j) == '$' {
    return Some("$$")
  }
  if j >= len {
    return None
  }
  let first = sql.code_unit_at(j)
  let valid_start = (first >= 'a' && first <= 'z') ||
    (first >= 'A' && first <= 'Z') ||
    first == '_' ||
    first >= 0x80
  if !valid_start {
    return None
  }
  j += 1
  while j < len {
    let c = sql.code_unit_at(j)
    if c == '$' {
      return Some(sql[start:j + 1].to_owned())
    }
    let valid_cont = (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '_' ||
      c >= 0x80
    if !valid_cont {
      return None
    }
    j += 1
  }
  None
}

///|
fn write_sql_code_unit(
  buf : StringBuilder,
  sql : String,
  i : Int32,
  len : Int32,
) -> Int32 {
  let cu = sql.code_unit_at(i)
  if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
    let low = sql.code_unit_at(i + 1)
    if low >= 0xDC00 && low <= 0xDFFF {
      buf.write_string(sql[i:i + 2].to_owned())
      return i + 2
    }
  }
  buf.write_char(cu.to_int().unsafe_to_char())
  i + 1
}

///|
fn Compiler::write_expr(self : Compiler, expr : @ast.Expr) -> Unit {
  match expr {
    @ast.Expr::Raw(sql~, params~) => {
      // Quote/comment-aware `?` placeholder expansion (`??` escapes to literal `?`, e.g. PG JSONB `?`)
      let mut p_idx = 0
      let mut state = RawSqlState::Normal
      let len = sql.length()
      let mut i = 0
      while i < len {
        let cu = sql.code_unit_at(i)
        match state {
          Normal =>
            if self.dialect == DialectKind::Postgres &&
              (cu == 'E' || cu == 'e') &&
              i + 1 < len &&
              sql.code_unit_at(i + 1) == '\'' &&
              (i == 0 || !is_sql_ident_cu(sql.code_unit_at(i - 1))) {
              state = EscapeSingleQuote
              self.buf.write_char(cu.to_int().unsafe_to_char())
              self.buf.write_char('\'')
              i += 2
            } else if cu == '\'' {
              state = SingleQuote
              self.buf.write_char('\'')
              i += 1
            } else if cu == '"' {
              state = DoubleQuote
              self.buf.write_char('"')
              i += 1
            } else if self.dialect != DialectKind::Postgres && cu == '`' {
              state = Backtick
              self.buf.write_char('`')
              i += 1
            } else if self.dialect == DialectKind::Postgres && cu == '$' {
              match parse_pg_dollar_tag(sql, i, len) {
                Some(tag) => {
                  state = DollarQuote(tag)
                  self.buf.write_string(tag)
                  i += tag.length()
                }
                None => {
                  self.buf.write_char('$')
                  i += 1
                }
              }
            } else if cu == '-' && i + 1 < len && sql.code_unit_at(i + 1) == '-' {
              state = LineComment
              self.buf.write_string("--")
              i += 2
            } else if self.dialect == DialectKind::MySql && cu == '#' {
              state = LineComment
              self.buf.write_char('#')
              i += 1
            } else if cu == '/' && i + 1 < len && sql.code_unit_at(i + 1) == '*' {
              if self.dialect == DialectKind::MySql &&
                i + 2 < len &&
                sql.code_unit_at(i + 2) == '!' {
                // MySQL executable comment `/*!...*/`: stay in Normal state so `?` expands
                self.buf.write_string("/*!")
                i += 3
              } else {
                state = BlockComment(1)
                self.buf.write_string("/*")
                i += 2
              }
            } else if cu == '?' {
              if i + 1 < len && sql.code_unit_at(i + 1) == '?' {
                self.buf.write_char('?')
                i += 2
              } else if p_idx < params.length() {
                self.push_param(params[p_idx])
                p_idx = p_idx + 1
                i += 1
              } else {
                self.buf.write_char('?')
                i += 1
              }
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          SingleQuote =>
            if self.dialect == DialectKind::MySql && cu == '\\' && i + 1 < len {
              self.buf.write_char('\\')
              i = write_sql_code_unit(self.buf, sql, i + 1, len)
            } else if cu == '\'' {
              self.buf.write_char('\'')
              if i + 1 < len && sql.code_unit_at(i + 1) == '\'' {
                self.buf.write_char('\'')
                i += 2
              } else {
                state = Normal
                i += 1
              }
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          EscapeSingleQuote =>
            if cu == '\\' && i + 1 < len {
              self.buf.write_char('\\')
              i = write_sql_code_unit(self.buf, sql, i + 1, len)
            } else if cu == '\'' {
              self.buf.write_char('\'')
              if i + 1 < len && sql.code_unit_at(i + 1) == '\'' {
                self.buf.write_char('\'')
                i += 2
              } else {
                state = Normal
                i += 1
              }
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          DoubleQuote =>
            if self.dialect == DialectKind::MySql && cu == '\\' && i + 1 < len {
              self.buf.write_char('\\')
              i = write_sql_code_unit(self.buf, sql, i + 1, len)
            } else if cu == '"' {
              self.buf.write_char('"')
              if i + 1 < len && sql.code_unit_at(i + 1) == '"' {
                self.buf.write_char('"')
                i += 2
              } else {
                state = Normal
                i += 1
              }
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          Backtick =>
            if cu == '`' {
              self.buf.write_char('`')
              if i + 1 < len && sql.code_unit_at(i + 1) == '`' {
                self.buf.write_char('`')
                i += 2
              } else {
                state = Normal
                i += 1
              }
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          LineComment =>
            if cu == '\n' {
              self.buf.write_char('\n')
              state = Normal
              i += 1
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          BlockComment(depth) =>
            if self.dialect == DialectKind::Postgres &&
              cu == '/' &&
              i + 1 < len &&
              sql.code_unit_at(i + 1) == '*' {
              self.buf.write_string("/*")
              state = BlockComment(depth + 1)
              i += 2
            } else if cu == '*' && i + 1 < len && sql.code_unit_at(i + 1) == '/' {
              self.buf.write_string("*/")
              state = if depth <= 1 { Normal } else { BlockComment(depth - 1) }
              i += 2
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          DollarQuote(tag) => {
            let tlen = tag.length()
            if cu == '$' && i + tlen <= len && sql[i:i + tlen].to_owned() == tag {
              self.buf.write_string(tag)
              state = Normal
              i += tlen
            } else {
              i = write_sql_code_unit(self.buf, sql, i, len)
            }
          }
        }
      }
    }
    @ast.Expr::Column(table~, name~) => {
      if !table.is_empty() {
        self.write_ident(table)
        self.buf.write_char('.')
      }
      self.write_ident(name)
    }
    @ast.Expr::Param(val) => self.push_param(val)
    @ast.Expr::Binary(left~, op~, right~) =>
      match (op, self.dialect) {
        (@ast.BinaryOp::ILike, Sqlite) => {
          self.buf.write_string("(LOWER(")
          self.write_expr(left)
          self.buf.write_string(") LIKE LOWER(")
          self.write_expr(right)
          self.buf.write_string(") ESCAPE '\\')")
        }
        (@ast.BinaryOp::ILike, MySql) => {
          self.buf.write_string("(LOWER(")
          self.write_expr(left)
          self.buf.write_string(") LIKE LOWER(")
          self.write_expr(right)
          self.buf.write_string(") ESCAPE '\\\\')")
        }
        (@ast.BinaryOp::Like, _) => {
          self.buf.write_char('(')
          self.write_expr(left)
          self.buf.write_string(" LIKE ")
          self.write_expr(right)
          match self.dialect {
            MySql => self.buf.write_string(" ESCAPE '\\\\')")
            Postgres | Sqlite => self.buf.write_string(" ESCAPE '\\')")
          }
        }
        (@ast.BinaryOp::ILike, _) => {
          self.buf.write_char('(')
          self.write_expr(left)
          self.buf.write_string(" ILIKE ")
          self.write_expr(right)
          self.buf.write_string(" ESCAPE '\\')")
        }
        _ => {
          self.buf.write_char('(')
          self.write_expr(left)
          let op_str = match op {
            @ast.BinaryOp::Eq => " = "
            @ast.BinaryOp::Ne => " <> "
            @ast.BinaryOp::Lt => " < "
            @ast.BinaryOp::Lte => " <= "
            @ast.BinaryOp::Gt => " > "
            @ast.BinaryOp::Gte => " >= "
            @ast.BinaryOp::Like => " LIKE "
            @ast.BinaryOp::ILike => " ILIKE "
            @ast.BinaryOp::Add => " + "
            @ast.BinaryOp::Sub => " - "
            @ast.BinaryOp::Mul => " * "
            @ast.BinaryOp::Div => " / "
          }
          self.buf.write_string(op_str)
          self.write_expr(right)
          self.buf.write_char(')')
        }
      }
    @ast.Expr::Unary(op~, expr=inner) => {
      self.buf.write_char('(')
      self.write_expr(inner)
      match op {
        @ast.UnaryOp::IsNull => self.buf.write_string(" IS NULL")
        @ast.UnaryOp::IsNotNull => self.buf.write_string(" IS NOT NULL")
      }
      self.buf.write_char(')')
    }
    @ast.Expr::InList(expr=inner, values~, negated~) =>
      if values.is_empty() {
        if negated {
          self.buf.write_string("(1 = 1)")
        } else {
          self.buf.write_string("(1 = 0)")
        }
      } else {
        self.buf.write_char('(')
        self.write_expr(inner)
        if negated {
          self.buf.write_string(" NOT IN (")
        } else {
          self.buf.write_string(" IN (")
        }
        for i in 0..<values.length() {
          if i > 0 {
            self.buf.write_string(", ")
          }
          self.push_param(values[i])
        }
        self.buf.write_string("))")
      }
    @ast.Expr::Between(expr=inner, low~, high~) => {
      self.buf.write_char('(')
      self.write_expr(inner)
      self.buf.write_string(" BETWEEN ")
      self.push_param(low)
      self.buf.write_string(" AND ")
      self.push_param(high)
      self.buf.write_char(')')
    }
    @ast.Expr::And(list) =>
      if list.is_empty() {
        self.buf.write_string("(1 = 1)")
      } else {
        self.buf.write_char('(')
        for i in 0..<list.length() {
          if i > 0 {
            self.buf.write_string(" AND ")
          }
          self.write_expr(list[i])
        }
        self.buf.write_char(')')
      }
    @ast.Expr::Or(list) =>
      if list.is_empty() {
        self.buf.write_string("(1 = 0)")
      } else {
        self.buf.write_char('(')
        for i in 0..<list.length() {
          if i > 0 {
            self.buf.write_string(" OR ")
          }
          self.write_expr(list[i])
        }
        self.buf.write_char(')')
      }
    @ast.Expr::Not(inner) => {
      self.buf.write_string("(NOT ")
      self.write_expr(inner)
      self.buf.write_char(')')
    }
    @ast.Expr::Agg(func~, expr=inner) => {
      let fn_name = match func {
        @ast.AggFunc::Count => "COUNT"
        @ast.AggFunc::Sum => "SUM"
        @ast.AggFunc::Avg => "AVG"
        @ast.AggFunc::Min => "MIN"
        @ast.AggFunc::Max => "MAX"
      }
      self.buf.write_string(fn_name)
      self.buf.write_char('(')
      match inner {
        Some(e) => self.write_expr(e)
        None => self.buf.write_char('*')
      }
      self.buf.write_char(')')
    }
    @ast.Expr::Exists(subquery~, negated~) => {
      if negated {
        self.buf.write_string("NOT EXISTS (")
      } else {
        self.buf.write_string("EXISTS (")
      }
      self.write_select(subquery)
      self.buf.write_char(')')
    }
    @ast.Expr::InSubquery(expr=inner, subquery~, negated~) => {
      self.buf.write_char('(')
      self.write_expr(inner)
      if negated {
        self.buf.write_string(" NOT IN (")
      } else {
        self.buf.write_string(" IN (")
      }
      self.write_select(subquery)
      self.buf.write_string("))")
    }
    @ast.Expr::ScalarSubquery(subquery) => {
      self.buf.write_char('(')
      self.write_select(subquery)
      self.buf.write_char(')')
    }
    @ast.Expr::Window(func~, partition_by~, order_by~) => {
      match func {
        @ast.WindowFunc::RowNumber => self.buf.write_string("ROW_NUMBER()")
        @ast.WindowFunc::Rank => self.buf.write_string("RANK()")
        @ast.WindowFunc::DenseRank => self.buf.write_string("DENSE_RANK()")
        @ast.WindowFunc::Lag(expr=e, offset~) => {
          self.buf.write_string("LAG(")
          self.write_expr(e)
          match offset {
            Some(off) => {
              self.buf.write_string(", ")
              self.push_param(@schema.SqlValue::Int32(off))
            }
            None => ()
          }
          self.buf.write_char(')')
        }
        @ast.WindowFunc::Lead(expr=e, offset~) => {
          self.buf.write_string("LEAD(")
          self.write_expr(e)
          match offset {
            Some(off) => {
              self.buf.write_string(", ")
              self.push_param(@schema.SqlValue::Int32(off))
            }
            None => ()
          }
          self.buf.write_char(')')
        }
        @ast.WindowFunc::Agg(func=agg, expr=inner) =>
          self.write_expr(@ast.Expr::Agg(func=agg, expr=inner))
      }
      self.buf.write_string(" OVER (")
      let mut has_part = false
      if !partition_by.is_empty() {
        has_part = true
        self.buf.write_string("PARTITION BY ")
        for i in 0..<partition_by.length() {
          if i > 0 {
            self.buf.write_string(", ")
          }
          self.write_expr(partition_by[i])
        }
      }
      if !order_by.is_empty() {
        if has_part {
          self.buf.write_char(' ')
        }
        self.buf.write_string("ORDER BY ")
        for i in 0..<order_by.length() {
          if i > 0 {
            self.buf.write_string(", ")
          }
          self.write_expr(order_by[i].expr)
          match order_by[i].dir {
            @ast.SortDir::Asc => self.buf.write_string(" ASC")
            @ast.SortDir::Desc => self.buf.write_string(" DESC")
          }
        }
      }
      self.buf.write_char(')')
    }
  }
}

///|
fn Compiler::write_returning(self : Compiler, cols : Array[String]) -> Unit {
  if cols.is_empty() {
    return
  }
  self.buf.write_string(" RETURNING ")
  for i in 0..<cols.length() {
    if i > 0 {
      self.buf.write_string(", ")
    }
    if cols[i] == "*" {
      self.buf.write_char('*')
    } else {
      self.write_ident(cols[i])
    }
  }
}

///|
fn Compiler::write_select(self : Compiler, ast : @ast.SelectAst) -> Unit {
  if !ast.ctes.is_empty() {
    let mut any_recursive = false
    for cte in ast.ctes {
      if cte.recursive {
        any_recursive = true
        break
      }
    }
    if any_recursive {
      self.buf.write_string("WITH RECURSIVE ")
    } else {
      self.buf.write_string("WITH ")
    }
    for i in 0..<ast.ctes.length() {
      if i > 0 {
        self.buf.write_string(", ")
      }
      let cte = ast.ctes[i]
      self.write_ident(cte.name)
      if !cte.columns.is_empty() {
        self.buf.write_string(" (")
        for j in 0..<cte.columns.length() {
          if j > 0 {
            self.buf.write_string(", ")
          }
          self.write_ident(cte.columns[j])
        }
        self.buf.write_char(')')
      }
      self.buf.write_string(" AS (")
      self.write_select(cte.query)
      self.buf.write_char(')')
    }
    self.buf.write_char(' ')
  }
  self.buf.write_string("SELECT ")
  if ast.distinct {
    self.buf.write_string("DISTINCT ")
  }
  if ast.columns.is_empty() {
    self.buf.write_char('*')
  } else {
    for i in 0..<ast.columns.length() {
      if i > 0 {
        self.buf.write_string(", ")
      }
      let col = ast.columns[i]
      self.write_expr(col.expr)
      match col.alias_ {
        Some(a) => {
          self.buf.write_string(" AS ")
          self.write_ident(a)
        }
        None => ()
      }
    }
  }
  self.buf.write_string(" FROM ")
  self.write_ident(ast.from_table)
  match ast.from_alias {
    Some(a) => {
      self.buf.write_string(" AS ")
      self.write_ident(a)
    }
    None => ()
  }
  for j in ast.joins {
    let kw = match j.kind {
      @ast.JoinKind::Inner => " INNER JOIN "
      @ast.JoinKind::Left => " LEFT JOIN "
      @ast.JoinKind::Right => " RIGHT JOIN "
      @ast.JoinKind::Full => " FULL JOIN "
    }
    self.buf.write_string(kw)
    self.write_ident(j.table)
    match j.alias_ {
      Some(a) => {
        self.buf.write_string(" AS ")
        self.write_ident(a)
      }
      None => ()
    }
    self.buf.write_string(" ON ")
    self.write_expr(j.on)
  }
  match ast.where_clause {
    Some(w) => {
      self.buf.write_string(" WHERE ")
      self.write_expr(w)
    }
    None => ()
  }
  if !ast.group_by.is_empty() {
    self.buf.write_string(" GROUP BY ")
    for i in 0..<ast.group_by.length() {
      if i > 0 {
        self.buf.write_string(", ")
      }
      self.write_expr(ast.group_by[i])
    }
  }
  match ast.having {
    Some(h) => {
      self.buf.write_string(" HAVING ")
      self.write_expr(h)
    }
    None => ()
  }
  if !ast.order_by.is_empty() {
    self.buf.write_string(" ORDER BY ")
    for i in 0..<ast.order_by.length() {
      if i > 0 {
        self.buf.write_string(", ")
      }
      self.write_expr(ast.order_by[i].expr)
      match ast.order_by[i].dir {
        @ast.SortDir::Asc => self.buf.write_string(" ASC")
        @ast.SortDir::Desc => self.buf.write_string(" DESC")
      }
    }
  }
  match (self.dialect, ast.limit, ast.offset) {
    (MySql, None, Some(off)) => {
      // MySQL requires LIMIT whenever OFFSET is present
      self.buf.write_string(" LIMIT 18446744073709551615 OFFSET ")
      self.push_param(@schema.SqlValue::Int32(off))
    }
    _ => {
      match ast.limit {
        Some(lim) => {
          self.buf.write_string(" LIMIT ")
          self.push_param(@schema.SqlValue::Int32(lim))
        }
        None => ()
      }
      match ast.offset {
        Some(off) => {
          self.buf.write_string(" OFFSET ")
          self.push_param(@schema.SqlValue::Int32(off))
        }
        None => ()
      }
    }
  }
  match (self.dialect, ast.lock_mode) {
    (Postgres | MySql, Some(mode)) =>
      match mode {
        @ast.LockMode::ForUpdate => self.buf.write_string(" FOR UPDATE")
        @ast.LockMode::ForUpdateSkipLocked =>
          self.buf.write_string(" FOR UPDATE SKIP LOCKED")
        @ast.LockMode::ForUpdateNoWait =>
          self.buf.write_string(" FOR UPDATE NOWAIT")
        @ast.LockMode::ForShare => self.buf.write_string(" FOR SHARE")
        @ast.LockMode::ForShareSkipLocked =>
          self.buf.write_string(" FOR SHARE SKIP LOCKED")
      }
    _ => ()
  }
}

///|
pub fn compile_select(
  dialect : DialectKind,
  ast : @ast.SelectAst,
) -> CompiledSql {
  let c = Compiler::new(dialect)
  c.write_select(ast)
  { sql: c.buf.to_string(), params: c.params, }
}

///|
pub fn compile_insert(
  dialect : DialectKind,
  ast : @ast.InsertAst,
) -> CompiledSql {
  let c = Compiler::new(dialect)
  let mysql_insert_ignore = match (dialect, ast.on_conflict) {
    (MySql, Some(oc)) =>
      match oc.action {
        @ast.ConflictAction::DoNothing => oc.target_columns.is_empty()
        @ast.ConflictAction::DoUpdate(set_columns~) => set_columns.is_empty()
      }
    _ => false
  }
  if mysql_insert_ignore {
    c.buf.write_string("INSERT IGNORE INTO ")
  } else {
    c.buf.write_string("INSERT INTO ")
  }
  c.write_ident(ast.table)
  if ast.columns.is_empty() {
    match dialect {
      MySql => c.buf.write_string(" () VALUES ()")
      _ => c.buf.write_string(" DEFAULT VALUES")
    }
  } else {
    c.buf.write_string(" (")
    for i in 0..<ast.columns.length() {
      if i > 0 {
        c.buf.write_string(", ")
      }
      c.write_ident(ast.columns[i])
    }
    c.buf.write_string(") VALUES ")
    for r in 0..<ast.values.length() {
      if r > 0 {
        c.buf.write_string(", ")
      }
      c.buf.write_char('(')
      let row = ast.values[r]
      for i in 0..<row.length() {
        if i > 0 {
          c.buf.write_string(", ")
        }
        c.push_param(row[i])
      }
      c.buf.write_char(')')
    }
  }
  match ast.on_conflict {
    Some(oc) =>
      match dialect {
        MySql =>
          if !mysql_insert_ignore {
            match oc.action {
              @ast.ConflictAction::DoNothing => {
                c.buf.write_string(" ON DUPLICATE KEY UPDATE ")
                c.write_ident(oc.target_columns[0])
                c.buf.write_string(" = ")
                c.write_ident(oc.target_columns[0])
              }
              @ast.ConflictAction::DoUpdate(set_columns~) => {
                // On MySQL, `ON DUPLICATE KEY UPDATE` fires on ANY primary or unique key
                // collision (ignoring `target_columns`). When `ast.tenant_col` is present in
                // `ast.columns`, guard every assignment with `IF(tcol = VALUES(tcol), ...)`
                // so a collision against another tenant's PK/UK row becomes a safe no-op.
                let mysql_tenant_guard : String? = match ast.tenant_col {
                  Some(tcol) => {
                    let tl = tcol.to_lower()
                    let mut found : String? = None
                    for col in ast.columns {
                      if col.to_lower() == tl {
                        found = Some(col)
                        break
                      }
                    }
                    found
                  }
                  None => None
                }
                c.buf.write_string(" ON DUPLICATE KEY UPDATE ")
                for i in 0..<set_columns.length() {
                  if i > 0 {
                    c.buf.write_string(", ")
                  }
                  c.write_ident(set_columns[i])
                  match mysql_tenant_guard {
                    Some(tcol) => {
                      c.buf.write_string(" = IF(")
                      c.write_ident(tcol)
                      c.buf.write_string(" = VALUES(")
                      c.write_ident(tcol)
                      c.buf.write_string("), VALUES(")
                      c.write_ident(set_columns[i])
                      c.buf.write_string("), ")
                      c.write_ident(set_columns[i])
                      c.buf.write_char(')')
                    }
                    None => {
                      c.buf.write_string(" = VALUES(")
                      c.write_ident(set_columns[i])
                      c.buf.write_char(')')
                    }
                  }
                }
              }
            }
          }
        Postgres | Sqlite => {
          c.buf.write_string(" ON CONFLICT")
          if !oc.target_columns.is_empty() {
            c.buf.write_string(" (")
            for i in 0..<oc.target_columns.length() {
              if i > 0 {
                c.buf.write_string(", ")
              }
              c.write_ident(oc.target_columns[i])
            }
            c.buf.write_char(')')
            match oc.target_where {
              Some(tw) => {
                c.buf.write_string(" WHERE ")
                c.write_expr(tw)
              }
              None => ()
            }
          }
          match oc.action {
            @ast.ConflictAction::DoNothing => c.buf.write_string(" DO NOTHING")
            @ast.ConflictAction::DoUpdate(set_columns~) =>
              if set_columns.is_empty() || oc.target_columns.is_empty() {
                c.buf.write_string(" DO NOTHING")
              } else {
                c.buf.write_string(" DO UPDATE SET ")
                for i in 0..<set_columns.length() {
                  if i > 0 {
                    c.buf.write_string(", ")
                  }
                  c.write_ident(set_columns[i])
                  c.buf.write_string(" = EXCLUDED.")
                  c.write_ident(set_columns[i])
                }
              }
          }
        }
      }
    None => ()
  }
  c.write_returning(ast.returning)
  { sql: c.buf.to_string(), params: c.params, }
}

///|
pub fn compile_update(
  dialect : DialectKind,
  ast : @ast.UpdateAst,
) -> CompiledSql {
  let c = Compiler::new(dialect)
  c.buf.write_string("UPDATE ")
  c.write_ident(ast.table)
  c.buf.write_string(" SET ")
  for i in 0..<ast.assignments.length() {
    if i > 0 {
      c.buf.write_string(", ")
    }
    let (col_name, expr) = ast.assignments[i]
    c.write_ident(col_name)
    c.buf.write_string(" = ")
    c.write_expr(expr)
  }
  match ast.where_clause {
    Some(w) => {
      c.buf.write_string(" WHERE ")
      c.write_expr(w)
    }
    None => ()
  }
  c.write_returning(ast.returning)
  { sql: c.buf.to_string(), params: c.params, }
}

///|
pub fn compile_delete(
  dialect : DialectKind,
  ast : @ast.DeleteAst,
) -> CompiledSql {
  let c = Compiler::new(dialect)
  c.buf.write_string("DELETE FROM ")
  c.write_ident(ast.table)
  match ast.where_clause {
    Some(w) => {
      c.buf.write_string(" WHERE ")
      c.write_expr(w)
    }
    None => ()
  }
  c.write_returning(ast.returning)
  { sql: c.buf.to_string(), params: c.params, }
}
