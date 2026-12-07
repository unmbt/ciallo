///|
/// Strongly-typed MoonBit RPC SDK generator (`ciallo-gen eden --target mbt`).
/// Generates self-contained DTO structs/enums from `components.schemas`, `EdenApiError`,
/// `EdenStream[T]` (SSE / NDJSON), percent-encoded path/query builders, and typed async methods.

///|
fn is_mbt_keyword(s : String) -> Bool {
  match s {
    "type"
    | "match"
    | "let"
    | "fn"
    | "struct"
    | "enum"
    | "in"
    | "override"
    | "pub"
    | "priv"
    | "mut"
    | "for"
    | "while"
    | "if"
    | "else"
    | "return"
    | "break"
    | "continue"
    | "raise"
    | "noraise"
    | "try"
    | "catch"
    | "guard"
    | "as"
    | "is"
    | "with"
    | "impl"
    | "trait"
    | "test"
    | "const"
    | "extern"
    | "self"
    | "true"
    | "false"
    | "async"
    | "defer"
    | "loop"
    | "using"
    | "suberror"
    | "typealias"
    | "fnalias"
    | "traitalias"
    | "readonly"
    | "import"
    | "package"
    | "open"
    | "module"
    | "super"
    | "derive"
    | "extend" => true
    _ => false
  }
}

///|
fn starts_with_ascii_digit(s : String) -> Bool {
  if s.is_empty() {
    false
  } else {
    let c = s.code_unit_at(0).to_int()
    c >= 48 && c <= 57
  }
}

///|
fn mbt_fn_ident(op_id : String) -> String {
  let sb = StringBuilder()
  let mut prev_us = false
  for ch in op_id {
    let c = ch.to_int()
    if (c >= 97 && c <= 122) || (c >= 48 && c <= 57) {
      sb.write_char(ch)
      prev_us = false
    } else if c >= 65 && c <= 90 {
      sb.write_char((c + 32).unsafe_to_char())
      prev_us = false
    } else if !prev_us {
      sb.write_char('_')
      prev_us = true
    }
  }
  let res = sb.to_string().trim(chars="_").to_owned()
  if res.is_empty() {
    "call"
  } else if starts_with_ascii_digit(res) {
    "arg_\{res}"
  } else if is_mbt_keyword(res) {
    "\{res}_"
  } else {
    res
  }
}

///|
fn mbt_type_ident(raw : String) -> String {
  let sb = StringBuilder()
  let mut cap = true
  for ch in raw {
    let c = ch.to_int()
    let is_alnum = (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57)
    if is_alnum {
      if cap && c >= 97 && c <= 122 {
        sb.write_char((c - 32).unsafe_to_char())
      } else {
        sb.write_char(ch)
      }
      cap = false
    } else {
      cap = true
    }
  }
  let res = sb.to_string()
  if res.is_empty() {
    "UnnamedDto"
  } else if starts_with_ascii_digit(res) {
    "T\{res}"
  } else {
    res
  }
}

///|
priv struct EdenEmitCtx {
  schemas_map : Map[String, Json]
  used_type_names : Map[String, Bool]
  nullable_aliases : Map[String, Bool]
  aux_defs : StringBuilder
}

///|
priv enum EdenBodyKind {
  JsonBody(String)
  MultipartForm
  UrlEncodedForm
}

///|
fn is_nullable_component_schema(schema : Json) -> Bool {
  match schema {
    Object(map) => {
      match map.get("anyOf") {
        Some(Array(variants)) =>
          if unwrap_nullable_two_branch(variants) is Some(_) {
            return true
          }
        _ => ()
      }
      match map.get("oneOf") {
        Some(Array(variants)) =>
          if unwrap_nullable_two_branch(variants) is Some(_) {
            return true
          }
        _ => ()
      }
      false
    }
    _ => false
  }
}

///|
fn is_nullable_mbt_type(ctx : EdenEmitCtx, ty : String) -> Bool {
  ty.has_prefix("@schema.Nullable[") || ctx.nullable_aliases.contains(ty)
}

///|
fn EdenEmitCtx::EdenEmitCtx(schemas_map : Map[String, Json]) -> EdenEmitCtx {
  let used_type_names : Map[String, Bool] = Map([
    ("EdenApiError", true),
    ("EdenStream", true),
    ("EdenClient", true),
  ])
  let nullable_aliases : Map[String, Bool] = Map([])
  schemas_map.each((name, s) => {
    let tid = mbt_type_ident(name)
    used_type_names[tid] = true
    if is_nullable_component_schema(s) {
      nullable_aliases[tid] = true
    }
  })
  { schemas_map, used_type_names, nullable_aliases, aux_defs: StringBuilder(), }
}

///|
fn is_null_schema(schema : Json) -> Bool {
  match schema {
    Object(vm) => vm.get("type") == Some(Json::string("null"))
    _ => false
  }
}

///|
fn unwrap_nullable_two_branch(variants : Array[Json]) -> Json? {
  if variants.length() != 2 {
    return None
  }
  let mut has_null = false
  let mut other : Json? = None
  for v in variants {
    if is_null_schema(v) {
      has_null = true
    } else {
      other = Some(v)
    }
  }
  if has_null {
    other
  } else {
    None
  }
}

///|
fn collect_all_of_object(
  members : Array[Json],
  schemas_map : Map[String, Json],
  visited : Map[String, Bool],
  prop_order : Array[String],
  prop_map : Map[String, Json],
  req_set : Map[String, Bool],
) -> Unit {
  for raw_member in members {
    let mut cur = raw_member
    let local_visited = visited.copy()
    for _hop in 0..<16 {
      match cur {
        Object(m) =>
          match m.get("$ref") {
            Some(String(r)) if r.has_prefix("#/components/schemas/") => {
              let ref_name = r[21:].to_owned()
              if local_visited.contains(ref_name) {
                break
              }
              local_visited[ref_name] = true
              match schemas_map.get(ref_name) {
                Some(target) => cur = target
                None => break
              }
            }
            _ => break
          }
        _ => break
      }
    }
    match cur {
      Object(m) => {
        match m.get("allOf") {
          Some(Array(nested)) =>
            collect_all_of_object(
              nested, schemas_map, local_visited, prop_order, prop_map, req_set,
            )
          _ => ()
        }
        match m.get("properties") {
          Some(Object(props)) =>
            props.each((k, v) => {
              if !prop_map.contains(k) {
                prop_order.push(k)
              }
              prop_map[k] = v
            })
          _ => ()
        }
        match m.get("required") {
          Some(Array(reqs)) =>
            for r in reqs {
              match r {
                String(rk) => req_set[rk] = true
                _ => ()
              }
            }
          _ => ()
        }
      }
      _ => ()
    }
  }
}

