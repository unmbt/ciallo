///|
#derive(Debug, Eq)
pub(all) struct McpFilter {
  prefix : String?
  tags : Array[String]
  exclude_paths : Array[String]
  include_streaming : Bool
}

///|
pub fn McpFilter::McpFilter(
  prefix? : String,
  tags~ : Array[String] = [],
  exclude_paths~ : Array[String] = ["/mcp", "/healthz", "/readyz", "/metrics"],
  include_streaming~ : Bool = false,
) -> McpFilter {
  { prefix, tags, exclude_paths, include_streaming, }
}

///|
#derive(Debug, Eq)
pub(all) struct McpTool {
  name : String
  title : String?
  description : String
  input_schema : Json
  output_schema : Json?
  annotations : ToolAnnotations?
  icons : Array[McpIcon]
  meta : Map[String, Json]?
  meth : @http.Method
  path : String
  param_names : Array[String]
  query_names : Array[String]
  body_is_wrapped : Bool
  /// Property name that carries the wrapped request body (defaults to `"body"`;
  /// disambiguated when a path/query parameter already uses that name).
  body_wrapper_key : String
  body_fields : Array[String]
  bearer_auth : Bool
  is_streaming : Bool
}

///|
/// Validates an MCP tool name against SEP-986 (`^[A-Za-z0-9._-]{1,128}$`).
/// Returns a list of human-readable issues (empty means strictly compliant).
pub fn validate_tool_name(name : String) -> Array[String] {
  let issues : Array[String] = []
  if name.is_empty() {
    issues.push("Tool name must not be empty")
    return issues
  }
  if name.length() > 128 {
    issues.push("Tool name exceeds maximum length of 128 characters")
  }
  let mut has_invalid_char = false
  for ch in name {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' ||
      ch == '-' ||
      ch == '.'
    if !ok {
      has_invalid_char = true
      break
    }
  }
  if has_invalid_char {
    issues.push(
      "Tool name should only contain ASCII letters, digits, '_', '-', and '.'",
    )
  }
  if name.has_prefix(".") || name.has_suffix(".") {
    issues.push("Tool name should not start or end with '.'")
  }
  issues
}

///|
pub fn McpTool::to_mcp_json(self : McpTool) -> Json {
  let m : Map[String, Json] = Map([
    ("name", Json::string(self.name)),
    ("description", Json::string(self.description)),
    ("inputSchema", self.input_schema),
  ])
  match self.title {
    Some(t) => m["title"] = Json::string(t)
    None => ()
  }
  match self.output_schema {
    Some(os) => m["outputSchema"] = os
    None => ()
  }
  match self.annotations {
    Some(a) => m["annotations"] = a.to_json()
    None => ()
  }
  if !self.icons.is_empty() {
    m["icons"] = Json::array(self.icons.map(i => i.to_json()))
  }
  match self.meta {
    Some(mt) => m["_meta"] = Json::object(mt)
    None => ()
  }
  Json::object(m)
}

///|
pub fn McpTool::to_openai_function_json(self : McpTool) -> Json {
  Json::object(
    Map([
      ("type", Json::string("function")),
      (
        "function",
        Json::object(
          Map([
            ("name", Json::string(self.name)),
            ("description", Json::string(self.description)),
            ("parameters", self.input_schema),
          ]),
        ),
      ),
    ]),
  )
}

///|
pub fn McpTool::to_anthropic_tool_json(self : McpTool) -> Json {
  Json::object(
    Map([
      ("name", Json::string(self.name)),
      ("description", Json::string(self.description)),
      ("input_schema", self.input_schema),
    ]),
  )
}

///|
fn default_tool_name(op : @openapi.OperationSpec) -> String {
  match op.operation_id {
    Some(id) if !id.is_empty() => id
    _ => {
      let sb = StringBuilder()
      sb.write_string(op.meth.as_str().to_lower())
      for seg in op.path.split("/") {
        let s = seg.to_owned()
        if s.is_empty() {
          continue
        }
        sb.write_char('_')
        if s.has_prefix(":") || s.has_prefix("*") {
          sb.write_string("by_")
          sb.write_string(s[1:].to_owned())
        } else {
          for ch in s {
            if (ch >= 'a' && ch <= 'z') ||
              (ch >= 'A' && ch <= 'Z') ||
              (ch >= '0' && ch <= '9') {
              sb.write_char(ch)
            } else {
              sb.write_char('_')
            }
          }
        }
      }
      sb.to_string()
    }
  }
}

