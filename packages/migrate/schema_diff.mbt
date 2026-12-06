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
  sb.write_string(col.sql_type)
  if col.primary_key && !has_composite_pk {
    sb.write_string(" PRIMARY KEY")
  }
  if !col.nullable && (!col.primary_key || has_composite_pk) {
    sb.write_string(" NOT NULL")
  }
  if col.unique && (!col.primary_key || has_composite_pk) {
    sb.write_string(" UNIQUE")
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
fn render_create_table_named(
  dialect : @dialect.DialectKind,
  table_name : String,
  table : TableDef,
) -> String {
  let qt = quote_id(dialect, table_name)
  let has_cpk = !table.composite_primary_key.is_empty()
  let items : Array[String] = []
  for c in table.columns {
    items.push("  " + render_column_ddl(dialect, c, has_cpk))
  }
  if has_cpk {
    let pk_cols = table.composite_primary_key
      .map(c => quote_id(dialect, c))
      .join(", ")
    items.push("  PRIMARY KEY (\{pk_cols})")
  }
  for fk in table.foreign_keys {
    items.push("  " + render_fk_clause(dialect, fk))
  }
  let joined = items.join(",\n")
  "CREATE TABLE \{qt} (\n\{joined}\n);"
}

///|
fn render_create_table(
  dialect : @dialect.DialectKind,
  table : TableDef,
) -> String {
  render_create_table_named(dialect, table.name, table)
}

///|
/// Standard SQLite 12-step safe table reconstruction DDL (handles column type/nullability/PK/FK alterations).
pub fn render_sqlite_table_rebuild(prev : TableDef, next : TableDef) -> String {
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
  let stmts : Array[String] = [
    "PRAGMA foreign_keys = OFF;",
    render_create_table_named(d, tmp_name, next),
  ]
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
  stmts.push("PRAGMA foreign_key_check;")
  stmts.push("PRAGMA foreign_keys = ON;")
  stmts.join("\n")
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
          pc.unique != nc.unique ||
          pc.default_expr != nc.default_expr {
          return true
        }
      None => ()
    }
  }
  false
}

