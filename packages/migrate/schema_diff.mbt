///|
/// 列定义快照（供 Schema Diff 与 DB-first 逆向建模共用）
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ColumnDef {
  name : String
  sql_type : String
  nullable : Bool
  primary_key : Bool
  auto_increment : Bool
  unique : Bool
  default_expr : String?
}

///|
pub fn ColumnDef::ColumnDef(
  name~ : String,
  sql_type~ : String,
  nullable~ : Bool = false,
  primary_key~ : Bool = false,
  auto_increment~ : Bool = false,
  unique~ : Bool = false,
  default_expr? : String,
) -> ColumnDef {
  {
    name,
    sql_type,
    nullable,
    primary_key,
    auto_increment,
    unique,
    default_expr,
  }
}

///|
/// 索引定义（普通索引 / 唯一索引）
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct IndexDef {
  name : String
  columns : Array[String]
  unique : Bool
}

///|
pub fn IndexDef::IndexDef(
  name~ : String,
  columns~ : Array[String],
  unique~ : Bool = false,
) -> IndexDef {
  { name, columns, unique, }
}

///|
/// 外键级联行为
#non_exhaustive
#derive(Debug, Eq, ToJson, FromJson)
pub(all) enum ForeignKeyAction {
  NoAction
  Restrict
  Cascade
  SetNull
  SetDefault
}

///|
pub fn ForeignKeyAction::to_sql(self : ForeignKeyAction) -> String {
  match self {
    NoAction => "NO ACTION"
    Restrict => "RESTRICT"
    Cascade => "CASCADE"
    SetNull => "SET NULL"
    SetDefault => "SET DEFAULT"
    ForeignKeyAction::.. => "NO ACTION"
  }
}

///|
/// 外键约束定义
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct ForeignKeyDef {
  name : String
  columns : Array[String]
  ref_table : String
  ref_columns : Array[String]
  on_delete : ForeignKeyAction
  on_update : ForeignKeyAction
}

///|
pub fn ForeignKeyDef::ForeignKeyDef(
  name~ : String,
  columns~ : Array[String],
  ref_table~ : String,
  ref_columns~ : Array[String],
  on_delete~ : ForeignKeyAction = ForeignKeyAction::NoAction,
  on_update~ : ForeignKeyAction = ForeignKeyAction::NoAction,
) -> ForeignKeyDef {
  { name, columns, ref_table, ref_columns, on_delete, on_update, }
}

///|
/// 表定义快照（支持普通/唯一索引、外键约束与复合主键）
#derive(Debug, Eq)
pub(all) struct TableDef {
  name : String
  columns : Array[ColumnDef]
  indexes : Array[IndexDef]
  foreign_keys : Array[ForeignKeyDef]
  composite_primary_key : Array[String]
}

///|
pub fn TableDef::TableDef(
  name~ : String,
  columns~ : Array[ColumnDef],
  indexes~ : Array[IndexDef] = [],
  foreign_keys~ : Array[ForeignKeyDef] = [],
  composite_primary_key~ : Array[String] = [],
) -> TableDef {
  { name, columns, indexes, foreign_keys, composite_primary_key, }
}

///|
pub impl ToJson for TableDef with fn to_json(self) -> Json {
  let obj : Map[String, Json] = Map([
    ("name", Json::string(self.name)),
    ("columns", ToJson::to_json(self.columns)),
  ])
  if !self.indexes.is_empty() {
    obj["indexes"] = ToJson::to_json(self.indexes)
  }
  if !self.foreign_keys.is_empty() {
    obj["foreign_keys"] = ToJson::to_json(self.foreign_keys)
  }
  if !self.composite_primary_key.is_empty() {
    obj["composite_primary_key"] = ToJson::to_json(self.composite_primary_key)
  }
  Json::object(obj)
}

///|
pub impl @json.FromJson for TableDef with fn from_json(json, path) -> TableDef raise @json.JsonDecodeError {
  guard json is Object(obj) else {
    raise @json.JsonDecodeError((path, "expected TableDef JSON object"))
  }
  let name : String = match obj.get("name") {
    Some(v) => @json.FromJson::from_json(v, path.add_key("name"))
    None => raise @json.JsonDecodeError((path, "missing TableDef.name"))
  }
  let columns : Array[ColumnDef] = match obj.get("columns") {
    Some(v) => @json.FromJson::from_json(v, path.add_key("columns"))
    None => raise @json.JsonDecodeError((path, "missing TableDef.columns"))
  }
  let indexes : Array[IndexDef] = match obj.get("indexes") {
    Some(v) => @json.FromJson::from_json(v, path.add_key("indexes"))
    None => []
  }
  let foreign_keys : Array[ForeignKeyDef] = match obj.get("foreign_keys") {
    Some(v) => @json.FromJson::from_json(v, path.add_key("foreign_keys"))
    None => []
  }
  let composite_primary_key : Array[String] = match
    obj.get("composite_primary_key") {
    Some(v) =>
      @json.FromJson::from_json(v, path.add_key("composite_primary_key"))
    None => []
  }
  { name, columns, indexes, foreign_keys, composite_primary_key, }
}

///|
/// 完整数据库 Schema 快照
#derive(Debug, Eq, ToJson, FromJson)
pub(all) struct SchemaSnapshot {
  tables : Array[TableDef]
}

///|
pub fn SchemaSnapshot::empty() -> SchemaSnapshot {
  { tables: [], }
}

///|
pub extend SchemaSnapshot with ToJson::{to_json}

///|
#derive(Debug, Eq)
pub(all) struct SchemaDiffResult {
  up_sql : String
  down_sql : String
  has_changes : Bool
  /// Destructive change warnings (DROP TABLE, DROP COLUMN, suspected rename)
  destructive_warnings : Array[String]
}

///|
pub fn SchemaDiffResult::has_destructive_changes(
  self : SchemaDiffResult,
) -> Bool {
  !self.destructive_warnings.is_empty()
}

///|
fn quote_id(dialect : @dialect.DialectKind, name : String) -> String {
  let clean = name.replace_all(old="\u0000", new="")
  match dialect {
    @dialect.DialectKind::MySql => {
      let escaped = clean.replace_all(old="`", new="``")
      "`\{escaped}`"
    }
    _ => {
      let escaped = clean.replace_all(old="\"", new="\"\"")
      "\"\{escaped}\""
    }
  }
}