///|
fn extract_path_params(path : String) -> Array[String] {
  let out : Array[String] = []
  for seg in path.split("/") {
    let s = seg.to_owned()
    if (s.has_prefix(":") || s.has_prefix("*")) && s.length() > 1 {
      out.push(s[1:].to_owned())
    }
  }
  out
}

///|
fn resolve_schema_node(node : @schema.SchemaNode) -> @schema.SchemaNode {
  match node {
    @schema.SchemaNode::Ref(r) => r.resolve()
    other => other
  }
}

///|
fn is_streaming_operation(op : @openapi.OperationSpec) -> Bool {
  for r in op.responses {
    match r.kind {
      @openapi.ResponseKind::Sse(..) | @openapi.ResponseKind::Ndjson(..) =>
        return true
      _ => ()
    }
  }
  false
}

///|
fn matches_filter(op : @openapi.OperationSpec, filter : McpFilter) -> Bool {
  for ex in filter.exclude_paths {
    if op.path == ex {
      return false
    }
  }
  // Skip unbounded GET SSE/NDJSON event streams by default to avoid hanging LLM calls
  if !filter.include_streaming &&
    op.meth == @http.Method::Get &&
    is_streaming_operation(op) {
    return false
  }
  match filter.prefix {
    Some(pfx) => if !op.path.has_prefix(pfx) { return false }
    None => ()
  }
  if !filter.tags.is_empty() {
    let mut matched = false
    for want in filter.tags {
      for have in op.tags {
        if want == have {
          matched = true
          break
        }
      }
      if matched {
        break
      }
    }
    if !matched {
      return false
    }
  }
  true
}

///|
fn apply_mcp_schema_meta(
  obj : Map[String, Json],
  meta : @schema.SchemaMeta,
) -> Unit {
  match meta.description {
    Some(d) => obj["description"] = Json::string(d)
    None => ()
  }
  match meta.format {
    Some(f) => obj["format"] = Json::string(f)
    None => ()
  }
  match meta.pattern {
    Some(p) => obj["pattern"] = Json::string(p)
    None => ()
  }
  match meta.default {
    Some(def) => obj["default"] = def
    None => ()
  }
  if meta.deprecated {
    obj["deprecated"] = Json::boolean(true)
  }
}

