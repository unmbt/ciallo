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
