///|
/// `#ciallo.schema` code generator powered by `moonbitlang/parser` AST.
/// Handles arbitrarily nested generics (`Map[String, Array[Int32]]`), trailing commas,
/// multi-line attributes, `UInt32`/`UInt64` constraints, `Nullable[T]` inner constraints,
/// `#ciallo.sensitive`, and automatic `///` doc-comment export to OpenAPI `description`.

///|
priv struct FieldAttr {
  mut min_len : Int32?
  mut max_len : Int32?
  mut min_int : Int64?
  mut max_int : Int64?
  mut min_num : Double?
  mut max_num : Double?
  mut min_items : Int32?
  mut max_items : Int32?
  mut format : String?
  mut pattern : String?
  mut description : String?
  mut sensitive : Bool
  mut rename : String?
}

///|
fn FieldAttr::new() -> FieldAttr {
  {
    min_len: None,
    max_len: None,
    min_int: None,
    max_int: None,
    min_num: None,
    max_num: None,
    min_items: None,
    max_items: None,
    format: None,
    pattern: None,
    description: None,
    sensitive: false,
    rename: None,
  }
}

///|
fn FieldAttr::has_constraints(self : FieldAttr) -> Bool {
  self.min_len is Some(_) ||
  self.max_len is Some(_) ||
  self.min_int is Some(_) ||
  self.max_int is Some(_) ||
  self.min_num is Some(_) ||
  self.max_num is Some(_) ||
  self.min_items is Some(_) ||
  self.max_items is Some(_) ||
  self.format is Some(_) ||
  self.pattern is Some(_)
}

///|
priv struct ParsedField {
  name : String
  wire_name : String
  is_optional : Bool
  is_labelled : Bool
  inner_ty : @syntax.Type
  inner_ty_str : String
  attr : FieldAttr
}

///|
priv struct ParsedVariant {
  name : String
  tag_value : String
  fields : Array[ParsedField]
  description : String?
}

///|
priv enum ParsedKind {
  RecordStruct(fields~ : Array[ParsedField], has_custom_serde~ : Bool)
  NewtypeStruct(@syntax.Type, String, FieldAttr, Int32)
  UnitEnum(variants~ : Array[(String, String)], has_custom_serde~ : Bool)
  TaggedEnum(
    tag_field~ : String,
    variants~ : Array[ParsedVariant],
    has_custom_serde~ : Bool,
  )
}

///|
priv struct ParsedTypeDef {
  name : String
  type_params : Array[String]
  kind : ParsedKind
  schema_id : String
  description : String?
}

///|
fn unquote_string_literal(raw : String) -> String {
  let t = raw.trim().to_owned()
  if t.length() >= 2 && t.has_prefix("\"") && t.has_suffix("\"") {
    let inner = t[1:t.length() - 1].to_owned()
    let sb = StringBuilder()
    let mut esc = false
    for ch in inner {
      if esc {
        match ch {
          '\\' => sb.write_char('\\')
          '"' => sb.write_char('"')
          'n' => sb.write_char('\n')
          'r' => sb.write_char('\r')
          't' => sb.write_char('\t')
          other => {
            sb.write_char('\\')
            sb.write_char(other)
          }
        }
        esc = false
      } else if ch == '\\' {
        esc = true
      } else {
        sb.write_char(ch)
      }
    }
    if esc {
      sb.write_char('\\')
    }
    sb.to_string()
  } else {
    t
  }
}

///|
fn strip_trailing_line_comment(raw : String) -> String {
  let len = raw.length()
  let mut in_str = false
  let mut escaped = false
  for i in 0..<len {
    let cu = raw.code_unit_at(i).to_int()
    if in_str {
      if escaped {
        escaped = false
      } else if cu == 92 {
        escaped = true
      } else if cu == 34 {
        in_str = false
      }
    } else if cu == 34 {
      in_str = true
    } else if cu == 47 && i + 1 < len && raw.code_unit_at(i + 1).to_int() == 47 {
      return raw[:i].trim().to_owned()
    }
  }
  raw.trim().to_owned()
}

///|
fn has_unterminated_string_literal(raw : String) -> Bool {
  let len = raw.length()
  let mut in_str = false
  let mut escaped = false
  for i in 0..<len {
    let cu = raw.code_unit_at(i).to_int()
    if in_str {
      if escaped {
        escaped = false
      } else if cu == 92 {
        escaped = true
      } else if cu == 34 {
        in_str = false
      }
    } else if cu == 34 {
      in_str = true
    }
  }
  in_str
}

///|
fn split_directive_name_and_args(rest_raw : String) -> (String, String) {
  let rest = strip_trailing_line_comment(rest_raw)
  let len = rest.length()
  let mut lp : Int32 = -1
  let mut in_str = false
  let mut escaped = false
  for i in 0..<len {
    let cu = rest.code_unit_at(i).to_int()
    if in_str {
      if escaped {
        escaped = false
      } else if cu == 92 {
        escaped = true
      } else if cu == 34 {
        in_str = false
      }
    } else if cu == 34 {
      in_str = true
    } else if cu == 40 {
      lp = i
      break
    }
  }
  if lp < 0 {
    return (rest.trim().to_owned(), "")
  }
  let mut depth : Int32 = 0
  let mut rp : Int32 = -1
  in_str = false
  escaped = false
  for i in lp..<len {
    let cu = rest.code_unit_at(i).to_int()
    if in_str {
      if escaped {
        escaped = false
      } else if cu == 92 {
        escaped = true
      } else if cu == 34 {
        in_str = false
      }
    } else if cu == 34 {
      in_str = true
    } else if cu == 40 {
      depth = depth + 1
    } else if cu == 41 {
      depth = depth - 1
      if depth == 0 {
        rp = i
        break
      }
    }
  }
  if rp > lp {
    (rest[:lp].trim().to_owned(), rest[lp + 1:rp].to_owned())
  } else {
    // Preserve unclosed args so strict unterminated-string checks can report errors
    (rest[:lp].trim().to_owned(), rest[lp + 1:].to_owned())
  }
}

