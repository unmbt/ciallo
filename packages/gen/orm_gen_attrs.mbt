///|
/// `#orm.table` / `#orm.entity` & `#orm.sql` code generator powered by `moonbitlang/parser` AST.
/// Emits full CRUD (`insert_*`, `find_*_by_id`, `update_*_by_id`, `delete_*_by_id`, `hard_delete_*_by_id`),
/// offset & cursor pagination (`list_*_page`, `list_*_cursor`), arbitrary PK types, custom FK/table
/// relations (`has_many` / `belongs_to`), and compile-time `:param`-validated `#orm.sql` queries.

///|
priv struct OrmFieldMeta {
  field_name : String
  col_name : String
  ty : String
  is_pk : Bool
  auto_increment : Bool
  unique : Bool
  default_expr : String?
}

///|
priv struct OrmRelationMeta {
  kind : String // "has_many" | "belongs_to"
  field_name : String
  target : String
  fk : String
  target_table : String?
  key_type : String?
}

///|
priv struct OrmTableSpec {
  struct_name : String
  table_name : String
  soft_delete_col : String?
  tenant_col : String?
  version_col : String?
  fields : Array[OrmFieldMeta]
  relations : Array[OrmRelationMeta]
  indexes : Array[@migrate.IndexDef]
  foreign_keys : Array[@migrate.ForeignKeyDef]
  composite_pk : Array[String]
}

///|
priv struct OrmSqlFnSpec {
  fn_name : String
  sql : String
  params : Array[(String, String)]
  returns : String
  line : Int32
}

///|
fn split_orm_directive(raw : String) -> (String, String)? {
  let trimmed = raw.trim().to_owned()
  if !trimmed.has_prefix("#orm.") {
    return None
  }
  let rest = trimmed[5:].to_owned()
  Some(split_directive_name_and_args(rest))
}

///|
fn parse_orm_kv_pairs(
  raw : String,
  file : String,
  line : Int32,
) -> (String, Array[(String, String)])? raise GenError {
  let (kind, args_str) = match split_orm_directive(raw) {
    Some(p) => p
    None => return None
  }
  if has_unterminated_string_literal(args_str) {
    raise GenError::InvalidSource(
      file~,
      line~,
      message="unterminated string literal in #orm.\{kind}(...)",
    )
  }
  let raw_pairs = parse_attr_args(args_str)
  let pairs : Array[(String, String)] = []
  for pair in raw_pairs {
    let k = pair.0.trim().to_owned()
    let v_raw = pair.1.trim().to_owned()
    if has_unterminated_string_literal(v_raw) {
      raise GenError::InvalidSource(
        file~,
        line~,
        message="unterminated string literal in #orm.\{kind}(...)",
      )
    }
    let v = unquote_string_literal(v_raw)
    pairs.push((k, v))
  }
  Some((kind, pairs))
}

///|
fn lookup_orm_kv(pairs : Array[(String, String)], key : String) -> String? {
  for p in pairs {
    if p.0 == key {
      return Some(p.1)
    }
  }
  None
}

///|
fn validate_orm_keys(
  directive : String,
  pairs : Array[(String, String)],
  allowed : Array[String],
  file : String,
  line : Int32,
) -> Unit raise GenError {
  for p in pairs {
    if !allowed.contains(p.0) {
      let allowed_str = allowed.filter(k => !k.is_empty()).join(", ")
      raise GenError::InvalidSource(
        file~,
        line~,
        message="unknown parameter '\{p.0}' in #orm.\{directive}(...); allowed: \{allowed_str}",
      )
    }
  }
}

///|
fn parse_orm_bool_param(
  raw : String?,
  key : String,
  directive : String,
  file : String,
  line : Int32,
) -> Bool raise GenError {
  match raw {
    None => false
    Some("true") => true
    Some("false") => false
    Some(other) =>
      raise GenError::InvalidSource(
        file~,
        line~,
        message="invalid boolean '\{other}' for parameter '\{key}' in #orm.\{directive}(...); expected true or false",
      )
  }
}

///|
fn check_canonical_orm_type(
  ty : String,
  file : String,
  line : Int32,
) -> Unit raise GenError {
  let t = ty.trim().to_owned()
  if t == "Int" || t == "Int?" {
    raise GenError::UnsupportedConstruct(
      file~,
      line~,
      message="legacy type '\{t}' is forbidden by ADR-013; use canonical 'Int32' instead",
    )
  }
  if t == "UInt" || t == "UInt?" {
    raise GenError::UnsupportedConstruct(
      file~,
      line~,
      message="legacy type '\{t}' is forbidden by ADR-013; use canonical 'UInt32' instead",
    )
  }
  if t.has_prefix("Option[") {
    raise GenError::UnsupportedConstruct(
      file~,
      line~,
      message="legacy type '\{t}' is forbidden by ADR-013; use canonical 'T?' syntax instead",
    )
  }
}

