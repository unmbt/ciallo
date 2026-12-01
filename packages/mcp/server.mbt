///|
priv struct RegisteredTool {
  name : String
  title : String?
  description : String
  input_schema : Json
  output_schema : Json?
  annotations : ToolAnnotations?
  icons : Array[McpIcon]
  meta : Map[String, Json]?
  mut enabled : Bool
  handler : async (Map[String, Json], McpRequestContext) -> CallToolResult
}

///|
fn RegisteredTool::to_mcp_json(self : RegisteredTool) -> Json {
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
priv struct RegisteredResource {
  info : McpResourceInfo
  mut enabled : Bool
  handler : async (String, McpRequestContext) -> ReadResourceResult
}

///|
priv struct RegisteredResourceTemplate {
  info : McpResourceTemplateInfo
  template : UriTemplate
  mut enabled : Bool
  list_callback : (async (McpRequestContext) -> Array[McpResourceInfo])?
  completers : Map[String, async (String, CompleteContext) -> CompleteResult]
  handler : async (String, Map[String, String], McpRequestContext) -> ReadResourceResult
}

///|
priv struct RegisteredPrompt {
  name : String
  title : String?
  description : String?
  arguments : Array[PromptArgument]
  icons : Array[McpIcon]
  meta : Map[String, Json]?
  mut enabled : Bool
  completers : Map[String, async (String, CompleteContext) -> CompleteResult]
  handler : async (Map[String, String], McpRequestContext) -> GetPromptResult
}

///|
fn RegisteredPrompt::to_json(self : RegisteredPrompt) -> Json {
  let m : Map[String, Json] = Map([("name", Json::string(self.name))])
  match self.title {
    Some(t) => m["title"] = Json::string(t)
    None => ()
  }
  match self.description {
    Some(d) => m["description"] = Json::string(d)
    None => ()
  }
  if !self.arguments.is_empty() {
    m["arguments"] = Json::array(self.arguments.map(a => a.to_json()))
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
/// Model Context Protocol (MCP 2025-11-25 + `server/discover`) Server.
/// Supports both standalone registration (`McpServer::McpServer`) and zero-extra-code
/// wrapping of a `@core.App` (`McpServer::from_app`), reusing the full 9-stage pipeline,
/// Schema validation, RBAC guards, and RFC 9457 error contracts.
pub struct McpServer {
  priv app_opt : @core.App?
  info : @openapi.OpenApiInfo
  priv server_info : McpImplementation
  protocol_version : String
  priv instructions : String?
  priv max_response_bytes : Int64
  priv page_size : Int32
  priv mut negotiated_version : String
  priv mut logging_enabled : Bool
  priv mut min_log_level : McpLogLevel
  priv mut subscriptions_enabled : Bool
  priv subscribed_uris : Map[String, Bool]
  priv mut on_initialized_cb : (() -> Unit)?
  priv mut notification_sink : ((Json) -> Unit)?
  tools : Array[McpTool]
  tool_index : Map[String, McpTool]
  priv app_tool_enabled : Map[String, Bool]
  priv custom_tools : Array[RegisteredTool]
  priv custom_tool_index : Map[String, Int32]
  priv resources : Array[RegisteredResource]
  priv resource_index : Map[String, Int32]
  priv resource_templates : Array[RegisteredResourceTemplate]
  priv template_index : Map[String, Int32]
  priv prompts : Array[RegisteredPrompt]
  priv prompt_index : Map[String, Int32]
}

///|
/// Creates a standalone MCP Server without wrapping an HTTP `@core.App`.
pub fn McpServer::McpServer(
  info~ : McpImplementation,
  protocol_version~ : String = latest_protocol_version,
  instructions? : String,
  max_response_bytes~ : Int64 = 4L * 1024L * 1024L,
  page_size~ : Int32 = 50,
) -> McpServer {
  let openapi_info = @openapi.OpenApiInfo::OpenApiInfo(
    title=info.name,
    version=info.version,
    description?=info.description,
  )
  {
    app_opt: None,
    info: openapi_info,
    server_info: info,
    protocol_version,
    instructions,
    max_response_bytes,
    page_size: if page_size > 0 {
      page_size
    } else {
      50
    },
    negotiated_version: protocol_version,
    logging_enabled: false,
    min_log_level: McpLogLevel::Info,
    subscriptions_enabled: false,
    subscribed_uris: Map([]),
    on_initialized_cb: None,
    notification_sink: None,
    tools: [],
    tool_index: Map([]),
    app_tool_enabled: Map([]),
    custom_tools: [],
    custom_tool_index: Map([]),
    resources: [],
    resource_index: Map([]),
    resource_templates: [],
    template_index: Map([]),
    prompts: [],
    prompt_index: Map([]),
  }
}

///|
/// Wraps a `@core.App`, automatically exporting matching routes as MCP Tools.
pub fn McpServer::from_app(
  app : @core.App,
  info~ : @openapi.OpenApiInfo,
  filter~ : McpFilter = McpFilter::McpFilter(),
  protocol_version~ : String = latest_protocol_version,
  instructions? : String,
  max_response_bytes~ : Int64 = 4L * 1024L * 1024L,
  page_size~ : Int32 = 50,
) -> McpServer raise @core.AppBuildError {
  let doc = app.openapi_document(info)
  let tools = export_mcp_tools(doc, filter~)
  let tool_index : Map[String, McpTool] = Map([])
  let app_tool_enabled : Map[String, Bool] = Map([])
  for t in tools {
    tool_index[t.name] = t
    app_tool_enabled[t.name] = true
  }
  {
    app_opt: Some(app),
    info,
    server_info: McpImplementation::from_openapi(info),
    protocol_version,
    instructions,
    max_response_bytes,
    page_size: if page_size > 0 {
      page_size
    } else {
      50
    },
    negotiated_version: protocol_version,
    logging_enabled: false,
    min_log_level: McpLogLevel::Info,
    subscriptions_enabled: false,
    subscribed_uris: Map([]),
    on_initialized_cb: None,
    notification_sink: None,
    tools,
    tool_index,
    app_tool_enabled,
    custom_tools: [],
    custom_tool_index: Map([]),
    resources: [],
    resource_index: Map([]),
    resource_templates: [],
    template_index: Map([]),
    prompts: [],
    prompt_index: Map([]),
  }
}

///|
pub fn McpServer::app(self : McpServer) -> @core.App? {
  self.app_opt
}

///|
pub fn McpServer::server_info(self : McpServer) -> McpImplementation {
  self.server_info
}

///|
pub fn McpServer::negotiated_protocol_version(self : McpServer) -> String {
  self.negotiated_version
}

///|
pub fn McpServer::min_log_level(self : McpServer) -> McpLogLevel {
  self.min_log_level
}

///|
pub fn McpServer::is_subscribed(self : McpServer, uri : String) -> Bool {
  self.subscribed_uris.get(uri).unwrap_or(false)
}

///|
pub fn McpServer::tools(self : McpServer) -> Array[McpTool] {
  self.tools.copy()
}

///|
pub fn McpServer::enable_logging(
  self : McpServer,
  min_level~ : McpLogLevel = McpLogLevel::Info,
) -> McpServer {
  self.logging_enabled = true
  self.min_log_level = min_level
  self
}

///|
pub fn McpServer::enable_resource_subscriptions(self : McpServer) -> McpServer {
  self.subscriptions_enabled = true
  self
}

///|
pub fn McpServer::on_initialized(
  self : McpServer,
  cb : () -> Unit,
) -> McpServer {
  self.on_initialized_cb = Some(cb)
  self
}

///|
pub fn McpServer::set_notification_sink(
  self : McpServer,
  sink : (Json) -> Unit,
) -> Unit {
  self.notification_sink = Some(sink)
}

///|
pub fn McpServer::clear_notification_sink(self : McpServer) -> Unit {
  self.notification_sink = None
}

///|
fn McpServer::emit_notification(
  self : McpServer,
  meth : String,
  params? : Json,
) -> Unit {
  match self.notification_sink {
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
/// Emits `notifications/resources/updated` if the client subscribed to `uri`.
pub fn McpServer::notify_resource_updated(
  self : McpServer,
  uri : String,
) -> Unit {
  if self.is_subscribed(uri) {
    self.emit_notification(
      "notifications/resources/updated",
      params=Json::object(Map([("uri", Json::string(uri))])),
    )
  }
}

///|
/// Emits `notifications/message` via the active transport notification sink if `level >= min_log_level`.
pub fn McpServer::send_log(
  self : McpServer,
  level : McpLogLevel,
  data : Json,
  logger? : String,
) -> Unit {
  if level.rank() < self.min_log_level.rank() {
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
  self.emit_notification("notifications/message", params=Json::object(p))
}

///|
/// Registers a custom programmatic MCP Tool (overrides an existing custom tool with the same name).
pub fn McpServer::register_tool(
  self : McpServer,
  name~ : String,
  description~ : String,
  input_schema~ : Json = Json::object(
    Map([
      ("type", Json::string("object")),
      ("properties", Json::object(Map([]))),
    ]),
  ),
  title? : String,
  output_schema? : Json,
  annotations? : ToolAnnotations,
  icons~ : Array[McpIcon] = [],
  meta? : Map[String, Json],
  handler~ : async (Map[String, Json], McpRequestContext) -> CallToolResult,
) -> McpServer {
  let entry : RegisteredTool = {
    name,
    title,
    description,
    input_schema,
    output_schema,
    annotations,
    icons,
    meta,
    enabled: true,
    handler,
  }
  match self.custom_tool_index.get(name) {
    Some(idx) => self.custom_tools[idx] = entry
    None => {
      let idx = self.custom_tools.length()
      self.custom_tools.push(entry)
      self.custom_tool_index[name] = idx
    }
  }
  self.emit_notification("notifications/tools/list_changed")
  self
}

///|
pub fn McpServer::set_tool_enabled(
  self : McpServer,
  name : String,
  enabled : Bool,
) -> Bool {
  let mut updated = false
  match self.custom_tool_index.get(name) {
    Some(idx) => {
      self.custom_tools[idx].enabled = enabled
      updated = true
    }
    None => ()
  }
  if self.tool_index.contains(name) {
    self.app_tool_enabled[name] = enabled
    updated = true
  }
  if updated {
    self.emit_notification("notifications/tools/list_changed")
  }
  updated
}

///|
pub fn McpServer::remove_tool(self : McpServer, name : String) -> Bool {
  let mut removed = false
  match self.custom_tool_index.get(name) {
    Some(idx) => {
      self.custom_tools[idx].enabled = false
      self.custom_tool_index.remove(name)
      removed = true
    }
    None => ()
  }
  if self.tool_index.contains(name) {
    self.tool_index.remove(name)
    self.app_tool_enabled.remove(name)
    removed = true
  }
  if removed {
    self.emit_notification("notifications/tools/list_changed")
  }
  removed
}

///|
/// Registers a static MCP Resource (`resources/list`, `resources/read`).
pub fn McpServer::register_resource(
  self : McpServer,
  info~ : McpResourceInfo,
  handler~ : async (String, McpRequestContext) -> ReadResourceResult,
) -> McpServer {
  let entry : RegisteredResource = { info, enabled: true, handler, }
  match self.resource_index.get(info.uri) {
    Some(idx) => self.resources[idx] = entry
    None => {
      let idx = self.resources.length()
      self.resources.push(entry)
      self.resource_index[info.uri] = idx
    }
  }
  self.emit_notification("notifications/resources/list_changed")
  self
}

///|
pub fn McpServer::set_resource_enabled(
  self : McpServer,
  uri : String,
  enabled : Bool,
) -> Bool {
  match self.resource_index.get(uri) {
    Some(idx) => {
      self.resources[idx].enabled = enabled
      self.emit_notification("notifications/resources/list_changed")
      true
    }
    None => false
  }
}

///|
pub fn McpServer::remove_resource(self : McpServer, uri : String) -> Bool {
  match self.resource_index.get(uri) {
    Some(idx) => {
      self.resources[idx].enabled = false
      self.resource_index.remove(uri)
      self.emit_notification("notifications/resources/list_changed")
      true
    }
    None => false
  }
}

///|
/// Registers an RFC 6570 Resource Template with optional dynamic `list_callback` and argument `completers`.
pub fn McpServer::register_resource_template(
  self : McpServer,
  info~ : McpResourceTemplateInfo,
  list_callback? : async (McpRequestContext) -> Array[McpResourceInfo],
  completers~ : Map[String, async (String, CompleteContext) -> CompleteResult] = Map([],
  ),
  handler~ : async (String, Map[String, String], McpRequestContext) -> ReadResourceResult,
) -> McpServer raise McpProtocolError {
  let template = UriTemplate::parse(info.uri_template)
  let entry : RegisteredResourceTemplate = {
    info,
    template,
    enabled: true,
    list_callback,
    completers,
    handler,
  }
  match self.template_index.get(info.uri_template) {
    Some(idx) => self.resource_templates[idx] = entry
    None => {
      let idx = self.resource_templates.length()
      self.resource_templates.push(entry)
      self.template_index[info.uri_template] = idx
    }
  }
  self.emit_notification("notifications/resources/list_changed")
  self
}

///|
pub fn McpServer::set_resource_template_enabled(
  self : McpServer,
  uri_template : String,
  enabled : Bool,
) -> Bool {
  match self.template_index.get(uri_template) {
    Some(idx) => {
      self.resource_templates[idx].enabled = enabled
      self.emit_notification("notifications/resources/list_changed")
      true
    }
    None => false
  }
}

///|
pub fn McpServer::remove_resource_template(
  self : McpServer,
  uri_template : String,
) -> Bool {
  match self.template_index.get(uri_template) {
    Some(idx) => {
      self.resource_templates[idx].enabled = false
      self.template_index.remove(uri_template)
      self.emit_notification("notifications/resources/list_changed")
      true
    }
    None => false
  }
}

///|
/// Registers an MCP Prompt (`prompts/list`, `prompts/get`) with optional argument `completers`.
pub fn McpServer::register_prompt(
  self : McpServer,
  name~ : String,
  description? : String,
  title? : String,
  arguments~ : Array[PromptArgument] = [],
  icons~ : Array[McpIcon] = [],
  meta? : Map[String, Json],
  completers~ : Map[String, async (String, CompleteContext) -> CompleteResult] = Map([],
  ),
  handler~ : async (Map[String, String], McpRequestContext) -> GetPromptResult,
) -> McpServer {
  let entry : RegisteredPrompt = {
    name,
    title,
    description,
    arguments,
    icons,
    meta,
    enabled: true,
    completers,
    handler,
  }
  match self.prompt_index.get(name) {
    Some(idx) => self.prompts[idx] = entry
    None => {
      let idx = self.prompts.length()
      self.prompts.push(entry)
      self.prompt_index[name] = idx
    }
  }
  self.emit_notification("notifications/prompts/list_changed")
  self
}

///|
pub fn McpServer::set_prompt_enabled(
  self : McpServer,
  name : String,
  enabled : Bool,
) -> Bool {
  match self.prompt_index.get(name) {
    Some(idx) => {
      self.prompts[idx].enabled = enabled
      self.emit_notification("notifications/prompts/list_changed")
      true
    }
    None => false
  }
}

///|
pub fn McpServer::remove_prompt(self : McpServer, name : String) -> Bool {
  match self.prompt_index.get(name) {
    Some(idx) => {
      self.prompts[idx].enabled = false
      self.prompt_index.remove(name)
      self.emit_notification("notifications/prompts/list_changed")
      true
    }
    None => false
  }
}

///|
fn json_scalar_to_string(v : Json) -> String {
  match v {
    String(s) => s
    Number(n, ..) => {
      let i = n.to_int64()
      if i.to_double() == n {
        i.to_string()
      } else {
        n.to_string()
      }
    }
    True => "true"
    False => "false"
    Null => ""
    other => other.stringify()
  }
}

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
    ProtocolError(code~, message~, data~) =>
      jsonrpc_err(id, code, message, data?)
  }
}

///|
fn parse_cursor(
  params_opt : Map[String, Json]?,
) -> Int32 raise McpProtocolError {
  match params_opt {
    Some(p) =>
      match p.get("cursor") {
        Some(String(c)) if !c.is_empty() => {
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
          let mut n = 0
          if txt.is_empty() {
            raise McpProtocolError::invalid_params("Invalid pagination cursor")
          }
          for ch in txt {
            if ch < '0' || ch > '9' {
              raise McpProtocolError::invalid_params(
                "Invalid pagination cursor",
              )
            }
            n = n * 10 + (ch.to_int() - '0'.to_int())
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
  if offset >= total {
    return ([], None)
  }
  let end = if offset + page_size < total { offset + page_size } else { total }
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
  Json::object(caps)
}

///|
fn McpServer::collect_all_tools_json(self : McpServer) -> Array[Json] {
  let out : Array[Json] = []
  let seen : Map[String, Bool] = Map([])
  // Custom tools take precedence if name overlaps
  for ct in self.custom_tools {
    if ct.enabled && self.custom_tool_index.contains(ct.name) {
      seen[ct.name] = true
      out.push(ct.to_mcp_json())
    }
  }
  for t in self.tools {
    if !seen.contains(t.name) &&
      self.tool_index.contains(t.name) &&
      self.app_tool_enabled.get(t.name).unwrap_or(true) {
      out.push(t.to_mcp_json())
    }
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
        Some(v) => json_scalar_to_string(v)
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

  // 3. Build JSON body
  let headers = base_headers.clone()
  let body : @http.Body = if tool.body_is_wrapped {
    match args.get("body") {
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
fn extract_mime_base(content_type : String) -> String {
  let trimmed = content_type.trim()
  match trimmed.find(";") {
    Some(idx) => trimmed[:idx].trim().to_lower().to_owned()
    None => trimmed.to_lower().to_owned()
  }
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
  match resp.body {
    @http.Body::Stream(bs) =>
      while true {
        match (bs.next_chunk)() {
          Some(chunk) =>
            if !process_chunk(chunk) {
              (bs.cancel)("max_response_bytes exceeded")
              exceeded = true
              break
            }
          None => break
        }
      }
    @http.Body::Bytes(b) => if !process_chunk(b) { exceeded = true }
    @http.Body::Text(t) =>
      if !process_chunk(@utf8.encode(t)) {
        exceeded = true
      }
    @http.Body::Empty => ()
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
fn is_modern_protocol_version(ver : String) -> Bool {
  for v in modern_protocol_versions {
    if v == ver {
      return true
    }
  }
  false
}

///|
fn is_known_protocol_version(ver : String) -> Bool {
  if is_modern_protocol_version(ver) {
    return true
  }
  for v in supported_protocol_versions {
    if v == ver {
      return true
    }
  }
  false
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
/// 2. `fillCacheFields`: ensures `ttlMs: 0` & `cacheScope: "private"` on the 6
///    cacheable operations when `resultType == "complete"`.
/// 3. `stampServerInfoMeta`: ensures `_meta["io.modelcontextprotocol/serverInfo"]`
///    is stamped on every modern result.
fn encode_modern_result(
  meth : String,
  resp : Json?,
  server_info : McpImplementation,
  is_modern : Bool,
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
          // Step 2: fillCacheFields (SEP-2549)
          if new_res.get("resultType") == Some(Json::string("complete")) &&
            is_cacheable_modern_method(meth) {
            if !new_res.contains("ttlMs") {
              new_res["ttlMs"] = Json::number(0.0)
            }
            if !new_res.contains("cacheScope") {
              new_res["cacheScope"] = Json::string("private")
            }
          }
          // Step 3: stampServerInfoMeta (spec PR #3002)
          let server_info_key = "io.modelcontextprotocol/serverInfo"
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
          if !meta_map.contains(server_info_key) {
            meta_map[server_info_key] = server_info.to_json()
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
      for v in modern_protocol_versions {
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
/// Handles a single MCP JSON-RPC 2.0 message across the full MCP 2025-11-25 +
/// `2026-07-28` stateless `server/discover` protocol surface.
/// Returns `None` for JSON-RPC notifications (no `id`).
pub async fn McpServer::handle_jsonrpc(
  self : McpServer,
  message : Json,
  env~ : @runtime.Env = @runtime.Env::Env(),
  exec_ctx~ : @runtime.ExecutionContext = @runtime.ExecutionContext::ExecutionContext(),
  headers~ : @http.Headers = @http.Headers::Headers(),
  transport~ : McpTransport = McpTransport::StreamableHttp,
  on_notification? : (Json) -> Unit,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
) -> Json? {
  let meth_opt : String? = match message {
    Object(m) =>
      match m.get("method") {
        Some(String(s)) => Some(s)
        _ => None
      }
    _ => None
  }
  let resp = self.handle_jsonrpc_inner(
    message,
    env~,
    exec_ctx~,
    headers~,
    transport~,
    on_notification?,
    request_client?,
  )
  let is_modern = is_modern_protocol_version(self.negotiated_version) &&
    meth_opt != Some("initialize")
  encode_modern_result(
    meth_opt.unwrap_or(""),
    resp,
    self.server_info,
    is_modern,
  )
}

///|
async fn McpServer::handle_jsonrpc_inner(
  self : McpServer,
  message : Json,
  env~ : @runtime.Env,
  exec_ctx~ : @runtime.ExecutionContext,
  headers~ : @http.Headers,
  transport~ : McpTransport,
  on_notification? : (Json) -> Unit,
  request_client? : async (String, Json?) -> Json raise McpProtocolError,
) -> Json? {
  let obj = match message {
    Object(m) => m
    _ =>
      return Some(
        jsonrpc_err(Json::null(), err_invalid_request, "Invalid Request"),
      )
  }
  let meth = match obj.get("method") {
    Some(String(s)) => s
    _ =>
      return Some(
        jsonrpc_err(Json::null(), err_invalid_request, "Missing method"),
      )
  }
  let id_opt = obj.get("id")
  let params_opt : Map[String, Json]? = match obj.get("params") {
    Some(Object(p)) => Some(p)
    _ => None
  }

  // Notifications have no `id`
  if id_opt is None {
    if meth == "notifications/initialized" {
      match self.on_initialized_cb {
        Some(cb) => cb()
        None => ()
      }
    }
    return None
  }
  let id = match id_opt {
    Some(v) => v
    None => Json::null()
  }

  // Extract `_meta` (`progressToken`, W3C `traceparent`/`tracestate`, `io.modelcontextprotocol/protocolVersion`)
  let meta_opt : Map[String, Json]? = match params_opt {
    Some(p) =>
      match p.get("_meta") {
        Some(Object(m)) => Some(m)
        _ =>
          match obj.get("_meta") {
            Some(Object(m)) => Some(m)
            _ => None
          }
      }
    None =>
      match obj.get("_meta") {
        Some(Object(m)) => Some(m)
        _ => None
      }
  }
  let meta_proto_ver : String? = match meta_opt {
    Some(m) =>
      match m.get("io.modelcontextprotocol/protocolVersion") {
        Some(String(v)) => Some(v)
        _ => None
      }
    None => None
  }
  let header_proto_ver = headers.get("mcp-protocol-version")
  match meta_proto_ver {
    Some(v) if is_known_protocol_version(v) => self.negotiated_version = v
    _ =>
      match header_proto_ver {
        Some(v) if is_known_protocol_version(v) => self.negotiated_version = v
        _ => ()
      }
  }
  let progress_token : Json? = match meta_opt {
    Some(m) => m.get("progressToken")
    None => None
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
        match m.get("tracestate") {
          Some(String(ts)) => effective_headers.set("tracestate", ts)
          _ => ()
        }
      }
    }
    None => ()
  }
  let bound_env = env.with_binding(mcp_transport_key, transport)
  let effective_sink : ((Json) -> Unit)? = match on_notification {
    Some(s) => Some(s)
    None => self.notification_sink
  }
  let req_ctx : McpRequestContext = {
    env: bound_env,
    exec_ctx,
    headers: effective_headers,
    transport,
    progress_token,
    meta: meta_opt,
    on_notification: effective_sink,
    request_client,
    get_min_log_level: () => self.min_log_level,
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
      self.negotiated_version = chosen
      let res : Map[String, Json] = Map([
        ("protocolVersion", Json::string(chosen)),
        ("capabilities", self.build_capabilities()),
        ("serverInfo", self.server_info.to_json()),
      ])
      match self.instructions {
        Some(instr) => res["instructions"] = Json::string(instr)
        None => ()
      }
      Some(jsonrpc_ok(id, Json::object(res)))
    }
    "server/discover" => {
      let modern_ver = modern_protocol_versions[0]
      self.negotiated_version = modern_ver
      let resources_json = self.collect_all_resources_json(req_ctx) catch {
        err =>
          return Some(
            jsonrpc_err(
              id,
              err_internal_error,
              "Failed to collect resources: \{Repr(err)}",
            ),
          )
      }
      let server_info_json = self.server_info.to_json()
      let discover_meta : Map[String, Json] = Map([
        ("io.modelcontextprotocol/serverInfo", server_info_json),
      ])
      let res : Map[String, Json] = Map([
        ("resultType", Json::string("complete")),
        ("ttlMs", Json::number(0.0)),
        ("cacheScope", Json::string("private")),
        ("supportedVersions", modern_supported_versions_json()),
        ("protocolVersion", Json::string(modern_ver)),
        ("capabilities", self.build_capabilities()),
        ("serverInfo", server_info_json),
        ("_meta", Json::object(discover_meta)),
        ("tools", Json::array(self.collect_all_tools_json())),
        ("resources", Json::array(resources_json)),
        ("resourceTemplates", Json::array(self.collect_all_templates_json())),
        ("prompts", Json::array(self.collect_all_prompts_json())),
      ])
      match self.instructions {
        Some(instr) => res["instructions"] = Json::string(instr)
        None => ()
      }
      Some(jsonrpc_ok(id, Json::object(res)))
    }
    "ping" => Some(jsonrpc_ok(id, Json::object(Map([]))))
    "tools/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return Some(jsonrpc_from_protocol_error(id, err))
      }
      let all_tools = self.collect_all_tools_json()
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
      Some(jsonrpc_ok(id, Json::object(res)))
    }
    "tools/call" => {
      let params = match params_opt {
        Some(p) => p
        None =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "tools/call requires params object",
            ),
          )
      }
      let tool_name = match params.get("name") {
        Some(String(s)) => s
        _ =>
          return Some(
            jsonrpc_err(id, err_invalid_params, "tools/call missing tool name"),
          )
      }
      let args : Map[String, Json] = match params.get("arguments") {
        Some(Object(a)) => a
        _ => Map([])
      }

      // 1. Check programmatic custom tools first
      match self.custom_tool_index.get(tool_name) {
        Some(idx) if self.custom_tools[idx].enabled => {
          let ct = self.custom_tools[idx]
          let result = (ct.handler)(args, req_ctx) catch {
            err => {
              if !exec_ctx.has_scheduler() {
                exec_ctx.drain_background()
              }
              return Some(
                jsonrpc_ok(
                  id,
                  CallToolResult::text(
                    "Tool execution error: \{Repr(err)}",
                    is_error=true,
                  ).to_json(),
                ),
              )
            }
          }
          if !exec_ctx.has_scheduler() {
            exec_ctx.drain_background()
          }
          return Some(jsonrpc_ok(id, result.to_json()))
        }
        _ => ()
      }

      // 2. Fallback to @core.App exported route tool
      let tool = match self.tool_index.get(tool_name) {
        Some(t) if self.app_tool_enabled.get(tool_name).unwrap_or(true) => t
        _ =>
          return Some(
            jsonrpc_err(id, err_invalid_params, "Unknown tool: \{tool_name}"),
          )
      }
      let app = match self.app_opt {
        Some(a) => a
        None =>
          return Some(
            jsonrpc_err(
              id,
              err_internal_error,
              "Tool '\{tool_name}' requires an attached ciallo App",
            ),
          )
      }
      let req = build_request_for_tool(tool, args, effective_headers) catch {
        err =>
          return Some(
            jsonrpc_err(
              id,
              err_invalid_params,
              "Failed to construct request for tool \{tool_name}: \{Repr(err)}",
            ),
          )
      }
      let resp = app.fetch(req, env=bound_env, exec_ctx~)
      let ct_mime = extract_mime_base(
        resp.headers.get("content-type").unwrap_or(""),
      )
      let tool_result : CallToolResult = if ct_mime == "text/event-stream" ||
        ct_mime == "application/x-ndjson" ||
        ct_mime == "application/ndjson" {
        consume_streaming_response(
          resp,
          ct_mime,
          self.max_response_bytes,
          req_ctx,
        )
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
            CallToolResult::CallToolResult(
              [ContentBlock::text(body_text)],
              structured_content?=parsed_opt,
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
      Some(jsonrpc_ok(id, tool_result.to_json()))
    }
    "resources/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return Some(jsonrpc_from_protocol_error(id, err))
      }
      let all_resources = self.collect_all_resources_json(req_ctx) catch {
        err =>
          return Some(
            jsonrpc_err(
              id,
              err_internal_error,
              "Failed to list resources: \{Repr(err)}",
            ),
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
      Some(jsonrpc_ok(id, Json::object(res)))
    }
    "resources/templates/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return Some(jsonrpc_from_protocol_error(id, err))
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
      Some(jsonrpc_ok(id, Json::object(res)))
    }
    "resources/read" => {
      let uri = match params_opt {
        Some(p) =>
          match p.get("uri") {
            Some(String(u)) if !u.is_empty() => u
            _ =>
              return Some(
                jsonrpc_err(
                  id, err_invalid_params, "resources/read requires non-empty uri",
                ),
              )
          }
        None =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "resources/read requires params",
            ),
          )
      }
      // 1. Static exact match
      match self.resource_index.get(uri) {
        Some(idx) if self.resources[idx].enabled => {
          let r = self.resources[idx]
          let res = (r.handler)(uri, req_ctx) catch {
            err => {
              if !exec_ctx.has_scheduler() {
                exec_ctx.drain_background()
              }
              return Some(
                jsonrpc_err(
                  id,
                  err_internal_error,
                  "Failed to read resource '\{uri}': \{Repr(err)}",
                ),
              )
            }
          }
          if !exec_ctx.has_scheduler() {
            exec_ctx.drain_background()
          }
          return Some(jsonrpc_ok(id, res.to_json()))
        }
        _ => ()
      }
      // 2. Resource template match
      for tmpl in self.resource_templates {
        if tmpl.enabled && self.template_index.contains(tmpl.info.uri_template) {
          match tmpl.template.match_uri(uri) {
            Some(vars) => {
              let res = (tmpl.handler)(uri, vars, req_ctx) catch {
                err => {
                  if !exec_ctx.has_scheduler() {
                    exec_ctx.drain_background()
                  }
                  return Some(
                    jsonrpc_err(
                      id,
                      err_internal_error,
                      "Failed to read resource '\{uri}': \{Repr(err)}",
                    ),
                  )
                }
              }
              if !exec_ctx.has_scheduler() {
                exec_ctx.drain_background()
              }
              return Some(jsonrpc_ok(id, res.to_json()))
            }
            None => ()
          }
        }
      }
      // 3. Per MCP 2025-11-25 spec: emit -32602 with data: { uri }
      Some(
        jsonrpc_from_protocol_error(
          id,
          McpProtocolError::resource_not_found(uri),
        ),
      )
    }
    "resources/subscribe" => {
      if !self.subscriptions_enabled {
        return Some(
          jsonrpc_err(
            id, err_method_not_found, "Resource subscriptions are not enabled",
          ),
        )
      }
      let uri = match params_opt {
        Some(p) =>
          match p.get("uri") {
            Some(String(u)) if !u.is_empty() => u
            _ =>
              return Some(
                jsonrpc_err(
                  id, err_invalid_params, "resources/subscribe requires uri",
                ),
              )
          }
        None =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "resources/subscribe requires params",
            ),
          )
      }
      self.subscribed_uris[uri] = true
      Some(jsonrpc_ok(id, Json::object(Map([]))))
    }
    "resources/unsubscribe" => {
      if !self.subscriptions_enabled {
        return Some(
          jsonrpc_err(
            id, err_method_not_found, "Resource subscriptions are not enabled",
          ),
        )
      }
      let uri = match params_opt {
        Some(p) =>
          match p.get("uri") {
            Some(String(u)) if !u.is_empty() => u
            _ =>
              return Some(
                jsonrpc_err(
                  id, err_invalid_params, "resources/unsubscribe requires uri",
                ),
              )
          }
        None =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "resources/unsubscribe requires params",
            ),
          )
      }
      self.subscribed_uris.remove(uri)
      Some(jsonrpc_ok(id, Json::object(Map([]))))
    }
    "prompts/list" => {
      let offset = parse_cursor(params_opt) catch {
        err => return Some(jsonrpc_from_protocol_error(id, err))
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
      Some(jsonrpc_ok(id, Json::object(res)))
    }
    "prompts/get" => {
      let params = match params_opt {
        Some(p) => p
        None =>
          return Some(
            jsonrpc_err(id, err_invalid_params, "prompts/get requires params"),
          )
      }
      let name = match params.get("name") {
        Some(String(s)) if !s.is_empty() => s
        _ =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "prompts/get requires prompt name",
            ),
          )
      }
      let prompt = match self.prompt_index.get(name) {
        Some(idx) if self.prompts[idx].enabled => self.prompts[idx]
        _ =>
          return Some(
            jsonrpc_err(id, err_invalid_params, "Unknown prompt: \{name}"),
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
          return Some(
            jsonrpc_err(
              id,
              err_invalid_params,
              "Missing required prompt argument: \{arg_spec.name}",
            ),
          )
        }
      }
      let res = (prompt.handler)(str_args, req_ctx) catch {
        err => {
          if !exec_ctx.has_scheduler() {
            exec_ctx.drain_background()
          }
          return Some(
            jsonrpc_err(
              id,
              err_internal_error,
              "Failed to render prompt '\{name}': \{Repr(err)}",
            ),
          )
        }
      }
      if !exec_ctx.has_scheduler() {
        exec_ctx.drain_background()
      }
      Some(jsonrpc_ok(id, res.to_json()))
    }
    "completion/complete" => {
      let params = match params_opt {
        Some(p) => p
        None =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "completion/complete requires params",
            ),
          )
      }
      let ref_obj = match params.get("ref") {
        Some(Object(r)) => r
        _ =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "completion/complete missing ref",
            ),
          )
      }
      let arg_obj = match params.get("argument") {
        Some(Object(a)) => a
        _ =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "completion/complete missing argument",
            ),
          )
      }
      let arg_name = match arg_obj.get("name") {
        Some(String(s)) => s
        _ =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "completion/complete missing argument.name",
            ),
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
              return Some(
                jsonrpc_err(id, err_invalid_params, "ref/prompt missing name"),
              )
          }
          match self.prompt_index.get(pname) {
            Some(idx) if self.prompts[idx].enabled =>
              match self.prompts[idx].completers.get(arg_name) {
                Some(comp_fn) => {
                  let res = comp_fn(arg_val, complete_ctx) catch {
                    err =>
                      return Some(
                        jsonrpc_err(
                          id,
                          err_internal_error,
                          "Completion failed: \{Repr(err)}",
                        ),
                      )
                  }
                  Some(jsonrpc_ok(id, res.to_json()))
                }
                None => Some(jsonrpc_ok(id, empty_result.to_json()))
              }
            _ => Some(jsonrpc_ok(id, empty_result.to_json()))
          }
        }
        Some(String("ref/resource")) => {
          let uri_ref = match ref_obj.get("uri") {
            Some(String(s)) => s
            _ =>
              return Some(
                jsonrpc_err(id, err_invalid_params, "ref/resource missing uri"),
              )
          }
          match self.template_index.get(uri_ref) {
            Some(idx) if self.resource_templates[idx].enabled =>
              match self.resource_templates[idx].completers.get(arg_name) {
                Some(comp_fn) => {
                  let res = comp_fn(arg_val, complete_ctx) catch {
                    err =>
                      return Some(
                        jsonrpc_err(
                          id,
                          err_internal_error,
                          "Completion failed: \{Repr(err)}",
                        ),
                      )
                  }
                  Some(jsonrpc_ok(id, res.to_json()))
                }
                None => Some(jsonrpc_ok(id, empty_result.to_json()))
              }
            _ => Some(jsonrpc_ok(id, empty_result.to_json()))
          }
        }
        _ =>
          Some(
            jsonrpc_err(
              id, err_invalid_params, "Unsupported completion ref type",
            ),
          )
      }
    }
    "logging/setLevel" => {
      if !self.logging_enabled {
        return Some(
          jsonrpc_err(
            id, err_method_not_found, "Logging capability is not enabled",
          ),
        )
      }
      let lvl_str = match params_opt {
        Some(p) =>
          match p.get("level") {
            Some(String(s)) => s
            _ =>
              return Some(
                jsonrpc_err(
                  id, err_invalid_params, "logging/setLevel requires level string",
                ),
              )
          }
        None =>
          return Some(
            jsonrpc_err(
              id, err_invalid_params, "logging/setLevel requires params",
            ),
          )
      }
      match McpLogLevel::parse(lvl_str) {
        Some(level) => {
          self.min_log_level = level
          Some(jsonrpc_ok(id, Json::object(Map([]))))
        }
        None =>
          Some(
            jsonrpc_err(
              id,
              err_invalid_params,
              "Invalid RFC-5424 log level: \{lvl_str}",
            ),
          )
      }
    }
    _ =>
      Some(jsonrpc_err(id, err_method_not_found, "Method not found: \{meth}"))
  }
}

