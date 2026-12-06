///|
/// 软删除拦截器：自动为 SELECT 追加 `<soft_delete_col> IS NULL`，并将 DELETE 透明改写为软删除 UPDATE
pub struct SoftDeleteHook {}

///|
pub fn SoftDeleteHook::SoftDeleteHook() -> SoftDeleteHook {
  SoftDeleteHook::{ }
}

///|
fn rewrite_expr_subqueries(
  expr : @ast.Expr,
  rewrite_select : (@ast.SelectAst) -> @ast.SelectAst raise @codec.DataError,
) -> @ast.Expr raise @codec.DataError {
  match expr {
    @ast.Expr::Raw(..) | @ast.Expr::Column(..) | @ast.Expr::Param(_) => expr
    @ast.Expr::Binary(left~, op~, right~) =>
      @ast.Expr::Binary(
        left=rewrite_expr_subqueries(left, rewrite_select),
        op~,
        right=rewrite_expr_subqueries(right, rewrite_select),
      )
    @ast.Expr::Unary(op~, expr=inner) =>
      @ast.Expr::Unary(op~, expr=rewrite_expr_subqueries(inner, rewrite_select))
    @ast.Expr::InList(expr=inner, values~, negated~) =>
      @ast.Expr::InList(
        expr=rewrite_expr_subqueries(inner, rewrite_select),
        values~,
        negated~,
      )
    @ast.Expr::Between(expr=inner, low~, high~) =>
      @ast.Expr::Between(
        expr=rewrite_expr_subqueries(inner, rewrite_select),
        low~,
        high~,
      )
    @ast.Expr::And(items) => {
      let next : Array[@ast.Expr] = Array(capacity=items.length())
      for item in items {
        next.push(rewrite_expr_subqueries(item, rewrite_select))
      }
      @ast.Expr::And(next)
    }
    @ast.Expr::Or(items) => {
      let next : Array[@ast.Expr] = Array(capacity=items.length())
      for item in items {
        next.push(rewrite_expr_subqueries(item, rewrite_select))
      }
      @ast.Expr::Or(next)
    }
    @ast.Expr::Not(inner) =>
      @ast.Expr::Not(rewrite_expr_subqueries(inner, rewrite_select))
    @ast.Expr::Agg(func~, expr=inner_opt) =>
      match inner_opt {
        Some(inner) =>
          @ast.Expr::Agg(
            func~,
            expr=Some(rewrite_expr_subqueries(inner, rewrite_select)),
          )
        None => expr
      }
    @ast.Expr::Exists(subquery~, negated~) =>
      @ast.Expr::Exists(subquery=rewrite_select(subquery), negated~)
    @ast.Expr::InSubquery(expr=inner, subquery~, negated~) =>
      @ast.Expr::InSubquery(
        expr=rewrite_expr_subqueries(inner, rewrite_select),
        subquery=rewrite_select(subquery),
        negated~,
      )
    @ast.Expr::ScalarSubquery(subquery) =>
      @ast.Expr::ScalarSubquery(rewrite_select(subquery))
    @ast.Expr::Window(func~, partition_by~, order_by~) => {
      let next_func = match func {
        @ast.WindowFunc::Lag(expr=e, offset~) =>
          @ast.WindowFunc::Lag(
            expr=rewrite_expr_subqueries(e, rewrite_select),
            offset~,
          )
        @ast.WindowFunc::Lead(expr=e, offset~) =>
          @ast.WindowFunc::Lead(
            expr=rewrite_expr_subqueries(e, rewrite_select),
            offset~,
          )
        @ast.WindowFunc::Agg(func=af, expr=e_opt) =>
          @ast.WindowFunc::Agg(
            func=af,
            expr=match e_opt {
              Some(e) => Some(rewrite_expr_subqueries(e, rewrite_select))
              None => None
            },
          )
        other => other
      }
      let next_part : Array[@ast.Expr] = Array(capacity=partition_by.length())
      for p in partition_by {
        next_part.push(rewrite_expr_subqueries(p, rewrite_select))
      }
      let next_ord : Array[@ast.OrderBy] = Array(capacity=order_by.length())
      for ob in order_by {
        next_ord.push({
          ..ob,
          expr: rewrite_expr_subqueries(ob.expr, rewrite_select),
        })
      }
      @ast.Expr::Window(
        func=next_func,
        partition_by=next_part,
        order_by=next_ord,
      )
    }
  }
}