///|
/// 比较新旧 SchemaSnapshot，按指定方言生成确定性 up.sql 与 down.sql 迁移脚本
/// （覆盖建/删表、列变更、普通/唯一索引、外键约束、复合主键与 SQLite 12 步安全重建表）
pub fn diff_schemas(
  prev : SchemaSnapshot,
  next : SchemaSnapshot,
  dialect~ : @dialect.DialectKind = @dialect.DialectKind::Postgres,
) -> SchemaDiffResult {
  let up_stmts : Array[String] = []
  let down_stmts : Array[String] = []
  let destructive_warnings : Array[String] = []
  let added_tables : Array[String] = []

  // 1. 新增表 & 变更已有表
  for nt in next.tables {
    match find_table(prev.tables, nt.name) {
      None => {
        added_tables.push(nt.name)
        up_stmts.push(render_create_table(dialect, nt))
        for idx in nt.indexes {
          up_stmts.push(render_create_index(dialect, nt.name, idx))
        }
        let qt = quote_id(dialect, nt.name)
        down_stmts.push("DROP TABLE IF EXISTS \{qt};")
      }
      Some(pt) => {
        let qt = quote_id(dialect, nt.name)
        // Collect added/dropped columns for destructive warning detection (including SQLite rebuilds)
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
        // Detect destructive column type changes, NOT NULL narrowing, and NOT NULL additions without default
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
        if dialect == @dialect.DialectKind::Sqlite &&
          table_needs_sqlite_rebuild(pt, nt) {
          up_stmts.push(render_sqlite_table_rebuild(pt, nt))
          down_stmts.push(render_sqlite_table_rebuild(nt, pt))
        } else {
          // 新增列
          let has_cpk = !nt.composite_primary_key.is_empty()
          for nc in nt.columns {
            match find_col(pt.columns, nc.name) {
              None => {
                let ddl = render_column_ddl(dialect, nc, has_cpk)
                let qc = quote_id(dialect, nc.name)
                up_stmts.push("ALTER TABLE \{qt} ADD COLUMN \{ddl};")
                down_stmts.push("ALTER TABLE \{qt} DROP COLUMN \{qc};")
              }
              Some(pc) =>
                if pc.sql_type != nc.sql_type || pc.nullable != nc.nullable {
                  let qc = quote_id(dialect, nc.name)
                  match dialect {
                    @dialect.DialectKind::Postgres => {
                      if pc.sql_type != nc.sql_type {
                        up_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} TYPE \{nc.sql_type};",
                        )
                        down_stmts.push(
                          "ALTER TABLE \{qt} ALTER COLUMN \{qc} TYPE \{pc.sql_type};",
                        )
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
                    _ => ()
                  }
                }
            }
          }
          // 删除列
          let prev_has_cpk = !pt.composite_primary_key.is_empty()
          for pc in pt.columns {
            if find_col(nt.columns, pc.name) is None {
              let qc = quote_id(dialect, pc.name)
              let pddl = render_column_ddl(dialect, pc, prev_has_cpk)
              up_stmts.push("ALTER TABLE \{qt} DROP COLUMN \{qc};")
              down_stmts.push("ALTER TABLE \{qt} ADD COLUMN \{pddl};")
            }
          }
          // 外键约束变更 (Postgres / MySQL)
          for nfk in nt.foreign_keys {
            match find_fk(pt.foreign_keys, nfk.name) {
              None => {
                let clause = render_fk_clause(dialect, nfk)
                let qn = quote_id(dialect, nfk.name)
                up_stmts.push("ALTER TABLE \{qt} ADD \{clause};")
                down_stmts.push(
                  "ALTER TABLE \{qt} DROP CONSTRAINT IF EXISTS \{qn};",
                )
              }
              Some(pfk) if pfk != nfk => {
                let qn = quote_id(dialect, nfk.name)
                let new_clause = render_fk_clause(dialect, nfk)
                let old_clause = render_fk_clause(dialect, pfk)
                up_stmts.push(
                  "ALTER TABLE \{qt} DROP CONSTRAINT IF EXISTS \{qn};\nALTER TABLE \{qt} ADD \{new_clause};",
                )
                down_stmts.push(
                  "ALTER TABLE \{qt} DROP CONSTRAINT IF EXISTS \{qn};\nALTER TABLE \{qt} ADD \{old_clause};",
                )
              }
              _ => ()
            }
          }
          for pfk in pt.foreign_keys {
            if find_fk(nt.foreign_keys, pfk.name) is None {
              let qn = quote_id(dialect, pfk.name)
              let old_clause = render_fk_clause(dialect, pfk)
              up_stmts.push(
                "ALTER TABLE \{qt} DROP CONSTRAINT IF EXISTS \{qn};",
              )
              down_stmts.push("ALTER TABLE \{qt} ADD \{old_clause};")
            }
          }
          // 索引变更
          for nidx in nt.indexes {
            match find_index(pt.indexes, nidx.name) {
              None => {
                up_stmts.push(render_create_index(dialect, nt.name, nidx))
                down_stmts.push(render_drop_index(dialect, nt.name, nidx))
              }
              Some(pidx) if pidx != nidx => {
                up_stmts.push(
                  "\{render_drop_index(dialect, nt.name, pidx)}\n\{render_create_index(dialect, nt.name, nidx)}",
                )
                down_stmts.push(
                  "\{render_drop_index(dialect, nt.name, nidx)}\n\{render_create_index(dialect, nt.name, pidx)}",
                )
              }
              _ => ()
            }
          }
          for pidx in pt.indexes {
            if find_index(nt.indexes, pidx.name) is None {
              up_stmts.push(render_drop_index(dialect, nt.name, pidx))
              down_stmts.push(render_create_index(dialect, nt.name, pidx))
            }
          }
        }
      }
    }
  }

  // 2. 删除表（将建表与其索引打包为同一逆序单元，确保 down_sql 始终先 CREATE TABLE 再 CREATE INDEX）
  for pt in prev.tables {
    if find_table(next.tables, pt.name) is None {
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
      let qt = quote_id(dialect, pt.name)
      up_stmts.push("DROP TABLE IF EXISTS \{qt};")
      let restore_parts : Array[String] = [render_create_table(dialect, pt)]
      for idx in pt.indexes {
        restore_parts.push(render_create_index(dialect, pt.name, idx))
      }
      down_stmts.push(restore_parts.join("\n\n"))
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
