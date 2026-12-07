///|
fn escape_json_pointer_segment(seg : String) -> String {
  let sb = StringBuilder()
  for ch in seg {
    if ch == '~' {
      sb.write_string("~0")
    } else if ch == '/' {
      sb.write_string("~1")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn append_pointer(base : String, seg : String) -> String {
  let escaped = escape_json_pointer_segment(seg)
  "\{base}/\{escaped}"
}

///|
fn is_signed_int_str(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  let mut i = 0
  if s.code_unit_at(0) == '-' {
    if s.length() == 1 {
      return false
    }
    i = 1
  }
  while i < s.length() {
    let c = s.code_unit_at(i).to_int()
    if c < 48 || c > 57 {
      return false
    }
    i = i + 1
  }
  true
}

///|
/// 严格安全整数提取：拒绝 NaN/Inf、超出 [-2^63, 2^63) 饱和边界以及超出 IEEE-754 安全整数范围 (±2^53-1) 的浮点值
fn as_exact_safe_int64(n : Double) -> Int64? {
  if n.is_nan() || n.is_inf() {
    return None
  }
  if n >= 9223372036854775808.0 || n < -9223372036854775808.0 {
    return None
  }
  if n.abs() > 9007199254740991.0 {
    return None
  }
  let i = n.to_int64()
  if i.to_double() == n {
    Some(i)
  } else {
    None
  }
}

///|
fn unwrap_schema_ref(node : SchemaNode) -> SchemaNode {
  match node {
    Ref(r) => unwrap_schema_ref(r.resolve())
    other => other
  }
}

///|
fn extract_variant_discriminator_value(
  variant : SchemaNode,
  tag_prop : String,
) -> String? {
  match unwrap_schema_ref(variant) {
    Object(fields~, ..) =>
      for f in fields {
        if f.name == tag_prop {
          match unwrap_schema_ref(f.schema) {
            Enum(values~, ..) if values.length() == 1 => return Some(values[0])
            _ => return None
          }
        }
      }
    _ => ()
  }
  None
}

///|
fn validate_rec(
  value : Json,
  schema : SchemaNode,
  path : String,
  issues : Array[ValidationIssue],
  ignore_additional~ : Bool = false,
  ignore_additional_self~ : Bool = false,
) -> Unit {
  match schema {
    Any => ()
    Empty =>
      match value {
        Null => ()
        _ =>
          issues.push({
            path,
            message: "expected empty/null payload",
            expected: "empty",
          })
      }
    Null =>
      match value {
        Null => ()
        _ => issues.push({ path, message: "expected null", expected: "null", })
      }
    Boolean(..) =>
      match value {
        True | False => ()
        _ =>
          issues.push({
            path,
            message: "expected boolean",
            expected: "boolean",
          })
      }
    Integer(min~, max~, ..) =>
      match value {
        Number(n, ..) =>
          match as_exact_safe_int64(n) {
            None =>
              if n.is_nan() || n.is_inf() {
                issues.push({
                  path,
                  message: "expected finite integer",
                  expected: "integer",
                })
              } else if n >= 9223372036854775808.0 ||
                n < -9223372036854775808.0 ||
                n.abs() > 9007199254740991.0 {
                issues.push({
                  path,
                  message: "integer out of IEEE-754 safe range; use Int64String",
                  expected: "safe integer",
                })
              } else {
                issues.push({
                  path,
                  message: "expected integer, got fractional number",
                  expected: "integer",
                })
              }
            Some(truncated) => {
              match min {
                Some(lo) =>
                  if truncated < lo {
                    issues.push({
                      path,
                      message: "integer must be >= \{lo}",
                      expected: "integer >= \{lo}",
                    })
                  }
                None => ()
              }
              match max {
                Some(hi) =>
                  if truncated > hi {
                    issues.push({
                      path,
                      message: "integer must be <= \{hi}",
                      expected: "integer <= \{hi}",
                    })
                  }
                None => ()
              }
            }
          }
        _ =>
          issues.push({
            path,
            message: "expected integer",
            expected: "integer",
          })
      }
    Int64String(min~, max~, meta~) =>
      match value {
        String(s) =>
          if !is_signed_int_str(s) {
            issues.push({
              path,
              message: "expected base-10 integer string",
              expected: "int64 string",
            })
          } else if meta.format == Some("uint64") {
            match (Some(@string.parse_uint64(s)) catch { _ => None }) {
              Some(u) => {
                match min {
                  Some(lo) =>
                    if lo > 0L && u < lo.reinterpret_as_uint64() {
                      issues.push({
                        path,
                        message: "uint64 must be >= \{lo}",
                        expected: "uint64 >= \{lo}",
                      })
                    }
                  None => ()
                }
                match max {
                  Some(hi) =>
                    if hi < 0L || u > hi.reinterpret_as_uint64() {
                      issues.push({
                        path,
                        message: "uint64 must be <= \{hi}",
                        expected: "uint64 <= \{hi}",
                      })
                    }
                  None => ()
                }
              }
              None =>
                issues.push({
                  path,
                  message: "invalid unsigned 64-bit integer string",
                  expected: "uint64 string",
                })
            }
          } else {
            match (Some(@string.parse_int64(s)) catch { _ => None }) {
              None =>
                issues.push({
                  path,
                  message: "int64 string out of range",
                  expected: "int64 string",
                })
              Some(v) => {
                match min {
                  Some(lo) =>
                    if v < lo {
                      issues.push({
                        path,
                        message: "int64 must be >= \{lo}",
                        expected: "int64 >= \{lo}",
                      })
                    }
                  None => ()
                }
                match max {
                  Some(hi) =>
                    if v > hi {
                      issues.push({
                        path,
                        message: "int64 must be <= \{hi}",
                        expected: "int64 <= \{hi}",
                      })
                    }
                  None => ()
                }
              }
            }
          }
        _ =>
          issues.push({
            path,
            message: "expected int64 encoded as JSON string",
            expected: "int64 string",
          })
      }
    Number(min~, max~, ..) =>
      match value {
        Number(n, ..) =>
          if n.is_nan() || n.is_inf() {
            issues.push({
              path,
              message: "expected finite number",
              expected: "finite number",
            })
          } else {
            match min {
              Some(lo) =>
                if n < lo {
                  issues.push({
                    path,
                    message: "number must be >= \{lo}",
                    expected: "number >= \{lo}",
                  })
                }
              None => ()
            }
            match max {
              Some(hi) =>
                if n > hi {
                  issues.push({
                    path,
                    message: "number must be <= \{hi}",
                    expected: "number <= \{hi}",
                  })
                }
              None => ()
            }
          }
        _ =>
          issues.push({ path, message: "expected number", expected: "number", })
      }
    String(min_len~, max_len~, meta~) =>
      match value {
        String(s) => {
          let char_len = s.char_length()
          match min_len {
            Some(lo) =>
              if char_len < lo {
                issues.push({
                  path,
                  message: "string length must be >= \{lo}",
                  expected: "string(min_len=\{lo})",
                })
              }
            None => ()
          }
          match max_len {
            Some(hi) =>
              if char_len > hi {
                issues.push({
                  path,
                  message: "string length must be <= \{hi}",
                  expected: "string(max_len=\{hi})",
                })
              }
            None => ()
          }
          match meta.format {
            Some(fmt) => validate_string_format(s, fmt, path, issues)
            None => ()
          }
          match meta.pattern {
            Some(pat) =>
              if !matches_pattern(s, pat) {
                issues.push({
                  path,
                  message: "string does not match pattern '\{pat}'",
                  expected: "pattern(\{pat})",
                })
              }
            None => ()
          }
        }
        _ =>
          issues.push({ path, message: "expected string", expected: "string", })
      }
    Array(items~, min_items~, max_items~, ..) =>
      match value {
        Array(arr) => {
          match min_items {
            Some(lo) =>
              if arr.length() < lo {
                issues.push({
                  path,
                  message: "array length must be >= \{lo}",
                  expected: "array(min_items=\{lo})",
                })
              }
            None => ()
          }
          match max_items {
            Some(hi) =>
              if arr.length() > hi {
                issues.push({
                  path,
                  message: "array length must be <= \{hi}",
                  expected: "array(max_items=\{hi})",
                })
              }
            None => ()
          }
          for i in 0..<arr.length() {
            validate_rec(
              arr[i],
              items,
              append_pointer(path, i.to_string()),
              issues,
              ignore_additional~,
            )
          }
        }
        _ =>
          issues.push({ path, message: "expected array", expected: "array", })
      }
    Record(value=val_schema, ..) =>
      match value {
        Object(map) =>
          map.each((k, v) => {
            validate_rec(
              v,
              val_schema,
              append_pointer(path, k),
              issues,
              ignore_additional~,
            )
          })
        _ =>
          issues.push({ path, message: "expected object", expected: "record", })
      }
    Object(fields~, additional_properties~, ..) =>
      match value {
        Object(map) =>
          if !additional_properties &&
            !ignore_additional &&
            !ignore_additional_self {
            let known : Map[String, Bool] = Map([])
            for f in fields {
              known[f.name] = true
              let child_path = append_pointer(path, f.name)
              match map.get(f.name) {
                Some(v) =>
                  validate_rec(
                    v,
                    f.schema,
                    child_path,
                    issues,
                    ignore_additional~,
                    ignore_additional_self=false,
                  )
                None =>
                  if f.required {
                    issues.push({
                      path: child_path,
                      message: "missing required field '\{f.name}'",
                      expected: "required",
                    })
                  }
              }
            }
            map.each((k, _v) => {
              if !known.contains(k) {
                issues.push({
                  path: append_pointer(path, k),
                  message: "unexpected additional property '\{k}'",
                  expected: "no additional properties",
                })
              }
            })
          } else {
            for f in fields {
              let child_path = append_pointer(path, f.name)
              match map.get(f.name) {
                Some(v) =>
                  validate_rec(
                    v,
                    f.schema,
                    child_path,
                    issues,
                    ignore_additional~,
                    ignore_additional_self=false,
                  )
                None =>
                  if f.required {
                    issues.push({
                      path: child_path,
                      message: "missing required field '\{f.name}'",
                      expected: "required",
                    })
                  }
              }
            }
          }
        _ =>
          issues.push({ path, message: "expected object", expected: "object", })
      }
    Enum(values~, ..) =>
      match value {
        String(s) =>
          if !values.contains(s) {
            issues.push({
              path,
              message: "value '\{s}' is not in enum",
              expected: values.join(" | "),
            })
          }
        _ =>
          issues.push({
            path,
            message: "expected enum string",
            expected: values.join(" | "),
          })
      }
    Union(variants~, discriminator~, ..) => {
      match discriminator {
        Some(tag_prop) => {
          let tag_map : Map[String, SchemaNode] = Map([])
          let known_tags : Array[String] = []
          let mut all_tagged = !variants.is_empty()
          for variant in variants {
            match extract_variant_discriminator_value(variant, tag_prop) {
              Some(tag_val) =>
                if tag_map.contains(tag_val) {
                  all_tagged = false
                } else {
                  tag_map[tag_val] = variant
                  known_tags.push(tag_val)
                }
              None => all_tagged = false
            }
          }
          if all_tagged {
            match value {
              Object(map) =>
                match map.get(tag_prop) {
                  Some(String(tag_val)) =>
                    match tag_map.get(tag_val) {
                      Some(selected) => {
                        validate_rec(
                          value,
                          selected,
                          path,
                          issues,
                          ignore_additional~,
                          ignore_additional_self~,
                        )
                        return
                      }
                      None => {
                        issues.push({
                          path: append_pointer(path, tag_prop),
                          message: "unknown discriminator value '\{tag_val}'",
                          expected: known_tags.join(" | "),
                        })
                        return
                      }
                    }
                  _ => {
                    issues.push({
                      path: append_pointer(path, tag_prop),
                      message: "missing or invalid discriminator field '\{tag_prop}'",
                      expected: known_tags.join(" | "),
                    })
                    return
                  }
                }
              _ => {
                issues.push({
                  path,
                  message: "expected object for discriminated union",
                  expected: "object",
                })
                return
              }
            }
          }
        }
        None => ()
      }
      let mut matched = false
      for variant in variants {
        let trial : Array[ValidationIssue] = []
        validate_rec(
          value,
          variant,
          path,
          trial,
          ignore_additional~,
          ignore_additional_self~,
        )
        if trial.is_empty() {
          matched = true
          break
        }
      }
      if !matched {
        issues.push({
          path,
          message: "value does not match any union variant",
          expected: "union",
        })
      }
    }
    AllOf(schemas~, ..) => {
      for sub_schema in schemas {
        validate_rec(
          value,
          sub_schema,
          path,
          issues,
          ignore_additional~,
          ignore_additional_self=true,
        )
      }
      if !ignore_additional && !ignore_additional_self {
        match value {
          Object(map) => {
            let allowed : Map[String, Bool] = Map([])
            let any_open : Ref[Bool] = { val: false, }
            let any_object : Ref[Bool] = { val: false, }
            collect_schema_all_of_fields(
              schemas, allowed, any_open, any_object, 0,
            )
            if any_object.val && !any_open.val {
              map.each((k, _v) => {
                if !allowed.contains(k) {
                  issues.push({
                    path: append_pointer(path, k),
                    message: "unexpected additional property '\{k}'",
                    expected: "declared property",
                  })
                }
              })
            }
          }
          _ => ()
        }
      }
    }
    OneOf(variants~, ..) => {
      let mut matches = 0
      for variant in variants {
        let trial : Array[ValidationIssue] = []
        validate_rec(
          value,
          variant,
          path,
          trial,
          ignore_additional~,
          ignore_additional_self~,
        )
        if trial.is_empty() {
          matches += 1
        }
      }
      if matches == 0 {
        issues.push({
          path,
          message: "value does not match any oneOf variant",
          expected: "oneOf",
        })
      } else if matches > 1 {
        issues.push({
          path,
          message: "value matches multiple oneOf variants",
          expected: "exactly one variant",
        })
      }
    }
    Nullable(inner) =>
      match value {
        Null => ()
        other =>
          validate_rec(
            other,
            inner,
            path,
            issues,
            ignore_additional~,
            ignore_additional_self~,
          )
      }
    Ref(r) =>
      validate_rec(
        value,
        r.resolve(),
        path,
        issues,
        ignore_additional~,
        ignore_additional_self~,
      )
  }
}

///|
pub fn validate_json(
  value : Json,
  schema : SchemaNode,
) -> Array[ValidationIssue] {
  let issues : Array[ValidationIssue] = []
  validate_rec(value, schema, "", issues)
  issues
}

///|
fn coerce_scalar(
  raw : String,
  schema : SchemaNode,
  path : String,
  issues : Array[ValidationIssue],
) -> Json {
  match schema {
    Ref(r) => coerce_scalar(raw, r.resolve(), path, issues)
    Nullable(inner) =>
      if raw == "null" {
        Json::null()
      } else {
        coerce_scalar(raw, inner, path, issues)
      }
    String(..) | Enum(..) | Any => Json::string(raw)
    Boolean(..) =>
      match raw {
        "true" | "1" => Json::boolean(true)
        "false" | "0" => Json::boolean(false)
        _ => {
          issues.push({
            path,
            message: "cannot coerce '\{raw}' to boolean",
            expected: "boolean",
          })
          Json::null()
        }
      }
    Integer(..) =>
      match (Some(@string.parse_int64(raw)) catch { _ => None }) {
        Some(v) => Json::number(v.to_double())
        None => {
          issues.push({
            path,
            message: "cannot coerce '\{raw}' to integer",
            expected: "integer",
          })
          Json::null()
        }
      }
    Int64String(..) => Json::string(raw)
    Number(..) =>
      match (Some(@string.parse_double(raw)) catch { _ => None }) {
        Some(v) => Json::number(v)
        None => {
          issues.push({
            path,
            message: "cannot coerce '\{raw}' to number",
            expected: "number",
          })
          Json::null()
        }
      }
    _ => Json::string(raw)
  }
}

///|
fn resolve_object_schema(schema : SchemaNode) -> SchemaNode {
  match schema {
    Ref(r) => resolve_object_schema(r.resolve())
    other => other
  }
}

///|
pub fn coerce_string_map(
  raw : Map[String, String],
  schema : SchemaNode,
) -> Json raise ValidationError {
  let resolved = resolve_object_schema(schema)
  let issues : Array[ValidationIssue] = []
  let out : Map[String, Json] = Map([])
  match resolved {
    Object(fields~, additional_properties~, ..) => {
      let known : Map[String, Bool] = Map([])
      for f in fields {
        known[f.name] = true
        let child_path = append_pointer("", f.name)
        match raw.get(f.name) {
          Some(s) =>
            out[f.name] = coerce_scalar(s, f.schema, child_path, issues)
          None =>
            if f.required {
              issues.push({
                path: child_path,
                message: "missing required parameter '\{f.name}'",
                expected: "required",
              })
            }
        }
      }
      if additional_properties {
        raw.each((k, v) => if !known.contains(k) { out[k] = Json::string(v) })
      }
    }
    _ => raw.each((k, v) => out[k] = Json::string(v))
  }
  if !issues.is_empty() {
    raise ValidationError::InvalidInput(issues~)
  }
  let obj = Json::object(out)
  let val_issues = validate_json(obj, resolved)
  if !val_issues.is_empty() {
    raise ValidationError::InvalidInput(issues=val_issues)
  }
  obj
}

///|
pub fn coerce_query_params(
  raw : Map[String, Array[String]],
  schema : SchemaNode,
) -> Json raise ValidationError {
  let resolved = resolve_object_schema(schema)
  let issues : Array[ValidationIssue] = []
  let out : Map[String, Json] = Map([])
  match resolved {
    Object(fields~, additional_properties~, ..) => {
      let known : Map[String, Bool] = Map([])
      for f in fields {
        known[f.name] = true
        let child_path = append_pointer("", f.name)
        match raw.get(f.name) {
          Some(vals) =>
            if vals.is_empty() {
              if f.required {
                issues.push({
                  path: child_path,
                  message: "missing required query parameter '\{f.name}'",
                  expected: "required",
                })
              }
            } else {
              match resolve_object_schema(f.schema) {
                Array(items~, ..) => {
                  let arr : Array[Json] = []
                  for i in 0..<vals.length() {
                    arr.push(
                      coerce_scalar(
                        vals[i],
                        items,
                        append_pointer(child_path, i.to_string()),
                        issues,
                      ),
                    )
                  }
                  out[f.name] = Json::array(arr)
                }
                _ =>
                  out[f.name] = coerce_scalar(
                    vals[0],
                    f.schema,
                    child_path,
                    issues,
                  )
              }
            }
          None =>
            if f.required {
              issues.push({
                path: child_path,
                message: "missing required query parameter '\{f.name}'",
                expected: "required",
              })
            }
        }
      }
      if additional_properties {
        raw.each((k, vals) => {
          if !known.contains(k) {
            if vals.length() == 1 {
              out[k] = Json::string(vals[0])
            } else {
              out[k] = Json::array(vals.map(v => Json::string(v)))
            }
          }
        })
      }
    }
    _ =>
      raw.each((k, vals) => {
        if vals.length() == 1 {
          out[k] = Json::string(vals[0])
        } else {
          out[k] = Json::array(vals.map(v => Json::string(v)))
        }
      })
  }
  if !issues.is_empty() {
    raise ValidationError::InvalidInput(issues~)
  }
  let obj = Json::object(out)
  let val_issues = validate_json(obj, resolved)
  if !val_issues.is_empty() {
    raise ValidationError::InvalidInput(issues=val_issues)
  }
  obj
}

///|
fn collect_schema_all_of_fields(
  schemas : Array[SchemaNode],
  allowed : Map[String, Bool],
  any_open : Ref[Bool],
  any_object : Ref[Bool],
  depth : Int32,
) -> Unit {
  if depth > 32 {
    return
  }
  for sub_schema in schemas {
    match sub_schema {
      Ref(r) =>
        collect_schema_all_of_fields(
          [r.resolve()],
          allowed,
          any_open,
          any_object,
          depth + 1,
        )
      AllOf(schemas=nested, ..) =>
        collect_schema_all_of_fields(
          nested,
          allowed,
          any_open,
          any_object,
          depth + 1,
        )
      SchemaNode::Object(fields~, additional_properties~, ..) => {
        any_object.val = true
        if additional_properties {
          any_open.val = true
        }
        for f in fields {
          allowed[f.name] = true
        }
      }
      SchemaNode::Any | SchemaNode::Record(..) => any_open.val = true
      _ => ()
    }
  }
}

///|
fn schema_variant_match_score(value : Json, schema : SchemaNode) -> Int32 {
  match (value, schema) {
    (_, Ref(r)) => schema_variant_match_score(value, r.resolve())
    (Null, Nullable(_)) => 0
    (other, Nullable(inner)) => schema_variant_match_score(other, inner)
    (Object(map), Object(fields~, ..)) => {
      let mut score = 0
      for f in fields {
        if map.contains(f.name) {
          score += 1
        }
      }
      score
    }
    (_, Union(variants~, ..)) | (_, OneOf(variants~, ..)) => {
      let mut best = 0
      for sub in variants {
        let trial : Array[ValidationIssue] = []
        validate_rec(value, sub, "", trial, ignore_additional=true)
        if trial.is_empty() {
          let s = schema_variant_match_score(value, sub)
          if s > best {
            best = s
          }
        }
      }
      best
    }
    (_, AllOf(schemas~, ..)) => {
      let mut total = 0
      for sub in schemas {
        total += schema_variant_match_score(value, sub)
      }
      total
    }
    _ => 0
  }
}

///|
fn select_union_variant_for_normalization(
  value : Json,
  variants : Array[SchemaNode],
  discriminator : String?,
) -> SchemaNode? {
  match (discriminator, value) {
    (Some(tag_prop), Object(map)) => {
      let tag_map : Map[String, SchemaNode] = Map([])
      let mut all_tagged = !variants.is_empty()
      for variant in variants {
        match extract_variant_discriminator_value(variant, tag_prop) {
          Some(tag_val) =>
            if tag_map.contains(tag_val) {
              all_tagged = false
            } else {
              tag_map[tag_val] = variant
            }
          None => all_tagged = false
        }
      }
      if all_tagged {
        match map.get(tag_prop) {
          Some(String(tag_val)) =>
            match tag_map.get(tag_val) {
              Some(selected) => return Some(selected)
              None => ()
            }
          _ => ()
        }
      }
    }
    _ => ()
  }
  let mut best_variant : SchemaNode? = None
  let mut best_score = -1
  for variant in variants {
    let trial : Array[ValidationIssue] = []
    validate_rec(value, variant, "", trial, ignore_additional=true)
    if trial.is_empty() {
      let score = schema_variant_match_score(value, variant)
      if score > best_score {
        best_score = score
        best_variant = Some(variant)
      }
    }
  }
  best_variant
}

///|
/// 响应脱敏（Exact Mirror Normalization）：按 SchemaNode 树递归剔除未在 Object Schema 声明的多余字段（如 passwordHash）
pub fn normalize_json(value : Json, schema : SchemaNode) -> Json {
  match schema {
    Ref(r) => normalize_json(value, r.resolve())
    Nullable(inner) =>
      match value {
        Null => Json::null()
        other => normalize_json(other, inner)
      }
    Object(fields~, additional_properties~, ..) =>
      match value {
        Object(map) => {
          let out : Map[String, Json] = Map([])
          if additional_properties {
            let known : Map[String, Bool] = Map([])
            for f in fields {
              known[f.name] = true
              match map.get(f.name) {
                Some(v) => out[f.name] = normalize_json(v, f.schema)
                None => ()
              }
            }
            map.each((k, v) => if !known.contains(k) { out[k] = v })
          } else {
            for f in fields {
              match map.get(f.name) {
                Some(v) => out[f.name] = normalize_json(v, f.schema)
                None => ()
              }
            }
          }
          Json::object(out)
        }
        other => other
      }
    Array(items~, ..) =>
      match value {
        Array(arr) => Json::array(arr.map(el => normalize_json(el, items)))
        other => other
      }
    Record(value=val_schema, ..) =>
      match value {
        Object(map) => {
          let out : Map[String, Json] = Map([])
          map.each((k, v) => out[k] = normalize_json(v, val_schema))
          Json::object(out)
        }
        other => other
      }
    Union(variants~, discriminator~, ..) =>
      match
        select_union_variant_for_normalization(value, variants, discriminator) {
        Some(selected) => normalize_json(value, selected)
        None =>
          match value {
            Object(_) => Json::object(Map([]))
            Array(_) => Json::array([])
            other => other
          }
      }
    OneOf(variants~, ..) =>
      match select_union_variant_for_normalization(value, variants, None) {
        Some(selected) => normalize_json(value, selected)
        None =>
          match value {
            Object(_) => Json::object(Map([]))
            Array(_) => Json::array([])
            other => other
          }
      }
    AllOf(schemas~, ..) =>
      match value {
        Object(map) => {
          let merged : Map[String, Json] = Map([])
          let any_open : Ref[Bool] = { val: false, }
          let record_values : Array[SchemaNode] = []
          let concrete_keys : Map[String, Bool] = Map([])
          let any_field_keys : Map[String, Bool] = Map([])
          normalize_schema_all_of_members(
            map, schemas, merged, any_open, record_values, concrete_keys, any_field_keys,
            0,
          )
          for k, v in map {
            if !concrete_keys.contains(k) {
              if !record_values.is_empty() {
                let mut cur = v
                for rec_schema in record_values {
                  cur = normalize_json(cur, rec_schema)
                }
                merged[k] = cur
              } else if any_open.val || any_field_keys.contains(k) {
                merged[k] = v
              }
            }
          }
          Json::object(merged)
        }
        other => other
      }
    _ => value
  }
}

///|
fn is_schema_any_like(node : SchemaNode, depth : Int32) -> Bool {
  if depth > 32 {
    return true
  }
  match node {
    SchemaNode::Any => true
    SchemaNode::Ref(r) => is_schema_any_like(r.resolve(), depth + 1)
    _ => false
  }
}

///|
fn normalize_schema_all_of_members(
  map : Map[String, Json],
  schemas : Array[SchemaNode],
  merged : Map[String, Json],
  any_open : Ref[Bool],
  record_values : Array[SchemaNode],
  concrete_keys : Map[String, Bool],
  any_field_keys : Map[String, Bool],
  depth : Int32,
) -> Unit {
  if depth > 32 {
    return
  }
  for sub_schema in schemas {
    match sub_schema {
      Ref(r) =>
        normalize_schema_all_of_members(
          map,
          [r.resolve()],
          merged,
          any_open,
          record_values,
          concrete_keys,
          any_field_keys,
          depth + 1,
        )
      AllOf(schemas=nested, ..) =>
        normalize_schema_all_of_members(
          map,
          nested,
          merged,
          any_open,
          record_values,
          concrete_keys,
          any_field_keys,
          depth + 1,
        )
      SchemaNode::Object(fields~, additional_properties~, ..) => {
        if additional_properties {
          any_open.val = true
        }
        for f in fields {
          match map.get(f.name) {
            Some(v) =>
              if is_schema_any_like(f.schema, 0) {
                any_field_keys[f.name] = true
              } else {
                let base = match merged.get(f.name) {
                  Some(prev) => prev
                  None => v
                }
                merged[f.name] = normalize_json(base, f.schema)
                concrete_keys[f.name] = true
              }
            None => ()
          }
        }
      }
      SchemaNode::Any => any_open.val = true
      SchemaNode::Record(value=val_schema, ..) => record_values.push(val_schema)
      _ => ()
    }
  }
}
