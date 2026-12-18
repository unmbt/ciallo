///|
/// Handles a single MCP JSON-RPC 2.0 message across both MCP `2025-11-25` and
/// `2026-07-28` eras, returning `None` for notifications.
pub async fn McpServer::handle_jsonrpc(
  self : McpServer,
  message : Json,
  env~ : @runtime.Env = @runtime.Env::Env(),
  exec_ctx~ : @runtime.ExecutionContext = @runtime.ExecutionContext::ExecutionContext(),
  headers~ : @http.Headers = @http.Headers::Headers(),
  transport~ : McpTransport = McpTransport::StreamableHttp,
  on_notification? : (Json) -> Unit,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
  session? : McpSessionState,
) -> Json? {
  let detailed = self.handle_jsonrpc_detailed(
    message,
    env~,
    exec_ctx~,
    headers~,
    transport~,
    on_notification?,
    request_client?,
    session?,
  )
  detailed.response
}

///|
/// Dispatches a single MCP JSON-RPC 2.0 message and returns the JSON-RPC response,
/// spec-mandated HTTP status code, resolved protocol version, and protocol era.
pub async fn McpServer::handle_jsonrpc_detailed(
  self : McpServer,
  message : Json,
  env~ : @runtime.Env = @runtime.Env::Env(),
  exec_ctx~ : @runtime.ExecutionContext = @runtime.ExecutionContext::ExecutionContext(),
  headers~ : @http.Headers = @http.Headers::Headers(),
  transport~ : McpTransport = McpTransport::StreamableHttp,
  era_override? : (McpEra, String),
  on_notification? : (Json) -> Unit,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
  session? : McpSessionState,
) -> McpDispatchResult {
  let current_negotiated_ver = match session {
    Some(s) => s.negotiated_version
    None => self.negotiated_version
  }
  let obj = match message {
    Object(m) => m
    _ =>
      return {
        response: Some(
          jsonrpc_err(Json::null(), err_invalid_request, "Invalid Request"),
        ),
        http_status: 400,
        http_headers: [],
        protocol_version: current_negotiated_ver,
        era: McpEra::Legacy,
      }
  }
  let meth = match obj.get("method") {
    Some(String(s)) => s
    _ =>
      return {
        response: Some(
          jsonrpc_err(Json::null(), err_invalid_request, "Missing method"),
        ),
        http_status: 400,
        http_headers: [],
        protocol_version: current_negotiated_ver,
        era: McpEra::Legacy,
      }
  }
  let id_opt = obj.get("id")
  let params_opt : Map[String, Json]? = match obj.get("params") {
    Some(Object(p)) => Some(p)
    Some(Null) | None => None
    Some(_) =>
      return {
        response: Some(
          jsonrpc_err(
            id_opt.unwrap_or(Json::null()),
            err_invalid_params,
            "Invalid params: params must be an object",
          ),
        ),
        http_status: 400,
        http_headers: [],
        protocol_version: current_negotiated_ver,
        era: match era_override {
          Some((e, _)) => e
          None => McpEra::Legacy
        },
      }
  }
  let params_meta_opt = extract_params_meta(params_opt)
  let meta_opt = params_meta_opt

  // Notifications have no `id`
  if id_opt is None {
    let (notif_era, notif_ver) = match era_override {
      Some(pair) => pair
      None =>
        match envelope_claim_version(params_opt) {
          Some(v) if is_supported_modern_version(v) => (McpEra::Modern, v)
          _ =>
            match headers.get("mcp-protocol-version") {
              Some(hv) if is_supported_legacy_version(hv) =>
                (McpEra::Legacy, hv)
              _ => (McpEra::Legacy, current_negotiated_ver)
            }
        }
    }
    if notif_era == McpEra::Legacy && meth == "notifications/initialized" {
      match self.on_initialized_cb {
        Some(cb) => cb()
        None => ()
      }
    }
    return {
      response: None,
      http_status: 202,
      http_headers: [],
      protocol_version: notif_ver,
      era: notif_era,
    }
  }

  let id = match id_opt {
    Some(v) => v
    None => Json::null()
  }

  // Resolve per-request `(era, effective_version)` without mutating shared server state on HTTP
  let (era, effective_version) : (McpEra, String) = match era_override {
    Some((McpEra::Modern, fallback_modern_ver)) =>
      if has_envelope_claim(params_opt) {
        let pmeta = params_meta_opt.unwrap_or(Map([]))
        match validate_envelope_meta(pmeta) {
          Some((bad_key, prob)) =>
            return {
              response: Some(
                jsonrpc_err(
                  id,
                  err_invalid_params,
                  "Invalid params: _meta['\{bad_key}'] \{prob}",
                ),
              ),
              http_status: 400,
              http_headers: [],
              protocol_version: fallback_modern_ver,
              era: McpEra::Modern,
            }
          None => ()
        }
        let claimed = envelope_claim_version(params_opt).unwrap_or("")
        if !is_supported_modern_version(claimed) {
          return {
            response: Some(
              jsonrpc_from_protocol_error(
                id,
                McpProtocolError::unsupported_protocol_version_list(
                  requested=claimed,
                  supported=modern_protocol_versions,
                ),
              ),
            ),
            http_status: 400,
            http_headers: [],
            protocol_version: fallback_modern_ver,
            era: McpEra::Modern,
          }
        }
        (McpEra::Modern, claimed)
      } else if meth == "initialize" {
        let req_ver : String? = match params_opt {
          Some(p) =>
            match p.get("protocolVersion") {
              Some(String(v)) => Some(v)
              _ => None
            }
          None => None
        }
        return {
          response: Some(
            jsonrpc_from_protocol_error(
              id,
              McpProtocolError::unsupported_protocol_version_list(
                requested?=req_ver,
                supported=modern_protocol_versions,
              ),
            ),
          ),
          http_status: 400,
          http_headers: [],
          protocol_version: fallback_modern_ver,
          era: McpEra::Modern,
        }
      } else {
        return {
          response: Some(
            jsonrpc_err(
              id,
              err_invalid_params,
              "Invalid params: missing required 2026-07-28 _meta envelope ('\{meta_key_protocol_version}' and '\{meta_key_client_capabilities}')",
            ),
          ),
          http_status: 400,
          http_headers: [],
          protocol_version: fallback_modern_ver,
          era: McpEra::Modern,
        }
      }
    Some((McpEra::Legacy | McpEra::.., legacy_ver)) =>
      (McpEra::Legacy, legacy_ver)
    None =>
      if has_envelope_claim(params_opt) {
        let pmeta = params_meta_opt.unwrap_or(Map([]))
        match validate_envelope_meta(pmeta) {
          Some((bad_key, prob)) =>
            return {
              response: Some(
                jsonrpc_err(
                  id,
                  err_invalid_params,
                  "Invalid params: _meta['\{bad_key}'] \{prob}",
                ),
              ),
              http_status: 400,
              http_headers: [],
              protocol_version: modern_protocol_versions[0],
              era: McpEra::Modern,
            }
          None => ()
        }
        let claimed = envelope_claim_version(params_opt).unwrap_or("")
        if !is_supported_modern_version(claimed) {
          return {
            response: Some(
              jsonrpc_from_protocol_error(
                id,
                McpProtocolError::unsupported_protocol_version_list(
                  requested=claimed,
                  supported=modern_protocol_versions,
                ),
              ),
            ),
            http_status: 400,
            http_headers: [],
            protocol_version: modern_protocol_versions[0],
            era: McpEra::Modern,
          }
        }
        (McpEra::Modern, claimed)
      } else if meth == "server/discover" {
        (McpEra::Modern, modern_protocol_versions[0])
      } else {
        match headers.get("mcp-protocol-version") {
          Some(hv) if is_supported_legacy_version(hv) => (McpEra::Legacy, hv)
          _ => (McpEra::Legacy, current_negotiated_ver)
        }
      }
  }

  // Enforce the exact 10-method registry on the modern (2026-07-28) era
  if era == McpEra::Modern && !is_rev2026_request_method(meth) {
    return {
      response: Some(
        jsonrpc_err(id, err_method_not_found, "Method not found: \{meth}"),
      ),
      http_status: 404,
      http_headers: [],
      protocol_version: effective_version,
      era,
    }
  }

  let extra_http_headers : Array[(String, String)] = []
  let (raw_resp, http_status, cache_hint_opt) = self.dispatch_request_method(
    id,
    meth,
    params_opt,
    meta_opt,
    era,
    effective_version,
    era_override is None,
    env~,
    exec_ctx~,
    headers~,
    transport~,
    extra_http_headers~,
    on_notification?,
    request_client?,
    session?,
  )
  let encoded = encode_modern_result(
    meth,
    raw_resp,
    self.server_info,
    era == McpEra::Modern,
    cache_hint?=cache_hint_opt,
  )
  {
    response: encoded,
    http_status,
    http_headers: extra_http_headers,
    protocol_version: effective_version,
    era,
  }
}

