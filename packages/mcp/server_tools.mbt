///|
async fn McpServer::dispatch_tools_call(
  self : McpServer,
  id : Json,
  params_opt : Map[String, Json]?,
  is_modern : Bool,
  bound_env~ : @runtime.Env,
  exec_ctx~ : @runtime.ExecutionContext,
  effective_headers~ : @http.Headers,
  extra_http_headers~ : Array[(String, String)],
  client_capabilities~ : Json?,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
  req_ctx~ : McpRequestContext,
  max_input_rounds~ : Int32,
) -> (Json?, Int32, CacheHint?) {
  let params = match params_opt {
    Some(p) => p
    None =>
      return (
        Some(
          jsonrpc_err(
            id, err_invalid_params, "tools/call requires params object",
          ),
        ),
        200,
        None,
      )
  }
  let tool_name = match params.get("name") {
    Some(String(s)) => s
    _ =>
      return (
        Some(
          jsonrpc_err(id, err_invalid_params, "tools/call missing tool name"),
        ),
        200,
        None,
      )
  }
  let args : Map[String, Json] = match params.get("arguments") {
    Some(Object(a)) => a
    None => Map([])
    Some(_) =>
      return (
        Some(
          jsonrpc_err(
            id, err_invalid_params, "tools/call arguments must be an object",
          ),
        ),
        200,
        None,
      )
  }

  // 1. Check programmatic custom tools first
  match self.custom_tool_index.get(tool_name) {
    Some(idx) if self.custom_tools[idx].enabled => {
      let ct = self.custom_tools[idx]
      if self.validate_tool_inputs {
        match validate_tool_arguments(args, ct.input_schema) {
          Some(problem) =>
            return (
              Some(
                jsonrpc_err(
                  id,
                  err_invalid_params,
                  "Invalid tool arguments for '\{tool_name}': \{problem}",
                ),
              ),
              200,
              None,
            )
          None => ()
        }
      }
      let mut cur_ctx = req_ctx
      let mut round = 0
      for ;; {
        let outcome : Result[CallToolResult, Error] = Ok(
          (ct.handler)(args, cur_ctx),
        ) catch {
          err => Err(err)
        }
        match outcome {
          Ok(result) => {
            if !exec_ctx.has_scheduler() {
              exec_ctx.drain_background()
            }
            if self.validate_tool_outputs && !result.is_error {
              match ct.output_schema {
                Some(os) =>
                  match result.structured_content {
                    None =>
                      return (
                        Some(
                          jsonrpc_ok(
                            id,
                            CallToolResult::text(
                              "Output validation error: Tool '\{tool_name}' has an output schema but no structured content was provided",
                              is_error=true,
                            ).to_json_for_era(is_modern~),
                          ),
                        ),
                        200,
                        None,
                      )
                    Some(sc) =>
                      match validate_value_against_schema("", sc, os) {
                        Some(prob) =>
                          return (
                            Some(
                              jsonrpc_ok(
                                id,
                                CallToolResult::text(
                                  "Output validation error: Invalid structured content for tool '\{tool_name}': \{prob}",
                                  is_error=true,
                                ).to_json_for_era(is_modern~),
                              ),
                            ),
                            200,
                            None,
                          )
                        None => ()
                      }
                  }
                None => ()
              }
            }
            return (
              Some(
                jsonrpc_ok(
                  id,
                  result.to_json_for_era(
                    is_modern~,
                    output_schema?=ct.output_schema,
                  ),
                ),
              ),
              200,
              None,
            )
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
                if !exec_ctx.has_scheduler() {
                  exec_ctx.drain_background()
                }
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
                perr => {
                  if !exec_ctx.has_scheduler() {
                    exec_ctx.drain_background()
                  }
                  return (
                    Some(jsonrpc_from_protocol_error(id, perr)),
                    200,
                    None,
                  )
                }
              }
              cur_ctx = clone_ctx_with_inputs(
                cur_ctx,
                Some(shimmed),
                request_state,
              )
            }
          Err(McpProtocolError::ProtocolError(code~, message~, data~) as perr) if code ==
            err_url_elicitation_required ||
            code == err_missing_required_client_capability => {
            if !exec_ctx.has_scheduler() {
              exec_ctx.drain_background()
            }
            ignore(message)
            ignore(data)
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
                jsonrpc_ok(
                  id,
                  CallToolResult::text(
                    "Tool execution error: \{Repr(err)}",
                    is_error=true,
                  ).to_json_for_era(is_modern~),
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

  // 2. Fallback to @core.App exported route tool
  let tool = match self.tool_index.get(tool_name) {
    Some(t) if self.app_tool_enabled.get(tool_name).unwrap_or(true) => t
    _ =>
      return (
        Some(jsonrpc_err(id, err_invalid_params, "Unknown tool: \{tool_name}")),
        200,
        None,
      )
  }
  let app = match self.app_opt {
    Some(a) => a
    None =>
      return (
        Some(
          jsonrpc_err(
            id,
            err_internal_error,
            "Tool '\{tool_name}' requires an attached ciallo App",
          ),
        ),
        200,
        None,
      )
  }
  let req = build_request_for_tool(tool, args, effective_headers) catch {
    err =>
      return (
        Some(
          jsonrpc_err(
            id,
            err_invalid_params,
            "Failed to construct request for tool \{tool_name}: \{Repr(err)}",
          ),
        ),
        200,
        None,
      )
  }
  let resp = app.fetch(req, env=bound_env, exec_ctx~) catch {
    err => {
      if !exec_ctx.has_scheduler() {
        exec_ctx.drain_background()
      }
      return (
        Some(
          jsonrpc_ok(
            id,
            CallToolResult::text(
              "Tool execution error: \{Repr(err)}",
              is_error=true,
            ).to_json_for_era(is_modern~),
          ),
        ),
        200,
        None,
      )
    }
  }
  // Preserve OAuth 2.1 / RFC 9728 HTTP 401 (or 403 + WWW-Authenticate) authorization
  // challenges instead of swallowing them into HTTP 200 CallToolResult(isError=true).
  if resp.status == 401 ||
    (resp.status == 403 && resp.headers.has("www-authenticate")) {
    for challenge in resp.headers.get_all("www-authenticate") {
      extra_http_headers.push(("www-authenticate", challenge))
    }
    let err_detail = resp.body.read_all_text(max_bytes=self.max_response_bytes) catch {
      _ => ""
    }
    if !exec_ctx.has_scheduler() {
      exec_ctx.drain_background()
    }
    let msg = if err_detail.trim().is_empty() {
      if resp.status == 401 {
        "Unauthorized"
      } else {
        "Forbidden"
      }
    } else {
      err_detail
    }
    return (
      Some(jsonrpc_err(id, err_server_overloaded, msg)),
      resp.status,
      None,
    )
  }
  let ct_mime = extract_mime_base(
    resp.headers.get("content-type").unwrap_or(""),
  )
  let tool_result : CallToolResult = if ct_mime == "text/event-stream" ||
    ct_mime == "application/x-ndjson" ||
    ct_mime == "application/ndjson" {
    consume_streaming_response(resp, ct_mime, self.max_response_bytes, req_ctx)
  } else if ct_mime.has_prefix("image/") || ct_mime.has_prefix("audio/") {
    let raw_opt : Bytes? = Some(
      resp.body.read_all_bytes(max_bytes=self.max_response_bytes),
    ) catch {
      _ => None
    }
    match raw_opt {
      Some(raw) => {
        let block = if ct_mime.has_prefix("image/") {
          ContentBlock::image_bytes(raw, mime_type=ct_mime)
        } else {
          ContentBlock::audio_bytes(raw, mime_type=ct_mime)
        }
        CallToolResult::CallToolResult([block], is_error=resp.status >= 400)
      }
      None =>
        CallToolResult::text(
          "Tool response exceeded max_response_bytes (\{self.max_response_bytes})",
          is_error=true,
        )
    }
  } else {
    let text_opt : String? = Some(
      resp.body.read_all_text(max_bytes=self.max_response_bytes),
    ) catch {
      _ => None
    }
    match text_opt {
      Some(body_text) => {
        let is_error = resp.status >= 400
        let parsed_opt : Json? = Some(@json.parse(body_text)) catch {
          _ => None
        }
        // On 2025-11-25 legacy era, HTTP route responses only populate `structuredContent`
        // when the JSON payload is an Object (2025 schema requires `z.record`);
        // on 2026-07-28 modern era, any valid JSON value is preserved.
        let structured_opt : Json? = match parsed_opt {
          Some(Object(_) as obj_val) => Some(obj_val)
          Some(other_val) => if is_modern { Some(other_val) } else { None }
          None => None
        }
        CallToolResult::CallToolResult(
          [ContentBlock::text(body_text)],
          structured_content?=structured_opt,
          is_error~,
        )
      }
      None =>
        CallToolResult::text(
          "Tool response exceeded max_response_bytes (\{self.max_response_bytes})",
          is_error=true,
        )
    }
  }
  if !exec_ctx.has_scheduler() {
    exec_ctx.drain_background()
  }
  (
    Some(
      jsonrpc_ok(
        id,
        tool_result.to_json_for_era(
          is_modern~,
          output_schema?=tool.output_schema,
        ),
      ),
    ),
    200,
    None,
  )
}
