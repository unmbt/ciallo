///|
pub using @mcp_protocol {
  type CacheHint,
  type CacheScope,
  type CallToolResult,
  type CompleteContext,
  type CompleteResult,
  type ContentBlock,
  type CreateMessageParams,
  type CreateMessageResult,
  type ElicitAction,
  type ElicitFormParams,
  type ElicitResult,
  type ElicitUrlParams,
  type GetPromptResult,
  type HttpResponseMode,
  type IconTheme,
  type InputRequest,
  type InputRequired,
  type LegacyHttpMode,
  type McpAnnotations,
  type McpEra,
  type McpFilter,
  type McpHttpOptions,
  type McpIcon,
  type McpImplementation,
  type McpLogLevel,
  type McpProtocolError,
  type McpResourceInfo,
  type McpResourceTemplateInfo,
  type McpRoot,
  type McpTool,
  type McpTransport,
  type ModelHint,
  type ModelPreferences,
  type PromptArgument,
  type PromptMessage,
  type PromptRole,
  type ReadResourceResult,
  type RequestStateCodec,
  type RequestStateError,
  type ResourceContents,
  type SamplingMessage,
  type ServerEvent,
  type SubscriptionFilter,
  type ToolAnnotations,
  type UriTemplate,
  carries_valid_modern_envelope_claim,
  decode_mcp_param_value,
  encode_mcp_param_value,
  envelope_claim_version,
  err_header_mismatch,
  err_internal_error,
  err_invalid_params,
  err_invalid_request,
  err_method_not_found,
  err_missing_required_client_capability,
  err_parse_error,
  err_resource_not_found,
  err_server_overloaded,
  flatten_portable_schema,
  err_unsupported_protocol_version,
  err_url_elicitation_required,
  export_anthropic_tools,
  export_mcp_tools,
  export_openai_tools,
  extract_mime_base,
  extract_params_meta,
  first_modern_protocol_version,
  has_envelope_claim,
  honored_subscription_filter,
  http_status_for_modern_error,
  is_modern_protocol_version,
  is_non_object_json_schema_root,
  is_rev2026_notification_method,
  is_rev2026_request_method,
  is_supported_legacy_version,
  is_supported_modern_version,
  json_scalar_to_string,
  latest_protocol_version,
  localhost_allowed_hostnames,
  localhost_allowed_origins,
  make_subscription_ack,
  make_subscription_close_result,
  make_subscription_event_notification,
  meta_key_baggage,
  meta_key_client_capabilities,
  meta_key_client_info,
  meta_key_log_level,
  meta_key_protocol_version,
  meta_key_server_info,
  meta_key_subscription_id,
  meta_key_traceparent,
  meta_key_tracestate,
  missing_capabilities_for_input_requests,
  modern_protocol_versions,
  parse_create_message_result,
  parse_elicit_result,
  parse_roots_result,
  parse_subscription_filter,
  subscription_filter_accepts,
  supported_protocol_versions,
  validate_envelope_meta,
  validate_host_header,
  validate_origin_header,
  validate_tool_arguments,
  validate_tool_name,
  validate_value_against_schema,
  type CompiledXMcpHeaders,
  compile_x_mcp_headers,
  validate_mcp_param_headers_compiled,
  validate_x_mcp_headers,
  wrap_output_schema_for_legacy,
}

///|
/// ContextKey bound into `@runtime.Env` so route handlers can distinguish
/// `McpTransport::Stdio` vs `McpTransport::StreamableHttp`.
pub let mcp_transport_key : @runtime.ContextKey[McpTransport] = @runtime.ContextKey::ContextKey(
  "ciallo.mcp.transport",
)

///|
/// Per-request execution context passed to custom Tool, Resource, and Prompt handlers.
/// Supports progress notifications, log notifications, bidirectional server->client RPC,
/// and 2026-07-28 multi-round-trip (`input_required` / `inputResponses` / `requestState`).
pub struct McpRequestContext {
  env : @runtime.Env
  exec_ctx : @runtime.ExecutionContext
  headers : @http.Headers
  transport : McpTransport
  progress_token : Json?
  meta : Map[String, Json]?
  protocol_version : String
  era : McpEra
  client_info : Json?
  client_capabilities : Json?
  input_responses : Map[String, Json]?
  request_state : String?
  priv request_log_level : McpLogLevel?
  priv on_notification : ((Json) -> Unit)?
  priv request_client : (async (String, Json?) -> Json raise McpProtocolError)?
  priv get_min_log_level : () -> McpLogLevel
}

///|
pub fn McpRequestContext::notify(
  self : McpRequestContext,
  meth : String,
  params? : Json,
) -> Unit {
  match self.on_notification {
    Some(sink) => {
      let msg : Map[String, Json] = Map([
        ("jsonrpc", Json::string("2.0")),
        ("method", Json::string(meth)),
      ])
      match params {
        Some(p) => msg["params"] = p
        None => ()
      }
      sink(Json::object(msg))
    }
    None => ()
  }
}

///|
/// Emit `notifications/progress` if the client supplied `params._meta.progressToken`.
pub fn McpRequestContext::send_progress(
  self : McpRequestContext,
  progress : Double,
  total? : Double,
  message? : String,
) -> Unit {
  match self.progress_token {
    Some(tok) => {
      let p : Map[String, Json] = Map([
        ("progressToken", tok),
        ("progress", Json::number(progress)),
      ])
      match total {
        Some(t) => p["total"] = Json::number(t)
        None => ()
      }
      match message {
        Some(m) => p["message"] = Json::string(m)
        None => ()
      }
      self.notify("notifications/progress", params=Json::object(p))
    }
    None => ()
  }
}