///|
fn emit_mbt_object_struct(
  ctx : EdenEmitCtx,
  sb : StringBuilder,
  tname : String,
  prop_order : Array[String],
  prop_map : Map[String, Json],
  req_set : Map[String, Bool],
) -> Unit {
  let fields : Array[(String, String, String, Bool)] = []
  let used_fields : Map[String, Bool] = Map([])
  let mut needs_custom_json = false
  for k in prop_order {
    match prop_map.get(k) {
      Some(v) => {
        let fname = alloc_unique_ident(mbt_fn_ident(k), used_fields, "_")
        let base_ty = oa_schema_to_mbt_type_ctx(
          v,
          ctx,
          hint="\{tname}\{mbt_type_ident(k)}",
        )
        let is_req = req_set.contains(k)
        if fname != k {
          needs_custom_json = true
        }
        fields.push((k, fname, base_ty, is_req))
      }
      None => ()
    }
  }
  if !needs_custom_json {
    sb.write_string("///|\n#derive(Debug, Eq, ToJson, FromJson)\n")
    sb.write_string("pub(all) struct \{tname} {\n")
    for f in fields {
      let field_ty = if f.3 { f.2 } else { "\{f.2}?" }
      sb.write_string("  \{f.1} : \{field_ty}\n")
    }
    sb.write_string("}\n\n")
    return
  }
  sb.write_string("///|\n#derive(Debug, Eq)\n")
  sb.write_string("pub(all) struct \{tname} {\n")
  for f in fields {
    let field_ty = if f.3 { f.2 } else { "\{f.2}?" }
    sb.write_string("  \{f.1} : \{field_ty}\n")
  }
  sb.write_string("}\n\n")
  sb.write_string(
    "///|\npub impl @json.ToJson for \{tname} with fn to_json(self) -> Json {\n  let __obj : Map[String, Json] = Map([])\n",
  )
  for f in fields {
    let wk = escape_mbt_string(f.0)
    if f.3 {
      sb.write_string(
        "  __obj[\"\{wk}\"] = @json.ToJson::to_json(self.\{f.1})\n",
      )
    } else {
      sb.write_string(
        "  match self.\{f.1} {\n    Some(__v) => __obj[\"\{wk}\"] = @json.ToJson::to_json(__v)\n    None => ()\n  }\n",
      )
    }
  }
  sb.write_string("  Json::object(__obj)\n}\n\n")
  sb.write_string("///|\npub extend \{tname} with @json.ToJson::{to_json}\n\n")
  sb.write_string(
    "///|\npub impl @json.FromJson for \{tname} with fn from_json(__json, __path) -> \{tname} raise {\n  guard __json is Object(__map) else {\n    raise __path.error(\"expected JSON object for \{tname}\")\n  }\n",
  )
  for f in fields {
    let wk = escape_mbt_string(f.0)
    if f.3 {
      sb.write_string(
        "  let \{f.1} : \{f.2} = match __map.get(\"\{wk}\") {\n    Some(__v) => @json.FromJson::from_json(__v, __path.add_key(\"\{wk}\"))\n    None => raise __path.error(\"missing required field '\{wk}'\")\n  }\n",
      )
    } else if is_nullable_mbt_type(ctx, f.2) {
      sb.write_string(
        "  let \{f.1} : \{f.2}? = match __map.get(\"\{wk}\") {\n    Some(__v) => Some(@json.FromJson::from_json(__v, __path.add_key(\"\{wk}\")))\n    None => None\n  }\n",
      )
    } else {
      sb.write_string(
        "  let \{f.1} : \{f.2}? = match __map.get(\"\{wk}\") {\n    Some(Null) | None => None\n    Some(__v) => Some(@json.FromJson::from_json(__v, __path.add_key(\"\{wk}\")))\n  }\n",
      )
    }
  }
  let init_fields = fields.map(f => "\{f.1},").join(" ")
  sb.write_string("  { \{init_fields} }\n}\n\n")
}

///|
fn union_variant_ctor_base(
  variant : Json,
  v_ty : String,
  idx : Int32,
) -> String {
  if is_null_schema(variant) {
    return "Null"
  }
  match variant {
    Object(vm) => {
      match vm.get("$ref") {
        Some(String(r)) if r.has_prefix("#/components/schemas/") =>
          return mbt_type_ident(r[21:].to_owned())
        _ => ()
      }
      match vm.get("title") {
        Some(String(t)) if !t.trim().is_empty() => return mbt_type_ident(t)
        _ => ()
      }
    }
    _ => ()
  }
  match v_ty {
    "String" => "StringVal"
    "Int32" => "IntVal"
    "Double" => "NumberVal"
    "Bool" => "BoolVal"
    "@schema.Base64Bytes" => "BytesVal"
    _ if v_ty.has_prefix("Array[") => "ArrayVal"
    _ if v_ty.has_prefix("Map[") => "MapVal"
    _ if v_ty.has_prefix("@schema.Nullable[") => "NullableVal"
    "Json" => "Variant\{idx + 1}"
    _ => mbt_type_ident(v_ty)
  }
}

///|
fn untagged_decode_priority(ty_opt : String?) -> Int32 {
  match ty_opt {
    None => 0 // Null literal first
    Some("Json") => 4 // Catch-all Json MUST be tried last
    Some("Bool")
    | Some("Int32")
    | Some("Double")
    | Some("String")
    | Some("@schema.Base64Bytes") => 3
    Some(ty) if ty.has_prefix("Array[") ||
      ty.has_prefix("Map[") ||
      ty.has_prefix("@schema.Nullable[") => 2
    Some(_) => 1 // Named structured DTOs/enums first
  }
}

///|
fn emit_mbt_untagged_union(
  ctx : EdenEmitCtx,
  sb : StringBuilder,
  tname : String,
  variants : Array[Json],
) -> Bool {
  if variants.is_empty() {
    return false
  }
  // (ctor_name, payload_ty_opt)
  let parsed : Array[(String, String?)] = []
  let used_ctors : Map[String, Bool] = Map([])
  for idx in 0..<variants.length() {
    let v = variants[idx]
    if is_null_schema(v) {
      let ctor = alloc_unique_ident("Null", used_ctors, "")
      parsed.push((ctor, None))
    } else {
      let v_ty = oa_schema_to_mbt_type_ctx(
        v,
        ctx,
        hint="\{tname}Variant\{idx + 1}",
      )
      let ctor = alloc_unique_ident(
        union_variant_ctor_base(v, v_ty, idx),
        used_ctors,
        "",
      )
      parsed.push((ctor, Some(v_ty)))
    }
  }
  sb.write_string("///|\n#derive(Debug, Eq)\n")
  sb.write_string("pub(all) enum \{tname} {\n")
  for item in parsed {
    match item.1 {
      Some(ty) => sb.write_string("  \{item.0}(\{ty})\n")
      None => sb.write_string("  \{item.0}\n")
    }
  }
  sb.write_string("}\n\n")

  // Emit ToJson
  sb.write_string(
    "///|\npub impl @json.ToJson for \{tname} with fn to_json(self) -> Json {\n  match self {\n",
  )
  for item in parsed {
    match item.1 {
      Some(_) =>
        sb.write_string("    \{item.0}(__v) => @json.ToJson::to_json(__v)\n")
      None => sb.write_string("    \{item.0} => Json::null()\n")
    }
  }
  sb.write_string("  }\n}\n\n")
  sb.write_string("///|\npub extend \{tname} with @json.ToJson::{to_json}\n\n")

  // Emit FromJson ordered by specificity so catch-all `Json` never shadows concrete variants
  let decode_order : Array[(Int32, Int32, String, String?)] = []
  for idx in 0..<parsed.length() {
    let (ctor, ty_opt) = parsed[idx]
    decode_order.push((untagged_decode_priority(ty_opt), idx, ctor, ty_opt))
  }
  decode_order.sort_by((a, b) => {
    let c = a.0.compare(b.0)
    if c != 0 {
      c
    } else {
      a.1.compare(b.1)
    }
  })
  sb.write_string(
    "///|\npub impl @json.FromJson for \{tname} with fn from_json(__json, __path) -> \{tname} raise {\n",
  )
  for step in 0..<decode_order.length() {
    let (_, _, ctor, ty_opt) = decode_order[step]
    match ty_opt {
      None =>
        sb.write_string("  if __json is Null {\n    return \{ctor}\n  }\n")
      Some(ty) => {
        sb.write_string(
          "  let __try_\{step} : \{ty}? = Some(@json.FromJson::from_json(__json, __path)) catch {\n    _ => None\n  }\n",
        )
        sb.write_string(
          "  match __try_\{step} {\n    Some(__v) => return \{ctor}(__v)\n    None => ()\n  }\n",
        )
      }
    }
  }
  sb.write_string(
    "  raise __path.error(\"JSON did not match any variant of \{tname}\")\n}\n\n",
  )
  true
}