///|
fn rewrite_select_children(
  ast : @ast.SelectAst,
  rewrite_select : (@ast.SelectAst) -> @ast.SelectAst raise @codec.DataError,
) -> @ast.SelectAst raise @codec.DataError {
  let next_ctes : Array[@ast.CteClause] = Array(capacity=ast.ctes.length())
  for cte in ast.ctes {
    next_ctes.push({ ..cte, query: rewrite_select(cte.query), })
  }
  let next_cols = Array(capacity=ast.columns.length())
  for col in ast.columns {
    next_cols.push({
      ..col,
      expr: rewrite_expr_subqueries(col.expr, rewrite_select),
    })
  }
  let next_joins : Array[@ast.JoinClause] = Array(capacity=ast.joins.length())
  for j in ast.joins {
    next_joins.push({ ..j, on: rewrite_expr_subqueries(j.on, rewrite_select), })
  }
  let next_where = match ast.where_clause {
    Some(w) => Some(rewrite_expr_subqueries(w, rewrite_select))
    None => None
  }
  let next_group : Array[@ast.Expr] = Array(capacity=ast.group_by.length())
  for g in ast.group_by {
    next_group.push(rewrite_expr_subqueries(g, rewrite_select))
  }
  let next_having = match ast.having {
    Some(h) => Some(rewrite_expr_subqueries(h, rewrite_select))
    None => None
  }
  let next_order : Array[@ast.OrderBy] = Array(capacity=ast.order_by.length())
  for ob in ast.order_by {
    next_order.push({
      ..ob,
      expr: rewrite_expr_subqueries(ob.expr, rewrite_select),
    })
  }
  {
    ..ast,
    ctes: next_ctes,
    columns: next_cols,
    joins: next_joins,
    where_clause: next_where,
    group_by: next_group,
    having: next_having,
    order_by: next_order,
  }
}

///|
fn rewrite_soft_delete_select(
  ast : @ast.SelectAst,
  ctx : QueryContext,
) -> @ast.SelectAst raise @codec.DataError {
  let mut cur = rewrite_select_children(ast, sub => {
    rewrite_soft_delete_select(sub, ctx)
  })
  match cur.soft_delete_col {
    None => ()
    Some(col) => {
      let tbl = cur.from_alias.unwrap_or(cur.from_table)
      let cond = @ast.Expr::Unary(
        op=@ast.UnaryOp::IsNull,
        expr=@ast.Expr::Column(table=tbl, name=col),
      )
      let merged = match cur.where_clause {
        Some(prev) => Some(prev.and_(cond))
        None => Some(cond)
      }
      cur = { ..cur, where_clause: merged, }
    }
  }
  if !cur.join_metas.is_empty() && !cur.joins.is_empty() {
    let next_joins = cur.joins.copy()
    let mut changed = false
    for meta in cur.join_metas {
      match meta.soft_delete_col {
        Some(col) if meta.join_index >= 0 &&
          meta.join_index < next_joins.length() => {
          let j = next_joins[meta.join_index]
          let tbl = j.alias_.unwrap_or(j.table)
          let cond = @ast.Expr::Unary(
            op=@ast.UnaryOp::IsNull,
            expr=@ast.Expr::Column(table=tbl, name=col),
          )
          next_joins[meta.join_index] = { ..j, on: j.on.and_(cond), }
          changed = true
        }
        _ => ()
      }
    }
    if changed {
      cur = { ..cur, joins: next_joins, }
    }
  }
  cur
}