///|
/// Converts a `SchemaNode` into self-contained JSON Schema suitable for MCP tools:
/// non-recursive `SchemaNode::Ref` nodes are inlined directly, while recursive
/// `SchemaNode::Ref` cycles are hoisted into `defs` and referenced via `#/$defs/<id>`.
fn export_mcp_schema_node(
  node : @schema.SchemaNode,
  defs : Map[String, Json],
  visiting : Map[String, Bool],
  used_defs : Map[String, Bool],
) -> Json {
  match node {
    @schema.SchemaNode::Ref(r) => {
      if visiting.contains(r.id) {
        used_defs[r.id] = true
        return Json::object(Map([("$ref", Json::string("#/$defs/\{r.id}"))]))
      }
      match defs.get(r.id) {
        Some(_) =>
          return Json::object(Map([("$ref", Json::string("#/$defs/\{r.id}"))]))
        None => ()
      }
      visiting[r.id] = true
      let resolved = export_mcp_schema_node(
        r.resolve(),
        defs,
        visiting,
        used_defs,
      )
      visiting.remove(r.id)
      if used_defs.contains(r.id) {
        defs[r.id] = resolved
        Json::object(Map([("$ref", Json::string("#/$defs/\{r.id}"))]))
      } else {
        resolved
      }
    }
    @schema.SchemaNode::Array(items~, min_items~, max_items~, meta~) => {
      let obj : Map[String, Json] = Map([
        ("type", Json::string("array")),
        ("items", export_mcp_schema_node(items, defs, visiting, used_defs)),
      ])
      match min_items {
        Some(v) => obj["minItems"] = Json::number(v.to_double())
        None => ()
      }
      match max_items {
        Some(v) => obj["maxItems"] = Json::number(v.to_double())
        None => ()
      }
      apply_mcp_schema_meta(obj, meta)
      Json::object(obj)
    }
    @schema.SchemaNode::Record(value~, meta~) => {
      let obj : Map[String, Json] = Map([
        ("type", Json::string("object")),
        (
          "additionalProperties",
          export_mcp_schema_node(value, defs, visiting, used_defs),
        ),
      ])
      apply_mcp_schema_meta(obj, meta)
      Json::object(obj)
    }
    @schema.SchemaNode::Object(
      fields~,
      additional_properties~,
      schema_id~,
      meta~,
    ) => {
      let props : Map[String, Json] = Map([])
      let reqs : Array[Json] = []
      for f in fields {
        let field_json = export_mcp_schema_node(
          f.schema,
          defs,
          visiting,
          used_defs,
        )
        let final_field = match (f.description, field_json) {
          (Some(desc), Object(m)) => {
            let copied : Map[String, Json] = Map([])
            m.each((k, v) => copied[k] = v)
            copied["description"] = Json::string(desc)
            Json::object(copied)
          }
          _ => field_json
        }
        props[f.name] = final_field
        if f.required {
          reqs.push(Json::string(f.name))
        }
      }
      let obj : Map[String, Json] = Map([
        ("type", Json::string("object")),
        ("properties", Json::object(props)),
        ("additionalProperties", Json::boolean(additional_properties)),
      ])
      if !reqs.is_empty() {
        obj["required"] = Json::array(reqs)
      }
      match schema_id {
        Some(id) => obj["x-ciallo-schema-id"] = Json::string(id)
        None => ()
      }
      apply_mcp_schema_meta(obj, meta)
      Json::object(obj)
    }
    @schema.SchemaNode::Union(variants~, discriminator~, meta~) => {
      let converted = variants.map(v => {
        export_mcp_schema_node(v, defs, visiting, used_defs)
      })
      // Emit strict JSON Schema 2020-12 (without OpenAPI-only "discriminator" keyword)
      let obj : Map[String, Json] = match discriminator {
        Some(_) => Map([("oneOf", Json::array(converted))])
        None => Map([("anyOf", Json::array(converted))])
      }
      apply_mcp_schema_meta(obj, meta)
      Json::object(obj)
    }
    @schema.SchemaNode::Nullable(inner) =>
      Json::object(
        Map([
          (
            "anyOf",
            Json::array([
              export_mcp_schema_node(inner, defs, visiting, used_defs),
              Json::object(Map([("type", Json::string("null"))])),
            ]),
          ),
        ]),
      )
    leaf => @openapi.schema_to_json(leaf)
  }
}

///|
fn export_standalone_schema(node : @schema.SchemaNode) -> Json {
  let defs : Map[String, Json] = Map([])
  let visiting : Map[String, Bool] = Map([])
  let used_defs : Map[String, Bool] = Map([])
  let root = export_mcp_schema_node(node, defs, visiting, used_defs)
  if defs.is_empty() {
    root
  } else {
    match root {
      Object(m) => {
        let copied : Map[String, Json] = Map([])
        m.each((k, v) => copied[k] = v)
        copied["$defs"] = Json::object(defs)
        Json::object(copied)
      }
      other => other
    }
  }
}

///|
fn extract_output_schema(op : @openapi.OperationSpec) -> Json? {
  for r in op.responses {
    if r.status >= 200 && r.status < 300 {
      match r.kind {
        @openapi.ResponseKind::Json(@schema.SchemaNode::Empty) => ()
        @openapi.ResponseKind::Json(node) =>
          return Some(export_standalone_schema(node))
        _ => ()
      }
    }
  }
  None
}

///|
fn infer_tool_annotations(op : @openapi.OperationSpec) -> ToolAnnotations {
  match op.meth {
    @http.Method::Get | @http.Method::Head | @http.Method::Options =>
      ToolAnnotations::ToolAnnotations(
        title?=op.summary,
        read_only_hint=true,
        destructive_hint=false,
        idempotent_hint=true,
      )
    @http.Method::Put =>
      ToolAnnotations::ToolAnnotations(
        title?=op.summary,
        read_only_hint=false,
        destructive_hint=false,
        idempotent_hint=true,
      )
    @http.Method::Delete =>
      ToolAnnotations::ToolAnnotations(
        title?=op.summary,
        read_only_hint=false,
        destructive_hint=true,
        idempotent_hint=true,
      )
    _ =>
      ToolAnnotations::ToolAnnotations(
        title?=op.summary,
        read_only_hint=false,
        destructive_hint=false,
        idempotent_hint=false,
      )
  }
}

///|
fn pick_body_wrapper_key(props : Map[String, Json]) -> String {
  let mut candidate = "body"
  let mut idx = 1
  while props.contains(candidate) {
    candidate = if idx == 1 { "request_body" } else { "__body\{idx - 1}" }
    idx = idx + 1
  }
  candidate
}

