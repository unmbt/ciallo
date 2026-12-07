///|
/// Compile-time zero-reflection DI (`#ciallo.provider`) generator powered by `moonbitlang/parser` AST.

///|
#derive(Debug, Eq)
pub(all) struct ProviderSpec {
  file : String
  line : Int32
  fn_name : String
  is_async : Bool
  can_raise : Bool
  params : Array[(String, String)]
  labelled_params : Array[Bool]
  optional_params : Array[Bool]
  return_type : String
  is_lifecycle : Bool
  is_health_check : Bool
}

///|
fn is_wire_ignored_file(path : String) -> Bool {
  path.has_suffix("_test.mbt") ||
  path.has_suffix("_wbtest.mbt") ||
  path.has_suffix(".gen.mbt") ||
  path.has_suffix(".schema.gen.mbt") ||
  path.has_suffix(".orm_gen.mbt") ||
  path.has_suffix(".wire_gen.mbt")
}

///|
fn parse_provider_attrs(
  attrs : Array[String],
  file : String,
  line : Int32,
) -> (Bool, Bool?, Bool?) raise GenError {
  let mut found = false
  let mut is_lifecycle : Bool? = None
  let mut is_health_check : Bool? = None
  for a in attrs {
    let trimmed = a.trim().to_owned()
    if trimmed.has_prefix("#wire.") {
      raise GenError::InvalidSource(
        file~,
        line~,
        message="unknown directive '\{trimmed}'; use #ciallo.provider for DI providers",
      )
    }
    match split_ciallo_directive(trimmed) {
      Some(("provider", args_str)) => {
        found = true
        let raw_args = args_str.trim().to_owned()
        if !raw_args.is_empty() {
          for part in raw_args.split(",") {
            let kv = part.trim().to_owned()
            if kv.is_empty() {
              continue
            }
            match kv.find("=") {
              Some(eq_idx) => {
                let k = kv[:eq_idx].trim().to_owned()
                let v = kv[eq_idx + 1:].trim().to_owned()
                let bval = match v {
                  "true" => true
                  "false" => false
                  _ =>
                    raise GenError::InvalidSource(
                      file~,
                      line~,
                      message="invalid boolean value '\{v}' for #ciallo.provider parameter '\{k}'",
                    )
                }
                match k {
                  "lifecycle" => is_lifecycle = Some(bval)
                  "health_check" => is_health_check = Some(bval)
                  _ =>
                    raise GenError::InvalidSource(
                      file~,
                      line~,
                      message="unknown #ciallo.provider parameter '\{k}'; expected 'lifecycle' or 'health_check'",
                    )
                }
              }
              None =>
                raise GenError::InvalidSource(
                  file~,
                  line~,
                  message="invalid #ciallo.provider argument '\{kv}'; expected lifecycle=true or health_check=true",
                )
            }
          }
        }
      }
      Some(("lifecycle", args_str)) => {
        if !args_str.trim().is_empty() {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="#ciallo.lifecycle takes no parameters, got '(\{args_str})'",
          )
        }
        is_lifecycle = Some(true)
      }
      Some(("health_check", args_str)) => {
        if !args_str.trim().is_empty() {
          raise GenError::InvalidSource(
            file~,
            line~,
            message="#ciallo.health_check takes no parameters, got '(\{args_str})'",
          )
        }
        is_health_check = Some(true)
      }
      Some(("schema", _))
      | Some(("serde", _))
      | Some(("rename", _))
      | Some(("string", _))
      | Some(("int", _))
      | Some(("number", _))
      | Some(("array", _))
      | Some(("sensitive", _))
      | Some(("desc", _))
      | Some(("description", _)) => ()
      Some((other, _)) =>
        raise GenError::InvalidSource(
          file~,
          line~,
          message="unknown directive #ciallo.\{other}; did you mean #ciallo.provider?",
        )
      None => ()
    }
  }
  (found, is_lifecycle, is_health_check)
}

///|
/// Matches ONLY explicitly `@runtime`-qualified `Lifecycle` / `HealthCheck` traits so
/// unrelated local or third-party traits with the same short name are never coerced to `@runtime`.
fn runtime_trait_kind(tn : @syntax.TypeName) -> String? {
  match tn.name {
    @syntax.LongIdent::Dot(pkg~, id~) if pkg == "runtime" &&
      (id == "Lifecycle" || id == "HealthCheck") => Some(id)
    _ => None
  }
}