///|
pub impl QueryHook for SoftDeleteHook with fn on_before_select(_self, ast, ctx) -> @ast.SelectAst raise @codec.DataError {
  if ctx.skip_soft_delete {
    return ast
  }
  rewrite_soft_delete_select(ast, ctx)
}

///|
pub impl QueryHook for SoftDeleteHook with fn on_before_update(_self, ast, ctx) -> @ast.UpdateAst raise @codec.DataError {
  if ctx.skip_soft_delete {
    return ast
  }
  let next_assigns : Array[(String, @ast.Expr)] = Array(
    capacity=ast.assignments.length(),
  )
  for pair in ast.assignments {
    let (col, expr) = pair
    next_assigns.push(
      (
        col,
        rewrite_expr_subqueries(expr, sub => {
          rewrite_soft_delete_select(sub, ctx)
        }),
      ),
    )
  }
  let next_where = match ast.where_clause {
    Some(w) =>
      Some(
        rewrite_expr_subqueries(w, sub => rewrite_soft_delete_select(sub, ctx)),
      )
    None => None
  }
  { ..ast, assignments: next_assigns, where_clause: next_where, }
}

///|
pub impl QueryHook for SoftDeleteHook with fn on_before_delete(_self, ast, ctx) -> DeleteRewrite raise @codec.DataError {
  if ctx.skip_soft_delete {
    return KeepDelete(ast)
  }
  let next_where = match ast.where_clause {
    Some(w) =>
      Some(
        rewrite_expr_subqueries(w, sub => rewrite_soft_delete_select(sub, ctx)),
      )
    None => None
  }
  let scoped_ast : @ast.DeleteAst = { ..ast, where_clause: next_where, }
  match scoped_ast.soft_delete_col {
    None => KeepDelete(scoped_ast)
    Some(col) => {
      let now_val = ctx.now_micros.unwrap_or(@async.now() * 1000L)
      let upd = @ast.UpdateAst::UpdateAst(
        table=scoped_ast.table,
        tenant_col?=scoped_ast.tenant_col,
        assignments=[(col, @ast.Expr::Param(@schema.SqlValue::Int64(now_val)))],
        where_clause?=scoped_ast.where_clause,
        returning=scoped_ast.returning,
      )
      RewriteToSoftUpdate(upd)
    }
  }
}

///|
/// 多租户隔离拦截器：当表声明了 tenant_col 时强制注入 tenant_id，上下文缺失租户 ID 时快速失败（Fail-Closed）
pub struct TenantHook {}

///|
pub fn TenantHook::TenantHook() -> TenantHook {
  TenantHook::{ }
}

///|
fn require_tenant_id(
  table : String,
  ctx : QueryContext,
) -> String raise @codec.DataError {
  match ctx.tenant_id {
    Some(tid) =>
      if tid.is_empty() {
        raise @codec.DataError::AuthFailed(
          "empty tenant_id in QueryContext for tenant-scoped table '\{table}'",
        )
      } else {
        tid
      }
    None =>
      raise @codec.DataError::AuthFailed(
        "missing tenant_id in QueryContext for tenant-scoped table '\{table}'",
      )
  }
}

