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
  exclude_tables : Array[String]
}

///|
pub fn AuditHook::AuditHook(
  created_at_col? : String,
  updated_at_col? : String,
  created_by_col? : String,
  updated_by_col? : String,
  timestamp_unit~ : TimestampUnit = TimestampUnit::Micros,
  exclude_tables~ : Array[String] = [],
) -> AuditHook {
  {
    created_at_col,
    updated_at_col,
    created_by_col,
    updated_by_col,
    timestamp_unit,
    exclude_tables: exclude_tables.copy(),
  }
}

///|
fn AuditHook::is_table_excluded(self : AuditHook, table : String) -> Bool {
  if self.exclude_tables.is_empty() {
    return false
  }
  let target = table.to_lower()
  for t in self.exclude_tables {
    if t.to_lower() == target {
      return true
    }
  }
  false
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
  if ctx.skip_audit ||
    self.is_table_excluded(ast.table) ||
    ast.values.is_empty() {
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
  let sets = ast.assignments.copy()
  let mut where_clause = ast.where_clause
  if !ctx.skip_audit && !self.is_table_excluded(ast.table) {
    let now_val = audit_now_value(ctx, self.timestamp_unit)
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
