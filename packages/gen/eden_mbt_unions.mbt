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
