///|
fn jsonrpc_ok(id : Json, result : Json) -> Json {
  Json::object(
    Map([("jsonrpc", Json::string("2.0")), ("id", id), ("result", result)]),
  )
}

///|
fn jsonrpc_err(id : Json, code : Int32, message : String, data? : Json) -> Json {
  let err_obj : Map[String, Json] = Map([
    ("code", Json::number(code.to_double())),
    ("message", Json::string(message)),
  ])
  match data {
    Some(d) => err_obj["data"] = d
    None => ()
  }
  Json::object(
    Map([
      ("jsonrpc", Json::string("2.0")),
      ("id", id),
      ("error", Json::object(err_obj)),
    ]),
  )
}

///|
fn jsonrpc_from_protocol_error(id : Json, err : McpProtocolError) -> Json {
  match err {
    ProtocolError(code~, message~, data~) => {
      // Per 2026-07-28 spec (enums.ts): map legacy -32002 ResourceNotFound to -32602 at the encode seam
      let wire_code = if code == err_resource_not_found {
        err_invalid_params
      } else {
        code
      }
      jsonrpc_err(id, wire_code, message, data?)
    }
    McpProtocolError::.. =>
      jsonrpc_err(id, err_internal_error, "Protocol error")
  }
}

///|
fn parse_cursor(
  params_opt : Map[String, Json]?,
) -> Int32 raise McpProtocolError {
  match params_opt {
    Some(p) =>
      match p.get("cursor") {
        Some(String(c)) => {
          if c.is_empty() {
            raise McpProtocolError::invalid_params("Invalid pagination cursor")
          }
          let raw = @base64.decode(c) catch {
            _ =>
              raise McpProtocolError::invalid_params(
                "Invalid pagination cursor",
              )
          }
          let txt = @utf8.decode(raw) catch {
            _ =>
              raise McpProtocolError::invalid_params(
                "Invalid pagination cursor",
              )
          }
          let mut n : Int32 = 0
          if txt.is_empty() {
            raise McpProtocolError::invalid_params("Invalid pagination cursor")
          }
          for ch in txt {
            if ch < '0' || ch > '9' {
              raise McpProtocolError::invalid_params(
                "Invalid pagination cursor",
              )
            }
            let digit = ch.to_int() - '0'.to_int()
            if n > 214748364 || (n == 214748364 && digit > 7) {
              raise McpProtocolError::invalid_params(
                "Invalid pagination cursor",
              )
            }
            n = n * 10 + digit
          }
          n
        }
        Some(Null) | None => 0
        _ => raise McpProtocolError::invalid_params("cursor must be a string")
      }
    None => 0
  }
}

///|
fn encode_cursor(offset : Int32) -> String {
  @base64.encode(@utf8.encode(offset.to_string()))
}

///|
fn paginate_json_array(
  items : Array[Json],
  offset : Int32,
  page_size : Int32,
) -> (Array[Json], String?) {
  let total = items.length()
  if offset < 0 || offset >= total {
    return ([], None)
  }
  let safe_page_size = if page_size > 0 { page_size } else { 1 }
  let end = if total - offset > safe_page_size {
    offset + safe_page_size
  } else {
    total
  }
  let page : Array[Json] = []
  for i = offset; i < end; i = i + 1 {
    page.push(items[i])
  }
  let next_cursor = if end < total { Some(encode_cursor(end)) } else { None }
  (page, next_cursor)
}

///|
fn McpServer::has_any_completers(self : McpServer) -> Bool {
  for p in self.prompts {
    if p.enabled && !p.completers.is_empty() {
      return true
    }
  }
  for t in self.resource_templates {
    if t.enabled && !t.completers.is_empty() {
      return true
    }
  }
  false
}

