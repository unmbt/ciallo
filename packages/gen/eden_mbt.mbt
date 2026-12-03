///|
/// Strongly-typed MoonBit RPC SDK generator (`ciallo-gen eden --target mbt`).
/// Generates self-contained DTO structs/enums from `components.schemas`, `EdenApiError`,
/// `EdenStream[T]` (SSE / NDJSON), percent-encoded path/query builders, and typed async methods.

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
  let safe = if res.is_empty() {
    "call"
  } else if res == "type" ||
    res == "match" ||
    res == "let" ||
    res == "fn" ||
    res == "struct" ||
    res == "enum" ||
    res == "in" ||
    res == "override" {
    "\{res}_"
  } else {
    res
  }
  safe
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
fn emit_mbt_component_schema(
  sb : StringBuilder,
  raw_name : String,
  schema : Json,
) -> Unit {
  let tname = mbt_type_ident(raw_name)
  match schema {
    Object(map) => {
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
            emit_mbt_component_schema(sb, name, s_json)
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
                    sig_params.push("\{mbt_fn_ident(pp.0)}~ : String")
                  }
                  for qp in query_params {
                    let q_ident = mbt_fn_ident(qp.0)
                    if qp.2 {
                      sig_params.push("\{q_ident}~ : String")
                    } else {
                      sig_params.push("\{q_ident}? : String")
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
                    "  let \{mut_kw}path = \"\{escape_mbt_string(oa_path)}\"\n",
                  )
                  for pp in path_params {
                    let p_ident = mbt_fn_ident(pp.0)
                    let rep_line = "  path = path.replace(old=\"{\{pp.0}}\", new=@url.percent_encode(\{p_ident}))"
                    if rep_line.length() <= 80 {
                      sb.write_string("\{rep_line}\n")
                    } else {
                      sb.write_string(
                        "  path = path.replace(\n    old=\"{\{pp.0}}\",\n    new=@url.percent_encode(\{p_ident}),\n  )\n",
                      )
                    }
                  }
                  if !query_params.is_empty() {
                    sb.write_string("  let qs_parts : Array[String] = []\n")
                    for qp in query_params {
                      let q_ident = mbt_fn_ident(qp.0)
                      let k_esc = escape_mbt_string(qp.0)
                      if qp.2 {
                        sb.write_string(
                          "  qs_parts.push(\"\{k_esc}=\\{@url.encode_query_component(\{q_ident})}\")\n",
                        )
                      } else {
                        sb.write_string(
                          "  match \{q_ident} {\n    Some(v) => qs_parts.push(\"\{k_esc}=\\{@url.encode_query_component(v)}\")\n    None => ()\n  }\n",
                        )
                      }
                    }
                    sb.write_string(
                      "  if !qs_parts.is_empty() {\n    let qs = qs_parts.join(\"&\")\n    path = \"\\{path}?\\{qs}\"\n  }\n",
                    )
                  }
                  sb.write_string(
                    "  let req_headers = @http.Headers::Headers()\n",
                  )
                  sb.write_string(
                    "  for h in self.default_headers {\n    req_headers.set(h.0, h.1)\n  }\n",
                  )
                  sb.write_string(
                    "  for h in headers {\n    req_headers.set(h.0, h.1)\n  }\n",
                  )
                  match body_ty {
                    Some(_) => {
                      sb.write_string(
                        "  req_headers.set(\"content-type\", \"application/json\")\n",
                      )
                      sb.write_string(
                        "  let req = @http.Request::Request(\n    meth=@http.Method::parse(\"\{meth_upper}\"),\n    url=\"\\{self.base_url}\\{path}\",\n    headers=req_headers,\n    body=@http.Body::Text(@json.ToJson::to_json(body).stringify()),\n  ) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid URL: \\{Repr(err)}\")\n  }\n",
                      )
                    }
                    None =>
                      sb.write_string(
                        "  let req = @http.Request::Request(\n    meth=@http.Method::parse(\"\{meth_upper}\"),\n    url=\"\\{self.base_url}\\{path}\",\n    headers=req_headers,\n  ) catch {\n    err => raise EdenApiError::DecodeFailed(\"invalid URL: \\{Repr(err)}\")\n  }\n",
                      )
                  }
                  sb.write_string("  let resp = self.send_checked(req)\n")
                  if is_sse {
                    sb.write_string("  eden_sse_stream(resp)\n}\n")
                  } else if is_ndjson {
                    sb.write_string("  eden_ndjson_stream(resp)\n}\n")
                  } else if is_void {
                    sb.write_string("  ignore(resp)\n}\n")
                  } else {
                    sb.write_string(
                      "  let raw = resp.body.read_all_text() catch {\n    err =>\n      raise EdenApiError::DecodeFailed(\"failed reading response body: \\{err}\")\n  }\n",
                    )
                    sb.write_string("  eden_decode_json(raw)\n}\n")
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