///|
fn request_body_required(spec : @openapi.RequestBodySpec) -> Bool {
  match spec {
    @openapi.RequestBodySpec::Json(required~, ..) => required
    @openapi.RequestBodySpec::Multipart(required~, ..) => required
    @openapi.RequestBodySpec::FormUrlEncoded(required~, ..) => required
    @openapi.RequestBodySpec::Raw(required~, ..) => required
    @openapi.RequestBodySpec::Multi(required~, ..) => required
    @openapi.RequestBodySpec::.. => true
  }
}

///|
fn operation_to_tool(op : @openapi.OperationSpec) -> McpTool {
  let props : Map[String, Json] = Map([])
  let input_defs : Map[String, Json] = Map([])
  let input_visiting : Map[String, Bool] = Map([])
  let input_used_defs : Map[String, Bool] = Map([])
  let required : Array[String] = []
  let param_names : Array[String] = []
  let query_names : Array[String] = []
  let body_fields : Array[String] = []

  // 1. Path params (from explicit params_schema + any :param segments in path)
  let explicit_param_fields : Map[String, @schema.ObjectField] = Map([])
  match op.params_schema {
    Some(ps) =>
      match resolve_schema_node(ps) {
        @schema.SchemaNode::Object(fields~, ..) =>
          for f in fields {
            explicit_param_fields[f.name] = f
          }
        _ => ()
      }
    None => ()
  }
  for pname in extract_path_params(op.path) {
    param_names.push(pname)
    match explicit_param_fields.get(pname) {
      Some(f) =>
        props[pname] = export_mcp_schema_node(
          f.schema,
          input_defs,
          input_visiting,
          input_used_defs,
        )
      None =>
        props[pname] = export_mcp_schema_node(
          @schema.SchemaNode::string(),
          input_defs,
          input_visiting,
          input_used_defs,
        )
    }
    required.push(pname)
  }

  // 2. Query params
  match op.query_schema {
    Some(qs) =>
      match resolve_schema_node(qs) {
        @schema.SchemaNode::Object(fields~, ..) =>
          for f in fields {
            if !props.contains(f.name) {
              query_names.push(f.name)
              props[f.name] = export_mcp_schema_node(
                f.schema,
                input_defs,
                input_visiting,
                input_used_defs,
              )
              if f.required {
                required.push(f.name)
              }
            }
          }
        _ => ()
      }
    None => ()
  }

  // 3. Body schema (flatten object fields when unambiguous; wrap under "body" otherwise).
  // Optional request bodies (`requestBody.required=false`, e.g. opt-body DELETE routes)
  // are always wrapped as an optional top-level `body` property so omitting the body
  // produces an empty request body instead of a synthesized `{}` that fails Stage 3 validation.
  let mut body_is_wrapped = false
  let mut body_wrapper_key = "body"
  let body_required = match op.request_body {
    Some(spec) => request_body_required(spec)
    None => true
  }
  match op.body_schema {
    Some(bs) =>
      if !body_required {
        body_is_wrapped = true
        body_wrapper_key = pick_body_wrapper_key(props)
        props[body_wrapper_key] = export_mcp_schema_node(
          bs, input_defs, input_visiting, input_used_defs,
        )
      } else {
        match resolve_schema_node(bs) {
          @schema.SchemaNode::Object(fields~, ..) => {
            let mut collision = false
            for f in fields {
              if props.contains(f.name) {
                collision = true
                break
              }
            }
            if collision {
              body_is_wrapped = true
              body_wrapper_key = pick_body_wrapper_key(props)
              props[body_wrapper_key] = export_mcp_schema_node(
                bs, input_defs, input_visiting, input_used_defs,
              )
              if !required.contains(body_wrapper_key) {
                required.push(body_wrapper_key)
              }
            } else {
              for f in fields {
                body_fields.push(f.name)
                props[f.name] = export_mcp_schema_node(
                  f.schema,
                  input_defs,
                  input_visiting,
                  input_used_defs,
                )
                if f.required {
                  required.push(f.name)
                }
              }
            }
          }
          _ => {
            body_is_wrapped = true
            body_wrapper_key = pick_body_wrapper_key(props)
            props[body_wrapper_key] = export_mcp_schema_node(
              bs, input_defs, input_visiting, input_used_defs,
            )
            if !required.contains(body_wrapper_key) {
              required.push(body_wrapper_key)
            }
          }
        }
      }
    None => ()
  }

  let schema_obj : Map[String, Json] = Map([
    ("type", Json::string("object")),
    ("properties", Json::object(props)),
    ("additionalProperties", Json::boolean(false)),
  ])
  if !required.is_empty() {
    schema_obj["required"] = Json::array(required.map(r => Json::string(r)))
  }
  if !input_defs.is_empty() {
    schema_obj["$defs"] = Json::object(input_defs)
  }
  let desc = match (op.summary, op.description) {
    (Some(s), Some(d)) => "\{s} - \{d}"
    (Some(s), None) => s
    (None, Some(d)) => d
    (None, None) => "\{op.meth.as_str()} \{op.path}"
  }
  {
    name: default_tool_name(op),
    title: op.summary,
    description: desc,
    input_schema: Json::object(schema_obj),
    output_schema: extract_output_schema(op),
    annotations: Some(infer_tool_annotations(op)),
    icons: [],
    meta: None,
    meth: op.meth,
    path: op.path,
    param_names,
    query_names,
    body_is_wrapped,
    body_wrapper_key,
    body_fields,
    bearer_auth: has_bearer_security(op.security),
    is_streaming: is_streaming_operation(op),
  }
}