///|
fn parse_attr_args(inner : String) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let mut in_str = false
  let mut escaped = false
  let mut start = 0
  let len = inner.length()
  for i in 0..<=len {
    let is_sep = if i == len {
      true
    } else {
      // Compare raw UTF-16 code units directly so non-BMP surrogate pairs never trigger unsafe_to_char
      let cu = inner.code_unit_at(i).to_int()
      if in_str {
        if escaped {
          escaped = false
        } else if cu == 92 {
          escaped = true
        } else if cu == 34 {
          in_str = false
        }
        false
      } else if cu == 34 {
        in_str = true
        false
      } else {
        cu == 44
      }
    }
    if is_sep {
      let piece = inner[start:i].trim().to_owned()
      if !piece.is_empty() {
        // Only treat `=` as a key=value separator if it appears outside string literals
        let mut eq_idx : Int32 = -1
        let mut p_in_str = false
        let mut p_esc = false
        for pi in 0..<piece.length() {
          let pcu = piece.code_unit_at(pi).to_int()
          if p_in_str {
            if p_esc {
              p_esc = false
            } else if pcu == 92 {
              p_esc = true
            } else if pcu == 34 {
              p_in_str = false
            }
          } else if pcu == 34 {
            p_in_str = true
          } else if pcu == 61 {
            eq_idx = pi
            break
          }
        }
        if eq_idx >= 0 {
          out.push(
            (
              piece[:eq_idx].trim().to_owned(),
              piece[eq_idx + 1:].trim().to_owned(),
            ),
          )
        } else {
          out.push(("", piece))
        }
      }
      start = i + 1
    }
  }
  out
}

///|
fn split_ciallo_directive(line_trimmed : String) -> (String, String)? {
  if !line_trimmed.has_prefix("#ciallo.") {
    return None
  }
  let rest = line_trimmed[8:].to_owned()
  Some(split_directive_name_and_args(rest))
}

///|
fn parse_int_param(
  raw : String,
  key : String,
  file : String,
  line : Int32,
) -> Int32 raise GenError {
  @string.parse_int(raw) catch {
    _ =>
      raise GenError::InvalidSource(
        file~,
        line~,
        message="invalid Int32 value '\{raw}' for parameter '\{key}'",
      )
  }
}

///|
fn parse_int64_param(
  raw : String,
  key : String,
  file : String,
  line : Int32,
) -> Int64 raise GenError {
  @string.parse_int64(raw) catch {
    _ =>
      raise GenError::InvalidSource(
        file~,
        line~,
        message="invalid Int64 value '\{raw}' for parameter '\{key}'",
      )
  }
}

///|
fn parse_double_param(
  raw : String,
  key : String,
  file : String,
  line : Int32,
) -> Double raise GenError {
  @string.parse_double(raw) catch {
    _ =>
      raise GenError::InvalidSource(
        file~,
        line~,
        message="invalid Double value '\{raw}' for parameter '\{key}'",
      )
  }
}

