///|
priv struct CompiledObjectField {
  name : String
  schema : CompiledNode
  required : Bool
}

///|
priv struct CompiledRefSlot {
  mut target : CompiledNode?
}

///|
priv enum CompiledNode {
  Any
  Empty
  Null
  Boolean
  Integer(min~ : Int64?, max~ : Int64?)
  Int64String(min~ : Int64?, max~ : Int64?, is_uint64~ : Bool)
  Number(min~ : Double?, max~ : Double?)
  String(
    min_len~ : Int32?,
    max_len~ : Int32?,
    format~ : String?,
    pattern~ : CompiledPattern?,
  )
  Array(items~ : CompiledNode, min_items~ : Int32?, max_items~ : Int32?)
  Record(value~ : CompiledNode)
  Object(
    fields~ : Array[CompiledObjectField],
    field_index~ : Map[String, CompiledObjectField],
    additional_properties~ : Bool,
  )
  Enum(value_set~ : Map[String, Bool], expected_desc~ : String)
  Union(
    variants~ : Array[CompiledNode],
    discriminator~ : String?,
    tag_index~ : Map[String, CompiledNode],
    all_tagged~ : Bool,
    expected_tags~ : String,
  )
  AllOf(schemas~ : Array[CompiledNode])
  OneOf(variants~ : Array[CompiledNode])
  Nullable(CompiledNode)
  RefSlot(CompiledRefSlot)
}

///|
/// Precompiled, cycle-safe JSON Schema validator & normalizer.
/// Resolves `SchemaRef` once and pre-builds immutable `Object` field lookup maps
/// so validating large arrays or hot route payloads allocates zero intermediate maps.
pub struct CompiledSchema {
  priv source : SchemaNode
  priv root : CompiledNode
}

///|
fn compile_node(
  node : SchemaNode,
  refs : Map[String, CompiledRefSlot],
) -> CompiledNode {
  match node {
    Any => CompiledNode::Any
    Empty => CompiledNode::Empty
    Null => CompiledNode::Null
    Boolean(..) => CompiledNode::Boolean
    Integer(min~, max~, ..) => CompiledNode::Integer(min~, max~)
    Int64String(min~, max~, meta~) =>
      CompiledNode::Int64String(
        min~,
        max~,
        is_uint64=meta.format == Some("uint64"),
      )
    Number(min~, max~, ..) => CompiledNode::Number(min~, max~)
    String(min_len~, max_len~, meta~) =>
      CompiledNode::String(
        min_len~,
        max_len~,
        format=meta.format,
        pattern=meta.pattern.map(compile_pattern),
      )
    Array(items~, min_items~, max_items~, ..) =>
      CompiledNode::Array(
        items=compile_node(items, refs),
        min_items~,
        max_items~,
      )
    Record(value~, ..) => CompiledNode::Record(value=compile_node(value, refs))
    Object(fields~, additional_properties~, ..) => {
      let field_index : Map[String, CompiledObjectField] = Map([])
      let unique_order : Array[String] = Array(capacity=fields.length())
      for f in fields {
        let cf : CompiledObjectField = {
          name: f.name,
          schema: compile_node(f.schema, refs),
          required: f.required,
        }
        if !field_index.contains(f.name) {
          unique_order.push(f.name)
        }
        field_index[f.name] = cf
      }
      let compiled_fields : Array[CompiledObjectField] = Array(
        capacity=unique_order.length(),
      )
      for name in unique_order {
        match field_index.get(name) {
          Some(cf) => compiled_fields.push(cf)
          None => ()
        }
      }
      CompiledNode::Object(
        fields=compiled_fields,
        field_index~,
        additional_properties~,
      )
    }
    Enum(values~, ..) => {
      let value_set : Map[String, Bool] = Map([])
      for v in values {
        value_set[v] = true
      }
      CompiledNode::Enum(value_set~, expected_desc=values.join(" | "))
    }
    Union(variants~, discriminator~, ..) => {
      let compiled_variants : Array[CompiledNode] = Array(
        capacity=variants.length(),
      )
      let tag_index : Map[String, CompiledNode] = Map([])
      let known_tags : Array[String] = []
      let mut all_tagged = discriminator is Some(_) && !variants.is_empty()
      for v in variants {
        let cv = compile_node(v, refs)
        compiled_variants.push(cv)
        match discriminator {
          Some(tag_prop) =>
            match extract_variant_discriminator_value(v, tag_prop) {
              Some(tag_val) =>
                if tag_index.contains(tag_val) {
                  all_tagged = false
                } else {
                  tag_index[tag_val] = cv
                  known_tags.push(tag_val)
                }
              None => all_tagged = false
            }
          None => ()
        }
      }
      CompiledNode::Union(
        variants=compiled_variants,
        discriminator~,
        tag_index~,
        all_tagged~,
        expected_tags=known_tags.join(" | "),
      )
    }
    AllOf(schemas~, ..) =>
      CompiledNode::AllOf(schemas=schemas.map(s => compile_node(s, refs)))
    OneOf(variants~, ..) =>
      CompiledNode::OneOf(variants=variants.map(v => compile_node(v, refs)))
    Nullable(inner) => CompiledNode::Nullable(compile_node(inner, refs))
    Ref(r) =>
      match refs.get(r.id) {
        Some(slot) => CompiledNode::RefSlot(slot)
        None => {
          let slot : CompiledRefSlot = { target: None, }
          refs[r.id] = slot
          let compiled = compile_node(r.resolve(), refs)
          slot.target = Some(compiled)
          CompiledNode::RefSlot(slot)
        }
      }
  }
}

