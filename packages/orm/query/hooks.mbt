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
  let next_joins = cur.joins.copy()
  let mut joins_changed = false
  let mut extra_where = cur.where_clause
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
      let (jc, nw) = apply_left_side_filter(
        next_joins, 0, tbl, col, cond, false, extra_where,
      )
      if jc {
        joins_changed = true
      }
      extra_where = nw
    }
  }
  if !cur.join_metas.is_empty() && !next_joins.is_empty() {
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
                false,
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
              let null_safe = make_null_safe(tbl, col, cond, false)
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
      let col_lower = col.to_lower()
      // Guard UPSERT (`ON CONFLICT ... DO UPDATE`): reject updating tenant_col and
      // require conflict target to include tenant_col so one tenant cannot overwrite another's row.
      match ast.on_conflict {
        Some(oc) =>
          match oc.action {
            @ast.ConflictAction::DoUpdate(set_columns~) => {
              for sc in set_columns {
                if sc.to_lower() == col_lower {
                  raise @codec.DataError::AuthFailed(
                    "TenantHook: cross-tenant UPSERT rejected on table '\{ast.table}': cannot update tenant column '\{col}'",
                  )
                }
              }
              if !set_columns.is_empty() &&
                !oc.target_columns.iter().any(tc => tc.to_lower() == col_lower) {
                raise @codec.DataError::AuthFailed(
                  "TenantHook: cross-tenant UPSERT rejected on table '\{ast.table}': ON CONFLICT target_columns must include tenant column '\{col}'",
                )
              }
            }
            @ast.ConflictAction::DoNothing => ()
          }
        None => ()
      }
      let matched_indices : Array[Int32] = []
      for i in 0..<ast.columns.length() {
        if ast.columns[i].to_lower() == col_lower {
          matched_indices.push(i)
        }
      }
      if !matched_indices.is_empty() {
        for row in ast.values {
          for col_idx in matched_indices {
            if col_idx >= row.length() ||
              row[col_idx] != @schema.SqlValue::Text(tid) {
              raise @codec.DataError::AuthFailed(
                "TenantHook: cross-tenant INSERT rejected on table '\{ast.table}' for column '\{col}'",
              )
            }
          }
        }
        return ast
      }
      if ast.values.is_empty() {
        if ast.columns.is_empty() {
          return {
            ..ast,
            columns: [col],
            values: [[@schema.SqlValue::Text(tid)]],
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
      let col_lower = col.to_lower()
      for pair in cur.assignments {
        if pair.0.to_lower() == col_lower {
          match pair.1 {
            @ast.Expr::Param(@schema.SqlValue::Text(v)) if v == tid => ()
            _ =>
              raise @codec.DataError::AuthFailed(
                "cross-tenant update blocked on table '\{cur.table}': cannot reassign '\{col}' away from active tenant '\{tid}'",
              )
          }
        }
      }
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
/// 审计时间戳精度单位
#derive(Debug, Eq)
pub(all) enum TimestampUnit {
  Micros
  Millis
}

///|
/// 审计与乐观锁拦截器：自动注入时间戳、操作人（created_by / updated_by）与 version = expected + 1 WHERE version = expected
pub struct AuditHook {
  created_at_col : String?
  updated_at_col : String?
  created_by_col : String?
  updated_by_col : String?
  timestamp_unit : TimestampUnit
}

///|
pub fn AuditHook::AuditHook(
  created_at_col? : String,
  updated_at_col? : String,
  created_by_col? : String,
  updated_by_col? : String,
  timestamp_unit~ : TimestampUnit = TimestampUnit::Micros,
) -> AuditHook {
  {
    created_at_col,
    updated_at_col,
    created_by_col,
    updated_by_col,
    timestamp_unit,
  }
}

///|
fn audit_now_value(ctx : QueryContext, unit : TimestampUnit) -> Int64 {
  match unit {
    TimestampUnit::Micros => ctx.now_micros.unwrap_or(@async.now() * 1000L)
    TimestampUnit::Millis =>
      match ctx.now_micros {
        Some(us) => us / 1000L
        None => @async.now()
      }
  }
}

///|
pub impl QueryHook for AuditHook with fn on_before_insert(self, ast, ctx) -> @ast.InsertAst raise @codec.DataError {
  if ast.values.is_empty() {
    return ast
  }
  let now_val = audit_now_value(ctx, self.timestamp_unit)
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
  match ctx.actor_id {
    Some(actor) if !actor.is_empty() => {
      match self.created_by_col {
        Some(c) =>
          if !cols.contains(c) {
            cols.push(c)
            extra_vals.push(@schema.SqlValue::Text(actor))
          }
        None => ()
      }
      match self.updated_by_col {
        Some(c) =>
          if !cols.contains(c) {
            cols.push(c)
            extra_vals.push(@schema.SqlValue::Text(actor))
          }
        None => ()
      }
    }
    _ => ()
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
  let now_val = audit_now_value(ctx, self.timestamp_unit)
  let sets = ast.assignments.copy()
  let mut where_clause = ast.where_clause
  match self.updated_at_col {
    Some(c) =>
      if !sets.iter().any(p => p.0 == c) {
        sets.push((c, @ast.Expr::Param(@schema.SqlValue::Int64(now_val))))
      }
    None => ()
  }
  match (self.updated_by_col, ctx.actor_id) {
    (Some(c), Some(actor)) if !actor.is_empty() =>
      if !sets.iter().any(p => p.0 == c) {
        sets.push((c, @ast.Expr::Param(@schema.SqlValue::Text(actor))))
      }
    _ => ()
  }
  match (ast.version_col, ast.expected_version) {
    (Some(vcol), Some(expected)) => {
      let next_val = @ast.Expr::Param(@schema.SqlValue::Int64(expected + 1L))
      let mut replaced = false
      for idx in 0..<sets.length() {
        if sets[idx].0 == vcol {
          sets[idx] = (vcol, next_val)
          replaced = true
        }
      }
      if !replaced {
        sets.push((vcol, next_val))
      }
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

///|
pub impl QueryHook for AuditHook with fn on_before_soft_delete(self, ast, ctx) -> @ast.UpdateAst raise @codec.DataError {
  QueryHook::on_before_update(self, ast, ctx)
}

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