///|
fn McpServer::build_capabilities(self : McpServer) -> Json {
  let caps : Map[String, Json] = Map([])
  // Tools capability: advertise whenever app or custom tools exist (or always when app is attached)
  let has_tools = !self.tools.is_empty() ||
    !self.custom_tools.is_empty() ||
    self.app_opt is Some(_)
  if has_tools {
    caps["tools"] = Json::object(Map([("listChanged", Json::boolean(true))]))
  }
  // Resources capability
  let has_resources = !self.resources.is_empty() ||
    !self.resource_templates.is_empty() ||
    self.subscriptions_enabled
  if has_resources {
    let rcap : Map[String, Json] = Map([("listChanged", Json::boolean(true))])
    if self.subscriptions_enabled {
      rcap["subscribe"] = Json::boolean(true)
    }
    caps["resources"] = Json::object(rcap)
  }
  // Prompts capability
  if !self.prompts.is_empty() {
    caps["prompts"] = Json::object(Map([("listChanged", Json::boolean(true))]))
  }
  // Completions capability
  if self.has_any_completers() {
    caps["completions"] = Json::object(Map([]))
  }
  // Logging capability
  if self.logging_enabled {
    caps["logging"] = Json::object(Map([]))
  }
  // Experimental capabilities
  if !self.experimental_capabilities.is_empty() {
    caps["experimental"] = Json::object(self.experimental_capabilities)
  }
  // Extensions capabilities
  if !self.extension_capabilities.is_empty() {
    caps["extensions"] = Json::object(self.extension_capabilities)
  }
  Json::object(caps)
}

///|
fn McpServer::collect_all_tools_json(
  self : McpServer,
  is_modern~ : Bool = true,
) -> Array[Json] {
  if is_modern {
    match self.cached_modern_tools_json {
      Some(cached) => return cached
      None => ()
    }
  } else {
    match self.cached_legacy_tools_json {
      Some(cached) => return cached
      None => ()
    }
  }
  let out : Array[Json] = []
  let seen : Map[String, Bool] = Map([])
  // Custom tools take precedence if name overlaps
  for ct in self.custom_tools {
    if ct.enabled && self.custom_tool_index.contains(ct.name) {
      seen[ct.name] = true
      out.push(ct.to_mcp_json(is_modern~))
    }
  }
  for t in self.tools {
    if !seen.contains(t.name) &&
      self.tool_index.contains(t.name) &&
      self.app_tool_enabled.get(t.name).unwrap_or(true) {
      let tj = t.to_mcp_json()
      if is_modern {
        out.push(tj)
      } else {
        match tj {
          Object(m) =>
            match m.get("outputSchema") {
              Some(os) => {
                let copy : Map[String, Json] = Map([])
                m.each((k, v) => copy[k] = v)
                copy["outputSchema"] = wrap_output_schema_for_legacy(os)
                out.push(Json::object(copy))
              }
              None => out.push(tj)
            }
          _ => out.push(tj)
        }
      }
    }
  }
  if is_modern {
    self.cached_modern_tools_json = Some(out)
  } else {
    self.cached_legacy_tools_json = Some(out)
  }
  out
}

///|
async fn McpServer::collect_all_resources_json(
  self : McpServer,
  req_ctx : McpRequestContext,
) -> Array[Json] {
  let out : Array[Json] = []
  let seen : Map[String, Bool] = Map([])
  for r in self.resources {
    if r.enabled && self.resource_index.contains(r.info.uri) {
      seen[r.info.uri] = true
      out.push(r.info.to_json())
    }
  }
  for tmpl in self.resource_templates {
    if tmpl.enabled && self.template_index.contains(tmpl.info.uri_template) {
      match tmpl.list_callback {
        Some(list_fn) => {
          let dynamic_items = list_fn(req_ctx)
          for item in dynamic_items {
            if !seen.contains(item.uri) {
              seen[item.uri] = true
              out.push(item.to_json())
            }
          }
        }
        None => ()
      }
    }
  }
  out
}

