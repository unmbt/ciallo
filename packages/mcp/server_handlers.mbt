///|
async fn McpServer::dispatch_resources_read(
  self : McpServer,
  id : Json,
  params_opt : Map[String, Json]?,
  is_modern : Bool,
  exec_ctx~ : @runtime.ExecutionContext,
  client_capabilities~ : Json?,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
  req_ctx~ : McpRequestContext,
  op_hint~ : CacheHint?,
  max_input_rounds~ : Int32,
) -> (Json?, Int32, CacheHint?) {
  let uri = match params_opt {
    Some(p) =>
      match p.get("uri") {
        Some(String(u)) if !u.is_empty() => u
        _ =>
          return (
            Some(
              jsonrpc_err(
                id, err_invalid_params, "resources/read requires non-empty uri",
              ),
            ),
            200,
            None,
          )
      }
    None =>
      return (
        Some(
          jsonrpc_err(id, err_invalid_params, "resources/read requires params"),
        ),
        200,
        None,
      )
  }
  let res_hint : CacheHint? = match self.resource_cache_hints.get(uri) {
    Some(h) => Some(h)
    None => op_hint
  }
  // 1. Static exact match
  match self.resource_index.get(uri) {
    Some(idx) if self.resources[idx].enabled => {
      let r = self.resources[idx]
      let mut cur_ctx = req_ctx
      let mut round = 0
      for ;; {
        let outcome : Result[ReadResourceResult, Error] = Ok(
          (r.handler)(uri, cur_ctx),
        ) catch {
          err => Err(err)
        }
        match outcome {
          Ok(res) => {
            if !exec_ctx.has_scheduler() {
              exec_ctx.drain_background()
            }
            return (Some(jsonrpc_ok(id, res.to_json())), 200, res_hint)
          }
          Err(
            InputRequired::InputRequired(input_requests~, request_state~, meta~),
          ) =>
            if is_modern {
              if !exec_ctx.has_scheduler() {
                exec_ctx.drain_background()
              }
              let (ir_resp, ir_status) = build_modern_input_required_response(
                id, input_requests, request_state, meta, client_capabilities,
              )
              return (Some(ir_resp), ir_status, None)
            } else {
              if round >= max_input_rounds {
                return (
                  Some(
                    jsonrpc_err(
                      id,
                      err_internal_error,
                      "Exceeded maximum input_required rounds (\{max_input_rounds})",
                    ),
                  ),
                  200,
                  None,
                )
              }
              round = round + 1
              let shimmed = execute_legacy_input_requests_shim(
                input_requests, round, request_client,
              ) catch {
                perr =>
                  return (
                    Some(jsonrpc_from_protocol_error(id, perr)),
                    200,
                    None,
                  )
              }
              cur_ctx = clone_ctx_with_inputs(
                cur_ctx,
                Some(shimmed),
                request_state,
              )
            }
          Err(McpProtocolError::ProtocolError(code~, ..) as perr) => {
            if !exec_ctx.has_scheduler() {
              exec_ctx.drain_background()
            }
            if is_modern && code == err_url_elicitation_required {
              return (
                Some(
                  jsonrpc_err(
                    id, err_internal_error, "UrlElicitationRequired (-32042) is not available on protocol revision 2026-07-28; raise InputRequired with InputRequest::UrlElicitation instead",
                  ),
                ),
                500,
                None,
              )
            }
            let st = http_status_for_modern_error(code, false)
            return (
              Some(jsonrpc_from_protocol_error(id, perr)),
              if is_modern {
                st
              } else {
                200
              },
              None,
            )
          }
          Err(err) => {
            if !exec_ctx.has_scheduler() {
              exec_ctx.drain_background()
            }
            return (
              Some(
                jsonrpc_err(
                  id,
                  err_internal_error,
                  "Failed to read resource '\{uri}': \{Repr(err)}",
                ),
              ),
              200,
              None,
            )
          }
        }
      }
    }
    _ => ()
  }
  // 2. Resource template match
  for tmpl in self.resource_templates {
    if tmpl.enabled && self.template_index.contains(tmpl.info.uri_template) {
      match tmpl.template.match_uri(uri) {
        Some(vars) => {
          let mut cur_ctx = req_ctx
          let mut round = 0
          for ;; {
            let outcome : Result[ReadResourceResult, Error] = Ok(
              (tmpl.handler)(uri, vars, cur_ctx),
            ) catch {
              err => Err(err)
            }
            match outcome {
              Ok(res) => {
                if !exec_ctx.has_scheduler() {
                  exec_ctx.drain_background()
                }
                return (Some(jsonrpc_ok(id, res.to_json())), 200, res_hint)
              }
              Err(
                InputRequired::InputRequired(
                  input_requests~,
                  request_state~,
                  meta~,
                ),
              ) =>
                if is_modern {
                  if !exec_ctx.has_scheduler() {
                    exec_ctx.drain_background()
                  }
                  let (ir_resp, ir_status) = build_modern_input_required_response(
                    id, input_requests, request_state, meta, client_capabilities,
                  )
                  return (Some(ir_resp), ir_status, None)
                } else {
                  if round >= max_input_rounds {
                    return (
                      Some(
                        jsonrpc_err(
                          id,
                          err_internal_error,
                          "Exceeded maximum input_required rounds (\{max_input_rounds})",
                        ),
                      ),
                      200,
                      None,
                    )
                  }
                  round = round + 1
                  let shimmed = execute_legacy_input_requests_shim(
                    input_requests, round, request_client,
                  ) catch {
                    perr =>
                      return (
                        Some(jsonrpc_from_protocol_error(id, perr)),
                        200,
                        None,
                      )
                  }
                  cur_ctx = clone_ctx_with_inputs(
                    cur_ctx,
                    Some(shimmed),
                    request_state,
                  )
                }
              Err(McpProtocolError::ProtocolError(code~, ..) as perr) => {
                if !exec_ctx.has_scheduler() {
                  exec_ctx.drain_background()
                }
                if is_modern && code == err_url_elicitation_required {
                  return (
                    Some(
                      jsonrpc_err(
                        id, err_internal_error, "UrlElicitationRequired (-32042) is not available on protocol revision 2026-07-28; raise InputRequired with InputRequest::UrlElicitation instead",
                      ),
                    ),
                    500,
                    None,
                  )
                }
                let st = http_status_for_modern_error(code, false)
                return (
                  Some(jsonrpc_from_protocol_error(id, perr)),
                  if is_modern {
                    st
                  } else {
                    200
                  },
                  None,
                )
              }
              Err(err) => {
                if !exec_ctx.has_scheduler() {
                  exec_ctx.drain_background()
                }
                return (
                  Some(
                    jsonrpc_err(
                      id,
                      err_internal_error,
                      "Failed to read resource '\{uri}': \{Repr(err)}",
                    ),
                  ),
                  200,
                  None,
                )
              }
            }
          }
        }
        None => ()
      }
    }
  }
  // 3. Per MCP 2026-07-28 spec: emit -32602 (Invalid Params) with data: { uri }
  (
    Some(
      jsonrpc_from_protocol_error(id, McpProtocolError::resource_not_found(uri)),
    ),
    200,
    None,
  )
}