///|
fn apply_field_attr(
  line_trimmed : String,
  attr : FieldAttr,
  file : String,
  line : Int32,
) -> Bool raise GenError {
  let (kind, args_str) = match split_ciallo_directive(line_trimmed) {
    Some(pair) => pair
    None => return false
  }
  if has_unterminated_string_literal(args_str) {
    raise GenError::InvalidSource(
      file~,
      line~,
      message="unterminated string literal in #ciallo.\{kind}(...)",
    )
  }
  let args = parse_attr_args(args_str)
  match kind {
    "string" =>
      for pair in args {
        match pair.0 {
          "min_len" =>
            attr.min_len = Some(parse_int_param(pair.1, pair.0, file, line))
          "max_len" =>
            attr.max_len = Some(parse_int_param(pair.1, pair.0, file, line))
          "format" => attr.format = Some(unquote_string_literal(pair.1))
          "pattern" => attr.pattern = Some(unquote_string_literal(pair.1))
          "desc" | "description" =>
            attr.description = Some(unquote_string_literal(pair.1))
          other =>
            raise GenError::InvalidSource(
              file~,
              line~,
              message="unknown parameter '\{other}' in #ciallo.string(...); allowed: min_len, max_len, format, pattern, desc, description",
            )
        }
      }
    "int" =>
      for pair in args {
        match pair.0 {
          "min" =>
            attr.min_int = Some(parse_int64_param(pair.1, pair.0, file, line))
          "max" =>
            attr.max_int = Some(parse_int64_param(pair.1, pair.0, file, line))
          "desc" | "description" =>
            attr.description = Some(unquote_string_literal(pair.1))
          other =>
            raise GenError::InvalidSource(
              file~,
              line~,
              message="unknown parameter '\{other}' in #ciallo.int(...); allowed: min, max, desc, description",
            )
        }
      }
    "number" =>
      for pair in args {
        match pair.0 {
          "min" =>
            attr.min_num = Some(parse_double_param(pair.1, pair.0, file, line))
          "max" =>
            attr.max_num = Some(parse_double_param(pair.1, pair.0, file, line))
          "desc" | "description" =>
            attr.description = Some(unquote_string_literal(pair.1))
          other =>
            raise GenError::InvalidSource(
              file~,
              line~,
              message="unknown parameter '\{other}' in #ciallo.number(...); allowed: min, max, desc, description",
            )
        }
      }
    "array" =>
      for pair in args {
        match pair.0 {
          "min_items" =>
            attr.min_items = Some(parse_int_param(pair.1, pair.0, file, line))
          "max_items" =>
            attr.max_items = Some(parse_int_param(pair.1, pair.0, file, line))
          "desc" | "description" =>
            attr.description = Some(unquote_string_literal(pair.1))
          other =>
            raise GenError::InvalidSource(
              file~,
              line~,
              message="unknown parameter '\{other}' in #ciallo.array(...); allowed: min_items, max_items, desc, description",
            )
        }
      }
    "sensitive" => {
      if !args.is_empty() {
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#ciallo.sensitive takes no parameters",
        )
      }
      attr.sensitive = true
    }
    "desc" | "description" => {
      if args.is_empty() {
        raise GenError::InvalidSource(
          file~,
          line~,
          message="#ciallo.\{kind} requires a description string",
        )
      }
      for pair in args {
        if pair.0 != "" && pair.0 != "desc" && pair.0 != "description" {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="unknown parameter '\{pair.0}' in #ciallo.\{kind}(...)",
          )
        }
      }
      attr.description = Some(unquote_string_literal(args[0].1))
    }
    "rename" => {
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
      attr.rename = Some(val)
    }
    other =>
      raise GenError::InvalidSource(
        file~,
        line~,
        message="unknown #ciallo.\{other} field directive; allowed: string, int, number, array, sensitive, desc, description, rename",
      )
  }
  true
}

///|
fn escape_mbt_string(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    match ch {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn emit_meta_expr(attr : FieldAttr, default_format? : String) -> String {
  let parts : Array[String] = []
  match attr.description {
    Some(d) => parts.push("description=\"\{escape_mbt_string(d)}\"")
    None => ()
  }
  match attr.format {
    Some(f) => parts.push("format=\"\{escape_mbt_string(f)}\"")
    None =>
      match default_format {
        Some(df) => parts.push("format=\"\{escape_mbt_string(df)}\"")
        None => ()
      }
  }
  match attr.pattern {
    Some(p) => parts.push("pattern=\"\{escape_mbt_string(p)}\"")
    None => ()
  }
  if parts.is_empty() {
    "@schema.SchemaMeta::SchemaMeta()"
  } else {
    let joined = parts.join(", ")
    "@schema.SchemaMeta::SchemaMeta(\{joined})"
  }
}

///|
fn emit_constrained_primitive_expr(
  base_ty : String,
  attr : FieldAttr,
  array_elem? : String,
) -> String? {
  if base_ty == "String" {
    let args : Array[String] = []
    match attr.min_len {
      Some(v) => args.push("min_len=\{v}")
      None => ()
    }
    match attr.max_len {
      Some(v) => args.push("max_len=\{v}")
      None => ()
    }
    args.push("meta=\{emit_meta_expr(attr)}")
    let joined = args.join(", ")
    Some("@schema.SchemaNode::string(\{joined})")
  } else if base_ty == "Int32" {
    let eff_min = match attr.min_int {
      Some(v) if v >= -2147483648L => v
      _ => -2147483648L
    }
    let eff_max = match attr.max_int {
      Some(v) if v <= 2147483647L => v
      _ => 2147483647L
    }
    let meta = emit_meta_expr(attr, default_format="int32")
    let args : Array[String] = [
      "min=\{eff_min}L",
      "max=\{eff_max}L",
      "meta=\{meta}",
    ]
    let joined = args.join(", ")
    Some("@schema.SchemaNode::integer(\{joined})")
  } else if base_ty == "UInt32" {
    let eff_min = match attr.min_int {
      Some(v) if v >= 0L => v
      _ => 0L
    }
    let eff_max = match attr.max_int {
      Some(v) if v <= 4294967295L => v
      _ => 4294967295L
    }
    let meta = emit_meta_expr(attr, default_format="uint32")
    let args : Array[String] = [
      "min=\{eff_min}L",
      "max=\{eff_max}L",
      "meta=\{meta}",
    ]
    let joined = args.join(", ")
    Some("@schema.SchemaNode::integer(\{joined})")
  } else if base_ty == "Int64" {
    let args : Array[String] = []
    match attr.min_int {
      Some(v) => args.push("min=\{v}L")
      None => ()
    }
    match attr.max_int {
      Some(v) => args.push("max=\{v}L")
      None => ()
    }
    let meta = emit_meta_expr(attr, default_format="int64")
    args.push("meta=\{meta}")
    let joined = args.join(", ")
    Some("@schema.SchemaNode::int64_string(\{joined})")
  } else if base_ty == "UInt64" {
    let args : Array[String] = []
    let eff_min = match attr.min_int {
      Some(v) if v >= 0L => v
      _ => 0L
    }
    args.push("min=\{eff_min}L")
    match attr.max_int {
      Some(v) => args.push("max=\{v}L")
      None => ()
    }
    let meta = emit_meta_expr(attr, default_format="uint64")
    args.push("meta=\{meta}")
    let joined = args.join(", ")
    Some("@schema.SchemaNode::int64_string(\{joined})")
  } else if base_ty == "Double" || base_ty == "Float" {
    let args : Array[String] = []
    match attr.min_num {
      Some(v) => args.push("min=\{v}")
      None => ()
    }
    match attr.max_num {
      Some(v) => args.push("max=\{v}")
      None => ()
    }
    args.push("meta=\{emit_meta_expr(attr)}")
    let joined = args.join(", ")
    Some("@schema.SchemaNode::number(\{joined})")
  } else {
    match array_elem {
      Some(elem) => {
        let args : Array[String] = ["@schema.schema_ref_of((None : \{elem}?))"]
        match attr.min_items {
          Some(v) => args.push("min_items=\{v}")
          None => ()
        }
        match attr.max_items {
          Some(v) => args.push("max_items=\{v}")
          None => ()
        }
        args.push("meta=\{emit_meta_expr(attr)}")
        let joined = args.join(", ")
        Some("@schema.SchemaNode::array(\{joined})")
      }
      None => None
    }
  }
}

///|
fn emit_field_schema_expr(
  inner_ty : @syntax.Type,
  inner_ty_str : String,
  attr : FieldAttr,
) -> String {
  if !attr.has_constraints() {
    return "@schema.schema_ref_of((None : \{inner_ty_str}?))"
  }
  // Support `Nullable[T]` (including `Nullable[Array[T]]`) inner constraint passthrough
  match unwrap_nullable_syntax_type(inner_ty) {
    Some(nullable_inner_ast) => {
      let nullable_inner = render_syntax_type(nullable_inner_ast)
      let inner_arr_elem = unwrap_array_type(nullable_inner_ast)
      match
        emit_constrained_primitive_expr(
          nullable_inner,
          attr,
          array_elem?=inner_arr_elem,
        ) {
        Some(inner_expr) => return "@schema.SchemaNode::nullable(\{inner_expr})"
        None => return "@schema.schema_ref_of((None : \{inner_ty_str}?))"
      }
    }
    None => ()
  }
  let arr_elem = unwrap_array_type(inner_ty)
  match
    emit_constrained_primitive_expr(inner_ty_str, attr, array_elem?=arr_elem) {
    Some(expr) => expr
    None => "@schema.schema_ref_of((None : \{inner_ty_str}?))"
  }
}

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
  match ty_str {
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
    | "NoContent" => true
    _ => false
  }
}

///|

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
              message="#ciallo.schema only supports struct, newtype struct, and unit enum declarations",
            )
        }
      }
      _ => ()
    }
  }
  defs
}