///|
/// Compiles a `SchemaNode` into a reusable, pre-indexed `CompiledSchema`.
pub fn CompiledSchema::compile(schema : SchemaNode) -> CompiledSchema {
  let refs : Map[String, CompiledRefSlot] = Map([])
  let root = compile_node(schema, refs)
  { source: schema, root, }
}

///|
/// Returns the original `SchemaNode` from which this `CompiledSchema` was compiled.
pub fn CompiledSchema::schema(self : CompiledSchema) -> SchemaNode {
  self.source
}

///|
fn validate_compiled_rec(
  value : Json,
  node : CompiledNode,
  path : String,
  issues : Array[ValidationIssue],
  ignore_additional~ : Bool = false,
  ignore_additional_self~ : Bool = false,
) -> Unit {
  match node {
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
    Boolean =>
      match value {
        True | False => ()
        _ =>
          issues.push({
            path,
            message: "expected boolean",
            expected: "boolean",
          })
      }
    Integer(min~, max~) =>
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
    Int64String(min~, max~, is_uint64~) =>
      match value {
        String(s) =>
          if !is_signed_int_str(s) {
            issues.push({
              path,
              message: "expected base-10 integer string",
              expected: "int64 string",
            })
          } else if is_uint64 {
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
    Number(min~, max~) =>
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
    String(min_len~, max_len~, format~, pattern~) =>
      match value {
        String(s) => {
          if min_len is Some(_) || max_len is Some(_) {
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
          }
          match format {
            Some(fmt) => validate_string_format(s, fmt, path, issues)
            None => ()
          }
          match pattern {
            Some(pat) =>
              if !pat.matches(s) {
                issues.push({
                  path,
                  message: "string does not match pattern '\{pat.raw}'",
                  expected: "pattern(\{pat.raw})",
                })
              }
            None => ()
          }
        }
        _ =>
          issues.push({ path, message: "expected string", expected: "string", })
      }
    Array(items~, min_items~, max_items~) =>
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
            validate_compiled_rec(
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
    Record(value=val_schema) =>
      match value {
        Object(map) =>
          map.each((k, v) => {
            validate_compiled_rec(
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
    Object(fields~, field_index~, additional_properties~) =>
      match value {
        Object(map) => {
          for f in fields {
            match map.get(f.name) {
              Some(v) =>
                validate_compiled_rec(
                  v,
                  f.schema,
                  append_pointer(path, f.name),
                  issues,
                  ignore_additional~,
                  ignore_additional_self=false,
                )
              None =>
                if f.required {
                  issues.push({
                    path: append_pointer(path, f.name),
                    message: "missing required field '\{f.name}'",
                    expected: "required",
                  })
                }
            }
          }
          if !additional_properties &&
            !ignore_additional &&
            !ignore_additional_self {
            map.each((k, _v) => {
              if !field_index.contains(k) {
                issues.push({
                  path: append_pointer(path, k),
                  message: "unexpected additional property '\{k}'",
                  expected: "no additional properties",
                })
              }
            })
          }
        }
        _ =>
          issues.push({ path, message: "expected object", expected: "object", })
      }
    Enum(value_set~, expected_desc~) =>
      match value {
        String(s) =>
          if !value_set.contains(s) {
            issues.push({
              path,
              message: "value '\{s}' is not in enum",
              expected: expected_desc,
            })
          }
        _ =>
          issues.push({
            path,
            message: "expected enum string",
            expected: expected_desc,
          })
      }
    Union(variants~, discriminator~, tag_index~, all_tagged~, expected_tags~) => {
      match discriminator {
        Some(tag_prop) if all_tagged =>
          match value {
            Object(map) =>
              match map.get(tag_prop) {
                Some(String(tag_val)) =>
                  match tag_index.get(tag_val) {
                    Some(selected) => {
                      validate_compiled_rec(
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
                        expected: expected_tags,
                      })
                      return
                    }
                  }
                _ => {
                  issues.push({
                    path: append_pointer(path, tag_prop),
                    message: "missing or invalid discriminator field '\{tag_prop}'",
                    expected: expected_tags,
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
        _ => ()
      }
      let mut matched = false
      for variant in variants {
        let trial : Array[ValidationIssue] = []
        validate_compiled_rec(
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
    AllOf(schemas~) => {
      for sub_schema in schemas {
        validate_compiled_rec(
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
            collect_compiled_all_of_fields(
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
    OneOf(variants~) => {
      let mut matches = 0
      for variant in variants {
        let trial : Array[ValidationIssue] = []
        validate_compiled_rec(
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
          validate_compiled_rec(
            other,
            inner,
            path,
            issues,
            ignore_additional~,
            ignore_additional_self~,
          )
      }
    RefSlot(slot) =>
      match slot.target {
        Some(target) =>
          validate_compiled_rec(
            value,
            target,
            path,
            issues,
            ignore_additional~,
            ignore_additional_self~,
          )
        None => ()
      }
  }
}

///|
/// Validates a `Json` value against this precompiled schema.
pub fn CompiledSchema::validate(
  self : CompiledSchema,
  value : Json,
) -> Array[ValidationIssue] {
  let issues : Array[ValidationIssue] = []
  validate_compiled_rec(value, self.root, "", issues)
  issues
}

///|
fn collect_compiled_all_of_fields(
  schemas : Array[CompiledNode],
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
      RefSlot(slot) =>
        match slot.target {
          Some(target) =>
            collect_compiled_all_of_fields(
              [target],
              allowed,
              any_open,
              any_object,
              depth + 1,
            )
          None => any_open.val = true
        }
      AllOf(schemas=nested) =>
        collect_compiled_all_of_fields(
          nested,
          allowed,
          any_open,
          any_object,
          depth + 1,
        )
      Object(fields~, additional_properties~, ..) => {
        any_object.val = true
        if additional_properties {
          any_open.val = true
        }
        for f in fields {
          allowed[f.name] = true
        }
      }
      Any | Record(..) => any_open.val = true
      _ => ()
    }
  }
}

///|
fn compiled_variant_match_score(value : Json, node : CompiledNode) -> Int32 {
  match (value, node) {
    (_, RefSlot(slot)) =>
      match slot.target {
        Some(target) => compiled_variant_match_score(value, target)
        None => 0
      }
    (Null, Nullable(_)) => 0
    (other, Nullable(inner)) => compiled_variant_match_score(other, inner)
    (Object(map), Object(fields~, ..)) => {
      let mut score = 0
      for f in fields {
        if map.contains(f.name) {
          score += 1
        }
      }
      score
    }
    (_, Union(variants~, ..)) | (_, OneOf(variants~)) => {
      let mut best = 0
      for sub in variants {
        let trial : Array[ValidationIssue] = []
        validate_compiled_rec(value, sub, "", trial, ignore_additional=true)
        if trial.is_empty() {
          let s = compiled_variant_match_score(value, sub)
          if s > best {
            best = s
          }
        }
      }
      best
    }
    (_, AllOf(schemas~)) => {
      let mut total = 0
      for sub in schemas {
        total += compiled_variant_match_score(value, sub)
      }
      total
    }
    _ => 0
  }
}

///|
const MAX_COMPILED_SCHEMA_CACHE_ENTRIES : Int32 = 256

///|
priv struct CompiledSchemaCache {
  entries : Map[String, CompiledSchema]
  order : Array[String]
}

///|
let compiled_schema_cache : CompiledSchemaCache = {
  entries: Map([]),
  order: [],
}

///|
fn schema_contains_ref(node : SchemaNode) -> Bool {
  match node {
    Ref(_) => true
    Nullable(inner) => schema_contains_ref(inner)
    Array(items~, ..) => schema_contains_ref(items)
    Record(value~, ..) => schema_contains_ref(value)
    Object(fields~, ..) => {
      for f in fields {
        if schema_contains_ref(f.schema) {
          return true
        }
      }
      false
    }
    Union(variants~, ..) | OneOf(variants~, ..) => {
      for v in variants {
        if schema_contains_ref(v) {
          return true
        }
      }
      false
    }
    AllOf(schemas~, ..) => {
      for s in schemas {
        if schema_contains_ref(s) {
          return true
        }
      }
      false
    }
    _ => false
  }
}

///|
fn extract_schema_cache_id(node : SchemaNode) -> String? {
  match node {
    Object(schema_id=Some(id), ..) =>
      // Never cache schemas containing `SchemaRef`: `SchemaRef::equal` only compares `id`
      // without inspecting the resolved body, so colliding ref IDs could poison the cache.
      if schema_contains_ref(node) {
        None
      } else {
        Some(id)
      }
    _ => None
  }
}

///|
/// Returns a cached `CompiledSchema` keyed by `schema_id` when available and structurally identical
/// to `schema`, avoiding per-request Thompson NFA and field-index recompilation on dynamic `ctx.json_as()` /
/// `ctx.query_as()` paths.
pub fn CompiledSchema::compile_cached(schema : SchemaNode) -> CompiledSchema {
  match extract_schema_cache_id(schema) {
    Some(id) => {
      match compiled_schema_cache.entries.get(id) {
        Some(cached) if cached.source == schema => return cached
        _ => ()
      }
      let compiled = CompiledSchema::compile(schema)
      if !compiled_schema_cache.entries.contains(id) {
        if compiled_schema_cache.order.length() >=
          MAX_COMPILED_SCHEMA_CACHE_ENTRIES {
          let oldest = compiled_schema_cache.order.remove(0)
          compiled_schema_cache.entries.remove(oldest)
        }
        compiled_schema_cache.order.push(id)
      }
      compiled_schema_cache.entries[id] = compiled
      compiled
    }
    None => CompiledSchema::compile(schema)
  }
}

///|
fn resolve_compiled_node(node : CompiledNode) -> CompiledNode {
  let mut cur = node
  for _ in 0..<32 {
    match cur {
      RefSlot(slot) =>
        match slot.target {
          Some(target) => cur = target
          None => return cur
        }
      other => return other
    }
  }
  cur
}

///|
fn coerce_compiled_scalar(
  raw : String,
  node : CompiledNode,
  path : String,
  issues : Array[ValidationIssue],
) -> Json {
  match resolve_compiled_node(node) {
    Nullable(inner) =>
      if raw == "null" {
        Json::null()
      } else {
        coerce_compiled_scalar(raw, inner, path, issues)
      }
    String(..) | Enum(..) | Any => Json::string(raw)
    Boolean =>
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
/// Coerces a flat string map (e.g. route path parameters) and validates it against this
/// precompiled schema without recompiling regex NFAs or per-request field lookup tables.
pub fn CompiledSchema::coerce_string_map(
  self : CompiledSchema,
  raw : Map[String, String],
) -> Json raise ValidationError {
  let resolved = resolve_compiled_node(self.root)
  let issues : Array[ValidationIssue] = []
  let out : Map[String, Json] = Map([])
  match resolved {
    Object(fields~, field_index~, additional_properties~) => {
      for f in fields {
        let child_path = append_pointer("", f.name)
        match raw.get(f.name) {
          Some(s) =>
            out[f.name] = coerce_compiled_scalar(
              s,
              f.schema,
              child_path,
              issues,
            )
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
        raw.each((k, v) => {
          if !field_index.contains(k) {
            out[k] = Json::string(v)
          }
        })
      }
    }
    _ => raw.each((k, v) => out[k] = Json::string(v))
  }
  if !issues.is_empty() {
    raise ValidationError::InvalidInput(issues~)
  }
  let obj = Json::object(out)
  let val_issues = self.validate(obj)
  if !val_issues.is_empty() {
    raise ValidationError::InvalidInput(issues=val_issues)
  }
  obj
}

///|
/// Coerces URL query multi-values and validates them against this precompiled schema
/// without recompiling regex NFAs or per-request field lookup tables.
pub fn CompiledSchema::coerce_query_params(
  self : CompiledSchema,
  raw : Map[String, Array[String]],
) -> Json raise ValidationError {
  let resolved = resolve_compiled_node(self.root)
  let issues : Array[ValidationIssue] = []
  let out : Map[String, Json] = Map([])
  match resolved {
    Object(fields~, field_index~, additional_properties~) => {
      for f in fields {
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
              match resolve_compiled_node(f.schema) {
                Array(items~, ..) => {
                  let arr : Array[Json] = Array(capacity=vals.length())
                  for i in 0..<vals.length() {
                    arr.push(
                      coerce_compiled_scalar(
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
                  out[f.name] = coerce_compiled_scalar(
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
          if !field_index.contains(k) {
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
  let val_issues = self.validate(obj)
  if !val_issues.is_empty() {
    raise ValidationError::InvalidInput(issues=val_issues)
  }
  obj
}

///|
/// Copy-on-write normalization: returns `(normalized, changed)` and reuses the original
/// `Json` subtree with zero `Map`/`Array` allocations whenever all children are clean
/// and no undeclared fields need to be stripped.
fn normalize_compiled_cow(value : Json, node : CompiledNode) -> (Json, Bool) {
  match node {
    RefSlot(slot) =>
      match slot.target {
        Some(target) => normalize_compiled_cow(value, target)
        None => (value, false)
      }
    Nullable(inner) =>
      match value {
        Null => (value, false)
        other => normalize_compiled_cow(other, inner)
      }
    Object(fields~, field_index~, additional_properties~) =>
      match value {
        Object(map) => {
          let mut out_opt : Map[String, Json]? = None
          let mut matched_known = 0
          for i in 0..<fields.length() {
            let f = fields[i]
            match map.get(f.name) {
              Some(v) => {
                matched_known += 1
                let (nv, ch) = normalize_compiled_cow(v, f.schema)
                match out_opt {
                  Some(out) => out[f.name] = nv
                  None =>
                    if ch {
                      let out : Map[String, Json] = Map([])
                      for j in 0..<i {
                        let prev = fields[j]
                        match map.get(prev.name) {
                          Some(pv) => out[prev.name] = pv
                          None => ()
                        }
                      }
                      out[f.name] = nv
                      out_opt = Some(out)
                    }
                }
              }
              None => ()
            }
          }
          let needs_strip = !additional_properties &&
            map.length() > matched_known
          match out_opt {
            None =>
              if !needs_strip {
                (value, false)
              } else {
                let out : Map[String, Json] = Map([])
                for f in fields {
                  match map.get(f.name) {
                    Some(v) => out[f.name] = v
                    None => ()
                  }
                }
                (Json::object(out), true)
              }
            Some(out) => {
              if additional_properties && map.length() > matched_known {
                map.each((k, v) => if !field_index.contains(k) { out[k] = v })
              }
              (Json::object(out), true)
            }
          }
        }
        other => (other, false)
      }
    Array(items~, ..) =>
      match value {
        Array(arr) => {
          let mut out_opt : Array[Json]? = None
          for i in 0..<arr.length() {
            let el = arr[i]
            let (nel, ch) = normalize_compiled_cow(el, items)
            match out_opt {
              Some(out) => out.push(nel)
              None =>
                if ch {
                  let out : Array[Json] = Array(capacity=arr.length())
                  for j in 0..<i {
                    out.push(arr[j])
                  }
                  out.push(nel)
                  out_opt = Some(out)
                }
            }
          }
          match out_opt {
            Some(out) => (Json::array(out), true)
            None => (value, false)
          }
        }
        other => (other, false)
      }
    Record(value=val_schema) =>
      match value {
        Object(map) => {
          let mut out_opt : Map[String, Json]? = None
          for k, v in map {
            let (nv, ch) = normalize_compiled_cow(v, val_schema)
            match out_opt {
              Some(out) => out[k] = nv
              None =>
                if ch {
                  let out = map.copy()
                  out[k] = nv
                  out_opt = Some(out)
                }
            }
          }
          match out_opt {
            Some(out) => (Json::object(out), true)
            None => (value, false)
          }
        }
        other => (other, false)
      }
    Union(variants~, discriminator~, tag_index~, all_tagged~, ..) => {
      match (discriminator, value) {
        (Some(tag_prop), Object(map)) if all_tagged =>
          match map.get(tag_prop) {
            Some(String(tag_val)) =>
              match tag_index.get(tag_val) {
                Some(selected) => return normalize_compiled_cow(value, selected)
                None => ()
              }
            _ => ()
          }
        _ => ()
      }
      let mut best_variant : CompiledNode? = None
      let mut best_score = -1
      for variant in variants {
        let trial : Array[ValidationIssue] = []
        validate_compiled_rec(value, variant, "", trial, ignore_additional=true)
        if trial.is_empty() {
          let score = compiled_variant_match_score(value, variant)
          if score > best_score {
            best_score = score
            best_variant = Some(variant)
          }
        }
      }
      match best_variant {
        Some(selected) => normalize_compiled_cow(value, selected)
        None =>
          match value {
            Object(map) =>
              if map.is_empty() {
                (value, false)
              } else {
                (Json::object(Map([])), true)
              }
            Array(arr) =>
              if arr.is_empty() {
                (value, false)
              } else {
                (Json::array([]), true)
              }
            other => (other, false)
          }
      }
    }
    OneOf(variants~) => {
      let mut best_variant : CompiledNode? = None
      let mut best_score = -1
      for variant in variants {
        let trial : Array[ValidationIssue] = []
        validate_compiled_rec(value, variant, "", trial, ignore_additional=true)
        if trial.is_empty() {
          let score = compiled_variant_match_score(value, variant)
          if score > best_score {
            best_score = score
            best_variant = Some(variant)
          }
        }
      }
      match best_variant {
        Some(selected) => normalize_compiled_cow(value, selected)
        None =>
          match value {
            Object(map) =>
              if map.is_empty() {
                (value, false)
              } else {
                (Json::object(Map([])), true)
              }
            Array(arr) =>
              if arr.is_empty() {
                (value, false)
              } else {
                (Json::array([]), true)
              }
            other => (other, false)
          }
      }
    }
    AllOf(schemas~) =>
      match value {
        Object(map) => normalize_compiled_all_of_cow(value, map, schemas)
        other => (other, false)
      }
    _ => (value, false)
  }
}

///|
fn is_compiled_any_like(node : CompiledNode, depth : Int32) -> Bool {
  if depth > 32 {
    return true
  }
  match node {
    Any => true
    RefSlot(slot) =>
      match slot.target {
        Some(target) => is_compiled_any_like(target, depth + 1)
        None => true
      }
    _ => false
  }
}

///|
fn inspect_compiled_all_of_openness(
  schemas : Array[CompiledNode],
  any_open : Ref[Bool],
  first_record : Ref[CompiledNode?],
  extra_records : Ref[Array[CompiledNode]?],
  depth : Int32,
) -> Unit {
  if depth > 32 {
    return
  }
  for sub_schema in schemas {
    match sub_schema {
      RefSlot(slot) =>
        match slot.target {
          Some(target) =>
            inspect_compiled_all_of_openness(
              [target],
              any_open,
              first_record,
              extra_records,
              depth + 1,
            )
          None => any_open.val = true
        }
      AllOf(schemas=nested) =>
        inspect_compiled_all_of_openness(
          nested,
          any_open,
          first_record,
          extra_records,
          depth + 1,
        )
      Object(additional_properties~, ..) =>
        if additional_properties {
          any_open.val = true
        }
      Any => any_open.val = true
      Record(value=val_schema) =>
        match first_record.val {
          None => first_record.val = Some(val_schema)
          Some(_) =>
            match extra_records.val {
              Some(arr) => arr.push(val_schema)
              None => extra_records.val = Some([val_schema])
            }
        }
      _ => ()
    }
  }
}

///|
fn normalize_compiled_all_of_key(
  key : String,
  value : Json,
  schemas : Array[CompiledNode],
  depth : Int32,
) -> (Json, Bool, Bool, Bool) {
  if depth > 32 {
    return (value, false, false, false)
  }
  let mut cur = value
  let mut matched_any = false
  let mut matched_concrete = false
  let mut changed = false
  for sub_schema in schemas {
    match sub_schema {
      RefSlot(slot) =>
        match slot.target {
          Some(target) => {
            let (nv, ma, mc, ch) = normalize_compiled_all_of_key(
              key,
              cur,
              [target],
              depth + 1,
            )
            cur = nv
            if ma {
              matched_any = true
            }
            if mc {
              matched_concrete = true
            }
            if ch {
              changed = true
            }
          }
          None => ()
        }
      AllOf(schemas=nested) => {
        let (nv, ma, mc, ch) = normalize_compiled_all_of_key(
          key,
          cur,
          nested,
          depth + 1,
        )
        cur = nv
        if ma {
          matched_any = true
        }
        if mc {
          matched_concrete = true
        }
        if ch {
          changed = true
        }
      }
      Object(field_index~, ..) =>
        match field_index.get(key) {
          Some(cf) =>
            if is_compiled_any_like(cf.schema, 0) {
              matched_any = true
            } else {
              matched_concrete = true
              let (nv, ch) = normalize_compiled_cow(cur, cf.schema)
              cur = nv
              if ch {
                changed = true
              }
            }
          None => ()
        }
      _ => ()
    }
  }
  (cur, matched_any, matched_concrete, changed)
}

///|
fn normalize_compiled_all_of_cow(
  value : Json,
  map : Map[String, Json],
  schemas : Array[CompiledNode],
) -> (Json, Bool) {
  if map.is_empty() {
    return (value, false)
  }
  let any_open : Ref[Bool] = { val: false, }
  let first_record : Ref[CompiledNode?] = { val: None, }
  let extra_records : Ref[Array[CompiledNode]?] = { val: None, }
  inspect_compiled_all_of_openness(
    schemas, any_open, first_record, extra_records, 0,
  )
  let mut out_opt : Map[String, Json]? = None
  for k, v in map {
    let (field_val, matched_any, matched_concrete, field_changed) = normalize_compiled_all_of_key(
      k, v, schemas, 0,
    )
    let mut cur = field_val
    let mut key_changed = field_changed
    let mut keep = matched_concrete
    if !matched_concrete {
      match first_record.val {
        Some(rec_schema) => {
          keep = true
          let (nv, ch) = normalize_compiled_cow(cur, rec_schema)
          cur = nv
          if ch {
            key_changed = true
          }
          match extra_records.val {
            Some(more) =>
              for extra_schema in more {
                let (nv2, ch2) = normalize_compiled_cow(cur, extra_schema)
                cur = nv2
                if ch2 {
                  key_changed = true
                }
              }
            None => ()
          }
        }
        None => keep = any_open.val || matched_any
      }
    }
    if !keep {
      match out_opt {
        Some(out) => out.remove(k)
        None => {
          let out = map.copy()
          out.remove(k)
          out_opt = Some(out)
        }
      }
    } else if key_changed {
      match out_opt {
        Some(out) => out[k] = cur
        None => {
          let out = map.copy()
          out[k] = cur
          out_opt = Some(out)
        }
      }
    }
  }
  match out_opt {
    Some(out) => (Json::object(out), true)
    None => (value, false)
  }
}

///|
/// Strips undeclared fields from `value` using this precompiled schema with copy-on-write
/// fast paths (zero `Map`/`Array` allocations when `value` is already clean).
pub fn CompiledSchema::normalize(self : CompiledSchema, value : Json) -> Json {
  normalize_compiled_cow(value, self.root).0
}