///|
fn has_bearer_security(
  requirements : Array[@openapi.SecurityRequirement],
) -> Bool {
  for req in requirements {
    match req.scheme {
      @openapi.SecurityScheme::Bearer(..) => return true
      _ => ()
    }
  }
  false
}

///|
/// Exports MCP tools directly from a ciallo `OpenApiDocument`.
pub fn export_mcp_tools(
  doc : @openapi.OpenApiDocument,
  filter~ : McpFilter = McpFilter::McpFilter(),
) -> Array[McpTool] {
  let out : Array[McpTool] = []
  for op in doc.operations {
    if matches_filter(op, filter) {
      out.push(operation_to_tool(op))
    }
  }
  out
}

///|
/// Exports OpenAI-compatible Function Calling JSON Schema array.
pub fn export_openai_tools(
  doc : @openapi.OpenApiDocument,
  filter~ : McpFilter = McpFilter::McpFilter(),
) -> Json {
  Json::array(
    export_mcp_tools(doc, filter~).map(t => t.to_openai_function_json()),
  )
}

///|
/// Exports Anthropic-compatible Tool Calling JSON Schema array.
pub fn export_anthropic_tools(
  doc : @openapi.OpenApiDocument,
  filter~ : McpFilter = McpFilter::McpFilter(),
) -> Json {
  Json::array(
    export_mcp_tools(doc, filter~).map(t => t.to_anthropic_tool_json()),
  )
}

///|
fn is_null_type_schema(node : Json) -> Bool {
  match node {
    Object(m) =>
      match m.get("type") {
        Some(String("null")) => true
        _ => false
      }
    _ => false
  }
}

///|
fn merge_outer_meta(target : Json, outer : Map[String, Json]) -> Json {
  match target {
    Object(inner) => {
      let merged : Map[String, Json] = Map([])
      inner.each((k, v) => merged[k] = v)
      for key in ["description", "default", "title", "format", "deprecated"] {
        if !merged.contains(key) {
          match outer.get(key) {
            Some(v) => merged[key] = v
            None => ()
          }
        }
      }
      Json::object(merged)
    }
    other => other
  }
}

///|
fn resolve_local_ref_key(ref_str : String) -> String? {
  if ref_str.has_prefix("#/$defs/") {
    Some(ref_str[8:].to_owned())
  } else if ref_str.has_prefix("#/definitions/") {
    Some(ref_str[14:].to_owned())
  } else {
    None
  }
}