///|
fn format_impl_header(
  type_params : Array[String],
  type_name : String,
) -> (String, String) {
  if type_params.is_empty() {
    ("pub impl @schema.Schema for \{type_name}", type_name)
  } else {
    let bounds = type_params.map(p => "\{p} : @schema.Schema").join(", ")
    let args = type_params.join(", ")
    (
      "pub impl[\{bounds}] @schema.Schema for \{type_name}[\{args}]",
      "\{type_name}[\{args}]",
    )
  }
}

///|
fn is_schema_ignored_file(path : String) -> Bool {
  path.has_suffix("_test.mbt") ||
  path.has_suffix("_wbtest.mbt") ||
  path.has_suffix(".gen.mbt") ||
  path.has_suffix(".schema.gen.mbt") ||
  path.has_suffix(".orm_gen.mbt") ||
  path.has_suffix(".wire_gen.mbt")
}

///|
pub fn generate_schema_sources(
  files : Array[(String, String)],
) -> String raise GenError {
  let sorted = files.copy()
  sorted.sort_by((a, b) => a.0.compare(b.0))
  let all_defs : Array[ParsedTypeDef] = []
  let seen_ids : Map[String, String] = Map([])
  for pair in sorted {
    let (file, src) = pair
    if is_schema_ignored_file(file) {
      continue
    }
    let defs = parse_schema_defs(src, file)
    for d in defs {
      match seen_ids.get(d.schema_id) {
        Some(prev_file) =>
          raise GenError::InvalidSource(
            file~,
            line=1,
            message="duplicate #ciallo.schema id '\{d.schema_id}' (already defined in '\{prev_file}')",
          )
        None => seen_ids[d.schema_id] = file
      }
      all_defs.push(d)
    }
  }
  emit_schema_defs(all_defs)
}

///|
pub fn generate_schema_source(
  source : String,
  file_name~ : String = "<input>.mbt",
) -> String raise GenError {
  let defs = parse_schema_defs(source, file_name)
  let seen_ids : Map[String, Bool] = Map([])
  for d in defs {
    if seen_ids.contains(d.schema_id) {
      raise GenError::InvalidSource(
        file=file_name,
        line=1,
        message="duplicate #ciallo.schema id '\{d.schema_id}'",
      )
    }
    seen_ids[d.schema_id] = true
  }
  emit_schema_defs(defs)
}