///|
fn McpServer::collect_all_templates_json(self : McpServer) -> Array[Json] {
  let out : Array[Json] = []
  for tmpl in self.resource_templates {
    if tmpl.enabled && self.template_index.contains(tmpl.info.uri_template) {
      out.push(tmpl.info.to_json())
    }
  }
  out
}

///|
fn McpServer::collect_all_prompts_json(self : McpServer) -> Array[Json] {
  let out : Array[Json] = []
  for p in self.prompts {
    if p.enabled && self.prompt_index.contains(p.name) {
      out.push(p.to_json())
    }
  }
  out
}

///|
fn build_request_for_tool(
  tool : McpTool,
  args : Map[String, Json],
  base_headers : @http.Headers,
) -> @http.Request raise @url.UrlError {
  // 1. Interpolate path parameters
  let path_segs : Array[String] = []
  for seg in tool.path.split("/") {
    let s = seg.to_owned()
    if s.has_prefix(":") && s.length() > 1 {
      let key = s[1:].to_owned()
      let val = match args.get(key) {
        Some(v) => @url.percent_encode(json_scalar_to_string(v))
        None => ""
      }
      path_segs.push(val)
    } else if s.has_prefix("*") && s.length() > 1 {
      let key = s[1:].to_owned()
      let val = match args.get(key) {
        Some(v) => {
          let raw_wild = json_scalar_to_string(v)
          let enc_parts : Array[String] = []
          for part in raw_wild.split("/") {
            enc_parts.push(@url.percent_encode(part.to_owned()))
          }
          enc_parts.join("/")
        }
        None => ""
      }
      path_segs.push(val)
    } else {
      path_segs.push(s)
    }
  }
  let resolved_path = path_segs.join("/")

  // 2. Build query string
  let q_parts : Array[String] = []
  for qk in tool.query_names {
    match args.get(qk) {
      Some(Array(items)) =>
        for item in items {
          q_parts.push(
            "\{@url.encode_query_component(qk)}=\{@url.encode_query_component(json_scalar_to_string(item))}",
          )
        }
      Some(v) =>
        if !(v is Null) {
          q_parts.push(
            "\{@url.encode_query_component(qk)}=\{@url.encode_query_component(json_scalar_to_string(v))}",
          )
        }
      None => ()
    }
  }
  let url_str = if q_parts.is_empty() {
    "http://mcp.local\{resolved_path}"
  } else {
    "http://mcp.local\{resolved_path}?\{q_parts.join("&")}"
  }

  // 3. Build JSON body (strip outer `/mcp` HTTP transport headers to prevent leaking POST headers into inner routes)
  let clean_entries : Array[(String, String)] = []
  for pair in base_headers.entries() {
    let lk = pair.0.to_lower()
    if lk == "content-length" ||
      lk == "content-type" ||
      lk == "transfer-encoding" ||
      lk == "host" ||
      lk == "accept" ||
      lk == "mcp-protocol-version" ||
      lk == "mcp-method" ||
      lk == "mcp-name" ||
      lk.has_prefix("mcp-param-") {
      continue
    }
    clean_entries.push((pair.0, pair.1))
  }
  let headers = @http.Headers::Headers(entries=clean_entries)
  let body : @http.Body = if tool.body_is_wrapped {
    match args.get(tool.body_wrapper_key) {
      Some(b) => {
        headers.set("content-type", "application/json")
        @http.Body::Text(b.stringify())
      }
      None => @http.Body::Empty
    }
  } else if !tool.body_fields.is_empty() {
    let body_obj : Map[String, Json] = Map([])
    for bf in tool.body_fields {
      match args.get(bf) {
        Some(v) => body_obj[bf] = v
        None => ()
      }
    }
    headers.set("content-type", "application/json")
    @http.Body::Text(Json::object(body_obj).stringify())
  } else {
    @http.Body::Empty
  }
  @http.Request::Request(meth=tool.meth, url=url_str, headers~, body~)
}