///|
fn render_column_ddl(
  dialect : @dialect.DialectKind,
  col : ColumnDef,
  has_composite_pk : Bool,
) -> String {
  let qname = quote_id(dialect, col.name)
  let sb = StringBuilder()
  sb.write_string(qname)
  sb.write_char(' ')
  if col.primary_key && col.auto_increment && !has_composite_pk {
    match dialect {
      @dialect.DialectKind::Postgres => sb.write_string("BIGSERIAL PRIMARY KEY")
      @dialect.DialectKind::Sqlite =>
        sb.write_string("INTEGER PRIMARY KEY AUTOINCREMENT")
      @dialect.DialectKind::MySql =>
        sb.write_string("BIGINT AUTO_INCREMENT PRIMARY KEY")
    }
    return sb.to_string()
  }
  if col.auto_increment && dialect == @dialect.DialectKind::Postgres {
    sb.write_string("BIGSERIAL")
  } else {
    sb.write_string(col.sql_type)
  }
  if col.primary_key && !has_composite_pk {
    sb.write_string(" PRIMARY KEY")
  }
  if !col.nullable && (!col.primary_key || has_composite_pk) {
    sb.write_string(" NOT NULL")
  }
  if col.auto_increment && dialect == @dialect.DialectKind::MySql {
    sb.write_string(" AUTO_INCREMENT")
  }
  if col.unique &&
    (!col.primary_key || has_composite_pk) &&
    dialect == @dialect.DialectKind::Sqlite {
    sb.write_string(" UNIQUE")
  }
  match col.default_expr {
    Some(d) => sb.write_string(" DEFAULT \{d}")
    None => ()
  }
  sb.to_string()
}

///|
/// Renders a MySQL `MODIFY COLUMN` specification without re-declaring `PRIMARY KEY`
/// (which triggers ERROR 1068) or `UNIQUE` (which creates duplicate unique indexes).
fn render_mysql_modify_column_ddl(col : ColumnDef) -> String {
  let qname = quote_id(@dialect.DialectKind::MySql, col.name)
  let sb = StringBuilder()
  sb.write_string(qname)
  sb.write_char(' ')
  sb.write_string(col.sql_type)
  if col.nullable && !col.primary_key {
    sb.write_string(" NULL")
  } else {
    sb.write_string(" NOT NULL")
  }
  if col.auto_increment {
    sb.write_string(" AUTO_INCREMENT")
  }
  match col.default_expr {
    Some(d) => sb.write_string(" DEFAULT \{d}")
    None => ()
  }
  sb.to_string()
}

///|
fn render_fk_clause(
  dialect : @dialect.DialectKind,
  fk : ForeignKeyDef,
) -> String {
  let qname = quote_id(dialect, fk.name)
  let cols = fk.columns.map(c => quote_id(dialect, c)).join(", ")
  let ref_t = quote_id(dialect, fk.ref_table)
  let ref_c = fk.ref_columns.map(c => quote_id(dialect, c)).join(", ")
  let sb = StringBuilder()
  sb.write_string(
    "CONSTRAINT \{qname} FOREIGN KEY (\{cols}) REFERENCES \{ref_t} (\{ref_c})",
  )
  if fk.on_delete != ForeignKeyAction::NoAction {
    sb.write_string(" ON DELETE \{fk.on_delete.to_sql()}")
  }
  if fk.on_update != ForeignKeyAction::NoAction {
    sb.write_string(" ON UPDATE \{fk.on_update.to_sql()}")
  }
  sb.to_string()
}

///|
fn render_create_index(
  dialect : @dialect.DialectKind,
  table_name : String,
  idx : IndexDef,
) -> String {
  let uq = if idx.unique { "UNIQUE " } else { "" }
  let qidx = quote_id(dialect, idx.name)
  let qt = quote_id(dialect, table_name)
  let cols = idx.columns.map(c => quote_id(dialect, c)).join(", ")
  "CREATE \{uq}INDEX \{qidx} ON \{qt} (\{cols});"
}

///|
fn render_drop_index(
  dialect : @dialect.DialectKind,
  table_name : String,
  idx : IndexDef,
) -> String {
  let qidx = quote_id(dialect, idx.name)
  match dialect {
    @dialect.DialectKind::MySql =>
      "DROP INDEX \{qidx} ON \{quote_id(dialect, table_name)};"
    _ => "DROP INDEX IF EXISTS \{qidx};"
  }
}

///|
fn mysql_col_is_pk_leading(pk_cols : Array[String], col_name : String) -> Bool {
  !pk_cols.is_empty() && pk_cols[0] == col_name
}

///|
fn mysql_col_has_inline_key(table : TableDef, col : ColumnDef) -> Bool {
  mysql_col_is_pk_leading(effective_pk_cols(table), col.name) || col.unique
}

///|
fn render_create_table_named(
  dialect : @dialect.DialectKind,
  table_name : String,
  table : TableDef,
  include_fks~ : Bool = true,
) -> String {
  let qt = quote_id(dialect, table_name)
  let has_cpk = !table.composite_primary_key.is_empty()
  let items : Array[String] = []
  for c in table.columns {
    let eff_c : ColumnDef = if dialect == @dialect.DialectKind::MySql &&
      c.auto_increment &&
      !mysql_col_has_inline_key(table, c) {
      { ..c, auto_increment: false, }
    } else {
      c
    }
    items.push("  " + render_column_ddl(dialect, eff_c, has_cpk))
  }
  if has_cpk {
    let pk_cols = table.composite_primary_key
      .map(c => quote_id(dialect, c))
      .join(", ")
    items.push("  PRIMARY KEY (\{pk_cols})")
  }
  for c in table.columns {
    if c.unique && (!c.primary_key || has_cpk) {
      let qc = quote_id(dialect, c.name)
      let uq_name = quote_id(dialect, "uq_\{table_name}_\{c.name}")
      match dialect {
        @dialect.DialectKind::Postgres =>
          items.push("  CONSTRAINT \{uq_name} UNIQUE (\{qc})")
        @dialect.DialectKind::MySql =>
          items.push("  UNIQUE KEY \{uq_name} (\{qc})")
        @dialect.DialectKind::Sqlite => ()
      }
    }
  }
  if include_fks {
    for fk in table.foreign_keys {
      items.push("  " + render_fk_clause(dialect, fk))
    }
  }
  let joined = items.join(",\n")
  match dialect {
    @dialect.DialectKind::MySql =>
      "CREATE TABLE \{qt} (\n\{joined}\n) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;"
    _ => "CREATE TABLE \{qt} (\n\{joined}\n);"
  }
}

///|
fn effective_pk_cols(table : TableDef) -> Array[String] {
  if !table.composite_primary_key.is_empty() {
    return table.composite_primary_key
  }
  let cols : Array[String] = []
  for c in table.columns {
    if c.primary_key {
      cols.push(c.name)
    }
  }
  cols
}