///|
fn emit_schema_defs(defs : Array[ParsedTypeDef]) -> String {
  let sb = StringBuilder()
  sb.write_string("// Generated by unmbt/ciallo-gen; DO NOT EDIT.\n")
  for def in defs {
    let (impl_hdr, full_ty) = format_impl_header(def.type_params, def.name)
    // schema_id (OpenAPI 3.1 component-name safe: [A-Za-z0-9._-])
    sb.write_string("\n///|\n")
    sb.write_string("\{impl_hdr} with fn schema_id(_proxy) -> String? {\n")
    if def.type_params.is_empty() {
      sb.write_string("  Some(\"\{escape_mbt_string(def.schema_id)}\")\n")
    } else {
      sb.write_string("  let parts : Array[String] = []\n")
      for tp in def.type_params {
        sb.write_string(
          "  parts.push(@schema.Schema::schema_id((None : \{tp}?)).unwrap_or(\"_\"))\n",
        )
      }
      sb.write_string("  let suffix = parts.join(\"_\")\n")
      sb.write_string(
        "  Some(\"\{escape_mbt_string(def.schema_id)}__\\{suffix}\")\n",
      )
    }
    sb.write_string("}\n")

    // schema_node
    sb.write_string("\n///|\n")
    sb.write_string(
      "\{impl_hdr} with fn schema_node(_proxy) -> @schema.SchemaNode {\n",
    )
    match def.kind {
      RecordStruct(fields~, ..) => {
        sb.write_string("  @schema.SchemaNode::object(\n    [\n")
        for f in fields {
          if f.attr.sensitive {
            continue
          }
          let schema_expr = emit_field_schema_expr(
            f.inner_ty,
            f.inner_ty_str,
            f.attr,
          )
          let opt_args : Array[String] = []
          if f.is_optional {
            opt_args.push("required=false")
          }
          match f.attr.description {
            Some(d) => opt_args.push("description=\"\{escape_mbt_string(d)}\"")
            None => ()
          }
          let wire_esc = escape_mbt_string(f.wire_name)
          if opt_args.is_empty() {
            sb.write_string(
              "      @schema.ObjectField::ObjectField(\"\{wire_esc}\", \{schema_expr}),\n",
            )
          } else {
            let joined = opt_args.join(", ")
            sb.write_string(
              "      @schema.ObjectField::ObjectField(\"\{wire_esc}\", \{schema_expr}, \{joined}),\n",
            )
          }
        }
        let meta_arg = match def.description {
          Some(d) =>
            ",\n    meta=@schema.SchemaMeta::SchemaMeta(description=\"\{escape_mbt_string(d)}\")"
          None => ""
        }
        sb.write_string(
          "    ],\n    schema_id?=@schema.Schema::schema_id((None : \{full_ty}?))\{meta_arg},\n  )\n",
        )
      }
      NewtypeStruct(inner_ast, inner_ty, nt_attr, _line) => {
        let expr = emit_field_schema_expr(inner_ast, inner_ty, nt_attr)
        sb.write_string("  \{expr}\n")
      }
      UnitEnum(variants~, ..) => {
        let vlist = variants
          .map(v => "\"\{escape_mbt_string(v.1)}\"")
          .join(", ")
        sb.write_string("  @schema.SchemaNode::str_enum([\{vlist}])\n")
      }
      TaggedEnum(tag_field~, variants~, ..) => {
        if !def.type_params.is_empty() {
          sb.write_string(
            "  let base_id = @schema.Schema::schema_id((None : \{full_ty}?)).unwrap_or(\"\{escape_mbt_string(def.schema_id)}\")\n",
          )
        }
        sb.write_string("  @schema.SchemaNode::union(\n    [\n")
        for v in variants {
          sb.write_string("      @schema.SchemaNode::object(\n        [\n")
          sb.write_string(
            "          @schema.ObjectField::ObjectField(\"\{escape_mbt_string(tag_field)}\", @schema.SchemaNode::str_enum([\"\{escape_mbt_string(v.tag_value)}\"])),\n",
          )
          for f in v.fields {
            if f.attr.sensitive {
              continue
            }
            let schema_expr = emit_field_schema_expr(
              f.inner_ty,
              f.inner_ty_str,
              f.attr,
            )
            let opt_args : Array[String] = []
            if f.is_optional {
              opt_args.push("required=false")
            }
            match f.attr.description {
              Some(d) =>
                opt_args.push("description=\"\{escape_mbt_string(d)}\"")
              None => ()
            }
            if opt_args.is_empty() {
              sb.write_string(
                "          @schema.ObjectField::ObjectField(\"\{escape_mbt_string(f.wire_name)}\", \{schema_expr}),\n",
              )
            } else {
              let joined = opt_args.join(", ")
              sb.write_string(
                "          @schema.ObjectField::ObjectField(\"\{escape_mbt_string(f.wire_name)}\", \{schema_expr}, \{joined}),\n",
              )
            }
          }
          let v_meta = match v.description {
            Some(d) =>
              ",\n        meta=@schema.SchemaMeta::SchemaMeta(description=\"\{escape_mbt_string(d)}\")"
            None => ""
          }
          let v_schema_id_expr = if def.type_params.is_empty() {
            "\"\{escape_mbt_string(def.schema_id)}.\{escape_mbt_string(v.name)}\""
          } else {
            "\"\\{base_id}.\{escape_mbt_string(v.name)}\""
          }
          sb.write_string(
            "        ],\n        schema_id=\{v_schema_id_expr}\{v_meta},\n      ),\n",
          )
        }
        let u_meta = match def.description {
          Some(d) =>
            ",\n    meta=@schema.SchemaMeta::SchemaMeta(description=\"\{escape_mbt_string(d)}\")"
          None => ""
        }
        sb.write_string(
          "    ],\n    discriminator=\"\{escape_mbt_string(tag_field)}\"\{u_meta},\n  )\n",
        )
      }
    }
    sb.write_string("}\n")

    // schema_ref (cycle-safe lazy ref for named structs/enums)
    sb.write_string("\n///|\n")
    sb.write_string(
      "\{impl_hdr} with fn schema_ref(_proxy) -> @schema.SchemaNode {\n",
    )
    sb.write_string(
      "  let id = @schema.Schema::schema_id((None : \{full_ty}?)).unwrap_or(\"\{escape_mbt_string(def.schema_id)}\")\n",
    )
    sb.write_string(
      "  @schema.SchemaNode::schema_ref(id~, build=() => @schema.Schema::schema_node((None : \{full_ty}?)))\n",
    )
    sb.write_string("}\n")

    // contains_dynamic_or_sensitive (GEN-02: cycle-guarded for direct & mutual recursion)
    let emit_cycle_guarded_checks = (checks : Array[String]) => {
      if checks.is_empty() {
        sb.write_string("\n///|\n")
        sb.write_string(
          "\{impl_hdr} with fn contains_dynamic_or_sensitive(_proxy) -> Bool {\n  false\n}\n",
        )
      } else if def.type_params.is_empty() {
        let guard_name = "_ciallo_visiting_\{def.name}"
        sb.write_string("\n///|\n")
        sb.write_string("let \{guard_name} : Ref[Bool] = { val: false, }\n")
        sb.write_string("\n///|\n")
        sb.write_string(
          "\{impl_hdr} with fn contains_dynamic_or_sensitive(_proxy) -> Bool {\n",
        )
        sb.write_string("  if \{guard_name}.val {\n    return false\n  }\n")
        sb.write_string("  \{guard_name}.val = true\n")
        sb.write_string("  defer { \{guard_name}.val = false }\n")
        sb.write_string("  ")
        sb.write_string(checks.join(" || "))
        sb.write_string("\n}\n")
      } else {
        let guard_name = "_ciallo_visiting_\{def.name}"
        sb.write_string("\n///|\n")
        sb.write_string("let \{guard_name} : Map[String, Bool] = Map([])\n")
        sb.write_string("\n///|\n")
        sb.write_string(
          "\{impl_hdr} with fn contains_dynamic_or_sensitive(_proxy) -> Bool {\n",
        )
        sb.write_string(
          "  let sid = @schema.Schema::schema_id((None : \{full_ty}?)).unwrap_or(\"\{escape_mbt_string(def.schema_id)}\")\n",
        )
        sb.write_string(
          "  if \{guard_name}.contains(sid) {\n    return false\n  }\n",
        )
        sb.write_string("  \{guard_name}[sid] = true\n")
        sb.write_string("  defer \{guard_name}.remove(sid)\n")
        sb.write_string("  ")
        sb.write_string(checks.join(" || "))
        sb.write_string("\n}\n")
      }
    }
    match def.kind {
      RecordStruct(fields~, ..) => {
        let mut has_sensitive = false
        let checks : Array[String] = []
        for f in fields {
          if f.attr.sensitive {
            has_sensitive = true
          } else if f.inner_ty_str != full_ty &&
            !is_known_non_dynamic_primitive(f.inner_ty_str) {
            let expr = "@schema.Schema::contains_dynamic_or_sensitive((None : \{f.inner_ty_str}?))"
            if !checks.contains(expr) {
              checks.push(expr)
            }
          }
        }
        if has_sensitive {
          sb.write_string("\n///|\n")
          sb.write_string(
            "\{impl_hdr} with fn contains_dynamic_or_sensitive(_proxy) -> Bool {\n  true\n}\n",
          )
        } else {
          emit_cycle_guarded_checks(checks)
        }
      }
      NewtypeStruct(_inner_ast, inner_ty, nt_attr, _) =>
        if nt_attr.sensitive {
          sb.write_string("\n///|\n")
          sb.write_string(
            "\{impl_hdr} with fn contains_dynamic_or_sensitive(_proxy) -> Bool {\n  true\n}\n",
          )
        } else if inner_ty == full_ty ||
          is_known_non_dynamic_primitive(inner_ty) {
          emit_cycle_guarded_checks([])
        } else {
          emit_cycle_guarded_checks([
            "@schema.Schema::contains_dynamic_or_sensitive((None : \{inner_ty}?))",
          ])
        }
      UnitEnum(..) => emit_cycle_guarded_checks([])
      TaggedEnum(variants~, ..) => {
        let mut has_sensitive = false
        let checks : Array[String] = []
        for v in variants {
          for f in v.fields {
            if f.attr.sensitive {
              has_sensitive = true
            } else if f.inner_ty_str != full_ty &&
              !is_known_non_dynamic_primitive(f.inner_ty_str) {
              let expr = "@schema.Schema::contains_dynamic_or_sensitive((None : \{f.inner_ty_str}?))"
              if !checks.contains(expr) {
                checks.push(expr)
              }
            }
          }
        }
        if has_sensitive {
          sb.write_string("\n///|\n")
          sb.write_string(
            "\{impl_hdr} with fn contains_dynamic_or_sensitive(_proxy) -> Bool {\n  true\n}\n",
          )
        } else {
          emit_cycle_guarded_checks(checks)
        }
      }
    }

    // GEN-03: Emit matching ToJson & FromJson for structs/enums using #ciallo.serde(...) or #ciallo.rename(...)
    match def.kind {
      RecordStruct(fields~, has_custom_serde=true) => {
        let to_hdr = if def.type_params.is_empty() {
          "pub impl ToJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : ToJson").join(", ")
          "pub impl[\{b}] ToJson for \{full_ty}"
        }
        let from_hdr = if def.type_params.is_empty() {
          "pub impl FromJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : FromJson").join(", ")
          "pub impl[\{b}] FromJson for \{full_ty}"
        }
        sb.write_string("\n///|\n\{to_hdr} with fn to_json(self) -> Json {\n")
        if fields.is_empty() {
          sb.write_string("  ignore(self)\n  Json::object(Map([]))\n}\n")
        } else {
          sb.write_string("  let __m : Map[String, Json] = Map([])\n")
          for f in fields {
            let wire_esc = escape_mbt_string(f.wire_name)
            if f.is_optional {
              sb.write_string(
                "  match self.\{f.name} {\n    Some(inner) => __m[\"\{wire_esc}\"] = ToJson::to_json(inner)\n    None => ()\n  }\n",
              )
            } else {
              sb.write_string(
                "  __m[\"\{wire_esc}\"] = ToJson::to_json(self.\{f.name})\n",
              )
            }
          }
          sb.write_string("  Json::object(__m)\n}\n")
        }
        sb.write_string(
          "\n///|\npub extend \{def.name} with ToJson::{to_json}\n",
        )
        sb.write_string(
          "\n///|\n\{from_hdr} with fn from_json(json, path) -> \{full_ty} raise {\n",
        )
        if fields.is_empty() {
          sb.write_string(
            "  match json {\n    Object(_) => \{def.name}::{}\n    _ => raise path.error(\"expected JSON object for \{escape_mbt_string(def.name)}\")\n  }\n}\n",
          )
        } else {
          sb.write_string("  match json {\n    Object(__m) => {\n")
          let ctor_fields : Array[String] = []
          for idx in 0..<fields.length() {
            let f = fields[idx]
            let bind = "_f\{idx}"
            let wire_esc = escape_mbt_string(f.wire_name)
            if f.is_optional {
              if unwrap_nullable_syntax_type(f.inner_ty) is Some(_) {
                sb.write_string(
                  "      let \{bind} : \{f.inner_ty_str}? = match __m.get(\"\{wire_esc}\") {\n        None => None\n        Some(raw) => Some(FromJson::from_json(raw, path.add_key(\"\{wire_esc}\")))\n      }\n",
                )
              } else {
                sb.write_string(
                  "      let \{bind} : \{f.inner_ty_str}? = match __m.get(\"\{wire_esc}\") {\n        Some(Null) | None => None\n        Some(raw) => Some(FromJson::from_json(raw, path.add_key(\"\{wire_esc}\")))\n      }\n",
                )
              }
            } else {
              sb.write_string(
                "      let \{bind} : \{f.inner_ty_str} = match __m.get(\"\{wire_esc}\") {\n        Some(raw) => FromJson::from_json(raw, path.add_key(\"\{wire_esc}\"))\n        None => raise path.add_key(\"\{wire_esc}\").error(\"missing required field '\{wire_esc}'\")\n      }\n",
              )
            }
            ctor_fields.push("\{f.name}: \{bind}")
          }
          let ctor_joined = ctor_fields.join(", ")
          sb.write_string("      \{def.name}::{ \{ctor_joined} }\n    }\n")
          sb.write_string(
            "    _ => raise path.error(\"expected JSON object for \{escape_mbt_string(def.name)}\")\n  }\n}\n",
          )
        }
      }
      UnitEnum(variants~, has_custom_serde=true) => {
        let to_hdr = if def.type_params.is_empty() {
          "pub impl ToJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : ToJson").join(", ")
          "pub impl[\{b}] ToJson for \{full_ty}"
        }
        let from_hdr = if def.type_params.is_empty() {
          "pub impl FromJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : FromJson").join(", ")
          "pub impl[\{b}] FromJson for \{full_ty}"
        }
        sb.write_string("\n///|\n\{to_hdr} with fn to_json(self) -> Json {\n")
        sb.write_string("  match self {\n")
        for v in variants {
          sb.write_string(
            "    \{def.name}::\{v.0} => Json::string(\"\{escape_mbt_string(v.1)}\")\n",
          )
        }
        sb.write_string("  }\n}\n")
        sb.write_string(
          "\n///|\npub extend \{def.name} with ToJson::{to_json}\n",
        )
        sb.write_string(
          "\n///|\n\{from_hdr} with fn from_json(json, path) -> \{full_ty} raise {\n",
        )
        sb.write_string("  match json {\n")
        for v in variants {
          sb.write_string(
            "    String(\"\{escape_mbt_string(v.1)}\") => \{def.name}::\{v.0}\n",
          )
        }
        sb.write_string(
          "    _ => raise path.error(\"invalid enum value for \{escape_mbt_string(def.name)}\")\n",
        )
        sb.write_string("  }\n}\n")
      }
      TaggedEnum(tag_field~, variants~, has_custom_serde=true) => {
        let to_hdr = if def.type_params.is_empty() {
          "pub impl ToJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : ToJson").join(", ")
          "pub impl[\{b}] ToJson for \{full_ty}"
        }
        let from_hdr = if def.type_params.is_empty() {
          "pub impl FromJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : FromJson").join(", ")
          "pub impl[\{b}] FromJson for \{full_ty}"
        }
        let tag_esc = escape_mbt_string(tag_field)
        sb.write_string("\n///|\n\{to_hdr} with fn to_json(self) -> Json {\n")
        sb.write_string("  match self {\n")
        for v in variants {
          let tv_esc = escape_mbt_string(v.tag_value)
          if v.fields.is_empty() {
            sb.write_string(
              "    \{def.name}::\{v.name} => Json::object(Map([(\"\{tag_esc}\", Json::string(\"\{tv_esc}\"))]))\n",
            )
          } else {
            let pat_parts : Array[String] = []
            for idx in 0..<v.fields.length() {
              let f = v.fields[idx]
              let bind = "_v\{idx}"
              if f.is_labelled {
                pat_parts.push("\{f.name}=\{bind}")
              } else {
                pat_parts.push(bind)
              }
            }
            let pat_joined = pat_parts.join(", ")
            sb.write_string("    \{def.name}::\{v.name}(\{pat_joined}) => {\n")
            sb.write_string(
              "      let m : Map[String, Json] = Map([(\"\{tag_esc}\", Json::string(\"\{tv_esc}\"))])\n",
            )
            for idx in 0..<v.fields.length() {
              let f = v.fields[idx]
              let bind = "_v\{idx}"
              let fn_esc = escape_mbt_string(f.wire_name)
              if f.is_optional {
                sb.write_string(
                  "      match \{bind} {\n        Some(inner) => m[\"\{fn_esc}\"] = ToJson::to_json(inner)\n        None => ()\n      }\n",
                )
              } else {
                sb.write_string(
                  "      m[\"\{fn_esc}\"] = ToJson::to_json(\{bind})\n",
                )
              }
            }
            sb.write_string("      Json::object(m)\n    }\n")
          }
        }
        sb.write_string("  }\n}\n")
        sb.write_string(
          "\n///|\npub extend \{def.name} with ToJson::{to_json}\n",
        )
        sb.write_string(
          "\n///|\n\{from_hdr} with fn from_json(json, path) -> \{full_ty} raise {\n",
        )
        sb.write_string("  match json {\n    Object(m) =>\n")
        sb.write_string("      match m.get(\"\{tag_esc}\") {\n")
        for v in variants {
          let tv_esc = escape_mbt_string(v.tag_value)
          if v.fields.is_empty() {
            sb.write_string(
              "        Some(String(\"\{tv_esc}\")) => \{def.name}::\{v.name}\n",
            )
          } else {
            sb.write_string("        Some(String(\"\{tv_esc}\")) => {\n")
            let arg_parts : Array[String] = []
            for idx in 0..<v.fields.length() {
              let f = v.fields[idx]
              let bind = "_f\{idx}"
              let fn_esc = escape_mbt_string(f.wire_name)
              if f.is_optional {
                if unwrap_nullable_syntax_type(f.inner_ty) is Some(_) {
                  sb.write_string(
                    "          let \{bind} : \{f.inner_ty_str}? = match m.get(\"\{fn_esc}\") {\n            None => None\n            Some(raw) => Some(FromJson::from_json(raw, path.add_key(\"\{fn_esc}\")))\n          }\n",
                  )
                } else {
                  sb.write_string(
                    "          let \{bind} : \{f.inner_ty_str}? = match m.get(\"\{fn_esc}\") {\n            Some(Null) | None => None\n            Some(raw) => Some(FromJson::from_json(raw, path.add_key(\"\{fn_esc}\")))\n          }\n",
                  )
                }
              } else {
                sb.write_string(
                  "          let \{bind} : \{f.inner_ty_str} = match m.get(\"\{fn_esc}\") {\n            Some(raw) => FromJson::from_json(raw, path.add_key(\"\{fn_esc}\"))\n            None => raise path.add_key(\"\{fn_esc}\").error(\"missing required field '\{fn_esc}'\")\n          }\n",
                )
              }
              if f.is_labelled {
                arg_parts.push("\{f.name}=\{bind}")
              } else {
                arg_parts.push(bind)
              }
            }
            let arg_joined = arg_parts.join(", ")
            sb.write_string(
              "          \{def.name}::\{v.name}(\{arg_joined})\n        }\n",
            )
          }
        }
        sb.write_string(
          "        _ => raise path.add_key(\"\{tag_esc}\").error(\"unknown or missing discriminator '\{tag_esc}' for \{escape_mbt_string(def.name)}\")\n",
        )
        sb.write_string(
          "      }\n    _ => raise path.error(\"expected JSON object for \{escape_mbt_string(def.name)}\")\n  }\n}\n",
        )
      }
      _ => ()
    }
  }
  sb.to_string()
}