///|
/// Emit `notifications/message` respecting the active log level threshold:
/// - On `2026-07-28` (`Modern`), obeys per-request `_meta["io.modelcontextprotocol/logLevel"]`
///   (and suppresses log notifications when the client did not opt in per spec).
/// - On `2025-11-25` (`Legacy`), obeys the server's `logging/setLevel` threshold.
pub fn McpRequestContext::send_log(
  self : McpRequestContext,
  level : McpLogLevel,
  data : Json,
  logger? : String,
) -> Unit {
  let effective_min = match self.era {
    Modern =>
      match self.request_log_level {
        Some(rl) => rl
        None => return
      }
    Legacy | McpEra::.. => (self.get_min_log_level)()
  }
  if level.rank() < effective_min.rank() {
    return
  }
  let p : Map[String, Json] = Map([
    ("level", Json::string(level.as_str())),
    ("data", data),
  ])
  match logger {
    Some(l) => p["logger"] = Json::string(l)
    None => ()
  }
  self.notify("notifications/message", params=Json::object(p))
}

///|
/// Pause this `tools/call`, `prompts/get`, or `resources/read` handler to request
/// client input (`input_required` on 2026-07-28; automatically shimmed on 2025-11-25).
pub fn[T] McpRequestContext::require_input(
  _self : McpRequestContext,
  input_requests? : Map[String, InputRequest],
  request_state? : String,
  meta? : Map[String, Json],
) -> T raise InputRequired {
  raise InputRequired::InputRequired(input_requests~, request_state~, meta~)
}

///|
/// Reads a form/url elicitation response for `key` from `ctx.input_responses`.
pub fn McpRequestContext::input_response_elicit(
  self : McpRequestContext,
  key : String,
) -> ElicitResult? {
  match self.input_responses {
    Some(map) =>
      match map.get(key) {
        Some(raw) => Some(parse_elicit_result(raw)) catch { _ => None }
        None => None
      }
    None => None
  }
}

///|
/// Reads a `roots/list` response for `key` from `ctx.input_responses`.
pub fn McpRequestContext::input_response_roots(
  self : McpRequestContext,
  key : String,
) -> Array[McpRoot]? {
  match self.input_responses {
    Some(map) =>
      match map.get(key) {
        Some(raw) => Some(parse_roots_result(raw)) catch { _ => None }
        None => None
      }
    None => None
  }
}

///|
/// Reads a `sampling/createMessage` response for `key` from `ctx.input_responses`.
pub fn McpRequestContext::input_response_sampling(
  self : McpRequestContext,
  key : String,
) -> CreateMessageResult? {
  match self.input_responses {
    Some(map) =>
      match map.get(key) {
        Some(raw) => Some(parse_create_message_result(raw)) catch { _ => None }
        None => None
      }
    None => None
  }
}

///|
/// Send a raw server->client JSON-RPC request over a bidirectional transport (2025-11-25).
/// On `2026-07-28`, direct server->client requests are removed; use `ctx.require_input(...)` instead.
pub async fn McpRequestContext::send_client_request(
  self : McpRequestContext,
  meth : String,
  params? : Json,
) -> Json raise McpProtocolError {
  if self.era == McpEra::Modern {
    raise McpProtocolError::internal_error(
      "Direct server->client RPC '\{meth}' is not permitted on protocol revision 2026-07-28; use ctx.require_input(...) for multi-round-trip input_required",
    )
  }
  match self.request_client {
    Some(req_fn) => req_fn(meth, params)
    None =>
      raise McpProtocolError::internal_error(
        "Client RPC '\{meth}' requires a bidirectional transport",
      )
  }
}

///|
/// Request filesystem / workspace roots from the MCP client (`roots/list`).
pub async fn McpRequestContext::list_roots(
  self : McpRequestContext,
) -> Array[McpRoot] raise McpProtocolError {
  let result = self.send_client_request("roots/list")
  parse_roots_result(result)
}

///|
/// Request LLM completion from the MCP client (`sampling/createMessage`).
pub async fn McpRequestContext::create_message(
  self : McpRequestContext,
  params : CreateMessageParams,
) -> CreateMessageResult raise McpProtocolError {
  let result = self.send_client_request(
    "sampling/createMessage",
    params=params.to_json(),
  )
  parse_create_message_result(result)
}

///|
/// Request structured user input via client form UI (`elicitation/create` mode="form").
pub async fn McpRequestContext::elicit_form(
  self : McpRequestContext,
  params : ElicitFormParams,
) -> ElicitResult raise McpProtocolError {
  let result = self.send_client_request(
    "elicitation/create",
    params=params.to_json(),
  )
  parse_elicit_result(result)
}

///|
/// Request out-of-band URL confirmation via client (`elicitation/create` mode="url").
pub async fn McpRequestContext::elicit_url(
  self : McpRequestContext,
  params : ElicitUrlParams,
) -> ElicitResult raise McpProtocolError {
  let result = self.send_client_request(
    "elicitation/create",
    params=params.to_json(),
  )
  parse_elicit_result(result)
}