///|
/// Topologically orders tables so FK-referenced parent tables appear before child tables.
/// Preserves original relative order on ties and appends any cycle members in original order.
fn topo_sort_tables(tables : Array[TableDef]) -> Array[TableDef] {
  let n = tables.length()
  if n <= 1 {
    return tables.copy()
  }
  let name_to_idx : Map[String, Int32] = Map([])
  for i in 0..<n {
    name_to_idx[tables[i].name] = i
  }
  let children : Array[Array[Int32]] = []
  let in_deg : Array[Int32] = []
  for _ in 0..<n {
    children.push([])
    in_deg.push(0)
  }
  for child_idx in 0..<n {
    let seen_parents : Map[Int32, Bool] = Map([])
    for fk in tables[child_idx].foreign_keys {
      match name_to_idx.get(fk.ref_table) {
        Some(parent_idx) if parent_idx != child_idx &&
          !seen_parents.contains(parent_idx) => {
          seen_parents[parent_idx] = true
          children[parent_idx].push(child_idx)
          in_deg[child_idx] = in_deg[child_idx] + 1
        }
        _ => ()
      }
    }
  }
  let visited : Array[Bool] = Array::make(n, false)
  let out : Array[TableDef] = []
  for _ in 0..<n {
    let mut picked = -1
    for i in 0..<n {
      if !visited[i] && in_deg[i] == 0 {
        picked = i
        break
      }
    }
    if picked < 0 {
      break
    }
    visited[picked] = true
    out.push(tables[picked])
    for c in children[picked] {
      in_deg[c] = in_deg[c] - 1
    }
  }
  for i in 0..<n {
    if !visited[i] {
      out.push(tables[i])
    }
  }
  out
}

///|
fn render_drop_fk_sql(
  dialect : @dialect.DialectKind,
  qt : String,
  fk_name : String,
) -> String {
  let qn = quote_id(dialect, fk_name)
  match dialect {
    @dialect.DialectKind::MySql => "ALTER TABLE \{qt} DROP FOREIGN KEY \{qn};"
    _ => "ALTER TABLE \{qt} DROP CONSTRAINT IF EXISTS \{qn};"
  }
}

///|
fn col_type_changed_in_snapshot(
  prev : SchemaSnapshot,
  next : SchemaSnapshot,
  table_name : String,
  col_name : String,
) -> Bool {
  match
    (find_table(prev.tables, table_name), find_table(next.tables, table_name)) {
    (Some(pt), Some(nt)) =>
      match (find_col(pt.columns, col_name), find_col(nt.columns, col_name)) {
        (Some(pc), Some(nc)) => pc.sql_type != nc.sql_type
        _ => true
      }
    _ => true
  }
}

///|
fn cols_overlap(a : Array[String], b : Array[String]) -> Bool {
  for x in a {
    if b.contains(x) {
      return true
    }
  }
  false
}

///|
fn cols_is_prefix(prefix : Array[String], target : Array[String]) -> Bool {
  if prefix.length() > target.length() {
    return false
  }
  for i in 0..<prefix.length() {
    if prefix[i] != target[i] {
      return false
    }
  }
  true
}

///|
fn table_pk_or_index_changed_for_cols(
  pt : TableDef,
  nt : TableDef,
  cols : Array[String],
  check_prefix : Bool,
  is_mysql : Bool,
) -> Bool {
  let prev_pk = effective_pk_cols(pt)
  let next_pk = effective_pk_cols(nt)
  if prev_pk != next_pk &&
    (cols_overlap(prev_pk, cols) || cols_overlap(next_pk, cols)) {
    return true
  }
  // Check indexes dropped/modified in Phase 2
  for pidx in pt.indexes {
    let dropped = match find_index(nt.indexes, pidx.name) {
      None => true
      Some(nidx) => nidx != pidx || index_col_type_changed(pt, nt, pidx)
    }
    if dropped {
      if check_prefix {
        if cols_is_prefix(cols, pidx.columns) {
          return true
        }
      } else if (pidx.unique && cols_overlap(pidx.columns, cols)) ||
        (is_mysql && cols_is_prefix(cols, pidx.columns)) {
        return true
      }
    }
  }
  // Check indexes added/modified in Phase 6 (for parent unique/MySQL indexes AND MySQL child down_sql symmetry)
  for nidx in nt.indexes {
    let added = match find_index(pt.indexes, nidx.name) {
      None => true
      Some(pidx) => pidx != nidx || index_col_type_changed(pt, nt, nidx)
    }
    if added {
      if check_prefix {
        if cols_is_prefix(cols, nidx.columns) {
          return true
        }
      } else if (nidx.unique && cols_overlap(nidx.columns, cols)) ||
        (is_mysql && cols_is_prefix(cols, nidx.columns)) {
        return true
      }
    }
  }
  // Check named unique constraints (`uq_<table>_<col>`) dropped in Phase 2 or added in Phase 6
  let prev_has_cpk = !pt.composite_primary_key.is_empty()
  let next_has_cpk = !nt.composite_primary_key.is_empty()
  for pc in pt.columns {
    let had_uq = pc.unique && (!pc.primary_key || prev_has_cpk)
    if !had_uq || !cols.contains(pc.name) {
      continue
    }
    let dropped_uq = match find_col(nt.columns, pc.name) {
      None => true
      Some(nc) => {
        let has_uq = nc.unique && (!nc.primary_key || next_has_cpk)
        !has_uq || pc.sql_type != nc.sql_type
      }
    }
    if dropped_uq {
      return true
    }
  }
  for nc in nt.columns {
    let has_uq = nc.unique && (!nc.primary_key || next_has_cpk)
    if !has_uq || !cols.contains(nc.name) {
      continue
    }
    let added_uq = match find_col(pt.columns, nc.name) {
      None => true
      Some(pc) => {
        let had_uq = pc.unique && (!pc.primary_key || prev_has_cpk)
        !had_uq || pc.sql_type != nc.sql_type
      }
    }
    if added_uq {
      return true
    }
  }
  false
}

///|
fn mysql_table_defers_ai(pt : TableDef, nt : TableDef) -> Bool {
  let prev_pk = effective_pk_cols(pt)
  let next_pk = effective_pk_cols(nt)
  if prev_pk != next_pk {
    return true
  }
  for pc in pt.columns {
    if pc.auto_increment {
      match find_col(nt.columns, pc.name) {
        None => return true
        Some(nc) => if !nc.auto_increment { return true }
      }
      if !mysql_col_is_pk_leading(prev_pk, pc.name) &&
        table_pk_or_index_changed_for_cols(pt, nt, [pc.name], true, true) {
        return true
      }
    }
  }
  for nc in nt.columns {
    if nc.auto_increment {
      match find_col(pt.columns, nc.name) {
        None => return true
        Some(pc) => if !pc.auto_increment { return true }
      }
      if !mysql_col_is_pk_leading(next_pk, nc.name) &&
        table_pk_or_index_changed_for_cols(pt, nt, [nc.name], true, true) {
        return true
      }
    }
  }
  false
}