///|
fn oa_schema_to_mbt_type_ctx(
  schema : Json,
  ctx : EdenEmitCtx,
  hint~ : String = "Inline",
) -> String {
  match schema {
    Object(map) => {
      match map.get("$ref") {
        Some(String(r)) =>
          if r.has_prefix("#/components/schemas/") {
            return mbt_type_ident(r[21:].to_owned())
          } else {
            return "Json"
          }
        _ => ()
      }
      // allOf composition
      match map.get("allOf") {
        Some(Array(members)) if !members.is_empty() => {
          let has_sibling_props = match map.get("properties") {
            Some(Object(p)) => !p.is_empty()
            _ => false
          }
          if members.length() == 1 && !has_sibling_props {
            return oa_schema_to_mbt_type_ctx(members[0], ctx, hint~)
          }
          let prop_order : Array[String] = []
          let prop_map : Map[String, Json] = Map([])
          let req_set : Map[String, Bool] = Map([])
          collect_all_of_object(
            members,
            ctx.schemas_map,
            Map([]),
            prop_order,
            prop_map,
            req_set,
          )
          match map.get("properties") {
            Some(Object(props)) =>
              props.each((k, v) => {
                if !prop_map.contains(k) {
                  prop_order.push(k)
                }
                prop_map[k] = v
              })
            _ => ()
          }
          match map.get("required") {
            Some(Array(reqs)) =>
              for r in reqs {
                match r {
                  String(rk) => req_set[rk] = true
                  _ => ()
                }
              }
            _ => ()
          }
          if !prop_order.is_empty() {
            let tname = alloc_unique_ident(
              mbt_type_ident(hint),
              ctx.used_type_names,
              "",
            )
            emit_mbt_object_struct(
              ctx,
              ctx.aux_defs,
              tname,
              prop_order,
              prop_map,
              req_set,
            )
            return tname
          }
        }
        _ => ()
      }
      // oneOf union (tagged or untagged)
      match map.get("oneOf") {
        Some(Array(variants)) if !variants.is_empty() => {
          match unwrap_nullable_two_branch(variants) {
            Some(inner) =>
              return "@schema.Nullable[\{oa_schema_to_mbt_type_ctx(inner, ctx, hint~)}]"
            None => ()
          }
          let tname = alloc_unique_ident(
            mbt_type_ident(hint),
            ctx.used_type_names,
            "",
          )
          match map.get("discriminator") {
            Some(Object(disc)) =>
              match disc.get("propertyName") {
                Some(String(tag_prop)) =>
                  if emit_mbt_tagged_union(
                      ctx,
                      ctx.aux_defs,
                      tname,
                      tag_prop,
                      variants,
                    ) {
                    return tname
                  }
                _ => ()
              }
            _ => ()
          }
          if emit_mbt_untagged_union(ctx, ctx.aux_defs, tname, variants) {
            return tname
          }
        }
        _ => ()
      }
      // anyOf union (Nullable[T] or multi-branch tagged/untagged)
      match map.get("anyOf") {
        Some(Array(variants)) if !variants.is_empty() => {
          match unwrap_nullable_two_branch(variants) {
            Some(inner) =>
              return "@schema.Nullable[\{oa_schema_to_mbt_type_ctx(inner, ctx, hint~)}]"
            None => ()
          }
          if variants.length() == 1 {
            return oa_schema_to_mbt_type_ctx(variants[0], ctx, hint~)
          }
          let tname = alloc_unique_ident(
            mbt_type_ident(hint),
            ctx.used_type_names,
            "",
          )
          match map.get("discriminator") {
            Some(Object(disc)) =>
              match disc.get("propertyName") {
                Some(String(tag_prop)) =>
                  if emit_mbt_tagged_union(
                      ctx,
                      ctx.aux_defs,
                      tname,
                      tag_prop,
                      variants,
                    ) {
                    return tname
                  }
                _ => ()
              }
            _ => ()
          }
          if emit_mbt_untagged_union(ctx, ctx.aux_defs, tname, variants) {
            return tname
          }
        }
        _ => ()
      }
      // Inline object with concrete properties
      match map.get("properties") {
        Some(Object(props)) if !props.is_empty() => {
          let prop_order : Array[String] = []
          let prop_map : Map[String, Json] = Map([])
          props.each((k, v) => {
            prop_order.push(k)
            prop_map[k] = v
          })
          let req_set : Map[String, Bool] = Map([])
          match map.get("required") {
            Some(Array(reqs)) =>
              for r in reqs {
                match r {
                  String(rk) => req_set[rk] = true
                  _ => ()
                }
              }
            _ => ()
          }
          let tname = alloc_unique_ident(
            mbt_type_ident(hint),
            ctx.used_type_names,
            "",
          )
          emit_mbt_object_struct(
            ctx,
            ctx.aux_defs,
            tname,
            prop_order,
            prop_map,
            req_set,
          )
          return tname
        }
        _ => ()
      }
      match map.get("type") {
        Some(String("boolean")) => "Bool"
        Some(String("integer")) => "Int32"
        Some(String("number")) => "Double"
        Some(String("string")) =>
          match map.get("format") {
            Some(String("byte")) => "@schema.Base64Bytes"
            // Int64String / uint64 wire contract is represented as JSON string
            Some(String("int64")) | Some(String("uint64")) => "String"
            _ => "String"
          }
        Some(String("array")) =>
          match map.get("items") {
            Some(items) => {
              let item_ty = oa_schema_to_mbt_type_ctx(
                items,
                ctx,
                hint="\{hint}Item",
              )
              "Array[\{item_ty}]"
            }
            None => "Array[Json]"
          }
        Some(String("object")) =>
          match map.get("additionalProperties") {
            Some(Object(ap)) => {
              let val_ty = oa_schema_to_mbt_type_ctx(
                Json::object(ap),
                ctx,
                hint="\{hint}Value",
              )
              "Map[String, \{val_ty}]"
            }
            _ => "Json"
          }
        _ => "Json"
      }
    }
    _ => "Json"
  }
}

///|
fn mbt_scalar_param_type(raw : String) -> String {
  match raw {
    "Int32" | "Double" | "Bool" | "String" => raw
    _ => "String"
  }
}

///|
fn mbt_query_param_type(raw : String) -> String {
  match raw {
    "Int32" | "Double" | "Bool" | "String" => raw
    "Array[String]" | "Array[Int32]" | "Array[Double]" | "Array[Bool]" => raw
    _ => "String"
  }
}

///|
fn mbt_scalar_to_str(expr : String, pty : String) -> String {
  if pty == "String" {
    expr
  } else {
    "\{expr}.to_string()"
  }
}

///|
fn mbt_array_elem_type(arr_ty : String) -> String? {
  if arr_ty.has_prefix("Array[") && arr_ty.has_suffix("]") {
    Some(arr_ty[6:arr_ty.length() - 1].to_owned())
  } else {
    None
  }
}

///|
fn hex_nibble(n : Int32) -> Char {
  match n & 0xF {
    0 => '0'
    1 => '1'
    2 => '2'
    3 => '3'
    4 => '4'
    5 => '5'
    6 => '6'
    7 => '7'
    8 => '8'
    9 => '9'
    10 => 'A'
    11 => 'B'
    12 => 'C'
    13 => 'D'
    14 => 'E'
    _ => 'F'
  }
}

