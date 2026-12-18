///|
/// 逻辑删除策略（兼容时间戳模式与防 MySQL 联合唯一索引冲突的 `deleted = 0 / deleted = id` 模式）
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum SoftDeleteStrategy {
  TimestampNull
  ZeroOrId(id_col~ : String)
}

///|
/// 软删除拦截器：支持 `<soft_delete_col> IS NULL`（默认）与 `<soft_delete_col> = 0` / `SET <col> = <id_col>` 双模式
pub struct SoftDeleteHook {
  strategy : SoftDeleteStrategy
}

///|
pub fn SoftDeleteHook::SoftDeleteHook(
  strategy~ : SoftDeleteStrategy = SoftDeleteStrategy::TimestampNull,
) -> SoftDeleteHook {
  SoftDeleteHook::{ strategy, }
}

///|
fn soft_delete_alive_cond(
  strategy : SoftDeleteStrategy,
  table : String,
  col : String,
) -> @ast.Expr {
  match strategy {
    SoftDeleteStrategy::ZeroOrId(..) =>
      @ast.Expr::Binary(
        left=@ast.Expr::Column(table~, name=col),
        op=@ast.BinaryOp::Eq,
        right=@ast.Expr::Param(@schema.SqlValue::Int64(0L)),
      )
    _ =>
      @ast.Expr::Unary(
        op=@ast.UnaryOp::IsNull,
        expr=@ast.Expr::Column(table~, name=col),
      )
  }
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
fn append_where(where_clause : @ast.Expr?, cond : @ast.Expr) -> @ast.Expr? {
  match where_clause {
    Some(prev) => Some(prev.and_(cond))
    None => Some(cond)
  }
}

///|
fn make_null_safe(
  tbl : String,
  col : String,
  cond : @ast.Expr,
  null_satisfies_cond : Bool,
) -> @ast.Expr {
  if null_satisfies_cond {
    cond
  } else {
    cond.or_(
      @ast.Expr::Unary(
        op=@ast.UnaryOp::IsNull,
        expr=@ast.Expr::Column(table=tbl, name=col),
      ),
    )
  }
}

///|
/// Injects a NULL-safe predicate into every downstream `RIGHT JOIN` or `FULL JOIN`
/// starting at `start_idx` so disallowed rows preserved by an earlier `FULL JOIN`
/// cannot match subsequent outer joins (which would drop preserved right-side rows
/// after `WHERE` runs).
fn inject_null_safe_downstream_rf(
  joins : Array[@ast.JoinClause],
  start_idx : Int32,
  null_safe : @ast.Expr,
) -> Bool {
  let mut changed = false
  for idx in start_idx..<joins.length() {
    match joins[idx].kind {
      @ast.JoinKind::Right | @ast.JoinKind::Full => {
        let j = joins[idx]
        joins[idx] = { ..j, on: j.on.and_(null_safe), }
        changed = true
      }
      _ => ()
    }
  }
  changed
}

///|
/// Applies an isolation/soft-delete predicate for a table that may be NULL-extended by a
/// subsequent `RIGHT JOIN` or `FULL JOIN` (`joins[start_idx..]`).
/// - If no subsequent `Right`/`Full` join exists, appends `cond` directly to `where_clause`.
/// - Otherwise injects `cond` into the first subsequent `Right`/`Full` join's `ON` clause
///   (preserving unmatched right-side rows). If that join is `Full`, also injects the
///   NULL-safe predicate (`cond OR tbl.col IS NULL`) into all further downstream `Right`/`Full`
///   joins. If any subsequent join is `Full`, also adds `null_safe` to `where_clause` to drop
///   unmatched disallowed left-side rows.
fn apply_left_side_filter(
  joins : Array[@ast.JoinClause],
  start_idx : Int32,
  tbl : String,
  col : String,
  cond : @ast.Expr,
  null_satisfies_cond : Bool,
  where_clause : @ast.Expr?,
) -> (Bool, @ast.Expr?) {
  let mut first_rf : Int32? = None
  let mut has_full = false
  for idx in start_idx..<joins.length() {
    match joins[idx].kind {
      @ast.JoinKind::Right => if first_rf is None { first_rf = Some(idx) }
      @ast.JoinKind::Full => {
        if first_rf is None {
          first_rf = Some(idx)
        }
        has_full = true
      }
      _ => ()
    }
  }
  match first_rf {
    None => (false, append_where(where_clause, cond))
    Some(rf_idx) => {
      let j = joins[rf_idx]
      joins[rf_idx] = { ..j, on: j.on.and_(cond), }
      let null_safe = make_null_safe(tbl, col, cond, null_satisfies_cond)
      match j.kind {
        @ast.JoinKind::Full =>
          ignore(inject_null_safe_downstream_rf(joins, rf_idx + 1, null_safe))
        _ => ()
      }
      let next_where = if has_full {
        append_where(where_clause, null_safe)
      } else {
        where_clause
      }
      (true, next_where)
    }
  }
}

///|
fn rewrite_soft_delete_select(
  strategy : SoftDeleteStrategy,
  ast : @ast.SelectAst,
  ctx : QueryContext,
) -> @ast.SelectAst raise @codec.DataError {
  let mut cur = rewrite_select_children(ast, sub => {
    rewrite_soft_delete_select(strategy, sub, ctx)
  })
  let next_joins = cur.joins.copy()
  let mut joins_changed = false
  let mut extra_where = cur.where_clause
  let null_satisfies = match strategy {
    SoftDeleteStrategy::ZeroOrId(..) => false
    _ => true
  }
  match cur.soft_delete_col {
    None => ()
    Some(col) => {
      let tbl = cur.from_alias.unwrap_or(cur.from_table)
      let cond = soft_delete_alive_cond(strategy, tbl, col)
      let (jc, nw) = apply_left_side_filter(
        next_joins, 0, tbl, col, cond, null_satisfies, extra_where,
      )
      if jc {
        joins_changed = true
      }
      extra_where = nw
    }
  }
  if !cur.join_metas.is_empty() && !next_joins.is_empty() {
    for meta in cur.join_metas {
      match meta.soft_delete_col {
        Some(col) if meta.join_index >= 0 &&
          meta.join_index < next_joins.length() => {
          let j = next_joins[meta.join_index]
          let tbl = j.alias_.unwrap_or(j.table)
          let cond = soft_delete_alive_cond(strategy, tbl, col)
          match j.kind {
            @ast.JoinKind::Inner | @ast.JoinKind::Left => {
              next_joins[meta.join_index] = { ..j, on: j.on.and_(cond), }
              joins_changed = true
            }
            @ast.JoinKind::Right => {
              let (jc, nw) = apply_left_side_filter(
                next_joins,
                meta.join_index + 1,
                tbl,
                col,
                cond,
                null_satisfies,
                extra_where,
              )
              if jc {
                joins_changed = true
              }
              extra_where = nw
            }
            @ast.JoinKind::Full => {
              next_joins[meta.join_index] = { ..j, on: j.on.and_(cond), }
              joins_changed = true
              let null_safe = make_null_safe(tbl, col, cond, null_satisfies)
              ignore(
                inject_null_safe_downstream_rf(
                  next_joins,
                  meta.join_index + 1,
                  null_safe,
                ),
              )
              extra_where = append_where(extra_where, null_safe)
            }
          }
        }
        _ => ()
      }
    }
  }
  if joins_changed {
    cur = { ..cur, joins: next_joins, where_clause: extra_where, }
  } else {
    cur = { ..cur, where_clause: extra_where, }
  }
  cur
}

///|
pub impl QueryHook for SoftDeleteHook with fn on_before_select(self, ast, ctx) -> @ast.SelectAst raise @codec.DataError {
  if ctx.skip_soft_delete {
    return ast
  }
  rewrite_soft_delete_select(self.strategy, ast, ctx)
}

///|
pub impl QueryHook for SoftDeleteHook with fn on_before_update(self, ast, ctx) -> @ast.UpdateAst raise @codec.DataError {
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
          rewrite_soft_delete_select(self.strategy, sub, ctx)
        }),
      ),
    )
  }
  let next_where = match ast.where_clause {
    Some(w) =>
      Some(
        rewrite_expr_subqueries(w, sub => {
          rewrite_soft_delete_select(self.strategy, sub, ctx)
        }),
      )
    None => None
  }
  { ..ast, assignments: next_assigns, where_clause: next_where, }
}

