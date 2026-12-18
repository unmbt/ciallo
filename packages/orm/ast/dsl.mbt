///|
/// Builds an untyped `Expr::Column` reference for lightweight SQL DSL queries.
/// When `table` is omitted, the column renders unqualified (`"name"` / `` `name` ``).
pub fn col(name : StringView, table? : String) -> Expr {
  Expr::Column(table=table.unwrap_or(""), name=name.to_owned())
}

///|
/// Encodes a typed value implementing `ToSqlValue` as an `Expr::Param` placeholder.
pub fn[V : @schema.ToSqlValue] val(value : V) -> Expr {
  Expr::Param(@schema.ToSqlValue::to_sql_value(value))
}

///|
pub fn[V : @schema.ToSqlValue] Expr::eq(self : Expr, value : V) -> Expr {
  Expr::Binary(left=self, op=BinaryOp::Eq, right=val(value))
}

///|
pub fn[V : @schema.ToSqlValue] Expr::ne(self : Expr, value : V) -> Expr {
  Expr::Binary(left=self, op=BinaryOp::Ne, right=val(value))
}

///|
pub fn[V : @schema.ToSqlValue] Expr::gt(self : Expr, value : V) -> Expr {
  Expr::Binary(left=self, op=BinaryOp::Gt, right=val(value))
}

///|
pub fn[V : @schema.ToSqlValue] Expr::ge(self : Expr, value : V) -> Expr {
  Expr::Binary(left=self, op=BinaryOp::Gte, right=val(value))
}

///|
pub fn[V : @schema.ToSqlValue] Expr::lt(self : Expr, value : V) -> Expr {
  Expr::Binary(left=self, op=BinaryOp::Lt, right=val(value))
}

///|
pub fn[V : @schema.ToSqlValue] Expr::le(self : Expr, value : V) -> Expr {
  Expr::Binary(left=self, op=BinaryOp::Lte, right=val(value))
}

///|
/// Builds a `LIKE` predicate matching `pattern`.
/// The dialect compiler automatically appends the matching `ESCAPE` clause (`\` on PG/SQLite, `\\` on MySQL);
/// pair with `escape_like_literal` or `like_contains` for user-supplied literals.
pub fn Expr::like(self : Expr, pattern : StringView) -> Expr {
  Expr::Binary(
    left=self,
    op=BinaryOp::Like,
    right=Expr::Param(@schema.SqlValue::Text(pattern.to_owned())),
  )
}

///|
/// Builds a case-insensitive `ILIKE` predicate matching `pattern`
/// (compiled as `ILIKE ... ESCAPE '\'` on PostgreSQL and `LOWER(...) LIKE LOWER(...) ESCAPE ...` on MySQL/SQLite).
pub fn Expr::ilike(self : Expr, pattern : StringView) -> Expr {
  Expr::Binary(
    left=self,
    op=BinaryOp::ILike,
    right=Expr::Param(@schema.SqlValue::Text(pattern.to_owned())),
  )
}

///|
pub fn[V : @schema.ToSqlValue] Expr::in_(
  self : Expr,
  values : Array[V],
) -> Expr {
  let encoded = values.map(v => @schema.ToSqlValue::to_sql_value(v))
  Expr::InList(expr=self, values=encoded, negated=false)
}

///|
pub fn[V : @schema.ToSqlValue] Expr::not_in(
  self : Expr,
  values : Array[V],
) -> Expr {
  let encoded = values.map(v => @schema.ToSqlValue::to_sql_value(v))
  Expr::InList(expr=self, values=encoded, negated=true)
}

///|
pub fn Expr::is_null(self : Expr) -> Expr {
  Expr::Unary(op=UnaryOp::IsNull, expr=self)
}

///|
pub fn Expr::is_not_null(self : Expr) -> Expr {
  Expr::Unary(op=UnaryOp::IsNotNull, expr=self)
}

///|
/// Compares two expressions for equality (useful for `JOIN ... ON` predicates).
pub fn Expr::eq_expr(self : Expr, other : Expr) -> Expr {
  Expr::Binary(left=self, op=BinaryOp::Eq, right=other)
}

///|
pub fn Expr::asc(self : Expr) -> OrderBy {
  { expr: self, dir: SortDir::Asc, }
}

///|
pub fn Expr::desc(self : Expr) -> OrderBy {
  { expr: self, dir: SortDir::Desc, }
}

///|
/// Combines two optional predicates with logical `AND`, flattening via `Expr::and_`.
pub fn and_opt(left : Expr?, right : Expr?) -> Expr? {
  match (left, right) {
    (None, None) => None
    (Some(a), None) => Some(a)
    (None, Some(b)) => Some(b)
    (Some(a), Some(b)) => Some(a.and_(b))
  }
}

///|
/// Combines two optional predicates with logical `OR`, flattening via `Expr::or_`.
pub fn or_opt(left : Expr?, right : Expr?) -> Expr? {
  match (left, right) {
    (None, None) => None
    (Some(a), None) => Some(a)
    (None, Some(b)) => Some(b)
    (Some(a), Some(b)) => Some(a.or_(b))
  }
}

///|
/// Escapes SQL `LIKE` wildcard characters (`\`, `%`, `_`) using `\` to match the `ESCAPE`
/// clause automatically emitted by the ORM dialect compiler (`\` on PG/SQLite, `\\` on MySQL).
pub fn escape_like_literal(input : StringView) -> String {
  let sb = StringBuilder()
  for ch in input {
    if ch == '\\' || ch == '%' || ch == '_' {
      sb.write_char('\\')
    }
    sb.write_char(ch)
  }
  sb.to_string()
}

///|
/// Trims `keyword`, returning `None` if `None` or blank; otherwise escapes `LIKE` wildcards
/// via `escape_like_literal` and wraps the result as `%<escaped>%`.
pub fn like_contains(keyword : String?) -> String? {
  match keyword {
    None => None
    Some(raw) => {
      let trimmed = raw.trim()
      if trimmed.is_empty() {
        None
      } else {
        Some("%\{escape_like_literal(trimmed)}%")
      }
    }
  }
}