///|
fn to_snake_case(name : String) -> String {
  let sb = StringBuilder()
  let mut idx = 0
  for ch in name {
    let code = ch.to_int()
    if code >= 65 && code <= 90 {
      if idx > 0 {
        sb.write_char('_')
      }
      sb.write_char((code + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
    idx = idx + 1
  }
  sb.to_string()
}

///|
fn to_pascal_case(name : String) -> String {
  let sb = StringBuilder()
  let mut cap = true
  for ch in name {
    if ch == '_' || ch == '-' {
      cap = true
    } else {
      let code = ch.to_int()
      if cap && code >= 97 && code <= 122 {
        sb.write_char((code - 32).unsafe_to_char())
      } else {
        sb.write_char(ch)
      }
      cap = false
    }
  }
  sb.to_string()
}

///|
fn orm_type_to_sql_type(ty : String) -> String {
  let base = if ty.has_suffix("?") {
    ty[:ty.length() - 1].to_owned()
  } else {
    ty
  }
  if base == "Json" || base.has_prefix("JsonCol[") || base.contains(".JsonCol[") {
    return "JSONB"
  }
  if base == "Snowflake" || base.has_suffix(".Snowflake") {
    return "BIGINT"
  }
  match base {
    "Int32" | "UInt32" => "INTEGER"
    "Int64" | "UInt64" => "BIGINT"
    "Double" | "Float" => "DOUBLE PRECISION"
    "Bool" => "BOOLEAN"
    "Bytes" => "BYTEA"
    _ => "TEXT"
  }
}

///|
fn sql_type_to_orm_type(sql_type : String, nullable : Bool) -> String {
  let up = sql_type.to_upper()
  let base = if up.contains("BIGINT") || up.contains("BIGSERIAL") {
    "Int64"
  } else if up.contains("INT") {
    "Int32"
  } else if up.contains("BOOL") {
    "Bool"
  } else if up.contains("DOUBLE") ||
    up.contains("REAL") ||
    up.contains("FLOAT") ||
    up.contains("NUMERIC") {
    "Double"
  } else if up.contains("BYTEA") || up.contains("BLOB") {
    "Bytes"
  } else if up.contains("JSON") {
    "Json"
  } else {
    "String"
  }
  if nullable {
    "\{base}?"
  } else {
    base
  }
}

///|
fn parse_fk_action(
  raw : String?,
  file : String,
  line : Int32,
) -> @migrate.ForeignKeyAction raise GenError {
  match raw {
    Some(s) =>
      match s.to_upper() {
        "NO ACTION" | "NO_ACTION" => @migrate.ForeignKeyAction::NoAction
        "CASCADE" => @migrate.ForeignKeyAction::Cascade
        "RESTRICT" => @migrate.ForeignKeyAction::Restrict
        "SET NULL" | "SET_NULL" => @migrate.ForeignKeyAction::SetNull
        "SET DEFAULT" | "SET_DEFAULT" => @migrate.ForeignKeyAction::SetDefault
        other =>
          raise GenError::InvalidSource(
            file~,
            line~,
            message="invalid foreign key action '\{other}'; allowed: CASCADE, RESTRICT, SET NULL, SET DEFAULT, NO ACTION",
          )
      }
    None => @migrate.ForeignKeyAction::NoAction
  }
}

///|
fn extract_sql_named_params(sql : String) -> Array[String] {
  let out : Array[String] = []
  let seen : Map[String, Bool] = Map([])
  let len = sql.length()
  let mut i = 0
  let mut in_quote = false
  while i < len {
    let c = sql.code_unit_at(i).to_int()
    if in_quote {
      if c == 39 {
        in_quote = false
      }
      i = i + 1
      continue
    }
    if c == 39 {
      in_quote = true
      i = i + 1
      continue
    }
    if c == 58 {
      if i + 1 < len && sql.code_unit_at(i + 1).to_int() == 58 {
        i = i + 2
        continue
      }
      if i + 1 < len {
        let next = sql.code_unit_at(i + 1).to_int()
        if (next >= 65 && next <= 90) ||
          (next >= 97 && next <= 122) ||
          next == 95 {
          let mut j = i + 1
          while j < len {
            let k = sql.code_unit_at(j).to_int()
            if (k >= 65 && k <= 90) ||
              (k >= 97 && k <= 122) ||
              (k >= 48 && k <= 57) ||
              k == 95 {
              j = j + 1
            } else {
              break
            }
          }
          let name = sql[i + 1:j].to_owned()
          if !seen.contains(name) {
            seen[name] = true
            out.push(name)
          }
          i = j
          continue
        }
      }
    }
    i = i + 1
  }
  out
}

///|
fn parse_relation_attr(
  doc : String,
  file : String,
  line : Int32,
) -> OrmRelationMeta? raise GenError {
  match parse_orm_kv_pairs(doc, file, line) {
    Some(("has_many", pairs)) => {
      validate_orm_keys(
        "has_many",
        pairs,
        ["target", "fk", "table", "key_type", "field"],
        file,
        line,
      )
      let target = lookup_orm_kv(pairs, "target").unwrap_or("")
      let fk = lookup_orm_kv(pairs, "fk").unwrap_or("")
      if target.is_empty() || fk.is_empty() {
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#orm.has_many requires non-empty target=... and fk=...",
        )
      }
      let target_table = lookup_orm_kv(pairs, "table")
      let key_type = lookup_orm_kv(pairs, "key_type")
      let field_name = lookup_orm_kv(pairs, "field").unwrap_or(
        to_snake_case(target) + "s",
      )
      Some({ kind: "has_many", field_name, target, fk, target_table, key_type, })
    }
    Some(("belongs_to", pairs)) => {
      validate_orm_keys(
        "belongs_to",
        pairs,
        ["target", "fk", "table", "key_type", "field"],
        file,
        line,
      )
      let target = lookup_orm_kv(pairs, "target").unwrap_or("")
      let fk = lookup_orm_kv(pairs, "fk").unwrap_or("")
      if target.is_empty() || fk.is_empty() {
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#orm.belongs_to requires non-empty target=... and fk=...",
        )
      }
      let target_table = lookup_orm_kv(pairs, "table")
      let key_type = lookup_orm_kv(pairs, "key_type")
      let field_name = lookup_orm_kv(pairs, "field").unwrap_or(
        to_snake_case(target),
      )
      Some({
        kind: "belongs_to",
        field_name,
        target,
        fk,
        target_table,
        key_type,
      })
    }
    _ => None
  }
}

///|
fn parse_index_attr(
  table_name : String,
  raw : String,
  idx_num : Int32,
  file : String,
  line : Int32,
) -> @migrate.IndexDef? raise GenError {
  match parse_orm_kv_pairs(raw, file, line) {
    Some(("index", pairs)) => {
      validate_orm_keys(
        "index",
        pairs,
        ["columns", "unique", "name"],
        file,
        line,
      )
      let cols_raw = lookup_orm_kv(pairs, "columns").unwrap_or("")
      let cols : Array[String] = []
      for part in cols_raw.split(",") {
        let c = part.trim().to_owned()
        if !c.is_empty() {
          cols.push(c)
        }
      }
      if cols.is_empty() {
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#orm.index requires non-empty columns=\"col1,col2\"",
        )
      }
      let unique = parse_orm_bool_param(
        lookup_orm_kv(pairs, "unique"),
        "unique",
        "index",
        file,
        line,
      )
      let joined_cols = cols.join("_")
      let name = lookup_orm_kv(pairs, "name").unwrap_or(
        "idx_\{table_name}_\{joined_cols}_\{idx_num}",
      )
      Some(@migrate.IndexDef::IndexDef(name~, columns=cols, unique~))
    }
    _ => None
  }
}

