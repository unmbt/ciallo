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
fn emit_meta_expr_opt(attr : FieldAttr, default_format? : String) -> String? {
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
    None
  } else {
    let joined = parts.join(", ")
    Some("@schema.SchemaMeta::SchemaMeta(\{joined})")
  }
}

///|
fn emit_meta_expr(attr : FieldAttr, default_format? : String) -> String {
  emit_meta_expr_opt(attr, default_format?).unwrap_or(
    "@schema.SchemaMeta::SchemaMeta()",
  )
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
    match emit_meta_expr_opt(attr) {
      Some(m) => args.push("meta=\{m}")
      None => ()
    }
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
    match emit_meta_expr_opt(attr) {
      Some(m) => args.push("meta=\{m}")
      None => ()
    }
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
        match emit_meta_expr_opt(attr) {
          Some(m) => args.push("meta=\{m}")
          None => ()
        }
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
fn format_impl_header(
  type_params : Array[String],
  type_name : String,
  is_pub~ : Bool = true,
) -> (String, String) {
  let vis = if is_pub { "pub " } else { "" }
  if type_params.is_empty() {
    ("\{vis}impl @schema.Schema for \{type_name}", type_name)
  } else {
    let bounds = type_params.map(p => "\{p} : @schema.Schema").join(", ")
    let args = type_params.join(", ")
    (
      "\{vis}impl[\{bounds}] @schema.Schema for \{type_name}[\{args}]",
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
    let (impl_hdr, full_ty) = format_impl_header(
      def.type_params,
      def.name,
      is_pub=def.is_pub,
    )
    let vis_prefix = if def.is_pub { "pub " } else { "" }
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
          let opt_args : Array[String] = []
          if f.is_optional {
            opt_args.push("required=false")
          }
          match f.attr.description {
            Some(d) => opt_args.push("description=\"\{escape_mbt_string(d)}\"")
            None => ()
          }
          let wire_esc = escape_mbt_string(f.wire_name)
          let suffix = if opt_args.is_empty() {
            ""
          } else {
            ", " + opt_args.join(", ")
          }
          if !f.attr.has_constraints() {
            sb.write_string(
              "      @schema.field_of(\"\{wire_esc}\", (None : \{f.inner_ty_str}?)\{suffix}),\n",
            )
          } else {
            let schema_expr = emit_field_schema_expr(
              f.inner_ty,
              f.inner_ty_str,
              f.attr,
            )
            sb.write_string(
              "      @schema.ObjectField::ObjectField(\"\{wire_esc}\", \{schema_expr}\{suffix}),\n",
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
      "  @schema.lazy_schema_ref(\"\{escape_mbt_string(def.schema_id)}\", (None : \{full_ty}?))\n",
    )
    sb.write_string("}\n")

    // contains_dynamic_or_sensitive (GEN-02: cycle-guarded; omitted when false via Schema default)
    let emit_cycle_guarded_checks = (checks : Array[String]) => {
      if checks.is_empty() {
        ()
      } else if def.type_params.is_empty() {
        let guard_name = "_ciallo_visiting_\{def.name}"
        let joined = checks.join(" || ")
        sb.write_string("\n///|\n")
        sb.write_string("let \{guard_name} : Ref[Bool] = { val: false, }\n")
        sb.write_string("\n///|\n")
        sb.write_string(
          "\{impl_hdr} with fn contains_dynamic_or_sensitive(_proxy) -> Bool {\n",
        )
        sb.write_string(
          "  @schema.with_visiting_flag(\{guard_name}, () => \{joined})\n}\n",
        )
      } else {
        let guard_name = "_ciallo_visiting_\{def.name}"
        let joined = checks.join(" || ")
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
          "  @schema.with_visiting_key(\{guard_name}, sid, () => \{joined})\n}\n",
        )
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
          "\{vis_prefix}impl ToJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : ToJson").join(", ")
          "\{vis_prefix}impl[\{b}] ToJson for \{full_ty}"
        }
        let from_hdr = if def.type_params.is_empty() {
          "\{vis_prefix}impl FromJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : FromJson").join(", ")
          "\{vis_prefix}impl[\{b}] FromJson for \{full_ty}"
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
                "  @schema.set_opt_json(__m, \"\{wire_esc}\", self.\{f.name})\n",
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
          "\n///|\n\{vis_prefix}extend \{def.name} with ToJson::{to_json}\n",
        )
        sb.write_string(
          "\n///|\n\{from_hdr} with fn from_json(json, path) -> \{full_ty} raise {\n",
        )
        if fields.is_empty() {
          sb.write_string(
            "  ignore(@schema.expect_json_object(json, path, \"\{escape_mbt_string(def.name)}\"))\n  \{def.name}::{}\n}\n",
          )
        } else {
          sb.write_string(
            "  let __m = @schema.expect_json_object(json, path, \"\{escape_mbt_string(def.name)}\")\n  \{def.name}::{\n",
          )
          for f in fields {
            let wire_esc = escape_mbt_string(f.wire_name)
            let decode_expr = if f.is_optional {
              if unwrap_nullable_syntax_type(f.inner_ty) is Some(_) {
                "@schema.opt_nullable_json_field(__m, \"\{wire_esc}\", path)"
              } else {
                "@schema.opt_json_field(__m, \"\{wire_esc}\", path)"
              }
            } else {
              "@schema.req_json_field(__m, \"\{wire_esc}\", path)"
            }
            sb.write_string("    \{f.name}: \{decode_expr},\n")
          }
          sb.write_string("  }\n}\n")
        }
      }
      UnitEnum(variants~, has_custom_serde=true) => {
        let to_hdr = if def.type_params.is_empty() {
          "\{vis_prefix}impl ToJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : ToJson").join(", ")
          "\{vis_prefix}impl[\{b}] ToJson for \{full_ty}"
        }
        let from_hdr = if def.type_params.is_empty() {
          "\{vis_prefix}impl FromJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : FromJson").join(", ")
          "\{vis_prefix}impl[\{b}] FromJson for \{full_ty}"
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
          "\n///|\n\{vis_prefix}extend \{def.name} with ToJson::{to_json}\n",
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
          "\{vis_prefix}impl ToJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : ToJson").join(", ")
          "\{vis_prefix}impl[\{b}] ToJson for \{full_ty}"
        }
        let from_hdr = if def.type_params.is_empty() {
          "\{vis_prefix}impl FromJson for \{full_ty}"
        } else {
          let b = def.type_params.map(p => "\{p} : FromJson").join(", ")
          "\{vis_prefix}impl[\{b}] FromJson for \{full_ty}"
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
                  "      @schema.set_opt_json(m, \"\{fn_esc}\", \{bind})\n",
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
          "\n///|\n\{vis_prefix}extend \{def.name} with ToJson::{to_json}\n",
        )
        sb.write_string(
          "\n///|\n\{from_hdr} with fn from_json(json, path) -> \{full_ty} raise {\n",
        )
        sb.write_string(
          "  let m = @schema.expect_json_object(json, path, \"\{escape_mbt_string(def.name)}\")\n",
        )
        sb.write_string("  match m.get(\"\{tag_esc}\") {\n")
        for v in variants {
          let tv_esc = escape_mbt_string(v.tag_value)
          if v.fields.is_empty() {
            sb.write_string(
              "    Some(String(\"\{tv_esc}\")) => \{def.name}::\{v.name}\n",
            )
          } else {
            let arg_parts : Array[String] = []
            for f in v.fields {
              let fn_esc = escape_mbt_string(f.wire_name)
              let decode_expr = if f.is_optional {
                if unwrap_nullable_syntax_type(f.inner_ty) is Some(_) {
                  "@schema.opt_nullable_json_field(m, \"\{fn_esc}\", path)"
                } else {
                  "@schema.opt_json_field(m, \"\{fn_esc}\", path)"
                }
              } else {
                "@schema.req_json_field(m, \"\{fn_esc}\", path)"
              }
              if f.is_labelled {
                arg_parts.push("\{f.name}=\{decode_expr}")
              } else {
                arg_parts.push(decode_expr)
              }
            }
            let arg_joined = arg_parts.join(", ")
            sb.write_string(
              "    Some(String(\"\{tv_esc}\")) => \{def.name}::\{v.name}(\{arg_joined})\n",
            )
          }
        }
        sb.write_string(
          "    _ => raise path.add_key(\"\{tag_esc}\").error(\"unknown or missing discriminator '\{tag_esc}' for \{escape_mbt_string(def.name)}\")\n  }\n}\n",
        )
      }
      _ => ()
    }
  }
  sb.to_string()
}