///|
async fn consume_streaming_response(
  resp : @http.Response,
  mime : String,
  max_bytes : Int64,
  req_ctx : McpRequestContext,
) -> CallToolResult {
  let is_error = resp.status >= 400
  let is_sse = mime == "text/event-stream"
  let sse_dec = @http.SseDecoder::SseDecoder()
  let ndjson_dec = @http.NdjsonDecoder::NdjsonDecoder()
  let items : Array[Json] = []
  let text_parts : Array[String] = []
  let mut progress_count = 0.0
  let mut total_bytes = 0L

  let process_chunk = (chunk : Bytes) => {
    total_bytes = total_bytes + chunk.length().to_int64()
    if total_bytes > max_bytes {
      return false
    }
    if is_sse {
      let events = sse_dec.feed(chunk)
      for ev in events {
        progress_count = progress_count + 1.0
        req_ctx.send_progress(progress_count, message=ev.data)
        text_parts.push(ev.data)
        let parsed_opt : Json? = Some(@json.parse(ev.data)) catch { _ => None }
        match parsed_opt {
          Some(j) => items.push(j)
          None => items.push(Json::string(ev.data))
        }
      }
    } else {
      let parsed_items = ndjson_dec.feed(chunk) catch { _ => [] }
      for item in parsed_items {
        progress_count = progress_count + 1.0
        let s = item.stringify()
        req_ctx.send_progress(progress_count, message=s)
        text_parts.push(s)
        items.push(item)
      }
    }
    true
  }

  let mut exceeded = false
  let mut stream_err : String? = None
  match resp.body {
    @http.Body::Stream(bs) =>
      while true {
        let next_res : Result[Bytes?, Error] = Ok((bs.next_chunk)()) catch {
          err => Err(err)
        }
        match next_res {
          Ok(Some(chunk)) =>
            if !process_chunk(chunk) {
              (bs.cancel)("max_response_bytes exceeded")
              exceeded = true
              break
            }
          Ok(None) => break
          Err(err) => {
            (bs.cancel)("stream error")
            stream_err = Some("\{Repr(err)}")
            break
          }
        }
      }
    @http.Body::Bytes(b) => if !process_chunk(b) { exceeded = true }
    @http.Body::Text(t) =>
      if !process_chunk(@utf8.encode(t)) {
        exceeded = true
      }
    @http.Body::Empty => ()
  }
  match stream_err {
    Some(msg) =>
      return CallToolResult::text(
        "Tool streaming response error: \{msg}",
        is_error=true,
      )
    None => ()
  }
  if exceeded {
    return CallToolResult::text(
      "Tool streaming response exceeded max_response_bytes (\{max_bytes})",
      is_error=true,
    )
  }
  if is_sse {
    for ev in sse_dec.finish() {
      progress_count = progress_count + 1.0
      req_ctx.send_progress(progress_count, message=ev.data)
      text_parts.push(ev.data)
      let parsed_opt : Json? = Some(@json.parse(ev.data)) catch { _ => None }
      match parsed_opt {
        Some(j) => items.push(j)
        None => items.push(Json::string(ev.data))
      }
    }
  } else {
    let tail = ndjson_dec.finish() catch { _ => [] }
    for item in tail {
      progress_count = progress_count + 1.0
      let s = item.stringify()
      req_ctx.send_progress(progress_count, message=s)
      text_parts.push(s)
      items.push(item)
    }
  }
  let joined_text = text_parts.join("\n")
  let structured = Json::object(Map([("events", Json::array(items))]))
  CallToolResult::CallToolResult(
    [ContentBlock::text(joined_text)],
    structured_content=structured,
    is_error~,
  )
}

///|
fn is_cacheable_modern_method(meth : String) -> Bool {
  match meth {
    "tools/list"
    | "prompts/list"
    | "resources/list"
    | "resources/templates/list"
    | "resources/read"
    | "server/discover" => true
    _ => false
  }
}

///|
fn modern_supported_versions_json() -> Json {
  Json::array(modern_protocol_versions.map(v => Json::string(v)))
}