///|
fn encode_query_key_literal(raw : String) -> String {
  let sb = StringBuilder()
  for b in @utf8.encode(raw) {
    let c = b.to_int()
    let safe = (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57) ||
      c == 45 ||
      c == 46 ||
      c == 95 ||
      c == 126
    if safe {
      sb.write_char(c.unsafe_to_char())
    } else {
      sb.write_char('%')
      sb.write_char(hex_nibble((c >> 4) & 0xF))
      sb.write_char(hex_nibble(c & 0xF))
    }
  }
  escape_mbt_string(sb.to_string())
}

///|
fn extract_variant_tag_literal(prop_schema : Json) -> String? {
  match prop_schema {
    Object(pm) =>
      match pm.get("const") {
        Some(String(s)) => Some(s)
        _ =>
          match pm.get("enum") {
            Some(Array(vals)) if vals.length() == 1 =>
              match vals[0] {
                String(s) => Some(s)
                _ => None
              }
            _ => None
          }
      }
    _ => None
  }
}

///|
fn resolve_component_ref(
  schema : Json,
  schemas_map : Map[String, Json],
) -> Json {
  let visited : Map[String, Bool] = Map([])
  let mut cur = schema
  for _hop in 0..<16 {
    match cur {
      Object(m) =>
        match m.get("$ref") {
          Some(String(r)) if r.has_prefix("#/components/schemas/") => {
            let name = r[21:].to_owned()
            if visited.contains(name) {
              return cur
            }
            visited[name] = true
            match schemas_map.get(name) {
              Some(target) => cur = target
              None => return cur
            }
          }
          _ => return cur
        }
      _ => return cur
    }
  }
  cur
}

///|
fn alloc_unique_ident(
  base : String,
  used : Map[String, Bool],
  sep : String,
) -> String {
  if !used.contains(base) {
    used[base] = true
    return base
  }
  let mut n = 2
  for ;; {
    let cand = "\{base}\{sep}\{n}"
    if !used.contains(cand) {
      used[cand] = true
      return cand
    }
    n = n + 1
  }
}

///|
fn emit_mbt_tagged_union(
  ctx : EdenEmitCtx,
  sb : StringBuilder,
  tname : String,
  tag_prop : String,
  variants : Array[Json],
) -> Bool {
  // Pass 1: validate every variant has object properties and a literal tag before emitting any aux types
  let validated : Array[(Map[String, Json], Map[String, Json], String)] = []
  for raw_v in variants {
    let v = resolve_component_ref(raw_v, ctx.schemas_map)
    match v {
      Object(vm) =>
        match vm.get("properties") {
          Some(Object(props)) => {
            let tag_lit = match props.get(tag_prop) {
              Some(ts) =>
                match extract_variant_tag_literal(ts) {
                  Some(lit) => lit
                  None => return false
                }
              None => return false
            }
            validated.push((vm, props, tag_lit))
          }
          _ => return false
        }
      _ => return false
    }
  }
  if validated.is_empty() {
    return false
  }
  // Pass 2: parse each validated variant object: (ctor_name, tag_literal, fields[(wire_key, mbt_ident, base_ty, is_req)])
  let parsed : Array[(String, String, Array[(String, String, String, Bool)])] = []
  let used_ctors : Map[String, Bool] = Map([])
  for entry in validated {
    let (vm, props, tag_lit) = entry
    let ctor_name = alloc_unique_ident(mbt_type_ident(tag_lit), used_ctors, "")
    let req_set : Map[String, Bool] = Map([])
    match vm.get("required") {
      Some(Array(reqs)) =>
        for r in reqs {
          match r {
            String(rk) => req_set[rk] = true
            _ => ()
          }
        }
      _ => ()
    }
    let fields : Array[(String, String, String, Bool)] = []
    let used_fields : Map[String, Bool] = Map([])
    props.each((k, pv) => {
      if k != tag_prop {
        let is_req = req_set.contains(k)
        let base_ty = oa_schema_to_mbt_type_ctx(
          pv,
          ctx,
          hint="\{tname}\{ctor_name}\{mbt_type_ident(k)}",
        )
        let f_ident = alloc_unique_ident(mbt_fn_ident(k), used_fields, "_")
        fields.push((k, f_ident, base_ty, is_req))
      }
    })
    parsed.push((ctor_name, tag_lit, fields))
  }
  // Emit enum declaration
  sb.write_string("///|\n#derive(Debug, Eq)\n")
  sb.write_string("pub(all) enum \{tname} {\n")
  for item in parsed {
    let (ctor, _tag_lit, fields) = item
    if fields.is_empty() {
      sb.write_string("  \{ctor}\n")
    } else {
      let params = fields
        .map(f => {
          let ty = if f.3 { f.2 } else { "\{f.2}?" }
          "\{f.1}~ : \{ty}"
        })
        .join(", ")
      sb.write_string("  \{ctor}(\{params})\n")
    }
  }
  sb.write_string("}\n\n")

  // Emit ToJson (prefixed internal locals avoid shadowing user fields like `obj` or `v`)
  let tag_esc = escape_mbt_string(tag_prop)
  sb.write_string(
    "///|\npub impl @json.ToJson for \{tname} with fn to_json(self) -> Json {\n  match self {\n",
  )
  for item in parsed {
    let (ctor, tag_lit, fields) = item
    let lit_esc = escape_mbt_string(tag_lit)
    if fields.is_empty() {
      sb.write_string(
        "    \{ctor} => Json::object(Map([(\"\{tag_esc}\", Json::string(\"\{lit_esc}\"))]))\n",
      )
    } else {
      let pat = fields.map(f => "\{f.1}~").join(", ")
      sb.write_string("    \{ctor}(\{pat}) => {\n")
      sb.write_string(
        "      let __obj : Map[String, Json] = Map([(\"\{tag_esc}\", Json::string(\"\{lit_esc}\"))])\n",
      )
      for f in fields {
        let wk = escape_mbt_string(f.0)
        if f.3 {
          sb.write_string(
            "      __obj[\"\{wk}\"] = @json.ToJson::to_json(\{f.1})\n",
          )
        } else {
          sb.write_string(
            "      match \{f.1} {\n        Some(__v) => __obj[\"\{wk}\"] = @json.ToJson::to_json(__v)\n        None => ()\n      }\n",
          )
        }
      }
      sb.write_string("      Json::object(__obj)\n    }\n")
    }
  }
  sb.write_string("  }\n}\n\n")
  sb.write_string("///|\npub extend \{tname} with @json.ToJson::{to_json}\n\n")

  // Emit FromJson (prefixed internal locals avoid shadowing user fields like `map`, `path`, `v`)
  sb.write_string(
    "///|\npub impl @json.FromJson for \{tname} with fn from_json(__json, __path) -> \{tname} raise {\n  guard __json is Object(__map) else {\n    raise __path.error(\"expected JSON object for \{tname}\")\n  }\n  match __map.get(\"\{tag_esc}\") {\n",
  )
  for item in parsed {
    let (ctor, tag_lit, fields) = item
    let lit_esc = escape_mbt_string(tag_lit)
    if fields.is_empty() {
      sb.write_string("    Some(String(\"\{lit_esc}\")) => \{ctor}\n")
    } else {
      sb.write_string("    Some(String(\"\{lit_esc}\")) => {\n")
      for f in fields {
        let wk = escape_mbt_string(f.0)
        if f.3 {
          sb.write_string(
            "      let \{f.1} : \{f.2} = match __map.get(\"\{wk}\") {\n        Some(__v) => @json.FromJson::from_json(__v, __path.add_key(\"\{wk}\"))\n        None => raise __path.error(\"missing required field '\{wk}'\")\n      }\n",
          )
        } else if is_nullable_mbt_type(ctx, f.2) {
          sb.write_string(
            "      let \{f.1} : \{f.2}? = match __map.get(\"\{wk}\") {\n        Some(__v) => Some(@json.FromJson::from_json(__v, __path.add_key(\"\{wk}\")))\n        None => None\n      }\n",
          )
        } else {
          sb.write_string(
            "      let \{f.1} : \{f.2}? = match __map.get(\"\{wk}\") {\n        Some(Null) | None => None\n        Some(__v) => Some(@json.FromJson::from_json(__v, __path.add_key(\"\{wk}\")))\n      }\n",
          )
        }
      }
      let args = fields.map(f => "\{f.1}~").join(", ")
      sb.write_string("      \{ctor}(\{args})\n    }\n")
    }
  }
  sb.write_string(
    "    _ => raise __path.error(\"unknown or missing discriminator '\{tag_esc}' for \{tname}\")\n  }\n}\n\n",
  )
  true
}