///|
fn parse_fk_attr(
  table_name : String,
  col_name : String,
  raw : String,
  file : String,
  line : Int32,
) -> @migrate.ForeignKeyDef? raise GenError {
  match parse_orm_kv_pairs(raw, file, line) {
    Some(("fk", pairs)) => {
      validate_orm_keys(
        "fk",
        pairs,
        ["ref_table", "table", "ref_col", "name", "on_delete", "on_update"],
        file,
        line,
      )
      let ref_table = lookup_orm_kv(pairs, "ref_table").unwrap_or(
        lookup_orm_kv(pairs, "table").unwrap_or(""),
      )
      let ref_col = lookup_orm_kv(pairs, "ref_col").unwrap_or("id")
      if ref_table.is_empty() {
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#orm.fk requires ref_table=\"...\" (or table=\"...\")",
        )
      }
      let name = lookup_orm_kv(pairs, "name").unwrap_or(
        "fk_\{table_name}_\{col_name}",
      )
      let on_delete = parse_fk_action(
        lookup_orm_kv(pairs, "on_delete"),
        file,
        line,
      )
      let on_update = parse_fk_action(
        lookup_orm_kv(pairs, "on_update"),
        file,
        line,
      )
      Some(
        @migrate.ForeignKeyDef::ForeignKeyDef(
          name~,
          columns=[col_name],
          ref_table~,
          ref_columns=[ref_col],
          on_delete~,
          on_update~,
        ),
      )
    }
    _ => None
  }
}
