///|
fn has_derive_json_trait(
  top_attrs : Array[String],
  deriving : @list.List[@syntax.DerivingDirective],
) -> Bool {
  for a in top_attrs {
    if a.has_prefix("#derive(") &&
      (a.contains("ToJson") || a.contains("FromJson")) {
      return true
    }
  }
  let mut cur = deriving
  for ;; {
    match cur {
      @list.List::Empty => break
      @list.List::More(d, tail~) => {
        let tn = render_long_ident(d.type_name.name)
        if tn == "ToJson" ||
          tn == "FromJson" ||
          tn.has_suffix(".ToJson") ||
          tn.has_suffix(".FromJson") {
          return true
        }
        cur = tail
      }
    }
  }
  false
}

///|
fn is_known_non_dynamic_primitive(ty_str : String) -> Bool {
  let t = ty_str.trim().to_owned()
  match t {
    "Bool"
    | "Int32"
    | "UInt32"
    | "Int64"
    | "UInt64"
    | "Double"
    | "Float"
    | "String"
    | "Bytes"
    | "@schema.Base64Bytes"
    | "Base64Bytes"
    | "@schema.NoContent"
    | "NoContent"
    | "@id.Uuid"
    | "@id.Ulid"
    | "@id.Snowflake" => true
    _ => {
      if t.has_suffix("]") {
        let prefixes = [
          "@schema.Nullable[", "Array[", "FixedArray[", "ReadOnlyArray[", "@schema.Page[",
          "@schema.CursorPage[", "Map[String, ", "Map[String,",
        ]
        for p in prefixes {
          if t.has_prefix(p) &&
            is_known_non_dynamic_primitive(
              t[p.length():t.length() - 1].to_owned(),
            ) {
            return true
          }
        }
      }
      false
    }
  }
}

///|
fn is_ascii_upper(c : Int32) -> Bool {
  c >= 65 && c <= 90
}

///|
fn is_ascii_lower(c : Int32) -> Bool {
  c >= 97 && c <= 122
}