///|
fn emit_mbt_component_schema(
  ctx : EdenEmitCtx,
  sb : StringBuilder,
  raw_name : String,
  schema : Json,
) -> Unit {
  let tname = mbt_type_ident(raw_name)
  match schema {
    Object(map) => {
      // allOf merged DTO struct (or single-member alias)
      match map.get("allOf") {
        Some(Array(members)) if !members.is_empty() => {
          let prop_order : Array[String] = []
          let prop_map : Map[String, Json] = Map([])
          let req_set : Map[String, Bool] = Map([])
          let visited : Map[String, Bool] = Map([(raw_name, true)])
          collect_all_of_object(
            members,
            ctx.schemas_map,
            visited,
            prop_order,
            prop_map,
            req_set,
          )
          match map.get("properties") {
            Some(Object(props)) =>
              props.each((k, v) => {
                if !prop_map.contains(k) {
                  prop_order.push(k)
                }
                prop_map[k] = v
              })
            _ => ()
          }
          match map.get("required") {
            Some(Array(reqs)) =>
              for r in reqs {
                match r {
                  String(rk) => req_set[rk] = true
                  _ => ()
                }
              }
            _ => ()
          }
          if !prop_order.is_empty() {
            emit_mbt_object_struct(
              ctx, sb, tname, prop_order, prop_map, req_set,
            )
            return
          }
        }
        _ => ()
      }
      // Discriminated or untagged oneOf union
      match map.get("oneOf") {
        Some(Array(variants)) if !variants.is_empty() => {
          match unwrap_nullable_two_branch(variants) {
            Some(inner) => {
              let inner_ty = oa_schema_to_mbt_type_ctx(
                inner,
                ctx,
                hint="\{tname}Value",
              )
              sb.write_string(
                "///|\npub type \{tname} = @schema.Nullable[\{inner_ty}]\n\n",
              )
              return
            }
            None => ()
          }
          match map.get("discriminator") {
            Some(Object(disc)) =>
              match disc.get("propertyName") {
                Some(String(tag_prop)) =>
                  if emit_mbt_tagged_union(ctx, sb, tname, tag_prop, variants) {
                    return
                  }
                _ => ()
              }
            _ => ()
          }
          if emit_mbt_untagged_union(ctx, sb, tname, variants) {
            return
          }
        }
        _ => ()
      }
      // anyOf union (Nullable[T] alias or multi-branch tagged/untagged enum)
      match map.get("anyOf") {
        Some(Array(variants)) if !variants.is_empty() => {
          match unwrap_nullable_two_branch(variants) {
            Some(inner) => {
              let inner_ty = oa_schema_to_mbt_type_ctx(
                inner,
                ctx,
                hint="\{tname}Value",
              )
              sb.write_string(
                "///|\npub type \{tname} = @schema.Nullable[\{inner_ty}]\n\n",
              )
              return
            }
            None => ()
          }
          if variants.length() == 1 {
            let alias_ty = oa_schema_to_mbt_type_ctx(
              variants[0],
              ctx,
              hint="\{tname}Value",
            )
            sb.write_string("///|\npub type \{tname} = \{alias_ty}\n\n")
            return
          }
          match map.get("discriminator") {
            Some(Object(disc)) =>
              match disc.get("propertyName") {
                Some(String(tag_prop)) =>
                  if emit_mbt_tagged_union(ctx, sb, tname, tag_prop, variants) {
                    return
                  }
                _ => ()
              }
            _ => ()
          }
          if emit_mbt_untagged_union(ctx, sb, tname, variants) {
            return
          }
        }
        _ => ()
      }
      // Unit enum
      match map.get("enum") {
        Some(Array(vals)) => {
          let variants : Array[String] = []
          for v in vals {
            match v {
              String(s) => variants.push(mbt_type_ident(s))
              _ => ()
            }
          }
          if !variants.is_empty() {
            sb.write_string("///|\n#derive(Debug, Eq, ToJson, FromJson)\n")
            sb.write_string("pub(all) enum \{tname} {\n")
            for v in variants {
              sb.write_string("  \{v}\n")
            }
            sb.write_string("}\n\n")
            return
          }
        }
        _ => ()
      }
      // Record struct
      match map.get("properties") {
        Some(Object(props)) => {
          let prop_order : Array[String] = []
          let prop_map : Map[String, Json] = Map([])
          props.each((k, v) => {
            prop_order.push(k)
            prop_map[k] = v
          })
          let req_set : Map[String, Bool] = Map([])
          match map.get("required") {
            Some(Array(reqs)) =>
              for r in reqs {
                match r {
                  String(rk) => req_set[rk] = true
                  _ => ()
                }
              }
            _ => ()
          }
          emit_mbt_object_struct(ctx, sb, tname, prop_order, prop_map, req_set)
          return
        }
        _ => ()
      }
      // Alias fallback
      let alias_ty = oa_schema_to_mbt_type_ctx(
        schema,
        ctx,
        hint="\{tname}Inner",
      )
      sb.write_string("///|\npub type \{tname} = \{alias_ty}\n\n")
    }
    _ => sb.write_string("///|\npub type \{tname} = Json\n\n")
  }
}

