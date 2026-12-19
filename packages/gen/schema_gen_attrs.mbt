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
  is_pub : Bool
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