///|
async fn McpServer::dispatch_request_method(
  self : McpServer,
  id : Json,
  meth : String,
  params_opt : Map[String, Json]?,
  meta_opt : Map[String, Json]?,
  era : McpEra,
  effective_version : String,
  allow_state_negotiation : Bool,
  env~ : @runtime.Env,
  exec_ctx~ : @runtime.ExecutionContext,
  headers~ : @http.Headers,
  transport~ : McpTransport,
  extra_http_headers~ : Array[(String, String)],
  on_notification? : (Json) -> Unit,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
  session? : McpSessionState,
) -> (Json?, Int32, CacheHint?) {
  let progress_token : Json? = match meta_opt {
    Some(m) =>
      match m.get("progressToken") {
        Some(String(_) as pt) | Some(Number(_, ..) as pt) => Some(pt)
        _ => None
      }
    None => None
  }
  let client_info : Json? = match meta_opt {
    Some(m) => m.get(meta_key_client_info)
    None => None
  }
  let client_capabilities : Json? = match meta_opt {
    Some(m) => m.get(meta_key_client_capabilities)
    None => None
  }
  let request_log_level : McpLogLevel? = match meta_opt {
    Some(m) =>
      match m.get(meta_key_log_level) {
        Some(String(lvl)) => McpLogLevel::parse(lvl)
        _ => None
      }
    None => None
  }
  let is_modern = era == McpEra::Modern
  // Only Modern (2026-07-28+) requests may carry MRTR `inputResponses` / `requestState`;
  // reject malformed types on Modern and ignore forged fields on Legacy.
  let input_responses : Map[String, Json]? = if is_modern {
    match params_opt {
      Some(p) =>
        match p.get("inputResponses") {
          Some(Object(ir)) => {
            let clean : Map[String, Json] = Map([])
            ir.each((k, v) => {
              match v {
                Object(_) => clean[k] = v
                _ => ()
              }
            })
            Some(clean)
          }
          Some(Null) | None => None
          Some(_) =>
            return (
              Some(
                jsonrpc_err(
                  id, err_invalid_params, "Invalid params: inputResponses must be an object",
                ),
              ),
              200,
              None,
            )
        }
      None => None
    }
  } else {
    None
  }
  let request_state : String? = if is_modern {
    match params_opt {
      Some(p) =>
        match p.get("requestState") {
          Some(String(rs)) => Some(rs)
          Some(Null) | None => None
          Some(_) =>
            return (
              Some(
                jsonrpc_err(
                  id,
                  err_invalid_params,
                  "Invalid or expired requestState",
                  data=Json::object(
                    Map([("reason", Json::string("invalid_request_state"))]),
                  ),
                ),
              ),
              200,
              None,
            )
        }
      None => None
    }
  } else {
    None
  }
  let effective_headers = headers.clone()
  match meta_opt {
    Some(m) => {
      if !effective_headers.has("traceparent") {
        match m.get("traceparent") {
          Some(String(tp)) => effective_headers.set("traceparent", tp)
          _ => ()
        }
      }
      if !effective_headers.has("tracestate") {
        match m.get(meta_key_tracestate) {
          Some(String(ts)) => effective_headers.set("tracestate", ts)
          _ => ()
        }
      }
      if !effective_headers.has("baggage") {
        match m.get(meta_key_baggage) {
          Some(String(bg)) => effective_headers.set("baggage", bg)
          _ => ()
        }
      }
    }
    None => ()
  }
  let bound_env = env.with_binding(mcp_transport_key, transport)
  let effective_sink : ((Json) -> Unit)? = match on_notification {
    Some(s) => Some(s)
    None =>
      match session {
        Some(sess) => sess.notification_sink
        None => self.notification_sink
      }
  }
  let req_ctx : McpRequestContext = {
    env: bound_env,
    exec_ctx,
    headers: effective_headers,
    transport,
    progress_token,
    meta: meta_opt,
    protocol_version: effective_version,
    era,
    client_info,
    client_capabilities,
    input_responses,
    request_state,
    request_log_level,
    on_notification: effective_sink,
    request_client,
    get_min_log_level: () => {
      match session {
        Some(sess) => sess.min_log_level
        None => self.min_log_level
      }
    },
  }
  let op_hint = self.cache_hints.get(meth)
  let max_input_rounds = 10

  // Verify echoed `params.requestState` if a verifier is configured (MRTR security MUST)
  if meth == "tools/call" || meth == "resources/read" || meth == "prompts/get" {
    match (request_state, self.request_state_verifier) {
      (Some(st), Some(verify_fn)) =>
        if !verify_fn(st, req_ctx) {
          return (
            Some(
              jsonrpc_err(
                id, err_invalid_params, "Invalid requestState: verification failed",
              ),
            ),
            200,
            None,
          )
        }
      _ => ()
    }
  }

  match meth {
    "initialize" => {
      let requested_ver : String? = match params_opt {
        Some(p) =>
          match p.get("protocolVersion") {
            Some(String(v)) => Some(v)
            _ => None
          }
        None => None
      }
      let chosen = negotiate_protocol_version(
        self.protocol_version,
        requested_ver,
      )
      if allow_state_negotiation {
        match session {
          Some(sess) => sess.negotiated_version = chosen
          None => self.negotiated_version = chosen
        }
      }
      let res : Map[String, Json] = Map([
        ("protocolVersion", Json::string(chosen)),
        ("capabilities", self.build_capabilities()),
        ("serverInfo", self.server_info.to_json()),
      ])
      match self.instructions {
        Some(instr) => res["instructions"] = Json::string(instr)
        None => ()
      }
      (Some(jsonrpc_ok(id, Json::object(res))), 200, None)
    }
    "server/discover" => {
      if !is_modern {
        return (
          Some(
            jsonrpc_err(id, err_method_not_found, "Method not found: \{meth}"),
          ),
          200,
          None,
        )
      }
      // Exact MCP 2026-07-28 PR #3002 `DiscoverResult` shape:
      // `supportedVersions`, `capabilities`, `instructions?`
      // (`resultType`, `ttlMs`, `cacheScope`, and `_meta["io.modelcontextprotocol/serverInfo"]`
      //  are stamped by `encode_modern_result`).
      let res : Map[String, Json] = Map([
        ("supportedVersions", modern_supported_versions_json()),
        ("capabilities", self.build_capabilities()),
      ])
      match self.instructions {
        Some(instr) => res["instructions"] = Json::string(instr)
        None => ()
      }
      (Some(jsonrpc_ok(id, Json::object(res))), 200, op_hint)
    }
    "ping" => (Some(jsonrpc_ok(id, Json::object(Map([])))), 200, None)
    "tools/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return (Some(jsonrpc_from_protocol_error(id, err)), 200, None)
      }
      let all_tools = self.collect_all_tools_json(is_modern~)
      let (page, next_cursor) = paginate_json_array(
        all_tools,
        offset,
        self.page_size,
      )
      let res : Map[String, Json] = Map([("tools", Json::array(page))])
      match next_cursor {
        Some(c) => res["nextCursor"] = Json::string(c)
        None => ()
      }
      (Some(jsonrpc_ok(id, Json::object(res))), 200, op_hint)
    }
    "tools/call" =>
      self.dispatch_tools_call(
        id,
        params_opt,
        is_modern,
        bound_env~,
        exec_ctx~,
        effective_headers~,
        extra_http_headers~,
        client_capabilities~,
        request_client?,
        req_ctx~,
        max_input_rounds~,
      )
    "resources/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return (Some(jsonrpc_from_protocol_error(id, err)), 200, None)
      }
      let all_resources = self.collect_all_resources_json(req_ctx) catch {
        err =>
          return (
            Some(
              jsonrpc_err(
                id,
                err_internal_error,
                "Failed to list resources: \{Repr(err)}",
              ),
            ),
            200,
            None,
          )
      }
      let (page, next_cursor) = paginate_json_array(
        all_resources,
        offset,
        self.page_size,
      )
      let res : Map[String, Json] = Map([("resources", Json::array(page))])
      match next_cursor {
        Some(c) => res["nextCursor"] = Json::string(c)
        None => ()
      }
      (Some(jsonrpc_ok(id, Json::object(res))), 200, op_hint)
    }
    "resources/templates/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return (Some(jsonrpc_from_protocol_error(id, err)), 200, None)
      }
      let all_templates = self.collect_all_templates_json()
      let (page, next_cursor) = paginate_json_array(
        all_templates,
        offset,
        self.page_size,
      )
      let res : Map[String, Json] = Map([
        ("resourceTemplates", Json::array(page)),
      ])
      match next_cursor {
        Some(c) => res["nextCursor"] = Json::string(c)
        None => ()
      }
      (Some(jsonrpc_ok(id, Json::object(res))), 200, op_hint)
    }
    "resources/read" =>
      self.dispatch_resources_read(
        id,
        params_opt,
        is_modern,
        exec_ctx~,
        client_capabilities~,
        request_client?,
        req_ctx~,
        op_hint~,
        max_input_rounds~,
      )
    "resources/subscribe" => {
      if !self.subscriptions_enabled {
        return (
          Some(
            jsonrpc_err(
              id, err_method_not_found, "Resource subscriptions are not enabled",
            ),
          ),
          200,
          None,
        )
      }
      let uri = match params_opt {
        Some(p) =>
          match p.get("uri") {
            Some(String(u)) if !u.is_empty() => u
            _ =>
              return (
                Some(
                  jsonrpc_err(
                    id, err_invalid_params, "resources/subscribe requires uri",
                  ),
                ),
                200,
                None,
              )
          }
        None =>
          return (
            Some(
              jsonrpc_err(
                id, err_invalid_params, "resources/subscribe requires params",
              ),
            ),
            200,
            None,
          )
      }
      match session {
        Some(sess) => sess.subscribed_uris[uri] = true
        None => self.subscribed_uris[uri] = true
      }
      (Some(jsonrpc_ok(id, Json::object(Map([])))), 200, None)
    }
    "resources/unsubscribe" => {
      if !self.subscriptions_enabled {
        return (
          Some(
            jsonrpc_err(
              id, err_method_not_found, "Resource subscriptions are not enabled",
            ),
          ),
          200,
          None,
        )
      }
      let uri = match params_opt {
        Some(p) =>
          match p.get("uri") {
            Some(String(u)) if !u.is_empty() => u
            _ =>
              return (
                Some(
                  jsonrpc_err(
                    id, err_invalid_params, "resources/unsubscribe requires uri",
                  ),
                ),
                200,
                None,
              )
          }
        None =>
          return (
            Some(
              jsonrpc_err(
                id, err_invalid_params, "resources/unsubscribe requires params",
              ),
            ),
            200,
            None,
          )
      }
      match session {
        Some(sess) => sess.subscribed_uris.remove(uri)
        None => self.subscribed_uris.remove(uri)
      }
      (Some(jsonrpc_ok(id, Json::object(Map([])))), 200, None)
    }
    "prompts/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return (Some(jsonrpc_from_protocol_error(id, err)), 200, None)
      }
      let all_prompts = self.collect_all_prompts_json()
      let (page, next_cursor) = paginate_json_array(
        all_prompts,
        offset,
        self.page_size,
      )
      let res : Map[String, Json] = Map([("prompts", Json::array(page))])
      match next_cursor {
        Some(c) => res["nextCursor"] = Json::string(c)
        None => ()
      }
      (Some(jsonrpc_ok(id, Json::object(res))), 200, op_hint)
    }
    "prompts/get" =>
      self.dispatch_prompts_get(
        id,
        params_opt,
        is_modern,
        exec_ctx~,
        client_capabilities~,
        request_client?,
        req_ctx~,
        max_input_rounds~,
      )
    "completion/complete" => self.dispatch_completion_complete(id, params_opt)
    "logging/setLevel" => {
      if !self.logging_enabled {
        return (
          Some(
            jsonrpc_err(
              id, err_method_not_found, "Logging capability is not enabled",
            ),
          ),
          200,
          None,
        )
      }
      let lvl_str = match params_opt {
        Some(p) =>
          match p.get("level") {
            Some(String(s)) => s
            _ =>
              return (
                Some(
                  jsonrpc_err(
                    id, err_invalid_params, "logging/setLevel requires level string",
                  ),
                ),
                200,
                None,
              )
          }
        None =>
          return (
            Some(
              jsonrpc_err(
                id, err_invalid_params, "logging/setLevel requires params",
              ),
            ),
            200,
            None,
          )
      }
      match McpLogLevel::parse(lvl_str) {
        Some(level) => {
          match session {
            Some(sess) => sess.min_log_level = level
            None => self.min_log_level = level
          }
          (Some(jsonrpc_ok(id, Json::object(Map([])))), 200, None)
        }
        None =>
          (
            Some(
              jsonrpc_err(
                id,
                err_invalid_params,
                "Invalid RFC-5424 log level: \{lvl_str}",
              ),
            ),
            200,
            None,
          )
      }
    }
    "subscriptions/listen" =>
      if !is_modern {
        (
          Some(
            jsonrpc_err(id, err_method_not_found, "Method not found: \{meth}"),
          ),
          200,
          None,
        )
      } else {
        // Direct `handle_jsonrpc` calls without a streaming transport cannot open a persistent subscription stream.
        // Streamable HTTP (`mount_http`) and Stdio (`serve_io`) intercept `subscriptions/listen` before reaching here.
        (
          Some(
            jsonrpc_err(
              id, err_internal_error, "subscriptions/listen requires a streaming transport (mount_http or serve_io)",
            ),
          ),
          200,
          None,
        )
      }
    _ =>
      (
        Some(jsonrpc_err(id, err_method_not_found, "Method not found: \{meth}")),
        if is_modern {
          404
        } else {
          200
        },
        None,
      )
  }
}