///|
fn rewrite_tenant_select(
  ast : @ast.SelectAst,
  ctx : QueryContext,
) -> @ast.SelectAst raise @codec.DataError {
  let mut cur = rewrite_select_children(ast, sub => {
    rewrite_tenant_select(sub, ctx)
  })
  match cur.tenant_col {
    None => ()
    Some(col) => {
      let tid = require_tenant_id(cur.from_table, ctx)
      let tbl = cur.from_alias.unwrap_or(cur.from_table)
      let cond = @ast.Expr::Binary(
        left=@ast.Expr::Column(table=tbl, name=col),
        op=@ast.BinaryOp::Eq,
        right=@ast.Expr::Param(@schema.SqlValue::Text(tid)),
      )
      let merged = match cur.where_clause {
        Some(prev) => Some(prev.and_(cond))
        None => Some(cond)
      }
      cur = { ..cur, where_clause: merged, }
    }
  }
  if !cur.join_metas.is_empty() && !cur.joins.is_empty() {
    let next_joins = cur.joins.copy()
    let mut changed = false
    for meta in cur.join_metas {
      match meta.tenant_col {
        Some(col) if meta.join_index >= 0 &&
          meta.join_index < next_joins.length() => {
          let j = next_joins[meta.join_index]
          let tid = require_tenant_id(j.table, ctx)
          let tbl = j.alias_.unwrap_or(j.table)
          let cond = @ast.Expr::Binary(
            left=@ast.Expr::Column(table=tbl, name=col),
            op=@ast.BinaryOp::Eq,
            right=@ast.Expr::Param(@schema.SqlValue::Text(tid)),
          )
          next_joins[meta.join_index] = { ..j, on: j.on.and_(cond), }
          changed = true
        }
        _ => ()
      }
    }
    if changed {
      cur = { ..cur, joins: next_joins, }
    }
  }
  cur
}

///|
pub impl QueryHook for TenantHook with fn on_before_select(_self, ast, ctx) -> @ast.SelectAst raise @codec.DataError {
  if ctx.skip_tenant {
    return ast
  }
  rewrite_tenant_select(ast, ctx)
}

///|
pub impl QueryHook for TenantHook with fn on_before_insert(_self, ast, ctx) -> @ast.InsertAst raise @codec.DataError {
  if ctx.skip_tenant {
    return ast
  }
  match ast.tenant_col {
    None => ast
    Some(col) => {
      let tid = require_tenant_id(ast.table, ctx)
      let mut col_idx = -1
      for i in 0..<ast.columns.length() {
        if ast.columns[i] == col {
          col_idx = i
          break
        }
      }
      if col_idx >= 0 {
        for row in ast.values {
          if col_idx >= row.length() ||
            row[col_idx] != @schema.SqlValue::Text(tid) {
            raise @codec.DataError::AuthFailed(
              "TenantHook: cross-tenant INSERT rejected on table '\{ast.table}' for column '\{col}'",
            )
          }
        }
        return ast
      }
      let next_cols = ast.columns.copy()
      next_cols.push(col)
      let next_vals : Array[Array[@schema.SqlValue]] = []
      for row in ast.values {
        let r = row.copy()
        r.push(@schema.SqlValue::Text(tid))
        next_vals.push(r)
      }
      { ..ast, columns: next_cols, values: next_vals, }
    }
  }
}

///|
pub impl QueryHook for TenantHook with fn on_before_update(_self, ast, ctx) -> @ast.UpdateAst raise @codec.DataError {
  if ctx.skip_tenant {
    return ast
  }
  let next_assigns : Array[(String, @ast.Expr)] = Array(
    capacity=ast.assignments.length(),
  )
  for pair in ast.assignments {
    let (col, expr) = pair
    next_assigns.push(
      (
        col,
        rewrite_expr_subqueries(expr, sub => rewrite_tenant_select(sub, ctx)),
      ),
    )
  }
  let next_where = match ast.where_clause {
    Some(w) =>
      Some(rewrite_expr_subqueries(w, sub => rewrite_tenant_select(sub, ctx)))
    None => None
  }
  let cur : @ast.UpdateAst = {
    ..ast,
    assignments: next_assigns,
    where_clause: next_where,
  }
  match cur.tenant_col {
    None => cur
    Some(col) => {
      let tid = require_tenant_id(cur.table, ctx)
      let cond = @ast.Expr::Binary(
        left=@ast.Expr::Column(table=cur.table, name=col),
        op=@ast.BinaryOp::Eq,
        right=@ast.Expr::Param(@schema.SqlValue::Text(tid)),
      )
      let merged = match cur.where_clause {
        Some(prev) => Some(prev.and_(cond))
        None => Some(cond)
      }
      { ..cur, where_clause: merged, }
    }
  }
}