///|
/// Applies the MCP 2026-07-28 outbound encode contract (matching official
/// `@modelcontextprotocol/core-internal` `wire/rev2026-07-28/encodeContract.ts`):
/// 1. `stampResultType`: ensures `resultType: "complete"` when absent.
/// 2. `fillCacheFields`: ensures `ttlMs` & `cacheScope` on the 6 cacheable operations
///    when `resultType == "complete"` (NEVER stamped on `input_required`).
/// 3. `stampServerInfoMeta`: ensures `_meta["io.modelcontextprotocol/serverInfo"]`
///    is stamped on every modern result.
fn encode_modern_result(
  meth : String,
  resp : Json?,
  server_info : McpImplementation,
  is_modern : Bool,
  cache_hint? : CacheHint,
) -> Json? {
  if !is_modern {
    return resp
  }
  match resp {
    Some(Object(root)) =>
      match root.get("result") {
        Some(Object(res_obj)) => {
          let new_res : Map[String, Json] = Map([])
          res_obj.each((k, v) => new_res[k] = v)
          // Step 1: stampResultType
          if !new_res.contains("resultType") {
            new_res["resultType"] = Json::string("complete")
          }
          // Step 2: fillCacheFields (SEP-2549) — ONLY when resultType == "complete"
          if new_res.get("resultType") == Some(Json::string("complete")) &&
            is_cacheable_modern_method(meth) {
            let hint = cache_hint.unwrap_or(CacheHint::CacheHint())
            if !new_res.contains("ttlMs") {
              new_res["ttlMs"] = Json::number(hint.ttl_ms.to_double())
            }
            if !new_res.contains("cacheScope") {
              new_res["cacheScope"] = Json::string(hint.cache_scope.as_str())
            }
          }
          // Step 3: stampServerInfoMeta (spec PR #3002)
          let meta_map : Map[String, Json] = match new_res.get("_meta") {
            Some(Object(existing_meta)) => {
              let copy : Map[String, Json] = Map([])
              existing_meta.each((k, v) => copy[k] = v)
              copy
            }
            None => Map([])
            Some(_) => {
              let new_root : Map[String, Json] = Map([])
              root.each((k, v) => new_root[k] = v)
              new_root["result"] = Json::object(new_res)
              return Some(Json::object(new_root))
            }
          }
          if !meta_map.contains(meta_key_server_info) {
            meta_map[meta_key_server_info] = server_info.to_json()
          }
          new_res["_meta"] = Json::object(meta_map)
          let new_root : Map[String, Json] = Map([])
          root.each((k, v) => new_root[k] = v)
          new_root["result"] = Json::object(new_res)
          Some(Json::object(new_root))
        }
        _ => resp
      }
    _ => resp
  }
}

///|
/// Negotiates protocol version on the legacy `initialize` handshake.
/// Strictly consults `supported_protocol_versions` (legacy revisions only);
/// `2026-07-28+` revisions are negotiated exclusively via `server/discover` / per-request `_meta`.
fn negotiate_protocol_version(
  server_default : String,
  requested_opt : String?,
) -> String {
  match requested_opt {
    Some(req_v) => {
      for v in supported_protocol_versions {
        if v == req_v {
          return req_v
        }
      }
      server_default
    }
    None => server_default
  }
}

///|
/// Detailed outcome of dispatching a single MCP JSON-RPC message.
pub struct McpDispatchResult {
  response : Json?
  http_status : Int32
  http_headers : Array[(String, String)]
  protocol_version : String
  era : McpEra
}

