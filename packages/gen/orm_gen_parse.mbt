///|
fn read_multiline_directive(
  lines : Array[String],
  start : Int32,
) -> (String, Int32) {
  let first_raw = lines[start].trim().to_owned()
  let first = if first_raw.has_prefix("///") {
    first_raw[3:].trim().to_owned()
  } else {
    first_raw
  }
  let sb = StringBuilder()
  sb.write_string(first)
  let (o0, c0) = count_parens_outside_strings(first)
  let mut open_p = o0
  let mut close_p = c0
  let mut idx = start
  while open_p > close_p && idx + 1 < lines.length() {
    idx += 1
    let nxt = lines[idx].trim().to_owned()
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
  (sb.to_string(), idx)
}

///|
/// Scans trailing doc directives inside struct bodies (e.g., `/// #orm.has_many(...)` before `}`)
/// and standalone `#orm.sql(...)` + `#orm.query_fn(...)` blocks (including `/// #orm.sql(...)` and multi-line).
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
    let stripped = if t.has_prefix("///") { t[3:].trim().to_owned() } else { t }
    if stripped.has_prefix("#orm.has_many") ||
      stripped.has_prefix("#orm.belongs_to") {
      let (full_dir, end_idx) = read_multiline_directive(lines, i)
      match parse_relation_attr(full_dir, file, i + 1) {
        Some(r) => pending_rels.push(r)
        None => ()
      }
      i = end_idx + 1
      continue
    } else if t == "}" || t.has_prefix("}") {
      if !pending_rels.is_empty() {
        rels_by_end_line[i + 1] = pending_rels.copy()
        pending_rels = []
      }
    } else if stripped.has_prefix("#orm.sql(") {
      let start_line = i + 1
      let (sql_dir, sql_end) = read_multiline_directive(lines, i)
      let sql_pairs = match parse_orm_kv_pairs(sql_dir, file, start_line) {
        Some(("sql", p)) => p
        _ => []
      }
      validate_orm_keys("sql", sql_pairs, ["", "sql", "name"], file, start_line)
      let sql = lookup_orm_kv(sql_pairs, "sql").unwrap_or(
        lookup_orm_kv(sql_pairs, "").unwrap_or(""),
      )
      if sql_end + 1 < lines.length() {
        let next_t = lines[sql_end + 1].trim().to_owned()
        let next_stripped = if next_t.has_prefix("///") {
          next_t[3:].trim().to_owned()
        } else {
          next_t
        }
        if next_stripped.has_prefix("#orm.query_fn(") {
          let (qfn_dir, qfn_end) = read_multiline_directive(lines, sql_end + 1)
          let q_pairs = match parse_orm_kv_pairs(qfn_dir, file, sql_end + 2) {
            Some(("query_fn", p)) => p
            _ => []
          }
          validate_orm_keys(
            "query_fn",
            q_pairs,
            ["name", "params", "returns"],
            file,
            sql_end + 2,
          )
          let fn_name = lookup_orm_kv(q_pairs, "name").unwrap_or("custom_query")
          let returns = lookup_orm_kv(q_pairs, "returns").unwrap_or("SqlRow")
          let params : Array[(String, String)] = []
          match lookup_orm_kv(q_pairs, "params") {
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
                    check_canonical_orm_type(pty, file, sql_end + 2)
                    params.push((pname, pty))
                  }
                  None =>
                    raise GenError::InvalidSource(
                      file~,
                      line=sql_end + 2,
                      message="invalid parameter entry '\{e}' in #orm.query_fn(params=...); expected 'name:Type'",
                    )
                }
              }
            None => ()
          }
          standalone_sql.push({
            fn_name,
            sql,
            params,
            returns,
            line: start_line,
          })
          i = qfn_end + 1
          continue
        }
      }
      i = sql_end + 1
      continue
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
      let (_sql_dir, sql_end) = read_multiline_directive(lines, i)
      if sql_end + 1 < lines.length() &&
        lines[sql_end + 1].trim().to_owned().has_prefix("#orm.query_fn(") {
        let (_q_dir, q_end) = read_multiline_directive(lines, sql_end + 1)
        for _ in i..<=q_end {
          out.push("")
        }
        i = q_end + 1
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
        let decl_line = td.loc.start.lnum
        let top_attrs = collect_attr_strings(td.attrs, td.doc)
        let table_attr = match find_orm_table_attr(top_attrs) {
          Some(a) => a
          None => {
            for a in top_attrs {
              match split_orm_directive(a) {
                Some((other, _)) =>
                  raise GenError::InvalidSource(
                    file~,
                    line=decl_line,
                    message="unknown or misplaced #orm.\{other} directive on type '\{td.tycon}'",
                  )
                None => ()
              }
            }
            continue
          }
        }
        let (table_dir_kind, table_pairs) = match
          parse_orm_kv_pairs(table_attr, file, decl_line) {
          Some(p) => p
          None => ("table", [])
        }
        validate_orm_keys(
          table_dir_kind,
          table_pairs,
          ["name", "soft_delete", "tenant", "version"],
          file,
          decl_line,
        )
        let table_name = lookup_orm_kv(table_pairs, "name").unwrap_or(
          to_snake_case(td.tycon),
        )
        let soft_delete_col = lookup_orm_kv(table_pairs, "soft_delete")
        let tenant_col = lookup_orm_kv(table_pairs, "tenant")
        let version_col = lookup_orm_kv(table_pairs, "version")
        let indexes : Array[@migrate.IndexDef] = []
        let relations : Array[OrmRelationMeta] = []
        let foreign_keys : Array[@migrate.ForeignKeyDef] = []
        let mut idx_seq = 1
        for a in top_attrs {
          match split_orm_directive(a) {
            Some(("table", _)) | Some(("entity", _)) => ()
            Some(("index", _)) =>
              match parse_index_attr(table_name, a, idx_seq, file, decl_line) {
                Some(ix) => {
                  indexes.push(ix)
                  idx_seq += 1
                }
                None => ()
              }
            Some(("has_many", _)) | Some(("belongs_to", _)) =>
              match parse_relation_attr(a, file, decl_line) {
                Some(r) => relations.push(r)
                None => ()
              }
            Some((other, _)) =>
              raise GenError::InvalidSource(
                file~,
                line=decl_line,
                message="unknown #orm.\{other} directive on table '\{td.tycon}'; allowed: table, entity, index, has_many, belongs_to",
              )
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
                    match parse_orm_kv_pairs(a, file, fline) {
                      Some(("pk", pairs)) => {
                        validate_orm_keys(
                          "pk",
                          pairs,
                          ["auto_increment", "auto"],
                          file,
                          fline,
                        )
                        is_pk = true
                        let ai1 = parse_orm_bool_param(
                          lookup_orm_kv(pairs, "auto_increment"),
                          "auto_increment",
                          "pk",
                          file,
                          fline,
                        )
                        let ai2 = parse_orm_bool_param(
                          lookup_orm_kv(pairs, "auto"),
                          "auto",
                          "pk",
                          file,
                          fline,
                        )
                        auto_increment = ai1 || ai2
                      }
                      Some(("col", pairs)) => {
                        validate_orm_keys(
                          "col",
                          pairs,
                          ["name", "unique", "default"],
                          file,
                          fline,
                        )
                        match lookup_orm_kv(pairs, "name") {
                          Some(cn) => col_name = cn
                          None => ()
                        }
                        if parse_orm_bool_param(
                            lookup_orm_kv(pairs, "unique"),
                            "unique",
                            "col",
                            file,
                            fline,
                          ) {
                          unique = true
                        }
                        match lookup_orm_kv(pairs, "default") {
                          Some(d) => default_expr = Some(d)
                          None => ()
                        }
                      }
                      Some(("fk", _)) =>
                        match
                          parse_fk_attr(table_name, col_name, a, file, fline) {
                          Some(fk) => foreign_keys.push(fk)
                          None => ()
                        }
                      Some(("has_many", _)) | Some(("belongs_to", _)) =>
                        match parse_relation_attr(a, file, fline) {
                          Some(r) => relations.push(r)
                          None => ()
                        }
                      Some((other, _)) =>
                        raise GenError::InvalidSource(
                          file~,
                          line=fline,
                          message="unknown #orm.\{other} directive on field '\{fd.name.label}'; allowed: pk, col, fk, has_many, belongs_to",
                        )
                      None => ()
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
        let line = fun_decl.loc.start.lnum
        let attrs = collect_attr_strings(fun_decl.attrs, fun_decl.doc)
        for a in attrs {
          match split_orm_directive(a) {
            Some(("sql", _)) | Some(("query_fn", _)) => ()
            Some((other, _)) =>
              raise GenError::InvalidSource(
                file~,
                line~,
                message="unknown #orm.\{other} directive on function '\{fun_decl.name.name}'; allowed: sql, query_fn",
              )
            None => ()
          }
        }
        match find_orm_sql_attr(attrs) {
          Some(sql_attr) => {
            let sql_pairs = match parse_orm_kv_pairs(sql_attr, file, line) {
              Some(("sql", p)) => p
              _ => []
            }
            validate_orm_keys("sql", sql_pairs, ["", "sql", "name"], file, line)
            let sql = lookup_orm_kv(sql_pairs, "sql").unwrap_or(
              lookup_orm_kv(sql_pairs, "").unwrap_or(""),
            )
            let target_fn_name = lookup_orm_kv(sql_pairs, "name").unwrap_or(
              fun_decl.name.name,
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
              fn_name: target_fn_name,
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
