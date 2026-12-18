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