///|
fn ascii_lower_word(word : String) -> String {
  let sb = StringBuilder(capacity=word.length())
  for ch in word {
    let c = ch.to_int()
    if is_ascii_upper(c) {
      sb.write_char((c + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn ascii_capitalize_word(word : String) -> String {
  let sb = StringBuilder(capacity=word.length())
  let mut first = true
  for ch in word {
    let c = ch.to_int()
    if first {
      if is_ascii_lower(c) {
        sb.write_char((c - 32).unsafe_to_char())
      } else {
        sb.write_char(ch)
      }
      first = false
    } else if is_ascii_upper(c) {
      sb.write_char((c + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn split_identifier_words(raw : String) -> Array[String] {
  let chars : Array[Char] = []
  for ch in raw {
    chars.push(ch)
  }
  let words : Array[String] = []
  let cur = StringBuilder()
  let mut cur_len = 0
  let flush = () => {
    if cur_len > 0 {
      words.push(cur.to_string())
      cur.reset()
      cur_len = 0
    }
  }
  for i in 0..<chars.length() {
    let ch = chars[i]
    if ch == '_' || ch == '-' {
      flush()
      continue
    }
    let c = ch.to_int()
    if cur_len > 0 && is_ascii_upper(c) {
      let prev = chars[i - 1].to_int()
      let next_is_lower = i + 1 < chars.length() &&
        is_ascii_lower(chars[i + 1].to_int())
      if !is_ascii_upper(prev) || next_is_lower {
        flush()
      }
    }
    cur.write_char(ch)
    cur_len += 1
  }
  flush()
  words
}

///|
fn apply_rename_all(name : String, strategy : String) -> String {
  let words = split_identifier_words(name)
  if words.is_empty() {
    return name
  }
  match strategy {
    "camelCase" => {
      let sb = StringBuilder()
      for i in 0..<words.length() {
        if i == 0 {
          sb.write_string(ascii_lower_word(words[i]))
        } else {
          sb.write_string(ascii_capitalize_word(words[i]))
        }
      }
      sb.to_string()
    }
    "PascalCase" => {
      let sb = StringBuilder()
      for w in words {
        sb.write_string(ascii_capitalize_word(w))
      }
      sb.to_string()
    }
    "snake_case" => words.map(w => ascii_lower_word(w)).join("_")
    "kebab-case" => words.map(w => ascii_lower_word(w)).join("-")
    _ => name
  }
}

///|
fn find_ciallo_serde_rename_all(
  attrs : Array[String],
  file : String,
  line : Int32,
) -> String? raise GenError {
  for a in attrs {
    match split_ciallo_directive(a) {
      Some(("serde", args_str)) => {
        if has_unterminated_string_literal(args_str) {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="unterminated string literal in #ciallo.serde(...)",
          )
        }
        let args = parse_attr_args(args_str)
        let mut found : String? = None
        for pair in args {
          match pair.0 {
            "rename_all" => {
              let val = unquote_string_literal(pair.1)
              match val {
                "camelCase" | "snake_case" | "kebab-case" | "PascalCase" =>
                  found = Some(val)
                _ =>
                  raise GenError::InvalidSource(
                    file~,
                    line~,
                    message="invalid rename_all strategy '\{val}' in #ciallo.serde(...); allowed: \"camelCase\", \"snake_case\", \"kebab-case\", \"PascalCase\"",
                  )
              }
            }
            other =>
              raise GenError::InvalidSource(
                file~,
                line~,
                message="unknown parameter '\{other}' in #ciallo.serde(...) on struct; allowed: rename_all",
              )
          }
        }
        if found is Some(_) {
          return found
        }
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#ciallo.serde(...) on struct requires rename_all=\"...\"",
        )
      }
      _ => ()
    }
  }
  None
}

///|
fn find_ciallo_serde_tag(
  attrs : Array[String],
  file : String,
  line : Int32,
) -> String? raise GenError {
  for a in attrs {
    match split_ciallo_directive(a) {
      Some(("serde", args_str)) => {
        if has_unterminated_string_literal(args_str) {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="unterminated string literal in #ciallo.serde(...)",
          )
        }
        let args = parse_attr_args(args_str)
        let mut found : String? = None
        for pair in args {
          match pair.0 {
            "tag" => {
              let val = unquote_string_literal(pair.1)
              if val.is_empty() {
                raise GenError::InvalidSource(
                  file~,
                  line~,
                  message="#ciallo.serde(tag=...) requires a non-empty tag string",
                )
              }
              found = Some(val)
            }
            other =>
              raise GenError::InvalidSource(
                file~,
                line~,
                message="unknown parameter '\{other}' in #ciallo.serde(...); allowed: tag",
              )
          }
        }
        if found is Some(_) {
          return found
        }
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#ciallo.serde(...) requires tag=\"...\"",
        )
      }
      _ => ()
    }
  }
  None
}

///|
fn find_ciallo_rename(
  attrs : Array[String],
  file : String,
  line : Int32,
) -> String? raise GenError {
  for a in attrs {
    match split_ciallo_directive(a) {
      Some(("rename", args_str)) => {
        if has_unterminated_string_literal(args_str) {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="unterminated string literal in #ciallo.rename(...)",
          )
        }
        let args = parse_attr_args(args_str)
        if args.is_empty() {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="#ciallo.rename(...) requires a non-empty string value",
          )
        }
        for pair in args {
          if pair.0 != "" && pair.0 != "name" {
            raise GenError::InvalidSource(
              file~,
              line~,
              message="unknown parameter '\{pair.0}' in #ciallo.rename(...); allowed: positional string or name=\"...\"",
            )
          }
        }
        let val = unquote_string_literal(args[0].1)
        if val.is_empty() {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="#ciallo.rename(...) requires a non-empty string value",
          )
        }
        return Some(val)
      }
      _ => ()
    }
  }
  None
}

///|
fn validate_top_level_schema_attrs(
  attrs : Array[String],
  is_newtype : Bool,
  file : String,
  line : Int32,
) -> Unit raise GenError {
  for a in attrs {
    match split_ciallo_directive(a) {
      Some((kind, _)) =>
        match kind {
          "schema" | "serde" | "provider" | "desc" | "description" => ()
          "string" | "int" | "number" | "array" | "sensitive" =>
            if !is_newtype {
              raise GenError::InvalidSource(
                file~,
                line~,
                message="#ciallo.\{kind} is a field directive and cannot be placed on a non-newtype declaration",
              )
            }
          other =>
            raise GenError::InvalidSource(
              file~,
              line~,
              message="unknown top-level directive #ciallo.\{other}",
            )
        }
      None => ()
    }
  }
}

///|
fn find_ciallo_schema_attr(
  attrs : Array[String],
  file : String,
  line : Int32,
) -> (Bool, String?) raise GenError {
  for a in attrs {
    match split_ciallo_directive(a) {
      Some(("schema", args_str)) => {
        if has_unterminated_string_literal(args_str) {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="unterminated string literal in #ciallo.schema(...)",
          )
        }
        let mut custom_id : String? = None
        if !args_str.trim().is_empty() {
          let args = parse_attr_args(args_str)
          for pair in args {
            match pair.0 {
              "id" | "" => custom_id = Some(unquote_string_literal(pair.1))
              other =>
                raise GenError::InvalidSource(
                  file~,
                  line~,
                  message="unknown parameter '\{other}' in #ciallo.schema(...); allowed: id",
                )
            }
          }
        }
        return (true, custom_id)
      }
      _ => ()
    }
  }
  (false, None)
}

///|
/// Scans field-level `#ciallo.*` attributes written directly above struct fields (since
/// MoonBit's core parser treats `#...` inside struct bodies as field attributes or raw lines).
fn extract_inline_field_attrs_by_line(
  source : String,
) -> Map[Int32, Array[String]] {
  let result : Map[Int32, Array[String]] = Map([])
  let raw_lines : Array[String] = []
  for l in source.split("\n") {
    let s = l.to_owned()
    raw_lines.push(
      if s.has_suffix("\r") {
        s[:s.length() - 1].to_owned()
      } else {
        s
      },
    )
  }
  let pending : Array[String] = []
  let mut i = 0
  while i < raw_lines.length() {
    let t = raw_lines[i].trim().to_owned()
    if t.has_prefix("#ciallo.") || t.has_prefix("/// #ciallo.") {
      let cleaned = if t.has_prefix("///") {
        t[3:].trim().to_owned()
      } else {
        t
      }
      // Join multi-line #ciallo.*(...) attribute until balanced ')' outside string literals
      let sb = StringBuilder()
      sb.write_string(cleaned)
      let (o0, c0) = count_parens_outside_strings(cleaned)
      let mut open_p = o0
      let mut close_p = c0
      while open_p > close_p && i + 1 < raw_lines.length() {
        i += 1
        let nxt = raw_lines[i].trim().to_owned()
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
/// Strips `#ciallo.*` lines inside struct bodies (keeping line numbers identical with blank lines)
/// so `moonbitlang/parser` parses struct fields cleanly even when `#ciallo.string(...)` precedes a field.
fn sanitize_struct_field_attrs_preserving_lines(source : String) -> String {
  let raw_lines : Array[String] = []
  for l in source.split("\n") {
    let s = l.to_owned()
    raw_lines.push(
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
  while i < raw_lines.length() {
    let line = raw_lines[i]
    let t = line.trim().to_owned()
    if t.has_prefix("#|") || t.has_prefix("$|") {
      out.push(line)
      i += 1
      continue
    }
    if brace_depth > 0 && t.has_prefix("#ciallo.") {
      let (o0, c0) = count_parens_outside_strings(t)
      let mut open_p = o0
      let mut close_p = c0
      out.push("")
      while open_p > close_p && i + 1 < raw_lines.length() {
        i += 1
        let nxt = raw_lines[i]
        let (on, cn) = count_parens_outside_strings(nxt)
        open_p += on
        close_p += cn
        out.push("")
      }
      i += 1
      continue
    }
    let mut in_str = false
    let mut in_char = false
    let mut esc = false
    let line_len = line.length()
    let mut j = 0
    while j < line_len {
      let cu = line.code_unit_at(j)
      if in_str {
        if esc {
          esc = false
        } else if cu == '\\' {
          esc = true
        } else if cu == '"' {
          in_str = false
        }
      } else if in_char {
        if esc {
          esc = false
        } else if cu == '\\' {
          esc = true
        } else if cu == '\'' {
          in_char = false
        }
      } else if cu == '/' && j + 1 < line_len && line.code_unit_at(j + 1) == '/' {
        // Line comment (`//` or `///`): ignore any `{`/`}` on the remainder of the line
        break
      } else if cu == '"' {
        in_str = true
      } else if cu == '\'' {
        in_char = true
      } else if cu == '{' {
        brace_depth += 1
      } else if cu == '}' {
        if brace_depth > 0 {
          brace_depth -= 1
        }
      }
      j += 1
    }
    out.push(line)
    i += 1
  }
  out.join("\n")
}

///|
fn parse_schema_defs(
  source : String,
  file : String,
) -> Array[ParsedTypeDef] raise GenError {
  let inline_attrs = extract_inline_field_attrs_by_line(source)
  let clean_src = sanitize_struct_field_attrs_preserving_lines(source)
  let impls = parse_mbt_ast(clean_src, file)
  let defs : Array[ParsedTypeDef] = []
  for item in impls {
    match item {
      @syntax.Impl::TopTypeDef(td) => {
        let decl_line = td.loc.start.lnum
        let top_attrs = collect_attr_strings(td.attrs, td.doc)
        let (has_schema, custom_id) = find_ciallo_schema_attr(
          top_attrs, file, decl_line,
        )
        if !has_schema {
          // Catch misspelled #ciallo.* schema directives even if `#ciallo.schema` itself had a typo
          for a in top_attrs {
            match split_ciallo_directive(a) {
              Some(("provider", _)) => ()
              Some((other, _)) =>
                raise GenError::InvalidSource(
                  file~,
                  line=decl_line,
                  message="unknown or misplaced top-level directive #ciallo.\{other} on type '\{td.tycon}'",
                )
              None => ()
            }
          }
          continue
        }
        let is_newtype = match td.components {
          @syntax.TypeDesc::TupleStruct(_) => true
          _ => false
        }
        validate_top_level_schema_attrs(top_attrs, is_newtype, file, decl_line)
        let type_params : Array[String] = []
        let mut pcur = td.params
        for ;; {
          match pcur {
            @list.List::Empty => break
            @list.List::More(p, tail~) => {
              match p.name {
                Some(n) => type_params.push(n)
                None => ()
              }
              pcur = tail
            }
          }
        }
        let schema_id = custom_id.unwrap_or(td.tycon)
        let description = extract_doc_description(td.doc)
        let is_pub = match td.type_vis {
          @syntax.Visibility::Pub(..) => true
          _ => false
        }
        match td.components {
          @syntax.TypeDesc::Record(fields~, ..) => {
            let rename_all = find_ciallo_serde_rename_all(
              top_attrs, file, decl_line,
            )
            let parsed_fields : Array[ParsedField] = []
            let seen_wire_names : Map[String, Bool] = Map([])
            let mut has_field_rename = false
            let mut fcur = fields
            for ;; {
              match fcur {
                @list.List::Empty => break
                @list.List::More(fd, tail~) => {
                  let fline = fd.loc.start.lnum
                  check_syntax_type_canonical(fd.ty, file, fline)
                  let attr = FieldAttr::new()
                  // Inherit plain `///` field doc comment as default OpenAPI description
                  match extract_doc_description(fd.doc) {
                    Some(desc) => attr.description = Some(desc)
                    None => ()
                  }
                  // Apply AST & doc-embedded attributes
                  for a in collect_attr_strings(fd.attrs, fd.doc) {
                    ignore(apply_field_attr(a, attr, file, fline))
                  }
                  // Apply line-anchored `#ciallo.*` attributes directly above the field
                  match inline_attrs.get(fline) {
                    Some(list) =>
                      for a in list {
                        ignore(apply_field_attr(a, attr, file, fline))
                      }
                    None => ()
                  }
                  let ty_str = render_syntax_type(fd.ty)
                  let (is_optional, inner_ty, inner_ty_str) = match fd.ty {
                    @syntax.Type::Option(ty=inner, ..) =>
                      (true, inner, render_syntax_type(inner))
                    other => (false, other, ty_str)
                  }
                  let wire_name = match attr.rename {
                    Some(r) => {
                      has_field_rename = true
                      r
                    }
                    None =>
                      match rename_all {
                        Some(strat) => apply_rename_all(fd.name.label, strat)
                        None => fd.name.label
                      }
                  }
                  if seen_wire_names.contains(wire_name) {
                    raise GenError::InvalidSource(
                      file~,
                      line=fline,
                      message="duplicate JSON wire field name '\{wire_name}' in struct '\{td.tycon}'",
                    )
                  }
                  seen_wire_names[wire_name] = true
                  parsed_fields.push({
                    name: fd.name.label,
                    wire_name,
                    is_optional,
                    is_labelled: true,
                    inner_ty,
                    inner_ty_str,
                    attr,
                  })
                  fcur = tail
                }
              }
            }
            let has_custom_serde = rename_all is Some(_) || has_field_rename
            if has_custom_serde && has_derive_json_trait(top_attrs, td.deriving) {
              raise GenError::InvalidSource(
                file~,
                line=decl_line,
                message="struct '\{td.tycon}' uses #ciallo.serde(rename_all=...) or #ciallo.rename(...); remove #derive(ToJson, FromJson) because ciallo-gen generates matching ToJson/FromJson implementations automatically",
              )
            }
            defs.push({
              name: td.tycon,
              is_pub,
              type_params,
              kind: RecordStruct(fields=parsed_fields, has_custom_serde~),
              schema_id,
              description,
            })
          }
          @syntax.TypeDesc::TupleStruct(tys) =>
            match tys {
              @list.List::More(inner, tail=@list.List::Empty) => {
                check_syntax_type_canonical(inner, file, decl_line)
                let nt_attr = FieldAttr::new()
                match description {
                  Some(d) => nt_attr.description = Some(d)
                  None => ()
                }
                for a in top_attrs {
                  match split_ciallo_directive(a) {
                    Some(("schema", _)) | Some(("provider", _)) => ()
                    Some(("serde", _)) =>
                      raise GenError::InvalidSource(
                        file~,
                        line=decl_line,
                        message="#ciallo.serde(...) is not supported on newtype tuple struct '\{td.tycon}'",
                      )
                    Some(_) =>
                      ignore(apply_field_attr(a, nt_attr, file, decl_line))
                    None => ()
                  }
                }
                defs.push({
                  name: td.tycon,
                  is_pub,
                  type_params,
                  kind: NewtypeStruct(
                    inner,
                    render_syntax_type(inner),
                    nt_attr,
                    decl_line,
                  ),
                  schema_id,
                  description: nt_attr.description,
                })
              }
              _ =>
                raise GenError::UnsupportedConstruct(
                  file~,
                  line=decl_line,
                  message="#ciallo.schema only supports single-element newtype tuple structs for '\{td.tycon}'",
                )
            }
          @syntax.TypeDesc::Variant(constrs) => {
            let explicit_tag = find_ciallo_serde_tag(top_attrs, file, decl_line)
            let unit_variants : Array[(String, String)] = []
            let tagged_variants : Array[ParsedVariant] = []
            let mut has_payload = false
            let mut has_rename = false
            let mut ccur = constrs
            for ;; {
              match ccur {
                @list.List::Empty => break
                @list.List::More(c, tail~) => {
                  let cline = c.loc.start.lnum
                  let c_attrs = collect_attr_strings(c.attrs, c.doc)
                  match inline_attrs.get(cline) {
                    Some(extra) =>
                      for a in extra {
                        if !c_attrs.contains(a) {
                          c_attrs.push(a)
                        }
                      }
                    None => ()
                  }
                  let renamed = find_ciallo_rename(c_attrs, file, cline)
                  if renamed is Some(_) {
                    has_rename = true
                  }
                  let variant_field_attrs : Array[String] = []
                  for a in c_attrs {
                    match split_ciallo_directive(a) {
                      Some(("rename", _)) => ()
                      Some(_) => variant_field_attrs.push(a)
                      None => ()
                    }
                  }
                  let tag_value = renamed.unwrap_or(c.name.name)
                  let mut v_desc = extract_doc_description(c.doc)
                  let v_fields : Array[ParsedField] = []
                  match c.args {
                    Some(arg_list) => {
                      has_payload = true
                      let mut acur = arg_list
                      let mut pos_idx = 0
                      for ;; {
                        match acur {
                          @list.List::Empty => break
                          @list.List::More(param, tail=atail) => {
                            check_syntax_type_canonical(param.ty, file, cline)
                            let (fname, is_labelled) = match param.label {
                              Some(lbl) => (lbl.name, true)
                              None => (pos_idx.to_string(), false)
                            }
                            let ty_str = render_syntax_type(param.ty)
                            let (is_optional, inner_ty, inner_ty_str) = match
                              param.ty {
                              @syntax.Type::Option(ty=inner, ..) =>
                                (true, inner, render_syntax_type(inner))
                              other => (false, other, ty_str)
                            }
                            let p_attr = FieldAttr::new()
                            let pline = param.ty.loc().start.lnum
                            if pline != cline {
                              match inline_attrs.get(pline) {
                                Some(list) =>
                                  for a in list {
                                    ignore(
                                      apply_field_attr(a, p_attr, file, pline),
                                    )
                                  }
                                None => ()
                              }
                            }
                            v_fields.push({
                              name: fname,
                              wire_name: p_attr.rename.unwrap_or(fname),
                              is_optional,
                              is_labelled,
                              inner_ty,
                              inner_ty_str,
                              attr: p_attr,
                            })
                            pos_idx += 1
                            acur = atail
                          }
                        }
                      }
                      if !variant_field_attrs.is_empty() {
                        if v_fields.length() == 1 {
                          for a in variant_field_attrs {
                            ignore(
                              apply_field_attr(a, v_fields[0].attr, file, cline),
                            )
                          }
                          match v_fields[0].attr.rename {
                            Some(rn) =>
                              v_fields[0] = { ..v_fields[0], wire_name: rn, }
                            None => ()
                          }
                        } else {
                          for a in variant_field_attrs {
                            match split_ciallo_directive(a) {
                              Some((k, _)) if k == "desc" || k == "description" => {
                                let tmp = FieldAttr::new()
                                ignore(apply_field_attr(a, tmp, file, cline))
                                if tmp.description is Some(_) {
                                  v_desc = tmp.description
                                }
                              }
                              _ =>
                                raise GenError::InvalidSource(
                                  file~,
                                  line=cline,
                                  message="field-level directive '\{a}' cannot be applied to multi-field enum variant '\{c.name.name}'; attach it to a single-payload variant or individual field",
                                )
                            }
                          }
                        }
                      }
                    }
                    None => {
                      for a in variant_field_attrs {
                        match split_ciallo_directive(a) {
                          Some((k, _)) if k == "desc" || k == "description" => {
                            let tmp = FieldAttr::new()
                            ignore(apply_field_attr(a, tmp, file, cline))
                            if tmp.description is Some(_) {
                              v_desc = tmp.description
                            }
                          }
                          _ =>
                            raise GenError::InvalidSource(
                              file~,
                              line=cline,
                              message="field-level directive '\{a}' cannot be applied to unit enum variant '\{c.name.name}'",
                            )
                        }
                      }
                      unit_variants.push((c.name.name, tag_value))
                    }
                  }
                  tagged_variants.push({
                    name: c.name.name,
                    tag_value,
                    fields: v_fields,
                    description: v_desc,
                  })
                  ccur = tail
                }
              }
            }
            let has_custom_tag = match explicit_tag {
              Some(t) => t != "$tag"
              None => false
            }
            let mut has_field_rename = false
            for v in tagged_variants {
              for f in v.fields {
                if f.wire_name != f.name {
                  has_field_rename = true
                }
              }
            }
            let has_custom_serde = has_custom_tag ||
              has_rename ||
              has_field_rename ||
              (!has_payload && explicit_tag is Some(_))
            if has_custom_serde && has_derive_json_trait(top_attrs, td.deriving) {
              raise GenError::InvalidSource(
                file~,
                line=decl_line,
                message="enum '\{td.tycon}' uses #ciallo.serde(tag=...) or #ciallo.rename(...); remove #derive(ToJson, FromJson) because ciallo-gen generates matching ToJson/FromJson implementations automatically",
              )
            }
            if has_payload || explicit_tag is Some(_) {
              let tag_field = explicit_tag.unwrap_or("$tag")
              for v in tagged_variants {
                let seen_wires : Map[String, String] = Map([])
                for f in v.fields {
                  if f.wire_name == tag_field {
                    raise GenError::InvalidSource(
                      file~,
                      line=decl_line,
                      message="variant '\{v.name}' payload field '\{f.name}' (wire name '\{f.wire_name}') collides with discriminator tag field '\{tag_field}'",
                    )
                  }
                  match seen_wires.get(f.wire_name) {
                    Some(prev) =>
                      raise GenError::InvalidSource(
                        file~,
                        line=decl_line,
                        message="variant '\{v.name}' fields '\{prev}' and '\{f.name}' map to duplicate JSON wire key '\{f.wire_name}'",
                      )
                    None => seen_wires[f.wire_name] = f.name
                  }
                }
              }
              defs.push({
                name: td.tycon,
                is_pub,
                type_params,
                kind: TaggedEnum(
                  tag_field~,
                  variants=tagged_variants,
                  has_custom_serde~,
                ),
                schema_id,
                description,
              })
            } else {
              defs.push({
                name: td.tycon,
                is_pub,
                type_params,
                kind: UnitEnum(variants=unit_variants, has_custom_serde~),
                schema_id,
                description,
              })
            }
          }
          _ =>
            raise GenError::UnsupportedConstruct(
              file~,
              line=decl_line,
              message="#ciallo.schema only supports struct, newtype struct, unit enum, and tagged enum declarations",
            )
        }
      }
      _ => ()
    }
  }
  defs
}
