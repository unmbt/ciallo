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
fn extract_attr_kv(raw : String, key : String) -> String? {
  let needle = "\{key}="
  match raw.find(needle) {
    None => None
    Some(idx) => {
      let start = idx + needle.length()
      let rest = raw[start:].trim_start().to_owned()
      if rest.has_prefix("\"") {
        let mut end = 1
        while end < rest.length() {
          if rest.code_unit_at(end).to_int() == 34 &&
            rest.code_unit_at(end - 1).to_int() != 92 {
            return Some(rest[1:end].to_owned())
          }
          end = end + 1
        }
        None
      } else {
        let mut end = 0
        while end < rest.length() {
          let c = rest.code_unit_at(end).to_int()
          if c == 44 || c == 41 || c == 32 || c == 9 {
            break
          }
          end = end + 1
        }
        Some(rest[:end].to_owned())
      }
    }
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
  match base {
    "Int32" | "UInt32" => "INTEGER"
    "Int64" | "UInt64" | "Snowflake" => "BIGINT"
    "Double" | "Float" => "DOUBLE PRECISION"
    "Bool" => "BOOLEAN"
    "Bytes" => "BYTEA"
    "Json" => "JSONB"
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
fn parse_fk_action(raw : String?) -> @migrate.ForeignKeyAction {
  match raw {
    Some(s) =>
      match s.to_upper() {
        "CASCADE" => @migrate.ForeignKeyAction::Cascade
        "RESTRICT" => @migrate.ForeignKeyAction::Restrict
        "SET NULL" | "SET_NULL" => @migrate.ForeignKeyAction::SetNull
        "SET DEFAULT" | "SET_DEFAULT" => @migrate.ForeignKeyAction::SetDefault
        _ => @migrate.ForeignKeyAction::NoAction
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
fn parse_relation_attr(doc : String) -> OrmRelationMeta? {
  if doc.has_prefix("#orm.has_many") {
    let target = extract_attr_kv(doc, "target").unwrap_or("")
    let fk = extract_attr_kv(doc, "fk").unwrap_or("")
    let target_table = extract_attr_kv(doc, "table")
    let key_type = extract_attr_kv(doc, "key_type")
    let field_name = extract_attr_kv(doc, "field").unwrap_or(
      to_snake_case(target) + "s",
    )
    if !target.is_empty() && !fk.is_empty() {
      return Some({
        kind: "has_many",
        field_name,
        target,
        fk,
        target_table,
        key_type,
      })
    }
  } else if doc.has_prefix("#orm.belongs_to") {
    let target = extract_attr_kv(doc, "target").unwrap_or("")
    let fk = extract_attr_kv(doc, "fk").unwrap_or("")
    let target_table = extract_attr_kv(doc, "table")
    let key_type = extract_attr_kv(doc, "key_type")
    let field_name = extract_attr_kv(doc, "field").unwrap_or(
      to_snake_case(target),
    )
    if !target.is_empty() && !fk.is_empty() {
      return Some({
        kind: "belongs_to",
        field_name,
        target,
        fk,
        target_table,
        key_type,
      })
    }
  }
  None
}

///|
fn parse_index_attr(
  table_name : String,
  raw : String,
  idx_num : Int32,
) -> @migrate.IndexDef? {
  if !raw.has_prefix("#orm.index") {
    return None
  }
  let cols_raw = extract_attr_kv(raw, "columns").unwrap_or("")
  let cols : Array[String] = []
  for part in cols_raw.split(",") {
    let c = part.trim().to_owned()
    if !c.is_empty() {
      cols.push(c)
    }
  }
  if cols.is_empty() {
    return None
  }
  let unique = extract_attr_kv(raw, "unique") == Some("true")
  let joined_cols = cols.join("_")
  let name = extract_attr_kv(raw, "name").unwrap_or(
    "idx_\{table_name}_\{joined_cols}_\{idx_num}",
  )
  Some(@migrate.IndexDef::IndexDef(name~, columns=cols, unique~))
}

///|
fn parse_fk_attr(
  table_name : String,
  col_name : String,
  raw : String,
) -> @migrate.ForeignKeyDef? {
  if !raw.has_prefix("#orm.fk") {
    return None
  }
  let ref_table = extract_attr_kv(raw, "ref_table").unwrap_or(
    extract_attr_kv(raw, "table").unwrap_or(""),
  )
  let ref_col = extract_attr_kv(raw, "ref_col").unwrap_or("id")
  if ref_table.is_empty() {
    return None
  }
  let name = extract_attr_kv(raw, "name").unwrap_or(
    "fk_\{table_name}_\{col_name}",
  )
  let on_delete = parse_fk_action(extract_attr_kv(raw, "on_delete"))
  let on_update = parse_fk_action(extract_attr_kv(raw, "on_update"))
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

///|
/// Scans trailing doc directives inside struct bodies (e.g., `/// #orm.has_many(...)` before `}`)
/// and standalone `#orm.sql(...)` + `#orm.query_fn(...)` blocks without a following `fn`.
fn extract_trailing_relations_and_standalone_sql(
  source : String,
  file : String,
) -> (Map[Int32, Array[OrmRelationMeta]], Array[OrmSqlFnSpec]) raise GenError {
  let lines : Array[String] = []
  for l in source.split("\n") {
    let s = l.to_owned()
    lines.push(
      if s.has_suffix("\r") {
        s[:s.length() - 1].to_owned()
      } else {
        s
      },
    )
  }
  let rels_by_end_line : Map[Int32, Array[OrmRelationMeta]] = Map([])
  let standalone_sql : Array[OrmSqlFnSpec] = []
  let mut pending_rels : Array[OrmRelationMeta] = []
  let mut i = 0
  while i < lines.length() {
    let t = lines[i].trim().to_owned()
    if t.has_prefix("///") {
      let body = t[3:].trim().to_owned()
      match parse_relation_attr(body) {
        Some(r) => pending_rels.push(r)
        None => ()
      }
    } else if t.has_prefix("#orm.has_many") || t.has_prefix("#orm.belongs_to") {
      match parse_relation_attr(t) {
        Some(r) => pending_rels.push(r)
        None => ()
      }
    } else if t == "}" || t.has_prefix("}") {
      if !pending_rels.is_empty() {
        rels_by_end_line[i + 1] = pending_rels.copy()
        pending_rels = []
      }
    } else if t.has_prefix("#orm.sql(") {
      let sql = extract_attr_kv(t, "sql").unwrap_or(
        match t.find("\"") {
          Some(s0) => {
            let tail = t[s0 + 1:].to_owned()
            match tail.rev_find("\"") {
              Some(s1) => tail[:s1].to_owned()
              None => ""
            }
          }
          None => ""
        },
      )
      if i + 1 < lines.length() {
        let next_line = lines[i + 1].trim().to_owned()
        if next_line.has_prefix("#orm.query_fn(") {
          let fn_name = extract_attr_kv(next_line, "name").unwrap_or(
            "custom_query",
          )
          let returns = extract_attr_kv(next_line, "returns").unwrap_or(
            "SqlRow",
          )
          let params : Array[(String, String)] = []
          match extract_attr_kv(next_line, "params") {
            Some(pstr) =>
              for entry in pstr.split(",") {
                let e = entry.trim().to_owned()
                if e.is_empty() {
                  continue
                }
                match e.find(":") {
                  Some(c) => {
                    let pname = e[:c].trim().to_owned()
                    let pty = e[c + 1:].trim().to_owned()
                    check_canonical_orm_type(pty, file, i + 2)
                    params.push((pname, pty))
                  }
                  None => ()
                }
              }
            None => ()
          }
          standalone_sql.push({ fn_name, sql, params, returns, line: i + 1, })
        }
      }
    } else if !t.is_empty() && !t.has_prefix("//") {
      // Field encountered; reset trailing-only list (field-attached relations are read via AST)
      pending_rels = []
    }
    i += 1
  }
  (rels_by_end_line, standalone_sql)
}

///|
/// Strips standalone `#orm.sql`/`#orm.query_fn` lines (not followed by `fn`) and inline struct `#orm.*` lines
/// while preserving exact line numbers so `moonbitlang/parser` parses the full module cleanly.
fn sanitize_orm_source_for_parser(source : String) -> String {
  let lines : Array[String] = []
  for l in source.split("\n") {
    let s = l.to_owned()
    lines.push(
      if s.has_suffix("\r") {
        s[:s.length() - 1].to_owned()
      } else {
        s
      },
    )
  }
  let out : Array[String] = []
  let mut brace_depth = 0
  let mut i = 0
  while i < lines.length() {
    let line = lines[i]
    let t = line.trim().to_owned()
    if brace_depth > 0 && t.has_prefix("#orm.") {
      let (o0, c0) = count_parens_outside_strings(t)
      let mut open_p = o0
      let mut close_p = c0
      out.push("")
      while open_p > close_p && i + 1 < lines.length() {
        i += 1
        let (on, cn) = count_parens_outside_strings(lines[i])
        open_p += on
        close_p += cn
        out.push("")
      }
      i += 1
      continue
    }
    if brace_depth == 0 && t.has_prefix("#orm.sql(") {
      // Check if followed by #orm.query_fn(...) without a real fn decl
      if i + 1 < lines.length() &&
        lines[i + 1].trim().to_owned().has_prefix("#orm.query_fn(") {
        out.push("")
        out.push("")
        i += 2
        continue
      }
    }
    let mut in_str = false
    let mut esc = false
    for ch in line {
      if in_str {
        if esc {
          esc = false
        } else if ch == '\\' {
          esc = true
        } else if ch == '"' {
          in_str = false
        }
      } else if ch == '"' {
        in_str = true
      } else if ch == '{' {
        brace_depth += 1
      } else if ch == '}' {
        if brace_depth > 0 {
          brace_depth -= 1
        }
      }
    }
    out.push(line)
    i += 1
  }
  out.join("\n")
}

///|
fn extract_inline_orm_field_attrs_by_line(
  source : String,
) -> Map[Int32, Array[String]] {
  let result : Map[Int32, Array[String]] = Map([])
  let lines : Array[String] = []
  for l in source.split("\n") {
    let s = l.to_owned()
    lines.push(
      if s.has_suffix("\r") {
        s[:s.length() - 1].to_owned()
      } else {
        s
      },
    )
  }
  let pending : Array[String] = []
  let mut i = 0
  while i < lines.length() {
    let t = lines[i].trim().to_owned()
    if t.has_prefix("#orm.") || t.has_prefix("/// #orm.") {
      let cleaned = if t.has_prefix("///") {
        t[3:].trim().to_owned()
      } else {
        t
      }
      let sb = StringBuilder()
      sb.write_string(cleaned)
      let (o0, c0) = count_parens_outside_strings(cleaned)
      let mut open_p = o0
      let mut close_p = c0
      while open_p > close_p && i + 1 < lines.length() {
        i += 1
        let nxt = lines[i].trim().to_owned()
        let nxt_clean = if nxt.has_prefix("///") {
          nxt[3:].trim().to_owned()
        } else {
          nxt
        }
        sb.write_char(' ')
        sb.write_string(nxt_clean)
        let (on, cn) = count_parens_outside_strings(nxt_clean)
        open_p += on
        close_p += cn
      }
      pending.push(sb.to_string())
    } else if !t.is_empty() && !t.has_prefix("///") && !t.has_prefix("//") {
      if !pending.is_empty() {
        result[i + 1] = pending.copy()
        pending.clear()
      }
    }
    i += 1
  }
  result
}

///|
fn find_orm_table_attr(attrs : Array[String]) -> String? {
  for a in attrs {
    if a == "#orm.table" ||
      a.has_prefix("#orm.table(") ||
      a == "#orm.entity" ||
      a.has_prefix("#orm.entity(") {
      return Some(a)
    }
  }
  None
}

///|
fn find_orm_sql_attr(attrs : Array[String]) -> String? {
  for a in attrs {
    if a.has_prefix("#orm.sql(") {
      return Some(a)
    }
  }
  None
}

///|
fn parse_orm_source(
  source : String,
  file : String,
) -> (Array[OrmTableSpec], Array[OrmSqlFnSpec]) raise GenError {
  let (trailing_rels, standalone_sql) = extract_trailing_relations_and_standalone_sql(
    source, file,
  )
  let inline_attrs = extract_inline_orm_field_attrs_by_line(source)
  let clean_src = sanitize_orm_source_for_parser(source)
  let impls = parse_mbt_ast(clean_src, file)
  let tables : Array[OrmTableSpec] = []
  let sql_fns : Array[OrmSqlFnSpec] = []
  for s in standalone_sql {
    sql_fns.push(s)
  }

  for item in impls {
    match item {
      @syntax.Impl::TopTypeDef(td) => {
        let top_attrs = collect_attr_strings(td.attrs, td.doc)
        let table_attr = match find_orm_table_attr(top_attrs) {
          Some(a) => a
          None => continue
        }
        let table_name = extract_attr_kv(table_attr, "name").unwrap_or(
          to_snake_case(td.tycon),
        )
        let soft_delete_col = extract_attr_kv(table_attr, "soft_delete")
        let tenant_col = extract_attr_kv(table_attr, "tenant")
        let version_col = extract_attr_kv(table_attr, "version")
        let indexes : Array[@migrate.IndexDef] = []
        let relations : Array[OrmRelationMeta] = []
        let foreign_keys : Array[@migrate.ForeignKeyDef] = []
        let mut idx_seq = 1
        for a in top_attrs {
          match parse_index_attr(table_name, a, idx_seq) {
            Some(ix) => {
              indexes.push(ix)
              idx_seq += 1
            }
            None => ()
          }
          match parse_relation_attr(a) {
            Some(r) => relations.push(r)
            None => ()
          }
        }
        match td.components {
          @syntax.TypeDesc::Record(fields~, ..) => {
            let parsed_fields : Array[OrmFieldMeta] = []
            let pk_cols : Array[String] = []
            let mut fcur = fields
            for ;; {
              match fcur {
                @list.List::Empty => break
                @list.List::More(fd, tail~) => {
                  let fline = fd.loc.start.lnum
                  check_syntax_type_canonical(
                    fd.ty,
                    file,
                    fline,
                    as_unsupported=true,
                  )
                  let f_attrs = collect_attr_strings(fd.attrs, fd.doc)
                  match inline_attrs.get(fline) {
                    Some(extra) =>
                      for a in extra {
                        if !f_attrs.contains(a) {
                          f_attrs.push(a)
                        }
                      }
                    None => ()
                  }
                  let mut is_pk = false
                  let mut auto_increment = false
                  let mut col_name = fd.name.label
                  let mut unique = false
                  let mut default_expr : String? = None
                  for a in f_attrs {
                    if a.has_prefix("#orm.pk") {
                      is_pk = true
                      auto_increment = extract_attr_kv(a, "auto_increment") ==
                        Some("true") ||
                        extract_attr_kv(a, "auto") == Some("true")
                    } else if a.has_prefix("#orm.col") {
                      match extract_attr_kv(a, "name") {
                        Some(cn) => col_name = cn
                        None => ()
                      }
                      if extract_attr_kv(a, "unique") == Some("true") {
                        unique = true
                      }
                      match extract_attr_kv(a, "default") {
                        Some(d) => default_expr = Some(d)
                        None => ()
                      }
                    } else if a.has_prefix("#orm.fk") {
                      match parse_fk_attr(table_name, col_name, a) {
                        Some(fk) => foreign_keys.push(fk)
                        None => ()
                      }
                    } else {
                      match parse_relation_attr(a) {
                        Some(r) => relations.push(r)
                        None => ()
                      }
                    }
                  }
                  if is_pk {
                    pk_cols.push(col_name)
                  }
                  parsed_fields.push({
                    field_name: fd.name.label,
                    col_name,
                    ty: render_syntax_type(fd.ty),
                    is_pk,
                    auto_increment,
                    unique,
                    default_expr,
                  })
                  fcur = tail
                }
              }
            }
            // Attach trailing struct-body relations (e.g. `/// #orm.has_many(...)` right before `}`)
            let end_line = td.loc.end.lnum
            match trailing_rels.get(end_line) {
              Some(trels) =>
                for r in trels {
                  relations.push(r)
                }
              None => ()
            }
            let composite_pk = if pk_cols.length() > 1 { pk_cols } else { [] }
            tables.push({
              struct_name: td.tycon,
              table_name,
              soft_delete_col,
              tenant_col,
              version_col,
              fields: parsed_fields,
              relations,
              indexes,
              foreign_keys,
              composite_pk,
            })
          }
          _ => ()
        }
      }
      @syntax.Impl::TopFuncDef(fun_decl~, ..) => {
        // Real `#orm.sql("SELECT ...")` attached to a MoonBit function signature!
        let attrs = collect_attr_strings(fun_decl.attrs, fun_decl.doc)
        match find_orm_sql_attr(attrs) {
          Some(sql_attr) => {
            let line = fun_decl.loc.start.lnum
            let sql = extract_attr_kv(sql_attr, "sql").unwrap_or(
              match sql_attr.find("\"") {
                Some(s0) => {
                  let tail = sql_attr[s0 + 1:].to_owned()
                  match tail.rev_find("\"") {
                    Some(s1) => tail[:s1].to_owned()
                    None => ""
                  }
                }
                None => ""
              },
            )
            let params : Array[(String, String)] = []
            match fun_decl.decl_params {
              Some(plist) => {
                let mut cur = plist
                for ;; {
                  match cur {
                    @list.List::Empty => break
                    @list.List::More(p, tail~) => {
                      match p {
                        @syntax.Parameter::Positional(binder~, ty~)
                        | @syntax.Parameter::Labelled(binder~, ty~)
                        | @syntax.Parameter::Optional(binder~, ty~, ..)
                        | @syntax.Parameter::QuestionOptional(binder~, ty~) =>
                          if binder.name != "exec" && binder.name != "self" {
                            match ty {
                              Some(t) => {
                                check_syntax_type_canonical(
                                  t,
                                  file,
                                  line,
                                  as_unsupported=true,
                                )
                                params.push(
                                  (binder.name, render_syntax_type(t)),
                                )
                              }
                              None => ()
                            }
                          }
                        @syntax.Parameter::DiscardPositional(..) => ()
                      }
                      cur = tail
                    }
                  }
                }
              }
              None => ()
            }
            let returns = match fun_decl.return_type {
              Some(rt) =>
                match unwrap_array_type(rt) {
                  Some(elem) => elem
                  None => render_syntax_type(rt)
                }
              None => "SqlRow"
            }
            sql_fns.push({
              fn_name: fun_decl.name.name,
              sql,
              params,
              returns,
              line,
            })
          }
          None => ()
        }
      }
      _ => ()
    }
  }
  (tables, sql_fns)
}

///|
/// 从带 #orm.table / #orm.entity 注解的 MoonBit 源码提取 SchemaSnapshot（含索引、外键与复合主键）
pub fn extract_orm_snapshot(
  source : String,
  file_name~ : String = "<input>",
) -> @migrate.SchemaSnapshot raise GenError {
  let (tables, _fns) = parse_orm_source(source, file_name)
  let out : Array[@migrate.TableDef] = []
  for t in tables {
    let cols : Array[@migrate.ColumnDef] = []
    for f in t.fields {
      cols.push(
        @migrate.ColumnDef::ColumnDef(
          name=f.col_name,
          sql_type=orm_type_to_sql_type(f.ty),
          nullable=f.ty.has_suffix("?"),
          primary_key=f.is_pk,
          auto_increment=f.auto_increment,
          unique=f.unique,
          default_expr?=f.default_expr,
        ),
      )
    }
    out.push(
      @migrate.TableDef::TableDef(
        name=t.table_name,
        columns=cols,
        indexes=t.indexes,
        foreign_keys=t.foreign_keys,
        composite_primary_key=t.composite_pk,
      ),
    )
  }
  { tables: out, }
}

///|
/// DB-first 逆向建模：将 SchemaSnapshot 反向生成干净的带 #orm.table 注解的 MoonBit Struct（严格遵守 ADR-013 规范拼写）
pub fn introspect_snapshot_to_mbt(snapshot : @migrate.SchemaSnapshot) -> String {
  let sb = StringBuilder()
  sb.write_string(
    "// Auto-generated by ciallo-gen orm introspect. Review and customize as needed.\n\n",
  )
  for t in snapshot.tables {
    let sname = to_pascal_case(t.name)
    sb.write_string("///|\n#orm.table(name=\"\{t.name}\")\n")
    sb.write_string("#derive(Debug, Eq)\npub(all) struct \{sname} {\n")
    for c in t.columns {
      if c.primary_key {
        let ai = if c.auto_increment { "true" } else { "false" }
        sb.write_string("  /// #orm.pk(auto_increment=\{ai})\n")
      } else if c.unique || c.default_expr is Some(_) {
        let parts : Array[String] = []
        if c.unique {
          parts.push("unique=true")
        }
        match c.default_expr {
          Some(d) => parts.push("default=\"\{d}\"")
          None => ()
        }
        let attrs = parts.join(", ")
        sb.write_string("  /// #orm.col(\{attrs})\n")
      }
      let mbt_ty = sql_type_to_orm_type(c.sql_type, c.nullable)
      sb.write_string("  \{c.name} : \{mbt_ty}\n")
    }
    sb.write_string("}\n\n")
  }
  sb.to_string()
}

///|
fn find_pk_fields(t : OrmTableSpec) -> Array[OrmFieldMeta] {
  let out : Array[OrmFieldMeta] = []
  for f in t.fields {
    if f.is_pk {
      out.push(f)
    }
  }
  out
}

///|
fn find_pk_field(t : OrmTableSpec) -> OrmFieldMeta? {
  let pks = find_pk_fields(t)
  if pks.length() == 1 {
    Some(pks[0])
  } else {
    None
  }
}

///|
/// 编译期生成 #orm.table / #orm.entity 与 #orm.sql 对应的零反射 ORM 绑定代码
/// （TableRef / Col / FromRow / UserQueries[E] 全套 CRUD+分页 / 自定义外键预加载 / 参数校验）
pub fn generate_orm_source(
  source : String,
  file_name~ : String = "<input>",
) -> String raise GenError {
  let (tables, sql_fns) = parse_orm_source(source, file_name)
  for qfn in sql_fns {
    let sql_params = extract_sql_named_params(qfn.sql)
    let declared : Map[String, Bool] = Map([])
    for pair in qfn.params {
      declared[pair.0] = true
    }
    for sp in sql_params {
      if !declared.contains(sp) {
        raise GenError::InvalidSource(
          file=file_name,
          line=qfn.line,
          message="SQL placeholder ':\{sp}' in #orm.sql is not declared in #orm.query_fn params",
        )
      }
    }
    for pair in qfn.params {
      if !sql_params.contains(pair.0) {
        raise GenError::InvalidSource(
          file=file_name,
          line=qfn.line,
          message="declared #orm.query_fn param '\{pair.0}' is never referenced in #orm.sql",
        )
      }
    }
  }

  let sb = StringBuilder()
  sb.write_string("// Code generated by ciallo-gen orm. DO NOT EDIT.\n\n")

  for t in tables {
    let snake = to_snake_case(t.struct_name)
    let sname = t.struct_name
    let ref_args : Array[String] = ["name=\"\{t.table_name}\""]
    match t.soft_delete_col {
      Some(c) => ref_args.push("soft_delete_col=\"\{c}\"")
      None => ()
    }
    match t.tenant_col {
      Some(c) => ref_args.push("tenant_col=\"\{c}\"")
      None => ()
    }
    match t.version_col {
      Some(c) => ref_args.push("version_col=\"\{c}\"")
      None => ()
    }
    let joined_ref = ref_args.join(",\n  ")
    sb.write_string(
      "///|\npub let \{snake}_table : @ast.TableRef[\{sname}] = @ast.TableRef::TableRef(\n  \{joined_ref},\n)\n\n",
    )

    for f in t.fields {
      let nullable = if f.ty.has_suffix("?") { "true" } else { "false" }
      sb.write_string(
        "///|\npub let \{snake}_col_\{f.field_name} : @ast.Col[\{sname}, \{f.ty}] = @ast.Col::Col(\n  table=\"\{t.table_name}\",\n  name=\"\{f.col_name}\",\n  nullable=\{nullable},\n)\n\n",
      )
    }

    let col_names_lit = t.fields.map(f => "\"\{f.col_name}\"").join(", ")
    sb.write_string(
      "///|\nlet \{snake}_columns : Array[String] = [\{col_names_lit}]\n\n",
    )
    sb.write_string(
      "///|\npub impl @orm_schema.FromRow for \{sname} with fn from_row(row) -> \{sname} raise @codec.DataError {\n  if row.matches_columns(\{snake}_columns) {\n    {\n",
    )
    for idx in 0..<t.fields.length() {
      let f = t.fields[idx]
      sb.write_string("      \{f.field_name}: row.decode_at(\{idx}),\n")
    }
    sb.write_string("    }\n  } else {\n    {\n")
    for f in t.fields {
      sb.write_string(
        "      \{f.field_name}: row.decode_by_name(\"\{f.col_name}\"),\n",
      )
    }
    sb.write_string("    }\n  }\n}\n\n")

    sb.write_string("///|\npub struct \{sname}Queries[E] {\n  exec : E\n}\n\n")
    sb.write_string(
      "///|\npub fn[E] \{sname}Queries::of(exec : E) -> \{sname}Queries[E] {\n  { exec, }\n}\n\n",
    )

    // 1. insert_*, New<Entity>, insert_many_*, upsert_*, upsert_many_*
    let ins_fields : Array[OrmFieldMeta] = []
    let ins_params : Array[String] = []
    let ins_cols : Array[String] = []
    let ins_vals : Array[String] = []
    for f in t.fields {
      if f.auto_increment {
        continue
      }
      ins_fields.push(f)
      if f.ty.has_suffix("?") {
        let inner = f.ty[:f.ty.length() - 1].to_owned()
        ins_params.push("\{f.field_name}? : \{inner}")
        ins_cols.push("\"\{f.col_name}\"")
        ins_vals.push("@orm_schema.ToSqlValue::to_sql_value(\{f.field_name})")
      } else {
        ins_params.push("\{f.field_name}~ : \{f.ty}")
        ins_cols.push("\"\{f.col_name}\"")
        ins_vals.push("@orm_schema.ToSqlValue::to_sql_value(\{f.field_name})")
      }
    }
    let ins_param_block = if ins_params.is_empty() {
      ""
    } else {
      "  " + ins_params.join(",\n  ") + ",\n"
    }
    let cols_lit = ins_cols.join(", ")
    let vals_block = if ins_vals.is_empty() {
      ""
    } else {
      "\n        " + ins_vals.join(",\n        ") + ",\n      "
    }
    if !ins_fields.is_empty() {
      sb.write_string(
        "///|\n#derive(Debug, Eq)\npub(all) struct New\{sname} {\n",
      )
      for f in ins_fields {
        sb.write_string("  \{f.field_name} : \{f.ty}\n")
      }
      sb.write_string("}\n\n")
    }
    sb.write_string(
      "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::insert_\{snake}(\n  self : \{sname}Queries[E],\n\{ins_param_block}  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
    )
    let tenant_line = match t.tenant_col {
      Some(tc) => "\n    tenant_col=\"\{tc}\","
      None => ""
    }
    sb.write_string(
      "  let ast = @ast.InsertAst::InsertAst(\n    table=\"\{t.table_name}\",\{tenant_line}\n    columns=[\{cols_lit}],\n    values=[\n      [\{vals_block}],\n    ],\n  )\n",
    )
    sb.write_string("  self.exec.exec_insert_ast(ast, loc)\n}\n\n")

    if !ins_fields.is_empty() {
      let item_row_vals = ins_fields.map(f => {
        "@orm_schema.ToSqlValue::to_sql_value(item.\{f.field_name})"
      })
      let item_row_block = "\n        " +
        item_row_vals.join(",\n        ") +
        ",\n      "
      let map_row_block = "{\n    [\n      " +
        item_row_vals.join(",\n      ") +
        ",\n    ]\n  }"
      sb.write_string(
        "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::insert_many_\{snake}(\n  self : \{sname}Queries[E],\n  items : Array[New\{sname}],\n  batch_size~ : Int32 = 500,\n  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
      )
      sb.write_string("  let rows = items.map(item => \{map_row_block})\n")
      sb.write_string(
        "  @query.insert_many_exec(\n    self.exec,\n    table=\"\{t.table_name}\",\{tenant_line}\n    columns=[\{cols_lit}],\n    rows~,\n    batch_size~,\n    loc~,\n  )\n}\n\n",
      )

      sb.write_string(
        "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::upsert_\{snake}(\n  self : \{sname}Queries[E],\n  item : New\{sname},\n  conflict_cols~ : Array[String],\n  update_cols~ : Array[String] = [],\n  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
      )
      sb.write_string(
        "  let on_conflict = @query.build_on_conflict(conflict_cols, update_cols~)\n",
      )
      sb.write_string(
        "  let ast = @ast.InsertAst::InsertAst(\n    table=\"\{t.table_name}\",\{tenant_line}\n    columns=[\{cols_lit}],\n    values=[\n      [\{item_row_block}],\n    ],\n    on_conflict~,\n  )\n",
      )
      sb.write_string("  self.exec.exec_insert_ast(ast, loc)\n}\n\n")

      sb.write_string(
        "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::upsert_many_\{snake}(\n  self : \{sname}Queries[E],\n  items : Array[New\{sname}],\n  conflict_cols~ : Array[String],\n  update_cols~ : Array[String] = [],\n  batch_size~ : Int32 = 500,\n  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
      )
      sb.write_string(
        "  let on_conflict = @query.build_on_conflict(conflict_cols, update_cols~)\n",
      )
      sb.write_string("  let rows = items.map(item => \{map_row_block})\n")
      sb.write_string(
        "  @query.insert_many_exec(\n    self.exec,\n    table=\"\{t.table_name}\",\{tenant_line}\n    columns=[\{cols_lit}],\n    rows~,\n    batch_size~,\n    on_conflict~,\n    loc~,\n  )\n}\n\n",
      )
    }

    // 2. PK-based methods: single PK -> *_by_id, composite PK -> *_by_pk (GEN-04: never drop extra PK columns!)
    let pk_fields = find_pk_fields(t)
    if !pk_fields.is_empty() {
      let is_composite_pk = pk_fields.length() > 1
      let method_suffix = if is_composite_pk { "by_pk" } else { "by_id" }
      let pk_params_block = if is_composite_pk {
        let parts : Array[String] = []
        for pk in pk_fields {
          parts.push("  \{pk.field_name}~ : \{pk.ty},\n")
        }
        parts.join("")
      } else {
        "  id : \{pk_fields[0].ty},\n"
      }
      let pk_where_expr = if is_composite_pk {
        let conds : Array[String] = []
        for pk in pk_fields {
          conds.push("\{snake}_col_\{pk.field_name}.eq(\{pk.field_name})")
        }
        "@ast.Expr::And([" + conds.join(", ") + "])"
      } else {
        "\{snake}_col_\{pk_fields[0].field_name}.eq(id)"
      }
      let sel_tenant_line = match t.tenant_col {
        Some(tc) => "\n    tenant_col=\"\{tc}\","
        None => ""
      }
      let sel_sd_line = match t.soft_delete_col {
        Some(sd) => "\n    soft_delete_col=\"\{sd}\","
        None => ""
      }
      // find_*_by_id / find_*_by_pk
      sb.write_string(
        "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::find_\{snake}_\{method_suffix}(\n  self : \{sname}Queries[E],\n\{pk_params_block}  loc~ : SourceLoc,\n) -> \{sname}? raise @codec.DataError {\n",
      )
      sb.write_string(
        "  let ast = @ast.SelectAst::SelectAst(\n    from_table=\"\{t.table_name}\",\{sel_tenant_line}\{sel_sd_line}\n    where_clause=\{pk_where_expr},\n    limit=1,\n  )\n",
      )
      sb.write_string(
        "  let rows = self.exec.exec_select_ast(ast, loc)\n  if rows.is_empty() {\n    None\n  } else {\n    Some(@orm_schema.FromRow::from_row(rows[0]))\n  }\n}\n\n",
      )

      // update_*_by_id / update_*_by_pk
      let patch_params : Array[String] = []
      for f in t.fields {
        if f.is_pk {
          continue
        }
        let base_ty = if f.ty.has_suffix("?") {
          f.ty[:f.ty.length() - 1].to_owned()
        } else {
          f.ty
        }
        patch_params.push(
          "\{f.field_name}~ : @ast.Patch[\{base_ty}] = @ast.Patch::Keep",
        )
      }
      let patch_block = if patch_params.is_empty() {
        ""
      } else {
        "  " + patch_params.join(",\n  ") + ",\n"
      }
      sb.write_string(
        "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::update_\{snake}_\{method_suffix}(\n  self : \{sname}Queries[E],\n\{pk_params_block}\{patch_block}  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
      )
      sb.write_string("  let sets : Array[(String, @ast.Expr)] = []\n")
      for f in t.fields {
        if f.is_pk {
          continue
        }
        sb.write_string(
          "  match \{f.field_name} {\n    @ast.Patch::Keep => ()\n    @ast.Patch::Set(v) =>\n      sets.push(\n        (\"\{f.col_name}\", @ast.Expr::Param(@orm_schema.ToSqlValue::to_sql_value(v))),\n      )\n    @ast.Patch::Clear =>\n      sets.push((\"\{f.col_name}\", @ast.Expr::Param(@orm_schema.SqlValue::Null)))\n  }\n",
        )
      }
      sb.write_string(
        "  if sets.is_empty() {\n    return @driver.ExecResult::ExecResult(rows_affected=0L)\n  }\n",
      )
      sb.write_string(
        "  let ast = @ast.UpdateAst::UpdateAst(\n    table=\"\{t.table_name}\",\{sel_tenant_line}\n    assignments=sets,\n    where_clause=\{pk_where_expr},\n  )\n",
      )
      sb.write_string("  self.exec.exec_update_ast(ast, loc)\n}\n\n")

      // delete_*_by_id / delete_*_by_pk (soft delete UPDATE when soft_delete_col configured, plus hard_delete_*)
      match t.soft_delete_col {
        Some(sd_col) => {
          sb.write_string(
            "///|\n/// Soft-deletes \{sname} by setting `\{sd_col}` (hook-safe; use `hard_delete_\{snake}_\{method_suffix}` to physically remove).\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::delete_\{snake}_\{method_suffix}(\n  self : \{sname}Queries[E],\n\{pk_params_block}  deleted_at~ : @orm_schema.SqlValue = @orm_schema.SqlValue::Int64(1L),\n  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
          )
          sb.write_string(
            "  let ast = @ast.UpdateAst::UpdateAst(\n    table=\"\{t.table_name}\",\{sel_tenant_line}\n    assignments=[(\"\{sd_col}\", @ast.Expr::Param(deleted_at))],\n    where_clause=\{pk_where_expr},\n  )\n",
          )
          sb.write_string("  self.exec.exec_update_ast(ast, loc)\n}\n\n")
          sb.write_string(
            "///|\n/// Physically deletes \{sname} by primary key (still respects tenant isolation hooks).\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::hard_delete_\{snake}_\{method_suffix}(\n  self : \{sname}Queries[E],\n\{pk_params_block}  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
          )
          sb.write_string(
            "  let ast = @ast.DeleteAst::DeleteAst(\n    table=\"\{t.table_name}\",\{sel_tenant_line}\n    where_clause=\{pk_where_expr},\n  )\n",
          )
          sb.write_string("  self.exec.exec_delete_ast(ast, loc)\n}\n\n")
        }
        None => {
          sb.write_string(
            "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::delete_\{snake}_\{method_suffix}(\n  self : \{sname}Queries[E],\n\{pk_params_block}  loc~ : SourceLoc,\n) -> @driver.ExecResult raise @codec.DataError {\n",
          )
          sb.write_string(
            "  let ast = @ast.DeleteAst::DeleteAst(\n    table=\"\{t.table_name}\",\{sel_tenant_line}\n    where_clause=\{pk_where_expr},\n  )\n",
          )
          sb.write_string("  self.exec.exec_delete_ast(ast, loc)\n}\n\n")
        }
      }
    }

    let page_tenant_line = match t.tenant_col {
      Some(tc) => "\n    tenant_col=\"\{tc}\","
      None => ""
    }
    let page_sd_line = match t.soft_delete_col {
      Some(sd) => "\n    soft_delete_col=\"\{sd}\","
      None => ""
    }
    // 3. list_*_page (offset pagination) & list_*_cursor (keyset pagination)
    sb.write_string(
      "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::list_\{snake}_page(\n  self : \{sname}Queries[E],\n  where_? : @ast.Expr,\n  order_by~ : Array[@ast.OrderBy] = [],\n  page~ : Int32 = 1,\n  page_size~ : Int32 = 20,\n  loc~ : SourceLoc,\n) -> @ciallo_schema.Page[\{sname}] raise @codec.DataError {\n",
    )
    sb.write_string(
      "  let eff_page = if page < 1 { 1 } else { page }\n  let eff_size = if page_size < 1 { 20 } else { page_size }\n  let offset_i64 = (eff_page.to_int64() - 1L) * eff_size.to_int64()\n  let offset = if offset_i64 > 2147483647L {\n    2147483647\n  } else {\n    offset_i64.to_int()\n  }\n",
    )
    sb.write_string(
      "  let count_ast = @ast.SelectAst::SelectAst(\n    columns=[\n      @ast.SelectColumn::{\n        expr: @ast.Expr::Agg(func=@ast.AggFunc::Count, expr=None),\n        alias_: None,\n      },\n    ],\n    from_table=\"\{t.table_name}\",\{page_tenant_line}\{page_sd_line}\n    where_clause?=where_,\n  )\n",
    )
    sb.write_string(
      "  let count_rows = self.exec.exec_select_ast(count_ast, loc)\n  let total : Int64 = if count_rows.is_empty() {\n    0L\n  } else {\n    count_rows[0].decode_at(0)\n  }\n",
    )
    sb.write_string(
      "  let list_ast = @ast.SelectAst::SelectAst(\n    from_table=\"\{t.table_name}\",\{page_tenant_line}\{page_sd_line}\n    where_clause?=where_,\n    order_by~,\n    limit=eff_size,\n    offset~,\n  )\n",
    )
    sb.write_string(
      "  let rows = self.exec.exec_select_ast(list_ast, loc)\n  let items : Array[\{sname}] = []\n  for r in rows {\n    items.push(@orm_schema.FromRow::from_row(r))\n  }\n  { items, total, page: eff_page, page_size: eff_size, }\n}\n\n",
    )

    sb.write_string(
      "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::list_\{snake}_cursor(\n  self : \{sname}Queries[E],\n  where_? : @ast.Expr,\n  order_by~ : Array[@ast.OrderBy] = [],\n  limit~ : Int32 = 20,\n  extract_cursor~ : (\{sname}) -> String,\n  loc~ : SourceLoc,\n) -> @ciallo_schema.CursorPage[\{sname}] raise @codec.DataError {\n",
    )
    sb.write_string(
      "  let eff_limit = if limit < 1 { 20 } else { limit }\n  let list_ast = @ast.SelectAst::SelectAst(\n    from_table=\"\{t.table_name}\",\{page_tenant_line}\{page_sd_line}\n    where_clause?=where_,\n    order_by~,\n    limit=eff_limit + 1,\n  )\n",
    )
    sb.write_string(
      "  let rows = self.exec.exec_select_ast(list_ast, loc)\n  let has_more = rows.length() > eff_limit\n  let take = if has_more { eff_limit } else { rows.length() }\n  let items : Array[\{sname}] = []\n  for i in 0..<take {\n    items.push(@orm_schema.FromRow::from_row(rows[i]))\n  }\n  let next_cursor : String? = if has_more && !items.is_empty() {\n    Some(extract_cursor(items[items.length() - 1]))\n  } else {\n    None\n  }\n  { items, next_cursor, has_more, }\n}\n\n",
    )

    sb.write_string(
      "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::list_\{snake}_composite_cursor(\n  self : \{sname}Queries[E],\n  where_? : @ast.Expr,\n  keys~ : Array[@query.CursorKeySpec],\n  after_cursor? : String,\n  limit~ : Int32 = 20,\n  extract_cursor_values~ : (\{sname}) -> Array[@orm_schema.SqlValue],\n  loc~ : SourceLoc,\n) -> @ciallo_schema.CursorPage[\{sname}] raise @codec.DataError {\n",
    )
    let comp_single = "  let ast = @ast.SelectAst::SelectAst(from_table=\"\{t.table_name}\", where_clause?=where_)"
    if page_tenant_line.is_empty() &&
      page_sd_line.is_empty() &&
      comp_single.length() <= 80 {
      sb.write_string("\{comp_single}\n")
    } else {
      sb.write_string(
        "  let ast = @ast.SelectAst::SelectAst(\n    from_table=\"\{t.table_name}\",\{page_tenant_line}\{page_sd_line}\n    where_clause?=where_,\n  )\n",
      )
    }
    sb.write_string(
      "  @query.find_composite_cursor_page_exec(\n    self.exec,\n    ast,\n    keys~,\n    after_cursor?,\n    limit~,\n    extract_cursor_values~,\n    loc~,\n  )\n}\n\n",
    )

    // 4. Anti-N+1 batch IN preloaders for both has_many and belongs_to (respecting custom table & arbitrary PK/FK types!)
    let self_pk_ty = match find_pk_field(t) {
      Some(pk) => pk.ty
      None => "Int64"
    }
    for rel in t.relations {
      let mut target_table_name = match rel.target_table {
        Some(tt) => tt
        None => "\{to_snake_case(rel.target)}s"
      }
      let mut target_tenant_col : String? = None
      let mut target_soft_delete_col : String? = None
      let mut target_pk_col = "id"
      let mut target_pk_ty = "Int64"
      for cand in tables {
        if cand.struct_name == rel.target {
          if rel.target_table is None {
            target_table_name = cand.table_name
          }
          target_tenant_col = cand.tenant_col
          target_soft_delete_col = cand.soft_delete_col
          match find_pk_field(cand) {
            Some(cpk) => {
              target_pk_col = cpk.col_name
              target_pk_ty = cpk.ty
            }
            None => ()
          }
          break
        }
      }
      let target_tenant_line = match target_tenant_col {
        Some(tc) => "\n    tenant_col=\"\{tc}\","
        None => ""
      }
      let target_sd_line = match target_soft_delete_col {
        Some(sd) => "\n    soft_delete_col=\"\{sd}\","
        None => ""
      }
      if rel.kind == "has_many" {
        let key_ty = rel.key_type.unwrap_or(self_pk_ty)
        sb.write_string(
          "///|\n/// Anti-N+1 batch IN preloader for \{sname}.\{rel.field_name} -> \{rel.target}\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::preload_\{rel.field_name}(\n  self : \{sname}Queries[E],\n  parent_ids : Array[\{key_ty}],\n  loc~ : SourceLoc,\n) -> Array[\{rel.target}] raise @codec.DataError {\n",
        )
        sb.write_string("  if parent_ids.is_empty() {\n    return []\n  }\n")
        sb.write_string(
          "  let fk_col : @ast.Col[\{rel.target}, \{key_ty}] = @ast.Col::Col(\n    table=\"\{target_table_name}\",\n    name=\"\{rel.fk}\",\n  )\n",
        )
        sb.write_string(
          "  let ast = @ast.SelectAst::SelectAst(\n    from_table=\"\{target_table_name}\",\{target_tenant_line}\{target_sd_line}\n    where_clause=fk_col.in_list(parent_ids),\n  )\n",
        )
        sb.write_string("  let rows = self.exec.exec_select_ast(ast, loc)\n")
        sb.write_string(
          "  let out : Array[\{rel.target}] = []\n  for r in rows {\n    out.push(@orm_schema.FromRow::from_row(r))\n  }\n  out\n}\n\n",
        )
      } else if rel.kind == "belongs_to" {
        // Infer FK type from local field if present, else target PK type
        let mut fk_ty = rel.key_type.unwrap_or(target_pk_ty)
        if rel.key_type is None {
          for lf in t.fields {
            if lf.col_name == rel.fk || lf.field_name == rel.fk {
              fk_ty = if lf.ty.has_suffix("?") {
                lf.ty[:lf.ty.length() - 1].to_owned()
              } else {
                lf.ty
              }
              break
            }
          }
        }
        sb.write_string(
          "///|\n/// Anti-N+1 batch IN preloader for belongs_to \{sname}.\{rel.field_name} -> \{rel.target}\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{sname}Queries::preload_\{rel.field_name}(\n  self : \{sname}Queries[E],\n  fk_ids : Array[\{fk_ty}],\n  loc~ : SourceLoc,\n) -> Array[\{rel.target}] raise @codec.DataError {\n",
        )
        sb.write_string("  if fk_ids.is_empty() {\n    return []\n  }\n")
        sb.write_string(
          "  let pk_col : @ast.Col[\{rel.target}, \{fk_ty}] = @ast.Col::Col(\n    table=\"\{target_table_name}\",\n    name=\"\{target_pk_col}\",\n  )\n",
        )
        sb.write_string(
          "  let ast = @ast.SelectAst::SelectAst(\n    from_table=\"\{target_table_name}\",\{target_tenant_line}\{target_sd_line}\n    where_clause=pk_col.in_list(fk_ids),\n  )\n",
        )
        sb.write_string("  let rows = self.exec.exec_select_ast(ast, loc)\n")
        sb.write_string(
          "  let out : Array[\{rel.target}] = []\n  for r in rows {\n    out.push(@orm_schema.FromRow::from_row(r))\n  }\n  out\n}\n\n",
        )
      }
    }
  }

  // Track C raw SQL functions
  for qfn in sql_fns {
    let param_sigs = qfn.params.map(p => "\{p.0}~ : \{p.1}").join(", ")
    let param_pairs = qfn.params
      .map(p => "(\"\{p.0}\", @orm_schema.ToSqlValue::to_sql_value(\{p.0}))")
      .join(", ")
    let p_block = if param_sigs.is_empty() { "" } else { "  \{param_sigs},\n" }
    sb.write_string(
      "///|\n#callsite(autofill(loc))\npub async fn[E : @driver.SqlExecutor] \{qfn.fn_name}(\n  exec : E,\n\{p_block}  loc~ : SourceLoc,\n) -> Array[\{qfn.returns}] raise @codec.DataError {\n",
    )
    sb.write_string(
      "  @query.raw_query(\n    exec,\n    \"\{escape_mbt_string(qfn.sql)}\",\n    params=[\{param_pairs}],\n    loc~,\n  )\n}\n\n",
    )
  }

  let out = sb.to_string()
  if out.has_suffix("\n\n") {
    out[:out.length() - 1].to_owned()
  } else {
    out
  }
}
