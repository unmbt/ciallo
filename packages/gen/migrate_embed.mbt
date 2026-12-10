///|
fn is_valid_lower_ident(s : String) -> Bool {
  if s.is_empty() || s == "_" || is_mbt_keyword(s) {
    return false
  }
  match s {
    "abstract"
    | "and"
    | "async"
    | "declare"
    | "defer"
    | "derive"
    | "dyn"
    | "enumview"
    | "extend"
    | "false"
    | "fnalias"
    | "import"
    | "init"
    | "interface"
    | "letrec"
    | "loop"
    | "main"
    | "module"
    | "not"
    | "open"
    | "or"
    | "package"
    | "readonly"
    | "Self"
    | "suberror"
    | "traitalias"
    | "true"
    | "typealias"
    | "use"
    | "using"
    | "virtual"
    | "where" => return false
    _ => ()
  }
  let mut idx = 0
  for ch in s {
    let ok = if idx == 0 {
      (ch >= 'a' && ch <= 'z') || ch == '_'
    } else {
      (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_'
    }
    if !ok {
      return false
    }
    idx += 1
  }
  true
}

///|
fn normalize_crlf_to_lf(raw : String) -> String {
  if !raw.contains("\r") {
    return raw
  }
  let sb = StringBuilder(capacity=raw.length())
  let mut prev_cr = false
  for ch in raw {
    if prev_cr {
      if ch == '\n' {
        sb.write_char('\n')
        prev_cr = false
      } else if ch == '\r' {
        sb.write_char('\r')
      } else {
        sb.write_char('\r')
        sb.write_char(ch)
        prev_cr = false
      }
    } else if ch == '\r' {
      prev_cr = true
    } else {
      sb.write_char(ch)
    }
  }
  if prev_cr {
    sb.write_char('\r')
  }
  sb.to_string()
}

///|
fn split_migration_stem(
  file_name : String,
  stem : String,
) -> (String, String) raise GenError {
  if stem.is_empty() {
    raise GenError::InvalidSource(
      file=file_name,
      line=1,
      message="migration filename stem must not be empty",
    )
  }
  match stem.find("_") {
    Some(0) =>
      raise GenError::InvalidSource(
        file=file_name,
        line=1,
        message="migration version prefix before '_' must not be empty",
      )
    Some(idx) => {
      let version = stem[:idx].to_owned()
      let mig_name = stem[idx + 1:].to_owned()
      if mig_name.is_empty() {
        raise GenError::InvalidSource(
          file=file_name,
          line=1,
          message="migration name after '_' must not be empty",
        )
      }
      (version, mig_name)
    }
    None => (stem, stem)
  }
}

///|
/// Collects and deterministically sorts migration files from `(file_name, content)` pairs.
/// Supports both Wrangler single-file `<version>_<name>.sql` and paired
/// `<version>_<name>.up.sql` + optional `<version>_<name>.down.sql` conventions.
pub fn collect_migration_files(
  entries : Array[(String, String)],
) -> Array[@migrate.MigrationFile] raise GenError {
  let down_by_stem : Map[String, (String, String)] = Map([])
  let up_entries : Array[(String, String, String, Bool)] = []

  // Sort input entries by filename first so error reporting is deterministic
  let sorted_entries = entries.copy()
  sorted_entries.sort_by((a, b) => a.0.compare(b.0))

  for pair in sorted_entries {
    let (file_name, content) = pair
    if !file_name.has_suffix(".sql") {
      continue
    }
    if file_name.has_suffix(".down.sql") {
      let stem = file_name[:file_name.length() - 9].to_owned()
      if down_by_stem.contains(stem) {
        raise GenError::InvalidSource(
          file=file_name,
          line=1,
          message="duplicate down migration file for '\{stem}'",
        )
      }
      down_by_stem[stem] = (file_name, content)
    } else if file_name.has_suffix(".up.sql") {
      let stem = file_name[:file_name.length() - 7].to_owned()
      up_entries.push((file_name, stem, content, true))
    } else {
      let stem = file_name[:file_name.length() - 4].to_owned()
      up_entries.push((file_name, stem, content, false))
    }
  }

  let seen_versions : Map[String, String] = Map([])
  let paired_down_stems : Map[String, Bool] = Map([])
  let out : Array[@migrate.MigrationFile] = []

  for item in up_entries {
    let (file_name, stem, up_raw, is_up_suffix) = item
    let (version, mig_name) = split_migration_stem(file_name, stem)
    match seen_versions.get(version) {
      Some(existing_file) =>
        raise GenError::InvalidSource(
          file=file_name,
          line=1,
          message="duplicate migration version '\{version}' (already defined by '\{existing_file}')",
        )
      None => seen_versions[version] = file_name
    }
    let down_sql : String? = if is_up_suffix {
      match down_by_stem.get(stem) {
        Some((_, down_raw)) => {
          paired_down_stems[stem] = true
          Some(normalize_crlf_to_lf(down_raw))
        }
        None => None
      }
    } else {
      if down_by_stem.contains(stem) {
        raise GenError::InvalidSource(
          file=file_name,
          line=1,
          message="cannot pair '\{stem}.down.sql' with single-file '\{file_name}'; rename to '\{stem}.up.sql'",
        )
      }
      None
    }
    out.push({
      version,
      name: mig_name,
      up_sql: normalize_crlf_to_lf(up_raw),
      down_sql,
    })
  }

  for stem, down_info in down_by_stem {
    if !paired_down_stems.contains(stem) {
      raise GenError::InvalidSource(
        file=down_info.0,
        line=1,
        message="orphan down migration '\{down_info.0}' has no matching '\{stem}.up.sql'",
      )
    }
  }

  out.sort_by((a, b) => {
    let vc = a.version.compare(b.version)
    if vc != 0 {
      vc
    } else {
      a.name.compare(b.name)
    }
  })
  out
}

///|
fn can_use_raw_multiline(sql : String) -> Bool {
  if sql.is_empty() {
    return false
  }
  for ch in sql {
    let code = ch.to_int()
    if ch == '\r' || (code < 32 && ch != '\n' && ch != '\t') || code == 127 {
      return false
    }
  }
  true
}

///|
fn write_mbt_quoted_string(sb : StringBuilder, s : String) -> Unit {
  sb.write_char('"')
  for ch in s {
    match ch {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => {
        let code = ch.to_int()
        if code < 32 || code == 127 {
          sb.write_string("\\u{")
          let hex_digits = "0123456789abcdef"
          let hi = (code >> 4) & 0xf
          let lo = code & 0xf
          sb.write_char(hex_digits.code_unit_at(hi).to_int().unsafe_to_char())
          sb.write_char(hex_digits.code_unit_at(lo).to_int().unsafe_to_char())
          sb.write_char('}')
        } else {
          sb.write_char(ch)
        }
      }
    }
  }
  sb.write_char('"')
}

///|
fn write_sql_binding(
  sb : StringBuilder,
  var_name : String,
  raw_sql : String,
) -> Unit {
  let sql = normalize_crlf_to_lf(raw_sql)
  if can_use_raw_multiline(sql) {
    sb.write_string("  let \{var_name} =\n")
    for line in sql.split("\n") {
      sb.write_string("    #|")
      sb.write_string(line.to_owned())
      sb.write_char('\n')
    }
  } else {
    sb.write_string("  let \{var_name} = ")
    write_mbt_quoted_string(sb, sql)
    sb.write_char('\n')
  }
}

///|
fn format_mbt_quoted_string(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 2)
  write_mbt_quoted_string(sb, s)
  sb.to_string()
}