///|
pub impl QueryHook for SoftDeleteHook with fn on_before_delete(self, ast, ctx) -> DeleteRewrite raise @codec.DataError {
  if ctx.skip_soft_delete {
    return KeepDelete(ast)
  }
  let next_where = match ast.where_clause {
    Some(w) =>
      Some(
        rewrite_expr_subqueries(w, sub => {
          rewrite_soft_delete_select(self.strategy, sub, ctx)
        }),
      )
    None => None
  }
  let scoped_ast : @ast.DeleteAst = { ..ast, where_clause: next_where, }
  match scoped_ast.soft_delete_col {
    None => KeepDelete(scoped_ast)
    Some(col) => {
      let assign_expr = match self.strategy {
        SoftDeleteStrategy::ZeroOrId(id_col~) =>
          @ast.Expr::Column(table=scoped_ast.table, name=id_col)
        _ => {
          let now_val = ctx.now_micros.unwrap_or(@async.now() * 1000L)
          @ast.Expr::Param(@schema.SqlValue::Int64(now_val))
        }
      }
      let alive = soft_delete_alive_cond(self.strategy, scoped_ast.table, col)
      let guarded_where = match scoped_ast.where_clause {
        Some(prev) => Some(prev.and_(alive))
        None => Some(alive)
      }
      let upd = @ast.UpdateAst::UpdateAst(
        table=scoped_ast.table,
        tenant_col?=scoped_ast.tenant_col,
        assignments=[(col, assign_expr)],
        where_clause?=guarded_where,
        returning=scoped_ast.returning,
      )
      RewriteToSoftUpdate(upd)
    }
  }
}