///|
fn pg_seq_regclass_lit(table_name : String, col_name : String) -> String {
  let raw_seq = "\{table_name}_\{col_name}_seq"
  let q_seq = quote_id(@dialect.DialectKind::Postgres, raw_seq)
  let esc = q_seq.replace_all(old="'", new="''")
  "'\{esc}'::regclass"
}

///|
fn fk_needs_recreate(
  dialect : @dialect.DialectKind,
  prev : SchemaSnapshot,
  next : SchemaSnapshot,
  table_name : String,
  pfk : ForeignKeyDef,
  nfk : ForeignKeyDef,
) -> Bool {
  let is_mysql = dialect == @dialect.DialectKind::MySql
  if pfk != nfk {
    return true
  }
  for c in pfk.columns {
    if col_type_changed_in_snapshot(prev, next, table_name, c) {
      return true
    }
  }
  for rc in pfk.ref_columns {
    if col_type_changed_in_snapshot(prev, next, pfk.ref_table, rc) {
      return true
    }
  }
  match
    (
      find_table(prev.tables, pfk.ref_table),
      find_table(next.tables, pfk.ref_table),
    ) {
    (Some(ref_pt), Some(ref_nt)) =>
      if table_pk_or_index_changed_for_cols(
          ref_pt,
          ref_nt,
          pfk.ref_columns,
          false,
          is_mysql,
        ) {
        return true
      }
    _ => ()
  }
  if is_mysql {
    match
      (find_table(prev.tables, table_name), find_table(next.tables, table_name)) {
      (Some(child_pt), Some(child_nt)) =>
        if table_pk_or_index_changed_for_cols(
            child_pt,
            child_nt,
            pfk.columns,
            true,
            true,
          ) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn index_col_type_changed(pt : TableDef, nt : TableDef, idx : IndexDef) -> Bool {
  for col in idx.columns {
    match (find_col(pt.columns, col), find_col(nt.columns, col)) {
      (Some(pc), Some(nc)) => if pc.sql_type != nc.sql_type { return true }
      _ => return true
    }
  }
  false
}

///|
fn render_create_table(
  dialect : @dialect.DialectKind,
  table : TableDef,
  include_fks~ : Bool = true,
) -> String {
  render_create_table_named(dialect, table.name, table, include_fks~)
}

///|
fn render_sqlite_table_rebuild_inner(
  prev : TableDef,
  next : TableDef,
  emit_fk_pragmas~ : Bool = true,
) -> String {
  let d = @dialect.DialectKind::Sqlite
  let tmp_name = "_ciallo_new_\{next.name}"
  let q_old = quote_id(d, next.name)
  let q_tmp = quote_id(d, tmp_name)
  let shared_cols : Array[String] = []
  for nc in next.columns {
    if find_col(prev.columns, nc.name) is Some(_) {
      shared_cols.push(quote_id(d, nc.name))
    }
  }
  let stmts : Array[String] = []
  if emit_fk_pragmas {
    stmts.push("PRAGMA foreign_keys = OFF;")
  }
  stmts.push(render_create_table_named(d, tmp_name, next))
  if !shared_cols.is_empty() {
    let col_list = shared_cols.join(", ")
    stmts.push(
      "INSERT INTO \{q_tmp} (\{col_list}) SELECT \{col_list} FROM \{q_old};",
    )
  }
  stmts.push("DROP TABLE \{q_old};")
  stmts.push("ALTER TABLE \{q_tmp} RENAME TO \{q_old};")
  for idx in next.indexes {
    stmts.push(render_create_index(d, next.name, idx))
  }
  if emit_fk_pragmas {
    stmts.push("PRAGMA foreign_key_check;")
    stmts.push("PRAGMA foreign_keys = ON;")
  }
  stmts.join("\n")
}

///|
/// Standard SQLite 12-step safe table reconstruction DDL (handles column type/nullability/PK/FK alterations).
pub fn render_sqlite_table_rebuild(prev : TableDef, next : TableDef) -> String {
  render_sqlite_table_rebuild_inner(prev, next, emit_fk_pragmas=true)
}

///|
fn find_table(tables : Array[TableDef], name : String) -> TableDef? {
  for t in tables {
    if t.name == name {
      return Some(t)
    }
  }
  None
}

///|
fn find_col(cols : Array[ColumnDef], name : String) -> ColumnDef? {
  for c in cols {
    if c.name == name {
      return Some(c)
    }
  }
  None
}

///|
fn find_index(idxs : Array[IndexDef], name : String) -> IndexDef? {
  for i in idxs {
    if i.name == name {
      return Some(i)
    }
  }
  None
}

///|
fn find_fk(fks : Array[ForeignKeyDef], name : String) -> ForeignKeyDef? {
  for fk in fks {
    if fk.name == name {
      return Some(fk)
    }
  }
  None
}

///|
fn table_needs_sqlite_rebuild(prev : TableDef, next : TableDef) -> Bool {
  if prev.composite_primary_key != next.composite_primary_key {
    return true
  }
  if prev.foreign_keys != next.foreign_keys {
    return true
  }
  for nc in next.columns {
    match find_col(prev.columns, nc.name) {
      Some(pc) =>
        if pc.sql_type != nc.sql_type ||
          pc.nullable != nc.nullable ||
          pc.primary_key != nc.primary_key ||
          pc.auto_increment != nc.auto_increment ||
          pc.unique != nc.unique ||
          pc.default_expr != nc.default_expr {
          return true
        }
      None => if nc.unique || nc.primary_key { return true }
    }
  }
  for pc in prev.columns {
    if find_col(next.columns, pc.name) is None && (pc.primary_key || pc.unique) {
      return true
    }
  }
  false
}

///|
/// 比较新旧 SchemaSnapshot，按指定方言生成确定性 up.sql 与 down.sql 迁移脚本
/// （全局跨表分阶段编排：撤外键 -> 撤索引/唯一约束 -> 撤变更主键 -> 建新表 -> 列变更/SQLite 重建 -> 建变更主键 -> 删旧表 -> 建索引/唯一约束 -> 建外键；
/// 逆序生成 down.sql 天然满足全三方言依赖序）
pub fn diff_schemas(
  prev : SchemaSnapshot,
  next : SchemaSnapshot,
  dialect~ : @dialect.DialectKind = @dialect.DialectKind::Postgres,
) -> SchemaDiffResult {
  let up_stmts : Array[String] = []
  let down_stmts : Array[String] = []
  let destructive_warnings : Array[String] = []
  let is_sqlite = dialect == @dialect.DialectKind::Sqlite

  // 0. 归类新增表、变更表、删除表，并按外键拓扑排序（建表父先子后，删表子先父后）
  let raw_new_tables : Array[TableDef] = []
  let altered_pairs : Array[(TableDef, TableDef)] = []
  for nt in next.tables {
    match find_table(prev.tables, nt.name) {
      None => raw_new_tables.push(nt)
      Some(pt) => altered_pairs.push((pt, nt))
    }
  }
  let new_tables = topo_sort_tables(raw_new_tables)
  let added_tables : Array[String] = new_tables.map(t => t.name)

  let raw_dropped_tables : Array[TableDef] = []
  for pt in prev.tables {
    if find_table(next.tables, pt.name) is None {
      raw_dropped_tables.push(pt)
    }
  }
  let sorted_dropped_parent_first = topo_sort_tables(raw_dropped_tables)
  let dropped_tables : Array[TableDef] = []
  let mut di = sorted_dropped_parent_first.length() - 1
  while di >= 0 {
    dropped_tables.push(sorted_dropped_parent_first[di])
    di = di - 1
  }

  // 收集破坏性变更警告（列删除/疑似重命名/类型变更/收窄 NOT NULL/无默认值 NOT NULL 新增列/删表）
  for pair in altered_pairs {
    let (pt, nt) = pair
    let added_cols : Array[ColumnDef] = []
    let dropped_cols : Array[ColumnDef] = []
    for nc in nt.columns {
      if find_col(pt.columns, nc.name) is None {
        added_cols.push(nc)
      }
    }
    for pc in pt.columns {
      if find_col(nt.columns, pc.name) is None {
        dropped_cols.push(pc)
      }
    }
    for pc in dropped_cols {
      let mut suspected_rename : String? = None
      for nc in added_cols {
        if nc.sql_type == pc.sql_type {
          suspected_rename = Some(nc.name)
          break
        }
      }
      match suspected_rename {
        Some(new_name) =>
          destructive_warnings.push(
            "DROP COLUMN \{nt.name}.\{pc.name} (suspected rename to '\{new_name}'; review before applying to avoid data loss)",
          )
        None =>
          destructive_warnings.push(
            "DROP COLUMN \{nt.name}.\{pc.name} will permanently delete column data",
          )
      }
    }
    for nc in nt.columns {
      match find_col(pt.columns, nc.name) {
        None =>
          if !nc.nullable && nc.default_expr is None {
            destructive_warnings.push(
              "ADD COLUMN \{nt.name}.\{nc.name} is NOT NULL without a DEFAULT (fails if table has existing rows)",
            )
          }
        Some(pc) => {
          if pc.sql_type != nc.sql_type {
            destructive_warnings.push(
              "ALTER COLUMN \{nt.name}.\{nc.name} TYPE \{pc.sql_type} -> \{nc.sql_type} may truncate or fail data conversion",
            )
          }
          if pc.nullable && !nc.nullable {
            destructive_warnings.push(
              "ALTER COLUMN \{nt.name}.\{nc.name} SET NOT NULL will fail if existing rows contain NULL",
            )
          }
        }
      }
    }
  }
  for pt in dropped_tables {
    if added_tables.is_empty() {
      destructive_warnings.push(
        "DROP TABLE \{pt.name} will permanently delete all rows in table",
      )
    } else {
      let candidates = added_tables.join(", ")
      destructive_warnings.push(
        "DROP TABLE \{pt.name} (suspected rename to one of [\{candidates}]; review before applying to avoid data loss)",
      )
    }
  }

  // Phase 1: 全局撤除所有待删/变更外键（含待删表的外键，Postgres / MySQL）
  if !is_sqlite {
    for pair in altered_pairs {
      let (pt, nt) = pair
      let qt = quote_id(dialect, nt.name)
      for pfk in pt.foreign_keys {
        let needs_drop = match find_fk(nt.foreign_keys, pfk.name) {
          None => true
          Some(nfk) => fk_needs_recreate(dialect, prev, next, nt.name, pfk, nfk)
        }
        if needs_drop {
          let old_clause = render_fk_clause(dialect, pfk)
          up_stmts.push(render_drop_fk_sql(dialect, qt, pfk.name))
          down_stmts.push("ALTER TABLE \{qt} ADD \{old_clause};")
        }
      }
    }
    for pt in dropped_tables {
      let qt = quote_id(dialect, pt.name)
      for pfk in pt.foreign_keys {
        let old_clause = render_fk_clause(dialect, pfk)
        up_stmts.push(render_drop_fk_sql(dialect, qt, pfk.name))
        down_stmts.push("ALTER TABLE \{qt} ADD \{old_clause};")
      }
    }
  }

  // SQLite 若包含任意表重建，使用单次全局 PRAGMA foreign_keys = OFF / foreign_key_check / ON 包裹，
  // 防止兄弟表重建或 Phase 5 删子表前提前触发全局 foreign_key_check 误报失败。
  let sqlite_has_rebuild = is_sqlite &&
    altered_pairs.iter().any(p => table_needs_sqlite_rebuild(p.0, p.1))
  if sqlite_has_rebuild {
    up_stmts.push("PRAGMA foreign_keys = OFF;")
    down_stmts.push("PRAGMA foreign_key_check;\nPRAGMA foreign_keys = ON;")
  }

  // Phase 1.5: MySQL 存在主键/自增/支撑索引变更时，在 Phase 2 撤索引前先撤除旧非主键首列的 AUTO_INCREMENT
  // （逆序 down_sql 中将在 Phase 2 复原旧二级索引后再恢复其 AUTO_INCREMENT）
  if dialect == @dialect.DialectKind::MySql {
    for pair in altered_pairs {
      let (pt, nt) = pair
      if mysql_table_defers_ai(pt, nt) {
        let prev_pk = effective_pk_cols(pt)
        let qt = quote_id(dialect, nt.name)
        for pc in pt.columns {
          if pc.auto_increment && !mysql_col_is_pk_leading(prev_pk, pc.name) {
            let no_ai : ColumnDef = { ..pc, auto_increment: false, }
            up_stmts.push(
              "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(no_ai)};",
            )
            down_stmts.push(
              "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(pc)};",
            )
          }
        }
      }
    }
  }

  // Phase 2: 全局撤除待删/变更索引与唯一约束（先于列修改/删列，防 MySQL 1170 / 1553 与 SQLite 删列报错）
  for pair in altered_pairs {
    let (pt, nt) = pair
    if is_sqlite && table_needs_sqlite_rebuild(pt, nt) {
      continue
    }
    let qt = quote_id(dialect, nt.name)
    for pidx in pt.indexes {
      let needs_drop = match find_index(nt.indexes, pidx.name) {
        None => true
        Some(nidx) => nidx != pidx || index_col_type_changed(pt, nt, pidx)
      }
      if needs_drop {
        up_stmts.push(render_drop_index(dialect, nt.name, pidx))
        down_stmts.push(render_create_index(dialect, nt.name, pidx))
      }
    }
    if !is_sqlite {
      let prev_has_cpk = !pt.composite_primary_key.is_empty()
      let next_has_cpk = !nt.composite_primary_key.is_empty()
      for pc in pt.columns {
        let had_uq = pc.unique && (!pc.primary_key || prev_has_cpk)
        if !had_uq {
          continue
        }
        let needs_drop_uq = match find_col(nt.columns, pc.name) {
          None => true
          Some(nc) => {
            let has_uq = nc.unique && (!nc.primary_key || next_has_cpk)
            !has_uq || pc.sql_type != nc.sql_type
          }
        }
        if needs_drop_uq {
          let qc = quote_id(dialect, pc.name)
          let unique_idx = quote_id(dialect, "uq_\{nt.name}_\{pc.name}")
          match dialect {
            @dialect.DialectKind::Postgres => {
              up_stmts.push(
                "ALTER TABLE \{qt} DROP CONSTRAINT IF EXISTS \{unique_idx};",
              )
              down_stmts.push(
                "ALTER TABLE \{qt} ADD CONSTRAINT \{unique_idx} UNIQUE (\{qc});",
              )
            }
            @dialect.DialectKind::MySql => {
              up_stmts.push("ALTER TABLE \{qt} DROP INDEX \{unique_idx};")
              down_stmts.push(
                "ALTER TABLE \{qt} ADD UNIQUE KEY \{unique_idx} (\{qc});",
              )
            }
            @dialect.DialectKind::Sqlite => ()
          }
        }
      }
    }
  }

  // Phase 2.5: 撤除已变更的旧主键约束 (Postgres / MySQL) 与 MySQL 旧主键首列 AUTO_INCREMENT
  if !is_sqlite {
    for pair in altered_pairs {
      let (pt, nt) = pair
      let prev_pk = effective_pk_cols(pt)
      let next_pk = effective_pk_cols(nt)
      let pk_changed = prev_pk != next_pk
      let defer_ai = dialect == @dialect.DialectKind::MySql &&
        mysql_table_defers_ai(pt, nt)
      if pk_changed || defer_ai {
        let qt = quote_id(dialect, nt.name)
        if dialect == @dialect.DialectKind::MySql {
          if defer_ai {
            for pc in pt.columns {
              if pc.auto_increment && mysql_col_is_pk_leading(prev_pk, pc.name) {
                let no_ai : ColumnDef = { ..pc, auto_increment: false, }
                up_stmts.push(
                  "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(no_ai)};",
                )
                down_stmts.push(
                  "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(pc)};",
                )
              }
            }
          }
          if pk_changed && !prev_pk.is_empty() {
            up_stmts.push("ALTER TABLE \{qt} DROP PRIMARY KEY;")
          }
        } else if pk_changed && !prev_pk.is_empty() {
          let pk_name = quote_id(dialect, "\{nt.name}_pkey")
          up_stmts.push("ALTER TABLE \{qt} DROP CONSTRAINT \{pk_name};")
        }
        if pk_changed && !prev_pk.is_empty() {
          let pk_cols = prev_pk.map(c => quote_id(dialect, c)).join(", ")
          down_stmts.push("ALTER TABLE \{qt} ADD PRIMARY KEY (\{pk_cols});")
        }
      }
    }
  }

  // Phase 3: 创建新表（父表先于子表；PG/MySQL 外键延后至 Phase 7 统一添加）
  for nt in new_tables {
    let qt = quote_id(dialect, nt.name)
    up_stmts.push(render_create_table(dialect, nt, include_fks=is_sqlite))
    down_stmts.push("DROP TABLE IF EXISTS \{qt};")
  }

  // Phase 4: 变更已有表的列结构（或 SQLite 12 步安全重建）
  for pair in altered_pairs {
    let (pt, nt) = pair
    let qt = quote_id(dialect, nt.name)
    if is_sqlite && table_needs_sqlite_rebuild(pt, nt) {
      up_stmts.push(
        render_sqlite_table_rebuild_inner(pt, nt, emit_fk_pragmas=false),
      )
      down_stmts.push(
        render_sqlite_table_rebuild_inner(nt, pt, emit_fk_pragmas=false),
      )
      continue
    }
    let prev_has_cpk = !pt.composite_primary_key.is_empty()
    let next_has_cpk = !nt.composite_primary_key.is_empty()
    let prev_pk = effective_pk_cols(pt)
    let next_pk = effective_pk_cols(nt)
    let pk_changed = !is_sqlite && prev_pk != next_pk
    let defer_ai = dialect == @dialect.DialectKind::MySql &&
      mysql_table_defers_ai(pt, nt)

    // 4a) 新增列
    for nc in nt.columns {
      if find_col(pt.columns, nc.name) is None {
        let col_for_add : ColumnDef = if defer_ai && nc.auto_increment {
          { ..nc, auto_increment: false, }
        } else {
          nc
        }
        let ddl = render_column_ddl(
          dialect,
          col_for_add,
          next_has_cpk || pk_changed,
        )
        let qc = quote_id(dialect, nc.name)
        up_stmts.push("ALTER TABLE \{qt} ADD COLUMN \{ddl};")
        down_stmts.push("ALTER TABLE \{qt} DROP COLUMN \{qc};")
      }
    }

    // 4b) 修改已有列 (Postgres / MySQL)
    if !is_sqlite {
      for nc in nt.columns {
        match find_col(pt.columns, nc.name) {
          Some(pc) =>
            if pc.sql_type != nc.sql_type ||
              pc.nullable != nc.nullable ||
              pc.default_expr != nc.default_expr ||
              pc.auto_increment != nc.auto_increment {
              let qc = quote_id(dialect, nc.name)
              match dialect {
                @dialect.DialectKind::Postgres => {
                  let seq_name = quote_id(dialect, "\{nt.name}_\{nc.name}_seq")
                  let seq_reg = pg_seq_regclass_lit(nt.name, nc.name)
                  let ai_removed = pc.auto_increment && !nc.auto_increment
                  let ai_added = !pc.auto_increment && nc.auto_increment
                  if pc.sql_type != nc.sql_type {
                    // Drop incompatible old default (or sequence default) before TYPE change;
                    // set new default (or sequence) after TYPE change.
                    // In reversed down_sql: drop new default/seq -> TYPE old -> restore old seq/default.
                    if ai_removed {
                      up_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                      )
                      down_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT nextval(\{seq_reg});",
                      )
                      up_stmts.push("DROP SEQUENCE IF EXISTS \{seq_name};")
                      down_stmts.push(
                        "CREATE SEQUENCE IF NOT EXISTS \{seq_name} OWNED BY \{qt}.\{qc};",
                      )
                    } else {
                      match pc.default_expr {
                        Some(old_d) => {
                          up_stmts.push(
                            "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                          )
                          down_stmts.push(
                            "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT \{old_d};",
                          )
                        }
                        None => ()
                      }
                    }
                    up_stmts.push(
                      "ALTER TABLE \{qt} ALTER COLUMN \{qc} TYPE \{nc.sql_type};",
                    )
                    down_stmts.push(
                      "ALTER TABLE \{qt} ALTER COLUMN \{qc} TYPE \{pc.sql_type};",
                    )
                    if ai_added {
                      up_stmts.push(
                        "CREATE SEQUENCE IF NOT EXISTS \{seq_name} OWNED BY \{qt}.\{qc};",
                      )
                      down_stmts.push("DROP SEQUENCE IF EXISTS \{seq_name};")
                      up_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT nextval(\{seq_reg});",
                      )
                      down_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                      )
                    } else {
                      match nc.default_expr {
                        Some(new_d) => {
                          up_stmts.push(
                            "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT \{new_d};",
                          )
                          down_stmts.push(
                            "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                          )
                        }
                        None => ()
                      }
                    }
                  } else if ai_removed {
                    up_stmts.push(
                      "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                    )
                    down_stmts.push(
                      "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT nextval(\{seq_reg});",
                    )
                    up_stmts.push("DROP SEQUENCE IF EXISTS \{seq_name};")
                    down_stmts.push(
                      "CREATE SEQUENCE IF NOT EXISTS \{seq_name} OWNED BY \{qt}.\{qc};",
                    )
                    match nc.default_expr {
                      Some(new_d) => {
                        up_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT \{new_d};",
                        )
                        down_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                        )
                      }
                      None => ()
                    }
                  } else if ai_added {
                    match pc.default_expr {
                      Some(old_d) => {
                        up_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                        )
                        down_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT \{old_d};",
                        )
                      }
                      None => ()
                    }
                    up_stmts.push(
                      "CREATE SEQUENCE IF NOT EXISTS \{seq_name} OWNED BY \{qt}.\{qc};",
                    )
                    down_stmts.push("DROP SEQUENCE IF EXISTS \{seq_name};")
                    up_stmts.push(
                      "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT nextval(\{seq_reg});",
                    )
                    down_stmts.push(
                      "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                    )
                  } else if pc.default_expr != nc.default_expr {
                    match nc.default_expr {
                      Some(d) =>
                        up_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT \{d};",
                        )
                      None =>
                        up_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                        )
                    }
                    match pc.default_expr {
                      Some(d) =>
                        down_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET DEFAULT \{d};",
                        )
                      None =>
                        down_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP DEFAULT;",
                        )
                    }
                  }
                  if pc.nullable != nc.nullable {
                    if nc.nullable {
                      up_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP NOT NULL;",
                      )
                      down_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET NOT NULL;",
                      )
                    } else {
                      up_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} SET NOT NULL;",
                      )
                      down_stmts.push(
                        "ALTER TABLE \{qt} ALTER COLUMN \{qc} DROP NOT NULL;",
                      )
                    }
                  }
                }
                @dialect.DialectKind::MySql => {
                  let eff_nc : ColumnDef = if defer_ai && nc.auto_increment {
                    { ..nc, auto_increment: false, }
                  } else {
                    nc
                  }
                  let eff_pc : ColumnDef = if defer_ai && pc.auto_increment {
                    { ..pc, auto_increment: false, }
                  } else {
                    pc
                  }
                  let next_ddl = render_mysql_modify_column_ddl(eff_nc)
                  let prev_ddl = render_mysql_modify_column_ddl(eff_pc)
                  if next_ddl != prev_ddl {
                    up_stmts.push(
                      "ALTER TABLE \{qt} MODIFY COLUMN \{next_ddl};",
                    )
                    down_stmts.push(
                      "ALTER TABLE \{qt} MODIFY COLUMN \{prev_ddl};",
                    )
                  }
                }
                _ => ()
              }
            }
          None => ()
        }
      }
    }

    // 4c) 删除旧列（其外键/索引/唯一约束/旧主键已在 Phase 1~2.5 撤除）
    for pc in pt.columns {
      if find_col(nt.columns, pc.name) is None {
        let qc = quote_id(dialect, pc.name)
        let col_for_restore : ColumnDef = if defer_ai && pc.auto_increment {
          { ..pc, auto_increment: false, }
        } else {
          pc
        }
        let pddl = render_column_ddl(
          dialect,
          col_for_restore,
          prev_has_cpk || pk_changed,
        )
        up_stmts.push("ALTER TABLE \{qt} DROP COLUMN \{qc};")
        down_stmts.push("ALTER TABLE \{qt} ADD COLUMN \{pddl};")
      }
    }
  }

  // Phase 4.5: 添加变更后的新主键约束 (Postgres / MySQL) 与 MySQL 新主键首列 AUTO_INCREMENT
  if !is_sqlite {
    for pair in altered_pairs {
      let (pt, nt) = pair
      let prev_pk = effective_pk_cols(pt)
      let next_pk = effective_pk_cols(nt)
      let pk_changed = prev_pk != next_pk
      let defer_ai = dialect == @dialect.DialectKind::MySql &&
        mysql_table_defers_ai(pt, nt)
      if pk_changed || defer_ai {
        let qt = quote_id(dialect, nt.name)
        if pk_changed && !next_pk.is_empty() {
          let pk_cols = next_pk.map(c => quote_id(dialect, c)).join(", ")
          up_stmts.push("ALTER TABLE \{qt} ADD PRIMARY KEY (\{pk_cols});")
          if dialect == @dialect.DialectKind::MySql {
            down_stmts.push("ALTER TABLE \{qt} DROP PRIMARY KEY;")
          } else {
            let pk_name = quote_id(dialect, "\{nt.name}_pkey")
            down_stmts.push("ALTER TABLE \{qt} DROP CONSTRAINT \{pk_name};")
          }
        }
        if defer_ai {
          for nc in nt.columns {
            if nc.auto_increment && mysql_col_is_pk_leading(next_pk, nc.name) {
              let no_ai : ColumnDef = { ..nc, auto_increment: false, }
              up_stmts.push(
                "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(nc)};",
              )
              down_stmts.push(
                "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(no_ai)};",
              )
            }
          }
        }
      }
    }
  }

  // Phase 5: 删除已移除的表（子表先于父表；PG/MySQL 回滚建表不含内联外键，由 Phase 1 逆序补全）
  for pt in dropped_tables {
    let qt = quote_id(dialect, pt.name)
    up_stmts.push("DROP TABLE IF EXISTS \{qt};")
    let restore_parts : Array[String] = [
      render_create_table(dialect, pt, include_fks=is_sqlite),
    ]
    for idx in pt.indexes {
      restore_parts.push(render_create_index(dialect, pt.name, idx))
    }
    if dialect == @dialect.DialectKind::MySql {
      for pc in pt.columns {
        if pc.auto_increment && !mysql_col_has_inline_key(pt, pc) {
          restore_parts.push(
            "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(pc)};",
          )
        }
      }
    }
    down_stmts.push(restore_parts.join("\n\n"))
  }

  // Phase 6: 全局创建新增/变更索引与唯一约束（位于建表/列变更/主键之后、建外键之前）
  for nt in new_tables {
    for idx in nt.indexes {
      up_stmts.push(render_create_index(dialect, nt.name, idx))
      down_stmts.push(render_drop_index(dialect, nt.name, idx))
    }
  }
  for pair in altered_pairs {
    let (pt, nt) = pair
    if is_sqlite && table_needs_sqlite_rebuild(pt, nt) {
      continue
    }
    let qt = quote_id(dialect, nt.name)
    if !is_sqlite {
      let prev_has_cpk = !pt.composite_primary_key.is_empty()
      let next_has_cpk = !nt.composite_primary_key.is_empty()
      for nc in nt.columns {
        let has_uq = nc.unique && (!nc.primary_key || next_has_cpk)
        if !has_uq {
          continue
        }
        let needs_add_uq = match find_col(pt.columns, nc.name) {
          None => true
          Some(pc) => {
            let had_uq = pc.unique && (!pc.primary_key || prev_has_cpk)
            !had_uq || pc.sql_type != nc.sql_type
          }
        }
        if needs_add_uq {
          let qc = quote_id(dialect, nc.name)
          let unique_idx = quote_id(dialect, "uq_\{nt.name}_\{nc.name}")
          match dialect {
            @dialect.DialectKind::Postgres => {
              up_stmts.push(
                "ALTER TABLE \{qt} ADD CONSTRAINT \{unique_idx} UNIQUE (\{qc});",
              )
              down_stmts.push(
                "ALTER TABLE \{qt} DROP CONSTRAINT IF EXISTS \{unique_idx};",
              )
            }
            @dialect.DialectKind::MySql => {
              up_stmts.push(
                "ALTER TABLE \{qt} ADD UNIQUE KEY \{unique_idx} (\{qc});",
              )
              down_stmts.push("ALTER TABLE \{qt} DROP INDEX \{unique_idx};")
            }
            @dialect.DialectKind::Sqlite => ()
          }
        }
      }
    }
    for nidx in nt.indexes {
      let needs_create = match find_index(pt.indexes, nidx.name) {
        None => true
        Some(pidx) => pidx != nidx || index_col_type_changed(pt, nt, nidx)
      }
      if needs_create {
        up_stmts.push(render_create_index(dialect, nt.name, nidx))
        down_stmts.push(render_drop_index(dialect, nt.name, nidx))
      }
    }
  }

  // Phase 6.5: MySQL 恢复/启用非主键首列的 AUTO_INCREMENT（含新表依赖二级索引的自增列与变更表延后自增列；此时 Phase 6 索引/唯一约束均已就绪）
  if dialect == @dialect.DialectKind::MySql {
    for nt in new_tables {
      let qt = quote_id(dialect, nt.name)
      for nc in nt.columns {
        if nc.auto_increment && !mysql_col_has_inline_key(nt, nc) {
          let no_ai : ColumnDef = { ..nc, auto_increment: false, }
          up_stmts.push(
            "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(nc)};",
          )
          down_stmts.push(
            "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(no_ai)};",
          )
        }
      }
    }
    for pair in altered_pairs {
      let (pt, nt) = pair
      if mysql_table_defers_ai(pt, nt) {
        let next_pk = effective_pk_cols(nt)
        let qt = quote_id(dialect, nt.name)
        for nc in nt.columns {
          if nc.auto_increment && !mysql_col_is_pk_leading(next_pk, nc.name) {
            let no_ai : ColumnDef = { ..nc, auto_increment: false, }
            up_stmts.push(
              "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(nc)};",
            )
            down_stmts.push(
              "ALTER TABLE \{qt} MODIFY COLUMN \{render_mysql_modify_column_ddl(no_ai)};",
            )
          }
        }
      }
    }
  }

  // SQLite 全部表重建与删表、索引就绪后，统一执行一次全局外键完整性校验并恢复外键开关
  if sqlite_has_rebuild {
    up_stmts.push("PRAGMA foreign_key_check;\nPRAGMA foreign_keys = ON;")
    down_stmts.push("PRAGMA foreign_keys = OFF;")
  }

  // Phase 7: 全局添加新增/变更外键约束（Postgres / MySQL；所有表、列、主键与唯一索引均已就绪）
  if !is_sqlite {
    for nt in new_tables {
      let qt = quote_id(dialect, nt.name)
      for nfk in nt.foreign_keys {
        let clause = render_fk_clause(dialect, nfk)
        up_stmts.push("ALTER TABLE \{qt} ADD \{clause};")
        down_stmts.push(render_drop_fk_sql(dialect, qt, nfk.name))
      }
    }
    for pair in altered_pairs {
      let (pt, nt) = pair
      let qt = quote_id(dialect, nt.name)
      for nfk in nt.foreign_keys {
        let needs_add = match find_fk(pt.foreign_keys, nfk.name) {
          None => true
          Some(pfk) => fk_needs_recreate(dialect, prev, next, nt.name, pfk, nfk)
        }
        if needs_add {
          let clause = render_fk_clause(dialect, nfk)
          up_stmts.push("ALTER TABLE \{qt} ADD \{clause};")
          down_stmts.push(render_drop_fk_sql(dialect, qt, nfk.name))
        }
      }
    }
  }

  // down_stmts 逆序输出以保持依赖安全
  let rev_down : Array[String] = []
  let mut i = down_stmts.length() - 1
  while i >= 0 {
    rev_down.push(down_stmts[i])
    i = i - 1
  }

  {
    up_sql: up_stmts.join("\n\n"),
    down_sql: rev_down.join("\n\n"),
    has_changes: !up_stmts.is_empty(),
    destructive_warnings,
  }
}