///|
pub fn generate_eden_mbt(openapi_json : Json) -> String raise GenError {
  guard openapi_json is Object(root) else {
    raise GenError::InvalidOpenApi("OpenAPI root must be a JSON object")
  }
  let schemas_map : Map[String, Json] = match root.get("components") {
    Some(Object(comps)) =>
      match comps.get("schemas") {
        Some(Object(schemas)) => schemas
        _ => Map([])
      }
    _ => Map([])
  }
  let ctx = EdenEmitCtx::EdenEmitCtx(schemas_map)
  // Pre-scan operations before emitting header so unused EdenStream[T] / helpers are omitted (--deny-warn clean)
  let mut has_ops = false
  let mut uses_sse = false
  let mut uses_ndjson = false
  let mut uses_decode_json = false
  match root.get("paths") {
    Some(Object(paths)) =>
      paths.each((_oa_path, path_val) => {
        match path_val {
          Object(methods) =>
            methods.each((_meth_lower, op_val) => {
              match op_val {
                Object(op) => {
                  has_ops = true
                  match op.get("responses") {
                    Some(Object(resps)) => {
                      let mut picked : Json? = None
                      let mut is_void = false
                      for code in ["200", "201", "202", "204"] {
                        match resps.get(code) {
                          Some(r) => {
                            picked = Some(r)
                            if code == "204" {
                              is_void = true
                            }
                            break
                          }
                          None => ()
                        }
                      }
                      if !is_void {
                        match picked {
                          Some(Object(rm)) =>
                            match rm.get("content") {
                              Some(Object(ct)) =>
                                match ct.get("text/event-stream") {
                                  Some(Object(_)) => {
                                    uses_sse = true
                                    uses_decode_json = true
                                  }
                                  _ =>
                                    match ct.get("application/x-ndjson") {
                                      Some(Object(_)) => uses_ndjson = true
                                      _ =>
                                        match ct.get("application/json") {
                                          Some(Object(_)) =>
                                            uses_decode_json = true
                                          _ => ()
                                        }
                                    }
                                }
                              _ => ()
                            }
                          _ => ()
                        }
                      }
                    }
                    _ => ()
                  }
                }
                _ => ()
              }
            })
          _ => ()
        }
      })
    _ => ()
  }

  let header_sb = StringBuilder()
  header_sb.write_string(
    "// Generated by unmbt/ciallo-gen eden; DO NOT EDIT.\n\n",
  )

  // Strong error ADT & (when needed) streaming iterator wrapper
  header_sb.write_string(
    "///|\n#non_exhaustive\n#derive(Debug, Eq)\npub(all) suberror EdenApiError {\n  Problem(@core.ProblemDetails)\n  HttpStatus(status~ : Int32, body~ : String)\n  DecodeFailed(String)\n  Transport(@runtime.RuntimeError)\n}\n\n",
  )
  if uses_sse || uses_ndjson {
    header_sb.write_string(
      "///|\npub struct EdenStream[T] {\n  priv next_fn : async () -> T? raise EdenApiError\n  priv cancel_fn : (String) -> Unit\n}\n\n",
    )
    header_sb.write_string(
      "///|\npub async fn[T] EdenStream::next(self : EdenStream[T]) -> T? raise EdenApiError {\n  (self.next_fn)()\n}\n\n",
    )
    header_sb.write_string(
      "///|\npub fn[T] EdenStream::close(self : EdenStream[T]) -> Unit {\n  (self.cancel_fn)(\"eden_stream_closed\")\n}\n\n",
    )
  }

  // Emit components.schemas DTOs
  let dto_sb = StringBuilder()
  schemas_map.each((name, s_json) => {
    emit_mbt_component_schema(ctx, dto_sb, name, s_json)
  })

  let sb = StringBuilder()

  // Client struct & internal helpers
  sb.write_string(
    "///|\npub struct EdenClient {\n  base_url : String\n  transport : &@runtime.HttpClient\n  default_headers : Array[(String, String)]\n}\n\n",
  )
  sb.write_string(
    "///|\npub fn EdenClient::EdenClient(\n  base_url~ : String,\n  transport~ : &@runtime.HttpClient,\n  default_headers~ : Array[(String, String)] = [],\n) -> EdenClient {\n  let mut clean = base_url\n  while clean.has_suffix(\"/\") && clean.length() > 1 {\n    clean = clean[:clean.length() - 1].to_owned()\n  }\n  { base_url: clean, transport, default_headers, }\n}\n\n",
  )
  if has_ops {
    sb.write_string(
      "///|\nasync fn EdenClient::send_checked(\n  self : EdenClient,\n  req : @http.Request,\n) -> @http.Response raise EdenApiError {\n  let resp = self.transport.send(req) catch {\n    err => raise EdenApiError::Transport(err)\n  }\n  if resp.status >= 400 {\n    let raw = resp.body.read_all_text() catch { _ => \"\" }\n    let parsed_opt : Json? = Some(@json.parse(raw)) catch { _ => None }\n    match parsed_opt {\n      Some(j) => {\n        let pd : @core.ProblemDetails? = Some(@json.from_json(j)) catch {\n          _ => None\n        }\n        match pd {\n          Some(details) => raise EdenApiError::Problem(details)\n          None => raise EdenApiError::HttpStatus(status=resp.status, body=raw)\n        }\n      }\n      None => raise EdenApiError::HttpStatus(status=resp.status, body=raw)\n    }\n  }\n  resp\n}\n",
    )
  }

  if uses_decode_json {
    sb.write_string(
      "\n///|\nfn[T : @json.FromJson] eden_decode_json(raw : String) -> T raise EdenApiError {\n  let j = @json.parse(raw) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid JSON: \\{err}\")\n  }\n  @json.from_json(j) catch {\n    err => raise EdenApiError::DecodeFailed(\"JSON decode failed: \\{err}\")\n  }\n}\n",
    )
  }
  if uses_sse {
    sb.write_string(
      "\n///|\nfn[T : @json.FromJson] eden_sse_stream(resp : @http.Response) -> EdenStream[T] {\n  let dec = @http.SseDecoder::SseDecoder()\n  let buffered : Array[T] = []\n  let mut buf_idx = 0\n  let mut done = false\n  match resp.body {\n    @http.Body::Stream(stream) =>\n      {\n        next_fn: () => {\n          for ;; {\n            if buf_idx < buffered.length() {\n              let item = buffered[buf_idx]\n              buf_idx += 1\n              return Some(item)\n            }\n            if done {\n              return None\n            }\n            let chunk_opt = (stream.next_chunk)() catch {\n              err =>\n                raise EdenApiError::DecodeFailed(\n                  \"SSE stream read error: \\{err}\",\n                )\n            }\n            match chunk_opt {\n              Some(chunk) => {\n                let evs = dec.feed(chunk[:]) catch {\n                  err =>\n                    raise EdenApiError::DecodeFailed(\n                      \"SSE decode error: \\{Repr(err)}\",\n                    )\n                }\n                for ev in evs {\n                  if !ev.data.is_empty() {\n                    buffered.push(eden_decode_json(ev.data))\n                  }\n                }\n              }\n              None => {\n                done = true\n                for ev in dec.finish() {\n                  if !ev.data.is_empty() {\n                    buffered.push(eden_decode_json(ev.data))\n                  }\n                }\n              }\n            }\n          }\n        },\n        cancel_fn: stream.cancel,\n      }\n    _ =>\n      {\n        next_fn: () => {\n          if buf_idx < buffered.length() {\n            let item = buffered[buf_idx]\n            buf_idx += 1\n            return Some(item)\n          }\n          if done {\n            return None\n          }\n          done = true\n          let txt = resp.body.read_all_text() catch {\n            err =>\n              raise EdenApiError::DecodeFailed(\"SSE stream read error: \\{err}\")\n          }\n          let evs = dec.feed(@utf8.encode(txt)[:]) catch {\n            err =>\n              raise EdenApiError::DecodeFailed(\"SSE decode error: \\{Repr(err)}\")\n          }\n          for ev in evs {\n            if !ev.data.is_empty() {\n              buffered.push(eden_decode_json(ev.data))\n            }\n          }\n          for ev in dec.finish() {\n            if !ev.data.is_empty() {\n              buffered.push(eden_decode_json(ev.data))\n            }\n          }\n          if buf_idx < buffered.length() {\n            let item = buffered[buf_idx]\n            buf_idx += 1\n            Some(item)\n          } else {\n            None\n          }\n        },\n        cancel_fn: _ => {\n          done = true\n          buf_idx = buffered.length()\n        },\n      }\n  }\n}\n",
    )
  }
  if uses_ndjson {
    sb.write_string(
      "\n///|\nfn[T : @json.FromJson] eden_decode_json_value(j : Json) -> T raise EdenApiError {\n  @json.from_json(j) catch {\n    err => raise EdenApiError::DecodeFailed(\"JSON decode failed: \\{err}\")\n  }\n}\n",
    )
    sb.write_string(
      "\n///|\nfn[T : @json.FromJson] eden_ndjson_stream(resp : @http.Response) -> EdenStream[T] {\n  let dec = @http.NdjsonDecoder::NdjsonDecoder()\n  let buffered : Array[T] = []\n  let mut buf_idx = 0\n  let mut done = false\n  match resp.body {\n    @http.Body::Stream(stream) =>\n      {\n        next_fn: () => {\n          for ;; {\n            if buf_idx < buffered.length() {\n              let item = buffered[buf_idx]\n              buf_idx += 1\n              return Some(item)\n            }\n            if done {\n              return None\n            }\n            let chunk_opt = (stream.next_chunk)() catch {\n              err =>\n                raise EdenApiError::DecodeFailed(\n                  \"NDJSON stream read error: \\{err}\",\n                )\n            }\n            match chunk_opt {\n              Some(chunk) => {\n                let items = dec.feed(chunk[:]) catch {\n                  err =>\n                    raise EdenApiError::DecodeFailed(\n                      \"NDJSON decode error: \\{Repr(err)}\",\n                    )\n                }\n                for item in items {\n                  buffered.push(eden_decode_json_value(item))\n                }\n              }\n              None => {\n                done = true\n                let tail = dec.finish() catch {\n                  err =>\n                    raise EdenApiError::DecodeFailed(\n                      \"NDJSON decode error: \\{Repr(err)}\",\n                    )\n                }\n                for item in tail {\n                  buffered.push(eden_decode_json_value(item))\n                }\n              }\n            }\n          }\n        },\n        cancel_fn: stream.cancel,\n      }\n    _ =>\n      {\n        next_fn: () => {\n          if buf_idx < buffered.length() {\n            let item = buffered[buf_idx]\n            buf_idx += 1\n            return Some(item)\n          }\n          if done {\n            return None\n          }\n          done = true\n          let txt = resp.body.read_all_text() catch {\n            err =>\n              raise EdenApiError::DecodeFailed(\n                \"NDJSON stream read error: \\{err}\",\n              )\n          }\n          let items = dec.feed(@utf8.encode(txt)[:]) catch {\n            err =>\n              raise EdenApiError::DecodeFailed(\n                \"NDJSON decode error: \\{Repr(err)}\",\n              )\n          }\n          for item in items {\n            buffered.push(eden_decode_json_value(item))\n          }\n          let tail = dec.finish() catch {\n            err =>\n              raise EdenApiError::DecodeFailed(\n                \"NDJSON decode error: \\{Repr(err)}\",\n              )\n          }\n          for item in tail {\n            buffered.push(eden_decode_json_value(item))\n          }\n          if buf_idx < buffered.length() {\n            let item = buffered[buf_idx]\n            buf_idx += 1\n            Some(item)\n          } else {\n            None\n          }\n        },\n        cancel_fn: _ => {\n          done = true\n          buf_idx = buffered.length()\n        },\n      }\n  }\n}\n",
    )
  }

  // Emit typed operation methods
  match root.get("paths") {
    Some(Object(paths)) =>
      paths.each((oa_path, path_val) => {
        match path_val {
          Object(methods) =>
            methods.each((meth_lower, op_val) => {
              match op_val {
                Object(op) => {
                  let op_id = match op.get("operationId") {
                    Some(String(id)) => id
                    _ => "\{meth_lower}_\{oa_path}"
                  }
                  let fn_name = mbt_fn_ident(op_id)
                  let meth_upper = meth_lower.to_upper()
                  let op_hint = mbt_type_ident(op_id)
                  let path_params : Array[(String, String)] = []
                  let query_params : Array[(String, String, Bool)] = []
                  match op.get("parameters") {
                    Some(Array(plist)) =>
                      for p in plist {
                        match p {
                          Object(pm) => {
                            let pname = match pm.get("name") {
                              Some(String(s)) => s
                              _ => ""
                            }
                            let pin = match pm.get("in") {
                              Some(String(s)) => s
                              _ => ""
                            }
                            let req = pm.get("required") ==
                              Some(Json::boolean(true))
                            let pty = match pm.get("schema") {
                              Some(ps) =>
                                oa_schema_to_mbt_type_ctx(
                                  ps,
                                  ctx,
                                  hint="\{op_hint}\{mbt_type_ident(pname)}",
                                )
                              None => "String"
                            }
                            if pin == "path" && !pname.is_empty() {
                              path_params.push((pname, pty))
                            } else if pin == "query" && !pname.is_empty() {
                              query_params.push((pname, pty, req))
                            }
                          }
                          _ => ()
                        }
                      }
                    _ => ()
                  }
                  let body_kind : EdenBodyKind? = match op.get("requestBody") {
                    Some(Object(rb)) =>
                      match rb.get("content") {
                        Some(Object(ct)) =>
                          match ct.get("application/json") {
                            Some(Object(aj)) =>
                              match aj.get("schema") {
                                Some(bs) =>
                                  Some(
                                    EdenBodyKind::JsonBody(
                                      oa_schema_to_mbt_type_ctx(
                                        bs,
                                        ctx,
                                        hint="\{op_hint}Request",
                                      ),
                                    ),
                                  )
                                None => Some(EdenBodyKind::JsonBody("Json"))
                              }
                            _ =>
                              if ct.contains("multipart/form-data") {
                                Some(EdenBodyKind::MultipartForm)
                              } else if ct.contains(
                                  "application/x-www-form-urlencoded",
                                ) {
                                Some(EdenBodyKind::UrlEncodedForm)
                              } else {
                                None
                              }
                          }
                        _ => None
                      }
                    _ => None
                  }
                  let mut is_sse = false
                  let mut is_ndjson = false
                  let mut is_void = false
                  let mut resp_ty = "Json"
                  match op.get("responses") {
                    Some(Object(resps)) => {
                      let mut picked : Json? = None
                      for code in ["200", "201", "202", "204"] {
                        match resps.get(code) {
                          Some(r) => {
                            picked = Some(r)
                            if code == "204" {
                              is_void = true
                            }
                            break
                          }
                          None => ()
                        }
                      }
                      match picked {
                        Some(Object(rm)) =>
                          match rm.get("content") {
                            None => is_void = true
                            Some(Object(ct)) =>
                              match ct.get("text/event-stream") {
                                Some(Object(se)) => {
                                  is_sse = true
                                  resp_ty = match se.get("schema") {
                                    Some(s) =>
                                      oa_schema_to_mbt_type_ctx(
                                        s,
                                        ctx,
                                        hint="\{op_hint}Event",
                                      )
                                    None => "Json"
                                  }
                                }
                                _ =>
                                  match ct.get("application/x-ndjson") {
                                    Some(Object(nd)) => {
                                      is_ndjson = true
                                      resp_ty = match nd.get("schema") {
                                        Some(s) =>
                                          oa_schema_to_mbt_type_ctx(
                                            s,
                                            ctx,
                                            hint="\{op_hint}Item",
                                          )
                                        None => "Json"
                                      }
                                    }
                                    _ =>
                                      match ct.get("application/json") {
                                        Some(Object(aj)) =>
                                          resp_ty = match aj.get("schema") {
                                            Some(s) =>
                                              oa_schema_to_mbt_type_ctx(
                                                s,
                                                ctx,
                                                hint="\{op_hint}Response",
                                              )
                                            None => "Json"
                                          }
                                        _ => is_void = true
                                      }
                                  }
                              }
                            _ => is_void = true
                          }
                        _ => is_void = true
                      }
                    }
                    _ => is_void = true
                  }

                  let sig_params : Array[String] = ["self : EdenClient"]
                  for pp in path_params {
                    let eff_ty = mbt_scalar_param_type(pp.1)
                    sig_params.push("\{mbt_fn_ident(pp.0)}~ : \{eff_ty}")
                  }
                  for qp in query_params {
                    let q_ident = mbt_fn_ident(qp.0)
                    let eff_ty = mbt_query_param_type(qp.1)
                    if qp.2 {
                      sig_params.push("\{q_ident}~ : \{eff_ty}")
                    } else {
                      sig_params.push("\{q_ident}? : \{eff_ty}")
                    }
                  }
                  match body_kind {
                    Some(EdenBodyKind::JsonBody(bt)) =>
                      sig_params.push("body~ : \{bt}")
                    Some(EdenBodyKind::MultipartForm)
                    | Some(EdenBodyKind::UrlEncodedForm) =>
                      sig_params.push("body~ : @http.FormData")
                    None => ()
                  }
                  sig_params.push("headers~ : Array[(String, String)] = []")
                  let ret_ty = if is_sse {
                    "EdenStream[\{resp_ty}]"
                  } else if is_ndjson {
                    "EdenStream[\{resp_ty}]"
                  } else if is_void {
                    "Unit"
                  } else {
                    resp_ty
                  }
                  sb.write_string("\n///|\n")
                  let sig_joined = sig_params.join(", ")
                  let single_line_sig = "pub async fn EdenClient::\{fn_name}(\{sig_joined}) -> \{ret_ty} raise EdenApiError {"
                  if single_line_sig.length() <= 80 {
                    sb.write_string("\{single_line_sig}\n")
                  } else {
                    sb.write_string("pub async fn EdenClient::\{fn_name}(\n")
                    for sp in sig_params {
                      sb.write_string("  \{sp},\n")
                    }
                    sb.write_string(") -> \{ret_ty} raise EdenApiError {\n")
                  }
                  let mut_kw = if path_params.is_empty() &&
                    query_params.is_empty() {
                    ""
                  } else {
                    "mut "
                  }
                  sb.write_string(
                    "  let \{mut_kw}__path = \"\{escape_mbt_string(oa_path)}\"\n",
                  )
                  for pp in path_params {
                    let p_ident = mbt_fn_ident(pp.0)
                    let eff_ty = mbt_scalar_param_type(pp.1)
                    let str_expr = mbt_scalar_to_str(p_ident, eff_ty)
                    let rep_line = "  __path = __path.replace(old=\"{\{pp.0}}\", new=@url.percent_encode(\{str_expr}))"
                    if rep_line.length() <= 80 {
                      sb.write_string("\{rep_line}\n")
                    } else {
                      sb.write_string(
                        "  __path = __path.replace(\n    old=\"{\{pp.0}}\",\n    new=@url.percent_encode(\{str_expr}),\n  )\n",
                      )
                    }
                  }
                  if !query_params.is_empty() {
                    sb.write_string("  let __qs_parts : Array[String] = []\n")
                    for qp in query_params {
                      let q_ident = mbt_fn_ident(qp.0)
                      let eff_ty = mbt_query_param_type(qp.1)
                      let k_esc = encode_query_key_literal(qp.0)
                      match mbt_array_elem_type(eff_ty) {
                        Some(elem_ty) => {
                          let item_expr = mbt_scalar_to_str("__item", elem_ty)
                          if qp.2 {
                            sb.write_string(
                              "  for __item in \{q_ident} {\n    __qs_parts.push(\"\{k_esc}=\\{@url.encode_query_component(\{item_expr})}\")\n  }\n",
                            )
                          } else {
                            sb.write_string(
                              "  match \{q_ident} {\n    Some(__items) =>\n      for __item in __items {\n        __qs_parts.push(\"\{k_esc}=\\{@url.encode_query_component(\{item_expr})}\")\n      }\n    None => ()\n  }\n",
                            )
                          }
                        }
                        None =>
                          if qp.2 {
                            let val_expr = mbt_scalar_to_str(q_ident, eff_ty)
                            sb.write_string(
                              "  __qs_parts.push(\"\{k_esc}=\\{@url.encode_query_component(\{val_expr})}\")\n",
                            )
                          } else {
                            let val_expr = mbt_scalar_to_str("__v", eff_ty)
                            sb.write_string(
                              "  match \{q_ident} {\n    Some(__v) => __qs_parts.push(\"\{k_esc}=\\{@url.encode_query_component(\{val_expr})}\")\n    None => ()\n  }\n",
                            )
                          }
                      }
                    }
                    sb.write_string(
                      "  if !__qs_parts.is_empty() {\n    let __qs = __qs_parts.join(\"&\")\n    __path = \"\\{__path}?\\{__qs}\"\n  }\n",
                    )
                  }
                  sb.write_string(
                    "  let __req_headers = @http.Headers::Headers()\n",
                  )
                  sb.write_string(
                    "  for __h in self.default_headers {\n    __req_headers.set(__h.0, __h.1)\n  }\n",
                  )
                  sb.write_string(
                    "  for __h in headers {\n    __req_headers.set(__h.0, __h.1)\n  }\n",
                  )
                  match body_kind {
                    Some(EdenBodyKind::JsonBody(_)) => {
                      sb.write_string(
                        "  __req_headers.set(\"content-type\", \"application/json\")\n",
                      )
                      sb.write_string(
                        "  let __req = @http.Request::Request(\n    meth=@http.Method::parse(\"\{meth_upper}\"),\n    url=\"\\{self.base_url}\\{__path}\",\n    headers=__req_headers,\n    body=@http.Body::Text(@json.ToJson::to_json(body).stringify()),\n  ) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid URL: \\{Repr(err)}\")\n  }\n",
                      )
                    }
                    Some(EdenBodyKind::MultipartForm) => {
                      sb.write_string(
                        "  let (__ct, __body_bytes) = body.encode_multipart()\n",
                      )
                      sb.write_string(
                        "  __req_headers.set(\"content-type\", __ct)\n",
                      )
                      sb.write_string(
                        "  let __req = @http.Request::Request(\n    meth=@http.Method::parse(\"\{meth_upper}\"),\n    url=\"\\{self.base_url}\\{__path}\",\n    headers=__req_headers,\n    body=@http.Body::Bytes(__body_bytes),\n  ) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid URL: \\{Repr(err)}\")\n  }\n",
                      )
                    }
                    Some(EdenBodyKind::UrlEncodedForm) => {
                      sb.write_string(
                        "  __req_headers.set(\"content-type\", \"application/x-www-form-urlencoded\")\n",
                      )
                      sb.write_string(
                        "  let __req = @http.Request::Request(\n    meth=@http.Method::parse(\"\{meth_upper}\"),\n    url=\"\\{self.base_url}\\{__path}\",\n    headers=__req_headers,\n    body=@http.Body::Text(body.encode_urlencoded()),\n  ) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid URL: \\{Repr(err)}\")\n  }\n",
                      )
                    }
                    None =>
                      sb.write_string(
                        "  let __req = @http.Request::Request(\n    meth=@http.Method::parse(\"\{meth_upper}\"),\n    url=\"\\{self.base_url}\\{__path}\",\n    headers=__req_headers,\n  ) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid URL: \\{Repr(err)}\")\n  }\n",
                      )
                  }
                  sb.write_string("  let __resp = self.send_checked(__req)\n")
                  if is_sse {
                    sb.write_string("  eden_sse_stream(__resp)\n}\n")
                  } else if is_ndjson {
                    sb.write_string("  eden_ndjson_stream(__resp)\n}\n")
                  } else if is_void {
                    sb.write_string("  ignore(__resp)\n}\n")
                  } else {
                    sb.write_string(
                      "  let __raw = __resp.body.read_all_text() catch {\n    err =>\n      raise EdenApiError::DecodeFailed(\"failed reading response body: \\{err}\")\n  }\n",
                    )
                    sb.write_string("  eden_decode_json(__raw)\n}\n")
                  }
                }
                _ => ()
              }
            })
          _ => ()
        }
      })
    _ => ()
  }
  let final_sb = StringBuilder()
  final_sb.write_string(header_sb.to_string())
  final_sb.write_string(dto_sb.to_string())
  final_sb.write_string(ctx.aux_defs.to_string())
  final_sb.write_string(sb.to_string())
  final_sb.to_string()
}