///|
fn is_lifecycle_return_type(rt : String) -> Bool {
  rt == "&@runtime.Lifecycle"
}

///|
fn is_health_check_return_type(rt : String) -> Bool {
  rt == "&@runtime.HealthCheck"
}

///|
fn generic_type_head(rendered : String) -> String? {
  match rendered.find("[") {
    Some(idx) if idx > 0 => Some(rendered[:idx].to_owned())
    _ => None
  }
}

///|
/// Returns `Some(head)` only when `quantifiers` has unconstrained type variables AND every
/// type argument of `st` is a bare distinct type variable from `quantifiers` (e.g., `impl[T] ... for Box[T]`),
/// so partially-specialized impls like `impl[T] ... for Pair[T, Int32]` never over-match `Pair[String, String]`.
fn fully_generic_impl_head(
  st : @syntax.Type,
  quantifiers : @list.List[@syntax.TypeVarBinder],
) -> String? {
  let vars : Map[String, Bool] = Map([])
  let mut qcur = quantifiers
  for ;; {
    match qcur {
      @list.List::Empty => break
      @list.List::More(q, tail~) => {
        if !(q.constraints is @list.List::Empty) {
          return None
        }
        vars[q.name] = true
        qcur = tail
      }
    }
  }
  if vars.is_empty() {
    return None
  }
  match st {
    @syntax.Type::Name(constr_id~, tys~, ..) => {
      let seen : Map[String, Bool] = Map([])
      let mut arg_count : Int32 = 0
      let mut tcur = tys
      for ;; {
        match tcur {
          @list.List::Empty => break
          @list.List::More(arg, tail~) => {
            arg_count = arg_count + 1
            match arg {
              @syntax.Type::Name(
                constr_id={ id: @syntax.LongIdent::Ident(name~), .. },
                tys=@list.List::Empty,
                ..
              ) if vars.contains(name) && !seen.contains(name) =>
                seen[name] = true
              _ => return None
            }
            tcur = tail
          }
        }
      }
      if arg_count > 0 {
        Some(render_long_ident(constr_id.id))
      } else {
        None
      }
    }
    _ => None
  }
}