///|
fn flatten_portable_node(
  node : Json,
  defs : Map[String, Json],
  visiting : Map[String, Bool],
) -> Json {
  match node {
    Object(m) => {
      // 1. Inline non-cyclic local $ref
      match m.get("$ref") {
        Some(String(ref_str)) =>
          match resolve_local_ref_key(ref_str) {
            Some(def_name) =>
              if !visiting.contains(def_name) {
                match defs.get(def_name) {
                  Some(target) => {
                    visiting[def_name] = true
                    let resolved = flatten_portable_node(target, defs, visiting)
                    visiting.remove(def_name)
                    return merge_outer_meta(resolved, m)
                  }
                  None => ()
                }
              }
            None => ()
          }
        _ => ()
      }

      // 2. Simplify nullable anyOf / oneOf: [T, {"type":"null"}] -> T
      for comb in ["anyOf", "oneOf"] {
        match m.get(comb) {
          Some(Array(variants)) => {
            let non_null : Array[Json] = []
            let mut saw_null = false
            for v in variants {
              let fv = flatten_portable_node(v, defs, visiting)
              if is_null_type_schema(fv) {
                saw_null = true
              } else {
                non_null.push(fv)
              }
            }
            if non_null.length() == 1 && (saw_null || variants.length() == 1) {
              return merge_outer_meta(non_null[0], m)
            }
          }
          _ => ()
        }
      }

      // 3. Merge object allOf branches into a single flat object schema
      match m.get("allOf") {
        Some(Array(branches)) => {
          let flat_branches = branches.map(b => {
            flatten_portable_node(b, defs, visiting)
          })
          if flat_branches.length() == 1 {
            return merge_outer_meta(flat_branches[0], m)
          }
          let mut all_objects = !flat_branches.is_empty()
          for b in flat_branches {
            match b {
              Object(bm) =>
                if !(bm.contains("properties") ||
                  bm.get("type") == Some(Json::string("object"))) {
                  all_objects = false
                }
              _ => all_objects = false
            }
          }
          if all_objects {
            let props : Map[String, Json] = Map([])
            let req_seen : Map[String, Bool] = Map([])
            let reqs : Array[Json] = []
            for b in flat_branches {
              match b {
                Object(bm) => {
                  match bm.get("properties") {
                    Some(Object(bp)) => bp.each((k, v) => props[k] = v)
                    _ => ()
                  }
                  match bm.get("required") {
                    Some(Array(br)) =>
                      for r in br {
                        match r {
                          String(name) =>
                            if !req_seen.contains(name) {
                              req_seen[name] = true
                              reqs.push(Json::string(name))
                            }
                          _ => ()
                        }
                      }
                    _ => ()
                  }
                }
                _ => ()
              }
            }
            let out : Map[String, Json] = Map([
              ("type", Json::string("object")),
              ("properties", Json::object(props)),
            ])
            if !reqs.is_empty() {
              out["required"] = Json::array(reqs)
            }
            return merge_outer_meta(Json::object(out), m)
          }
        }
        _ => ()
      }

      // 4. Rebuild object recursively, stripping non-portable keys
      let out : Map[String, Json] = Map([])
      m.each((k, v) => {
        if k == "$defs" ||
          k == "definitions" ||
          k == "x-ciallo-schema-id" ||
          k == "$schema" {
          return
        }
        if k == "properties" {
          match v {
            Object(pm) => {
              let flat_props : Map[String, Json] = Map([])
              pm.each((pk, pv) => {
                flat_props[pk] = flatten_portable_node(pv, defs, visiting)
              })
              out[k] = Json::object(flat_props)
            }
            other => out[k] = other
          }
        } else if k == "items" {
          out[k] = flatten_portable_node(v, defs, visiting)
        } else if k == "additionalProperties" {
          match v {
            Object(_) => out[k] = flatten_portable_node(v, defs, visiting)
            other => out[k] = other
          }
        } else if k == "anyOf" || k == "oneOf" || k == "allOf" {
          match v {
            Array(items) =>
              out[k] = Json::array(
                items.map(it => flatten_portable_node(it, defs, visiting)),
              )
            other => out[k] = other
          }
        } else {
          out[k] = v
        }
      })
      Json::object(out)
    }
    other => other
  }
}

///|
/// Flattens a JSON Schema into a portable subset accepted cleanly by strict LLM
/// tool-calling validators (Claude, OpenAI, Gemini):
/// - Inlines non-recursive local `#/$defs/...` and `#/definitions/...` refs;
/// - Simplifies nullable `anyOf`/`oneOf` (`[T, {"type":"null"}]`) to `T`;
/// - Merges object `allOf` branches into one flat object schema;
/// - Strips `$defs`, `definitions`, `$schema`, and `x-ciallo-schema-id`.
pub fn flatten_portable_schema(schema : Json) -> Json {
  let defs : Map[String, Json] = Map([])
  match schema {
    Object(m) =>
      for def_key in ["$defs", "definitions"] {
        match m.get(def_key) {
          Some(Object(dm)) => dm.each((k, v) => defs[k] = v)
          _ => ()
        }
      }
    _ => ()
  }
  let visiting : Map[String, Bool] = Map([])
  flatten_portable_node(schema, defs, visiting)
}