///|
/// Builds a 2026-07-28 `resultType: "input_required"` response (or `-32021` / `-32603` error).
fn build_modern_input_required_response(
  id : Json,
  input_requests : Map[String, InputRequest]?,
  request_state : String?,
  meta : Map[String, Json]?,
  client_capabilities : Json?,
) -> (Json, Int32) {
  let has_reqs = match input_requests {
    Some(reqs) => !reqs.is_empty()
    None => false
  }
  if !has_reqs && request_state is None {
    return (
      jsonrpc_err(
        id, err_internal_error, "input_required requires at least one embedded inputRequest or requestState",
      ),
      200,
    )
  }
  match input_requests {
    Some(reqs) if !reqs.is_empty() =>
      match missing_capabilities_for_input_requests(reqs, client_capabilities) {
        Some(missing) =>
          return (
            jsonrpc_from_protocol_error(
              id,
              McpProtocolError::missing_required_client_capability(missing),
            ),
            400,
          )
        None => ()
      }
    _ => ()
  }
  let res : Map[String, Json] = Map([
    ("resultType", Json::string("input_required")),
  ])
  match input_requests {
    Some(reqs) if !reqs.is_empty() => {
      let serialized : Map[String, Json] = Map([])
      reqs.each((k, v) => serialized[k] = v.to_json())
      res["inputRequests"] = Json::object(serialized)
    }
    _ => ()
  }
  match request_state {
    Some(st) => res["requestState"] = Json::string(st)
    None => ()
  }
  match meta {
    Some(m) => res["_meta"] = Json::object(m)
    None => ()
  }
  (jsonrpc_ok(id, Json::object(res)), 200)
}

///|
/// Executes embedded `InputRequest`s over a legacy bidirectional `request_client` transport
/// so handlers using `ctx.require_input(...)` seamlessly work on 2025-11-25 clients too.
async fn execute_legacy_input_requests_shim(
  input_requests : Map[String, InputRequest]?,
  round : Int32,
  request_client_opt : (async (String, Json?) -> Json raise McpProtocolError)?,
) -> Map[String, Json] raise McpProtocolError {
  let reqs = match input_requests {
    Some(r) if !r.is_empty() => r
    _ =>
      raise McpProtocolError::internal_error(
        "State-only input_required pause is not supported on 2025-11-25 legacy clients",
      )
  }
  let req_fn = match request_client_opt {
    Some(f) => f
    None =>
      raise McpProtocolError::internal_error(
        "Fulfilling input_required on 2025-11-25 requires a bidirectional transport (e.g. Stdio)",
      )
  }
  let keys : Array[String] = []
  reqs.each((k, _v) => keys.push(k))
  let responses : Map[String, Json] = Map([])
  for key in keys {
    let ireq = match reqs.get(key) {
      Some(v) => v
      None => continue
    }
    let reply = match ireq {
      InputRequest::ElicitForm(p) =>
        req_fn("elicitation/create", Some(p.to_json()))
      InputRequest::ElicitUrl(message~, url~, elicitation_id~) => {
        let eid = elicitation_id.unwrap_or("elicit-\{round}-\{key}")
        let p = ElicitUrlParams::ElicitUrlParams(
          message~,
          url~,
          elicitation_id=eid,
        )
        req_fn("elicitation/create", Some(p.to_json()))
      }
      InputRequest::CreateMessage(p) =>
        req_fn("sampling/createMessage", Some(p.to_json()))
      InputRequest::ListRoots => req_fn("roots/list", None)
      InputRequest::.. =>
        raise McpProtocolError::internal_error(
          "Unsupported InputRequest variant for legacy shim",
        )
    }
    responses[key] = reply
  }
  responses
}

///|
fn clone_ctx_with_inputs(
  base : McpRequestContext,
  input_responses : Map[String, Json]?,
  request_state : String?,
) -> McpRequestContext {
  {
    env: base.env,
    exec_ctx: base.exec_ctx,
    headers: base.headers,
    transport: base.transport,
    progress_token: base.progress_token,
    meta: base.meta,
    protocol_version: base.protocol_version,
    era: base.era,
    client_info: base.client_info,
    client_capabilities: base.client_capabilities,
    input_responses,
    request_state,
    request_log_level: base.request_log_level,
    on_notification: base.on_notification,
    request_client: base.request_client,
    get_min_log_level: base.get_min_log_level,
  }
}