///|
async fn McpServer::dispatch_prompts_get(
  self : McpServer,
  id : Json,
  params_opt : Map[String, Json]?,
  is_modern : Bool,
  exec_ctx~ : @runtime.ExecutionContext,
  client_capabilities~ : Json?,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
  req_ctx~ : McpRequestContext,
  max_input_rounds~ : Int32,
) -> (Json?, Int32, CacheHint?) {
  let params = match params_opt {
    Some(p) => p
    None =>
      return (
        Some(jsonrpc_err(id, err_invalid_params, "prompts/get requires params")),
        200,
        None,
      )
  }
  let name = match params.get("name") {
    Some(String(s)) if !s.is_empty() => s
    _ =>
      return (
        Some(
          jsonrpc_err(
            id, err_invalid_params, "prompts/get requires prompt name",
          ),
        ),
        200,
        None,
      )
  }
  let prompt = match self.prompt_index.get(name) {
    Some(idx) if self.prompts[idx].enabled => self.prompts[idx]
    _ =>
      return (
        Some(jsonrpc_err(id, err_invalid_params, "Unknown prompt: \{name}")),
        200,
        None,
      )
  }
  let str_args : Map[String, String] = Map([])
  match params.get("arguments") {
    Some(Object(raw_args)) =>
      raw_args.each((k, v) => str_args[k] = json_scalar_to_string(v))
    _ => ()
  }
  for arg_spec in prompt.arguments {
    if arg_spec.required && !str_args.contains(arg_spec.name) {
      return (
        Some(
          jsonrpc_err(
            id,
            err_invalid_params,
            "Missing required prompt argument: \{arg_spec.name}",
          ),
        ),
        200,
        None,
      )
    }
  }
  let mut cur_ctx = req_ctx
  let mut round = 0
  for ;; {
    let outcome : Result[GetPromptResult, Error] = Ok(
      (prompt.handler)(str_args, cur_ctx),
    ) catch {
      err => Err(err)
    }
    match outcome {
      Ok(res) => {
        if !exec_ctx.has_scheduler() {
          exec_ctx.drain_background()
        }
        return (Some(jsonrpc_ok(id, res.to_json())), 200, None)
      }
      Err(InputRequired::InputRequired(input_requests~, request_state~, meta~)) =>
        if is_modern {
          if !exec_ctx.has_scheduler() {
            exec_ctx.drain_background()
          }
          let (ir_resp, ir_status) = build_modern_input_required_response(
            id, input_requests, request_state, meta, client_capabilities,
          )
          return (Some(ir_resp), ir_status, None)
        } else {
          if round >= max_input_rounds {
            return (
              Some(
                jsonrpc_err(
                  id,
                  err_internal_error,
                  "Exceeded maximum input_required rounds (\{max_input_rounds})",
                ),
              ),
              200,
              None,
            )
          }
          round = round + 1
          let shimmed = execute_legacy_input_requests_shim(
            input_requests, round, request_client,
          ) catch {
            perr =>
              return (Some(jsonrpc_from_protocol_error(id, perr)), 200, None)
          }
          cur_ctx = clone_ctx_with_inputs(cur_ctx, Some(shimmed), request_state)
        }
      Err(McpProtocolError::ProtocolError(code~, ..) as perr) => {
        if !exec_ctx.has_scheduler() {
          exec_ctx.drain_background()
        }
        if is_modern && code == err_url_elicitation_required {
          return (
            Some(
              jsonrpc_err(
                id, err_internal_error, "UrlElicitationRequired (-32042) is not available on protocol revision 2026-07-28; raise InputRequired with InputRequest::UrlElicitation instead",
              ),
            ),
            500,
            None,
          )
        }
        let st = http_status_for_modern_error(code, false)
        return (
          Some(jsonrpc_from_protocol_error(id, perr)),
          if is_modern {
            st
          } else {
            200
          },
          None,
        )
      }
      Err(err) => {
        if !exec_ctx.has_scheduler() {
          exec_ctx.drain_background()
        }
        return (
          Some(
            jsonrpc_err(
              id,
              err_internal_error,
              "Failed to render prompt '\{name}': \{Repr(err)}",
            ),
          ),
          200,
          None,
        )
      }
    }
  }
}

