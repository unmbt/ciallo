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
fn oa_schema_to_mbt_type(schema : Json) -> String {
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
      match map.get("anyOf") {
        Some(Array(variants)) =>
          if variants.length() == 2 {
            let mut has_null = false
            let mut other : Json? = None
            for v in variants {
              match v {
                Object(vm) if vm.get("type") == Some(Json::string("null")) =>
                  has_null = true
                _ => other = Some(v)
              }
            }
            if has_null {
              match other {
                Some(inner) =>
                  return "@schema.Nullable[\{oa_schema_to_mbt_type(inner)}]"
                None => ()
              }
            }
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
            Some(items) => "Array[\{oa_schema_to_mbt_type(items)}]"
            None => "Array[Json]"
          }
        Some(String("object")) =>
          match map.get("additionalProperties") {
            Some(Object(ap)) =>
              "Map[String, \{oa_schema_to_mbt_type(Json::object(ap))}]"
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
  sb : StringBuilder,
  tname : String,
  tag_prop : String,
  variants : Array[Json],
  schemas_map : Map[String, Json],
) -> Bool {
  // Parse each variant object: (ctor_name, tag_literal, fields[(wire_key, mbt_ident, base_ty, is_req)])
  let parsed : Array[(String, String, Array[(String, String, String, Bool)])] = []
  let used_ctors : Map[String, Bool] = Map([])
  for raw_v in variants {
    let v = resolve_component_ref(raw_v, schemas_map)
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
            let ctor_name = alloc_unique_ident(
              mbt_type_ident(tag_lit),
              used_ctors,
              "",
            )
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
                let base_ty = oa_schema_to_mbt_type(pv)
                let f_ident = alloc_unique_ident(
                  mbt_fn_ident(k),
                  used_fields,
                  "_",
                )
                fields.push((k, f_ident, base_ty, is_req))
              }
            })
            parsed.push((ctor_name, tag_lit, fields))
          }
          _ => return false
        }
      _ => return false
    }
  }
  if parsed.is_empty() {
    return false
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
        } else if f.2.has_prefix("@schema.Nullable[") {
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
  sb : StringBuilder,
  raw_name : String,
  schema : Json,
  schemas_map : Map[String, Json],
) -> Unit {
  let tname = mbt_type_ident(raw_name)
  match schema {
    Object(map) => {
      // Discriminated tagged union (OpenAPI 3.1 oneOf + discriminator)
      match (map.get("oneOf"), map.get("discriminator")) {
        (Some(Array(variants)), Some(Object(disc))) =>
          match disc.get("propertyName") {
            Some(String(tag_prop)) =>
              if emit_mbt_tagged_union(
                  sb, tname, tag_prop, variants, schemas_map,
                ) {
                return
              }
            _ => ()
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
          sb.write_string("///|\n#derive(Debug, Eq, ToJson, FromJson)\n")
          sb.write_string("pub(all) struct \{tname} {\n")
          props.each((k, v) => {
            let fname = mbt_fn_ident(k)
            let base_ty = oa_schema_to_mbt_type(v)
            let field_ty = if req_set.contains(k) {
              base_ty
            } else {
              "\{base_ty}?"
            }
            sb.write_string("  \{fname} : \{field_ty}\n")
          })
          sb.write_string("}\n\n")
          return
        }
        _ => ()
      }
      // Alias fallback
      let alias_ty = oa_schema_to_mbt_type(schema)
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
  let sb = StringBuilder()
  sb.write_string("// Generated by unmbt/ciallo-gen eden; DO NOT EDIT.\n\n")

  // Strong error ADT & streaming iterator wrapper
  sb.write_string(
    "///|\n#non_exhaustive\n#derive(Debug, Eq)\npub(all) suberror EdenApiError {\n  Problem(@core.ProblemDetails)\n  HttpStatus(status~ : Int32, body~ : String)\n  DecodeFailed(String)\n  Transport(@runtime.RuntimeError)\n}\n\n",
  )
  sb.write_string(
    "///|\npub struct EdenStream[T] {\n  priv next_fn : async () -> T? raise EdenApiError\n  priv cancel_fn : (String) -> Unit\n}\n\n",
  )
  sb.write_string(
    "///|\npub async fn[T] EdenStream::next(self : EdenStream[T]) -> T? raise EdenApiError {\n  (self.next_fn)()\n}\n\n",
  )
  sb.write_string(
    "///|\npub fn[T] EdenStream::close(self : EdenStream[T]) -> Unit {\n  (self.cancel_fn)(\"eden_stream_closed\")\n}\n\n",
  )

  // Emit components.schemas DTOs
  match root.get("components") {
    Some(Object(comps)) =>
      match comps.get("schemas") {
        Some(Object(schemas)) =>
          schemas.each((name, s_json) => {
            emit_mbt_component_schema(sb, name, s_json, schemas)
          })
        _ => ()
      }
    _ => ()
  }

  // Client struct & internal helpers
  sb.write_string(
    "///|\npub struct EdenClient {\n  base_url : String\n  transport : &@runtime.HttpClient\n  default_headers : Array[(String, String)]\n}\n\n",
  )
  sb.write_string(
    "///|\npub fn EdenClient::EdenClient(\n  base_url~ : String,\n  transport~ : &@runtime.HttpClient,\n  default_headers~ : Array[(String, String)] = [],\n) -> EdenClient {\n  let mut clean = base_url\n  while clean.has_suffix(\"/\") && clean.length() > 1 {\n    clean = clean[:clean.length() - 1].to_owned()\n  }\n  { base_url: clean, transport, default_headers, }\n}\n\n",
  )
  sb.write_string(
    "///|\nasync fn EdenClient::send_checked(\n  self : EdenClient,\n  req : @http.Request,\n) -> @http.Response raise EdenApiError {\n  let resp = self.transport.send(req) catch {\n    err => raise EdenApiError::Transport(err)\n  }\n  if resp.status >= 400 {\n    let raw = resp.body.read_all_text() catch { _ => \"\" }\n    let parsed_opt : Json? = Some(@json.parse(raw)) catch { _ => None }\n    match parsed_opt {\n      Some(j) => {\n        let pd : @core.ProblemDetails? = Some(@json.from_json(j)) catch {\n          _ => None\n        }\n        match pd {\n          Some(details) => raise EdenApiError::Problem(details)\n          None => raise EdenApiError::HttpStatus(status=resp.status, body=raw)\n        }\n      }\n      None => raise EdenApiError::HttpStatus(status=resp.status, body=raw)\n    }\n  }\n  resp\n}\n",
  )
  // Pre-scan operations so only referenced stream/decode helpers are emitted (--deny-warn clean)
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
                Object(op) =>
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
                _ => ()
              }
            })
          _ => ()
        }
      })
    _ => ()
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
                              Some(ps) => oa_schema_to_mbt_type(ps)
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
                  let body_ty : String? = match op.get("requestBody") {
                    Some(Object(rb)) =>
                      match rb.get("content") {
                        Some(Object(ct)) =>
                          match ct.get("application/json") {
                            Some(Object(aj)) =>
                              match aj.get("schema") {
                                Some(bs) => Some(oa_schema_to_mbt_type(bs))
                                None => Some("Json")
                              }
                            _ => None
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
                                    Some(s) => oa_schema_to_mbt_type(s)
                                    None => "Json"
                                  }
                                }
                                _ =>
                                  match ct.get("application/x-ndjson") {
                                    Some(Object(nd)) => {
                                      is_ndjson = true
                                      resp_ty = match nd.get("schema") {
                                        Some(s) => oa_schema_to_mbt_type(s)
                                        None => "Json"
                                      }
                                    }
                                    _ =>
                                      match ct.get("application/json") {
                                        Some(Object(aj)) =>
                                          resp_ty = match aj.get("schema") {
                                            Some(s) => oa_schema_to_mbt_type(s)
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
                  match body_ty {
                    Some(bt) => sig_params.push("body~ : \{bt}")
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
                  match body_ty {
                    Some(_) => {
                      sb.write_string(
                        "  __req_headers.set(\"content-type\", \"application/json\")\n",
                      )
                      sb.write_string(
                        "  let __req = @http.Request::Request(\n    meth=@http.Method::parse(\"\{meth_upper}\"),\n    url=\"\\{self.base_url}\\{__path}\",\n    headers=__req_headers,\n    body=@http.Body::Text(@json.ToJson::to_json(body).stringify()),\n  ) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid URL: \\{Repr(err)}\")\n  }\n",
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
  sb.to_string()
}