///|
pub impl QueryHook for TenantHook with fn on_before_delete(_self, ast, ctx) -> DeleteRewrite raise @codec.DataError {
  if ctx.skip_tenant {
    return KeepDelete(ast)
  }
  let next_where = match ast.where_clause {
    Some(w) =>
      Some(rewrite_expr_subqueries(w, sub => rewrite_tenant_select(sub, ctx)))
    None => None
  }
  let cur : @ast.DeleteAst = { ..ast, where_clause: next_where, }
  match cur.tenant_col {
    None => KeepDelete(cur)
    Some(col) => {
      let tid = require_tenant_id(cur.table, ctx)
      let cond = @ast.Expr::Binary(
        left=@ast.Expr::Column(table=cur.table, name=col),
        op=@ast.BinaryOp::Eq,
        right=@ast.Expr::Param(@schema.SqlValue::Text(tid)),
      )
      let merged = match cur.where_clause {
        Some(prev) => Some(prev.and_(cond))
        None => Some(cond)
      }
      KeepDelete({ ..cur, where_clause: merged, })
    }
  }
}

///|
/// 审计与乐观锁拦截器：自动注入时间戳与 version = expected + 1 WHERE version = expected
pub struct AuditHook {
  created_at_col : String?
  updated_at_col : String?
}

///|
pub fn AuditHook::AuditHook(
  created_at_col? : String,
  updated_at_col? : String,
) -> AuditHook {
  { created_at_col, updated_at_col, }
}

///|
pub impl QueryHook for AuditHook with fn on_before_insert(self, ast, ctx) -> @ast.InsertAst raise @codec.DataError {
  let now_val = ctx.now_micros.unwrap_or(@async.now() * 1000L)
  let cols = ast.columns.copy()
  let extra_vals : Array[@schema.SqlValue] = []
  match self.created_at_col {
    Some(c) =>
      if !cols.contains(c) {
        cols.push(c)
        extra_vals.push(@schema.SqlValue::Int64(now_val))
      }
    None => ()
  }
  match self.updated_at_col {
    Some(c) =>
      if !cols.contains(c) {
        cols.push(c)
        extra_vals.push(@schema.SqlValue::Int64(now_val))
      }
    None => ()
  }
  if extra_vals.is_empty() {
    return ast
  }
  let rows : Array[Array[@schema.SqlValue]] = []
  for r in ast.values {
    let nr = r.copy()
    for v in extra_vals {
      nr.push(v)
    }
    rows.push(nr)
  }
  { ..ast, columns: cols, values: rows, }
}

///|
pub impl QueryHook for AuditHook with fn on_before_update(self, ast, ctx) -> @ast.UpdateAst raise @codec.DataError {
  let now_val = ctx.now_micros.unwrap_or(@async.now() * 1000L)
  let sets = ast.assignments.copy()
  let mut where_clause = ast.where_clause
  match self.updated_at_col {
    Some(c) =>
      if !sets.iter().any(p => p.0 == c) {
        sets.push((c, @ast.Expr::Param(@schema.SqlValue::Int64(now_val))))
      }
    None => ()
  }
  match (ast.version_col, ast.expected_version) {
    (Some(vcol), Some(expected)) => {
      sets.push(
        (vcol, @ast.Expr::Param(@schema.SqlValue::Int64(expected + 1L))),
      )
      let ver_cond = @ast.Expr::Binary(
        left=@ast.Expr::Column(table=ast.table, name=vcol),
        op=@ast.BinaryOp::Eq,
        right=@ast.Expr::Param(@schema.SqlValue::Int64(expected)),
      )
      where_clause = match where_clause {
        Some(prev) => Some(prev.and_(ver_cond))
        None => Some(ver_cond)
      }
    }
    _ => ()
  }
  { ..ast, assignments: sets, where_clause, }
}