///|
async fn McpServer::dispatch_completion_complete(
  self : McpServer,
  id : Json,
  params_opt : Map[String, Json]?,
) -> (Json?, Int32, CacheHint?) {
  let params = match params_opt {
    Some(p) => p
    None =>
      return (
        Some(
          jsonrpc_err(
            id, err_invalid_params, "completion/complete requires params",
          ),
        ),
        200,
        None,
      )
  }
  let ref_obj = match params.get("ref") {
    Some(Object(r)) => r
    _ =>
      return (
        Some(
          jsonrpc_err(id, err_invalid_params, "completion/complete missing ref"),
        ),
        200,
        None,
      )
  }
  let arg_obj = match params.get("argument") {
    Some(Object(a)) => a
    _ =>
      return (
        Some(
          jsonrpc_err(
            id, err_invalid_params, "completion/complete missing argument",
          ),
        ),
        200,
        None,
      )
  }
  let arg_name = match arg_obj.get("name") {
    Some(String(s)) => s
    _ =>
      return (
        Some(
          jsonrpc_err(
            id, err_invalid_params, "completion/complete missing argument.name",
          ),
        ),
        200,
        None,
      )
  }
  let arg_val = match arg_obj.get("value") {
    Some(String(s)) => s
    _ => ""
  }
  let ctx_args : Map[String, String] = Map([])
  match params.get("context") {
    Some(Object(ctx_obj)) =>
      match ctx_obj.get("arguments") {
        Some(Object(a)) =>
          a.each((k, v) => ctx_args[k] = json_scalar_to_string(v))
        _ => ()
      }
    _ => ()
  }
  let complete_ctx = CompleteContext::CompleteContext(arguments=ctx_args)
  let empty_result = CompleteResult::CompleteResult([])
  match ref_obj.get("type") {
    Some(String("ref/prompt")) => {
      let pname = match ref_obj.get("name") {
        Some(String(s)) => s
        _ =>
          return (
            Some(jsonrpc_err(id, err_invalid_params, "ref/prompt missing name")),
            200,
            None,
          )
      }
      match self.prompt_index.get(pname) {
        Some(idx) if self.prompts[idx].enabled =>
          match self.prompts[idx].completers.get(arg_name) {
            Some(comp_fn) => {
              let res = comp_fn(arg_val, complete_ctx) catch {
                err =>
                  match err {
                    McpProtocolError::ProtocolError(..) as perr =>
                      return (
                        Some(jsonrpc_from_protocol_error(id, perr)),
                        200,
                        None,
                      )
                    _ =>
                      return (
                        Some(
                          jsonrpc_err(
                            id,
                            err_internal_error,
                            "Completion failed: \{Repr(err)}",
                          ),
                        ),
                        200,
                        None,
                      )
                  }
              }
              (Some(jsonrpc_ok(id, res.to_json())), 200, None)
            }
            None => (Some(jsonrpc_ok(id, empty_result.to_json())), 200, None)
          }
        _ => (Some(jsonrpc_ok(id, empty_result.to_json())), 200, None)
      }
    }
    Some(String("ref/resource")) => {
      let uri_ref = match ref_obj.get("uri") {
        Some(String(s)) => s
        _ =>
          return (
            Some(
              jsonrpc_err(id, err_invalid_params, "ref/resource missing uri"),
            ),
            200,
            None,
          )
      }
      match self.template_index.get(uri_ref) {
        Some(idx) if self.resource_templates[idx].enabled =>
          match self.resource_templates[idx].completers.get(arg_name) {
            Some(comp_fn) => {
              let res = comp_fn(arg_val, complete_ctx) catch {
                err =>
                  match err {
                    McpProtocolError::ProtocolError(..) as perr =>
                      return (
                        Some(jsonrpc_from_protocol_error(id, perr)),
                        200,
                        None,
                      )
                    _ =>
                      return (
                        Some(
                          jsonrpc_err(
                            id,
                            err_internal_error,
                            "Completion failed: \{Repr(err)}",
                          ),
                        ),
                        200,
                        None,
                      )
                  }
              }
              (Some(jsonrpc_ok(id, res.to_json())), 200, None)
            }
            None => (Some(jsonrpc_ok(id, empty_result.to_json())), 200, None)
          }
        _ => (Some(jsonrpc_ok(id, empty_result.to_json())), 200, None)
      }
    }
    _ =>
      (
        Some(
          jsonrpc_err(id, err_invalid_params, "Unsupported completion ref type"),
        ),
        200,
        None,
      )
  }
}