///|
/// Scans all `#ciallo.provider` functions across package files using `moonbitlang/parser` AST
/// (deterministically ordered by filename; automatically skips `*_test.mbt` and generated files).
pub fn parse_wire_providers(
  files : Array[(String, String)],
) -> Array[ProviderSpec] raise GenError {
  let sorted = files.copy()
  sorted.sort_by((a, b) => a.0.compare(b.0))
  let parsed_files : Array[(String, Array[@syntax.Impl])] = []
  let lifecycle_types : Map[String, Bool] = Map([])
  let health_check_types : Map[String, Bool] = Map([])
  let lifecycle_generic_heads : Map[String, Bool] = Map([])
  let health_check_generic_heads : Map[String, Bool] = Map([])
  for pair in sorted {
    let (file, src) = pair
    if is_wire_ignored_file(file) {
      continue
    }
    let impls = parse_mbt_ast(src, file)
    parsed_files.push((file, impls))
    for item in impls {
      match item {
        @syntax.Impl::TopImpl(self_ty=Some(st), trait_~, quantifiers~, ..) =>
          match runtime_trait_kind(trait_) {
            Some("Lifecycle") => {
              lifecycle_types[render_syntax_type(st)] = true
              match fully_generic_impl_head(st, quantifiers) {
                Some(head) => lifecycle_generic_heads[head] = true
                None => ()
              }
            }
            Some("HealthCheck") => {
              health_check_types[render_syntax_type(st)] = true
              match fully_generic_impl_head(st, quantifiers) {
                Some(head) => health_check_generic_heads[head] = true
                None => ()
              }
            }
            _ => ()
          }
        @syntax.Impl::TopImplRelation(self_ty=st, trait_~, quantifiers~, ..) =>
          match runtime_trait_kind(trait_) {
            Some("Lifecycle") => {
              lifecycle_types[render_syntax_type(st)] = true
              match fully_generic_impl_head(st, quantifiers) {
                Some(head) => lifecycle_generic_heads[head] = true
                None => ()
              }
            }
            Some("HealthCheck") => {
              health_check_types[render_syntax_type(st)] = true
              match fully_generic_impl_head(st, quantifiers) {
                Some(head) => health_check_generic_heads[head] = true
                None => ()
              }
            }
            _ => ()
          }
        _ => ()
      }
    }
  }
  let out : Array[ProviderSpec] = []
  for pair in parsed_files {
    let (file, impls) = pair
    for item in impls {
      match item {
        @syntax.Impl::TopFuncDef(fun_decl~, ..) => {
          let line = fun_decl.loc.start.lnum
          let attrs = collect_attr_strings(fun_decl.attrs, fun_decl.doc)
          let (is_provider, attr_lc, attr_hc) = parse_provider_attrs(
            attrs, file, line,
          )
          if !is_provider {
            continue
          }
          let fn_name = match fun_decl.type_name {
            Some(tn) => "\{render_long_ident(tn.name)}::\{fun_decl.name.name}"
            None => fun_decl.name.name
          }
          let is_async = fun_decl.is_async is Some(_)
          let can_raise = match fun_decl.error_type {
            @syntax.ErrorType::NoErrorType | @syntax.ErrorType::Noraise(..) =>
              false
            _ => true
          }
          let params : Array[(String, String)] = []
          let labelled_params : Array[Bool] = []
          let optional_params : Array[Bool] = []
          match fun_decl.decl_params {
            Some(plist) => {
              let mut cur = plist
              for ;; {
                match cur {
                  @list.List::Empty => break
                  @list.List::More(p, tail~) => {
                    let (binder_opt, ty_opt, is_labelled, is_optional) : (
                      @syntax.Binder?,
                      @syntax.Type?,
                      Bool,
                      Bool,
                    ) = match p {
                      @syntax.Parameter::Positional(binder~, ty~) =>
                        (Some(binder), ty, false, false)
                      @syntax.Parameter::Labelled(binder~, ty~) =>
                        (Some(binder), ty, true, false)
                      @syntax.Parameter::Optional(binder~, ty~, ..)
                      | @syntax.Parameter::QuestionOptional(binder~, ty~) =>
                        (Some(binder), ty, true, true)
                      @syntax.Parameter::DiscardPositional(..) =>
                        (None, None, false, false)
                    }
                    match binder_opt {
                      Some(binder) =>
                        match ty_opt {
                          Some(t) => {
                            check_syntax_type_canonical(
                              t,
                              file,
                              line,
                              as_unsupported=true,
                            )
                            params.push((binder.name, render_syntax_type(t)))
                            labelled_params.push(is_labelled)
                            optional_params.push(is_optional)
                          }
                          None =>
                            raise GenError::InvalidSource(
                              file~,
                              line~,
                              message="missing explicit type annotation on parameter '\{binder.name}' in #ciallo.provider '\{fn_name}'",
                            )
                        }
                      None => ()
                    }
                    cur = tail
                  }
                }
              }
            }
            None => ()
          }
          let return_type = match fun_decl.return_type {
            Some(rt) => {
              check_syntax_type_canonical(rt, file, line, as_unsupported=true)
              render_syntax_type(rt)
            }
            None =>
              raise GenError::InvalidSource(
                file~,
                line~,
                message="missing '-> ReturnType' in #ciallo.provider function '\{fn_name}'",
              )
          }
          let auto_lc = lifecycle_types.contains(return_type) ||
            is_lifecycle_return_type(return_type) ||
            (match generic_type_head(return_type) {
              Some(h) => lifecycle_generic_heads.contains(h)
              None => false
            })
          let auto_hc = health_check_types.contains(return_type) ||
            is_health_check_return_type(return_type) ||
            (match generic_type_head(return_type) {
              Some(h) => health_check_generic_heads.contains(h)
              None => false
            })
          let is_lifecycle = attr_lc.unwrap_or(auto_lc)
          let is_health_check = attr_hc.unwrap_or(auto_hc)
          out.push({
            file,
            line,
            fn_name,
            is_async,
            can_raise,
            params,
            labelled_params,
            optional_params,
            return_type,
            is_lifecycle,
            is_health_check,
          })
        }
        _ => ()
      }
    }
  }
  out
}