///|
/// Mounts this MCP server onto an HTTP `App` as a Streamable HTTP JSON-RPC endpoint (default `POST /mcp`).
/// Supports `MCP-Protocol-Version` headers, `202 Accepted` for notifications,
/// and `Accept: text/event-stream` SSE streaming when notifications are emitted.
pub fn McpServer::mount_http(
  self : McpServer,
  target_app : @core.App,
  path~ : String = "/mcp",
) -> @core.App raise @core.AppBuildError {
  target_app.post(path, ctx => {
    let payload = ctx.json()
    let fwd_headers = @http.Headers::Headers()
    match ctx.header("authorization") {
      Some(auth) => fwd_headers.set("authorization", auth)
      None => ()
    }
    match ctx.header("traceparent") {
      Some(tp) => fwd_headers.set("traceparent", tp)
      None => ()
    }
    match ctx.header("tracestate") {
      Some(ts) => fwd_headers.set("tracestate", ts)
      None => ()
    }
    match ctx.header("mcp-session-id") {
      Some(sid) => fwd_headers.set("mcp-session-id", sid)
      None => ()
    }
    match ctx.header("mcp-protocol-version") {
      Some(ver) => fwd_headers.set("mcp-protocol-version", ver)
      None => ()
    }
    let accept = ctx.header("accept").unwrap_or("").to_lower()
    let accepts_sse = accept.contains("text/event-stream")
    let accepts_json = accept.contains("application/json") || accept.is_empty()
    let emitted_notifications : Array[Json] = []
    let resp_opt = self.handle_jsonrpc(
      payload,
      env=ctx.env(),
      exec_ctx=ctx.exec_ctx(),
      headers=fwd_headers,
      transport=McpTransport::StreamableHttp,
      on_notification=n => emitted_notifications.push(n),
    )
    let resp_headers = @http.Headers::Headers(entries=[
      ("mcp-protocol-version", self.negotiated_version),
    ])
    match resp_opt {
      None => @http.Response::empty(status=202, headers=resp_headers)
      Some(resp_json) =>
        if accepts_sse && (!emitted_notifications.is_empty() || !accepts_json) {
          let events : Array[@http.SseEvent] = []
          for n in emitted_notifications {
            events.push(
              @http.SseEvent::SseEvent(event="message", data=n.stringify()),
            )
          }
          events.push(
            @http.SseEvent::SseEvent(
              event="message",
              data=resp_json.stringify(),
            ),
          )
          let idx = Ref(0)
          @http.Response::sse_events(
            () => {
              if idx.val < events.length() {
                let ev = events[idx.val]
                idx.val = idx.val + 1
                Some(ev)
              } else {
                None
              }
            },
            headers=resp_headers,
          )
        } else {
          @http.Response::json(resp_json, headers=resp_headers)
        }
    }
  })
}