///|
fn write_migration_struct_multiline(
  sb : StringBuilder,
  ver_lit : String,
  name_lit : String,
  up_ident : String,
  down_expr : String,
) -> Unit {
  sb.write_string("    {\n")
  sb.write_string("      version: \{ver_lit},\n")
  sb.write_string("      name: \{name_lit},\n")
  sb.write_string("      up_sql: \{up_ident},\n")
  sb.write_string("      down_sql: \{down_expr},\n")
  sb.write_string("    },\n")
}

///|
/// Generates deterministic, `moon fmt`-clean MoonBit source code exporting
/// `pub fn <fn_name>() -> Array[@<migrate_alias>.MigrationFile]`.
pub fn generate_migrations_embed_source(
  migrations : Array[@migrate.MigrationFile],
  fn_name~ : String = "app_migrations",
  migrate_alias~ : String = "migrate",
) -> String raise GenError {
  if !is_valid_lower_ident(fn_name) {
    raise GenError::InvalidSource(
      file="<cli>",
      line=1,
      message="invalid --fn-name identifier '\{fn_name}'",
    )
  }
  if !is_valid_lower_ident(migrate_alias) {
    raise GenError::InvalidSource(
      file="<cli>",
      line=1,
      message="invalid --migrate-alias identifier '\{migrate_alias}'",
    )
  }
  let sorted = migrations.copy()
  sorted.sort_by((a, b) => {
    let vc = a.version.compare(b.version)
    if vc != 0 {
      vc
    } else {
      a.name.compare(b.name)
    }
  })

  let sb = StringBuilder()
  sb.write_string("// Generated by ciallo-gen migrate embed. DO NOT EDIT.\n\n")
  sb.write_string("///|\n")
  sb.write_string(
    "pub fn \{fn_name}() -> Array[@\{migrate_alias}.MigrationFile] {\n",
  )
  if sorted.is_empty() {
    sb.write_string("  []\n")
    sb.write_string("}\n")
    return sb.to_string()
  }

  for i in 0..<sorted.length() {
    let m = sorted[i]
    write_sql_binding(sb, "sql_\{i}_up", m.up_sql)
    match m.down_sql {
      Some(down) => write_sql_binding(sb, "sql_\{i}_down", down)
      None => ()
    }
  }

  if sorted.length() == 1 {
    let m = sorted[0]
    let ver_lit = format_mbt_quoted_string(m.version)
    let name_lit = format_mbt_quoted_string(m.name)
    let up_ident = "sql_0_up"
    let down_expr = match m.down_sql {
      Some(_) => "Some(sql_0_down)"
      None => "None"
    }
    let inline_item = "{ version: \{ver_lit}, name: \{name_lit}, up_sql: \{up_ident}, down_sql: \{down_expr}, }"
    let inline_arr = "  [\{inline_item}]"
    if inline_arr.length() <= 80 {
      sb.write_string(inline_arr)
      sb.write_char('\n')
    } else {
      sb.write_string("  [\n")
      if 4 + inline_item.length() <= 80 {
        sb.write_string("    \{inline_item},\n")
      } else {
        write_migration_struct_multiline(
          sb, ver_lit, name_lit, up_ident, down_expr,
        )
      }
      sb.write_string("  ]\n")
    }
  } else {
    sb.write_string("  [\n")
    for i in 0..<sorted.length() {
      let m = sorted[i]
      let ver_lit = format_mbt_quoted_string(m.version)
      let name_lit = format_mbt_quoted_string(m.name)
      let up_ident = "sql_\{i}_up"
      let down_expr = match m.down_sql {
        Some(_) => "Some(sql_\{i}_down)"
        None => "None"
      }
      let inline_item = "{ version: \{ver_lit}, name: \{name_lit}, up_sql: \{up_ident}, down_sql: \{down_expr}, }"
      if 4 + inline_item.length() <= 80 {
        sb.write_string("    \{inline_item},\n")
      } else {
        write_migration_struct_multiline(
          sb, ver_lit, name_lit, up_ident, down_expr,
        )
      }
    }
    sb.write_string("  ]\n")
  }
  sb.write_string("}\n")
  sb.to_string()
}