///|
/// Compile-time static DI topological sort + cycle detection + zero-reflection container wiring.
pub fn generate_wire_source(
  files : Array[(String, String)],
  wire_fn_name~ : String = "wire_container",
) -> String raise GenError {
  let providers = parse_wire_providers(files)
  let by_type : Map[String, Int32] = Map([])
  let field_names : Array[String] = []
  let seen_field_names : Map[String, (String, String, Int32)] = Map([])
  for idx in 0..<providers.length() {
    let p = providers[idx]
    if by_type.contains(p.return_type) {
      raise GenError::InvalidSource(
        file=p.file,
        line=p.line,
        message="duplicate #ciallo.provider for return type '\{p.return_type}'",
      )
    }
    let field_name = sanitize_mbt_field_ident(to_snake_case(p.return_type))
    match seen_field_names.get(field_name) {
      Some((prev_ty, prev_file, prev_line)) =>
        raise GenError::InvalidSource(
          file=p.file,
          line=p.line,
          message="WiredContainer field name collision: '\{field_name}' for return type '\{p.return_type}' conflicts with '\{prev_ty}' (\{prev_file}:\{prev_line})",
        )
      None => seen_field_names[field_name] = (p.return_type, p.file, p.line)
    }
    field_names.push(field_name)
    by_type[p.return_type] = idx
  }

  let n = providers.length()
  let indegree : FixedArray[Int32] = FixedArray::make(n, 0)
  let adj : Array[Array[Int32]] = []
  for _ in 0..<n {
    adj.push([])
  }
  // (name, ty, is_optional)
  let external_inputs : Array[(String, String, Bool)] = []
  // name -> index in external_inputs
  let seen_ext_idx : Map[String, Int32] = Map([])

  for idx in 0..<n {
    let p = providers[idx]
    for pi in 0..<p.params.length() {
      let (pname, pty) = p.params[pi]
      let is_opt = pi < p.optional_params.length() && p.optional_params[pi]
      match by_type.get(pty) {
        Some(dep_idx) => {
          adj[dep_idx].push(idx)
          indegree[idx] = indegree[idx] + 1
        }
        None =>
          match seen_ext_idx.get(pname) {
            Some(ext_i) => {
              let (_, prev_ty, prev_opt) = external_inputs[ext_i]
              if prev_ty != pty {
                raise GenError::InvalidSource(
                  file=p.file,
                  line=p.line,
                  message="external #ciallo.provider parameter name conflict: '\{pname}' has type '\{pty}' in '\{p.fn_name}' but was already bound as '\{prev_ty}'",
                )
              }
              if prev_opt && !is_opt {
                external_inputs[ext_i] = (pname, prev_ty, false)
              }
            }
            None => {
              seen_ext_idx[pname] = external_inputs.length()
              external_inputs.push((pname, pty, is_opt))
            }
          }
      }
    }
  }

  // Deterministic Kahn topological sort
  let order : Array[Int32] = []
  let visited : FixedArray[Bool] = FixedArray::make(n, false)
  while order.length() < n {
    let mut picked : Int32 = -1
    for i in 0..<n {
      if !visited[i] && indegree[i] == 0 {
        picked = i
        break
      }
    }
    if picked < 0 {
      let cycle_types : Array[String] = []
      let mut first_file = "<wire>"
      let mut first_line : Int32 = 1
      for i in 0..<n {
        if !visited[i] {
          if cycle_types.is_empty() {
            first_file = providers[i].file
            first_line = providers[i].line
          }
          cycle_types.push(providers[i].return_type)
        }
      }
      let desc = cycle_types.join(" -> ")
      raise GenError::InvalidSource(
        file=first_file,
        line=first_line,
        message="cyclic #ciallo.provider dependency detected among: \{desc}",
      )
    }
    visited[picked] = true
    order.push(picked)
    for nxt in adj[picked] {
      indegree[nxt] = indegree[nxt] - 1
    }
  }

  let has_async = providers.iter().any(p => p.is_async)
  let has_raise = providers.iter().any(p => p.can_raise)
  let sb = StringBuilder()
  sb.write_string("// Code generated by ciallo-gen wire. DO NOT EDIT.\n\n")

  sb.write_string("///|\npub(all) struct WiredContainer {\n")
  for idx in 0..<n {
    let p = providers[idx]
    let field_name = field_names[idx]
    sb.write_string("  \{field_name} : \{p.return_type}\n")
  }
  sb.write_string("}\n\n")

  let lifecycle_fields : Array[String] = []
  let health_check_fields : Array[String] = []
  for idx in order {
    if providers[idx].is_lifecycle {
      lifecycle_fields.push(field_names[idx])
    }
    if providers[idx].is_health_check {
      health_check_fields.push(field_names[idx])
    }
  }
  if !lifecycle_fields.is_empty() {
    sb.write_string(
      "///|\npub fn WiredContainer::lifecycles(\n  self : WiredContainer,\n) -> Array[&@runtime.Lifecycle] {\n  let out : Array[&@runtime.Lifecycle] = []\n",
    )
    for f in lifecycle_fields {
      sb.write_string("  out.push(self.\{f})\n")
    }
    sb.write_string("  out\n}\n\n")
  }
  if !health_check_fields.is_empty() {
    sb.write_string(
      "///|\npub fn WiredContainer::health_checks(\n  self : WiredContainer,\n) -> Array[&@runtime.HealthCheck] {\n  let out : Array[&@runtime.HealthCheck] = []\n",
    )
    for f in health_check_fields {
      sb.write_string("  out.push(self.\{f})\n")
    }
    sb.write_string("  out\n}\n\n")
  }

  let async_kw = if has_async { "async " } else { "" }
  let raise_kw = if has_raise { " raise" } else { "" }
  let ext_sig = external_inputs
    .map(e => if e.2 { "\{e.0}? : \{e.1}" } else { "\{e.0}~ : \{e.1}" })
    .join(", ")
  sb.write_string(
    "///|\npub \{async_kw}fn \{wire_fn_name}(\{ext_sig}) -> WiredContainer\{raise_kw} {\n",
  )

  let var_of_type : Map[String, String] = Map([])
  let var_names : FixedArray[String] = FixedArray::make(n, "")
  for idx in order {
    let p = providers[idx]
    let base_vname = "dep_\{field_names[idx]}"
    let mut vname = base_vname
    while seen_ext_idx.contains(vname) {
      vname = "_\{vname}"
    }
    var_names[idx] = vname
    var_of_type[p.return_type] = vname
    let call_args : Array[String] = []
    for i in 0..<p.params.length() {
      let param = p.params[i]
      let is_opt = i < p.optional_params.length() && p.optional_params[i]
      let is_lbl = i < p.labelled_params.length() && p.labelled_params[i]
      match var_of_type.get(param.1) {
        Some(dep_var) =>
          if is_lbl {
            call_args.push("\{param.0}=\{dep_var}")
          } else {
            call_args.push(dep_var)
          }
        None => {
          let ext_is_opt = match seen_ext_idx.get(param.0) {
            Some(ext_i) => external_inputs[ext_i].2
            None => is_opt
          }
          if is_opt && ext_is_opt {
            call_args.push("\{param.0}?=\{param.0}")
          } else if is_lbl {
            call_args.push("\{param.0}=\{param.0}")
          } else {
            call_args.push(param.0)
          }
        }
      }
    }
    let joined_args = call_args.join(", ")
    let call_line = "  let \{vname} : \{p.return_type} = \{p.fn_name}(\{joined_args})"
    if call_line.length() <= 80 || call_args.is_empty() {
      sb.write_string("\{call_line}\n")
    } else {
      sb.write_string("  let \{vname} : \{p.return_type} = \{p.fn_name}(\n")
      for arg in call_args {
        sb.write_string("    \{arg},\n")
      }
      sb.write_string("  )\n")
    }
  }
  sb.write_string("  {\n")
  for idx in 0..<n {
    let field_name = field_names[idx]
    let vname = var_names[idx]
    sb.write_string("    \{field_name}: \{vname},\n")
  }
  sb.write_string("  }\n}\n")
  sb.to_string()
}

///|
fn sanitize_mbt_field_ident(raw : String) -> String {
  let sb = StringBuilder()
  let mut prev_us = false
  for ch in raw {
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
  let s = sb.to_string().trim(chars="_").to_owned()
  if s.is_empty() {
    "dep"
  } else if starts_with_ascii_digit(s) {
    "f_\{s}"
  } else if is_mbt_keyword(s) {
    "\{s}_"
  } else {
    s
  }
}
