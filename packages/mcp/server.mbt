///|
priv struct RegisteredTool {
  name : String
  title : String?
  description : String
  input_schema : Json
  x_mcp_headers : CompiledXMcpHeaders
  output_schema : Json?
  annotations : ToolAnnotations?
  icons : Array[McpIcon]
  meta : Map[String, Json]?
  mut enabled : Bool
  handler : async (Map[String, Json], McpRequestContext) -> CallToolResult
}

///|
fn RegisteredTool::to_mcp_json(
  self : RegisteredTool,
  is_modern~ : Bool = true,
) -> Json {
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
    Some(os) =>
      m["outputSchema"] = if is_modern {
        os
      } else {
        wrap_output_schema_for_legacy(os)
      }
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
/// Per-connection / per-session mutable state for `McpServer` (isolating concurrent
/// Stdio and Streamable HTTP sessions from mutating shared server state).
pub struct McpSessionState {
  priv mut negotiated_version : String
  priv mut min_log_level : McpLogLevel
  priv subscribed_uris : Map[String, Bool]
  priv mut notification_sink : ((Json) -> Unit)?
}

///|
pub fn McpSessionState::McpSessionState(
  protocol_version~ : String = latest_protocol_version,
  min_log_level~ : McpLogLevel = McpLogLevel::Info,
  notification_sink? : (Json) -> Unit,
) -> McpSessionState {
  {
    negotiated_version: protocol_version,
    min_log_level,
    subscribed_uris: Map([]),
    notification_sink,
  }
}

///|
pub fn McpSessionState::negotiated_protocol_version(
  self : McpSessionState,
) -> String {
  self.negotiated_version
}

///|
pub fn McpSessionState::min_log_level(self : McpSessionState) -> McpLogLevel {
  self.min_log_level
}

///|
pub fn McpSessionState::is_subscribed(
  self : McpSessionState,
  uri : String,
) -> Bool {
  self.subscribed_uris.get(uri).unwrap_or(false)
}

///|
pub fn McpSessionState::set_notification_sink(
  self : McpSessionState,
  sink : (Json) -> Unit,
) -> Unit {
  self.notification_sink = Some(sink)
}

///|
pub fn McpSessionState::clear_notification_sink(self : McpSessionState) -> Unit {
  self.notification_sink = None
}

///|
fn McpSessionState::emit_notification(
  self : McpSessionState,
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
/// Model Context Protocol (MCP 2025-11-25 & 2026-07-28 dual-era) Server.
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
  priv mut min_log_level : McpLogLevel
  priv mut logging_enabled : Bool
  priv mut subscriptions_enabled : Bool
  priv subscribed_uris : Map[String, Bool]
  priv mut on_initialized_cb : (() -> Unit)?
  priv mut notification_sink : ((Json) -> Unit)?
  priv mut next_session_id : Int32
  priv sessions : Map[Int32, McpSessionState]
  priv cache_hints : Map[String, CacheHint]
  priv resource_cache_hints : Map[String, CacheHint]
  priv experimental_capabilities : Map[String, Json]
  priv extension_capabilities : Map[String, Json]
  priv mut validate_tool_inputs : Bool
  priv mut validate_tool_outputs : Bool
  priv mut request_state_verifier : ((String, McpRequestContext) -> Bool)?
  priv mut max_subscriptions : Int32
  priv mut next_subscriber_id : Int32
  priv event_subscribers : Map[Int32, (ServerEvent) -> Unit]
  priv active_subscription_closers : Map[Int32, () -> Unit]
  tools : Array[McpTool]
  tool_index : Map[String, McpTool]
  priv app_tool_enabled : Map[String, Bool]
  priv app_tool_x_mcp_headers : Map[String, CompiledXMcpHeaders]
  priv mut cached_modern_tools_json : Array[Json]?
  priv mut cached_legacy_tools_json : Array[Json]?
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
    next_session_id: 1,
    sessions: Map([]),
    cache_hints: Map([]),
    resource_cache_hints: Map([]),
    experimental_capabilities: Map([]),
    extension_capabilities: Map([]),
    validate_tool_inputs: true,
    validate_tool_outputs: true,
    request_state_verifier: None,
    max_subscriptions: 1024,
    next_subscriber_id: 1,
    event_subscribers: Map([]),
    active_subscription_closers: Map([]),
    tools: [],
    tool_index: Map([]),
    app_tool_enabled: Map([]),
    app_tool_x_mcp_headers: Map([]),
    cached_modern_tools_json: None,
    cached_legacy_tools_json: None,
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
  let app_tool_x_mcp_headers : Map[String, CompiledXMcpHeaders] = Map([])
  for t in tools {
    tool_index[t.name] = t
    app_tool_enabled[t.name] = true
    app_tool_x_mcp_headers[t.name] = compile_x_mcp_headers(t.input_schema)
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
    next_session_id: 1,
    sessions: Map([]),
    cache_hints: Map([]),
    resource_cache_hints: Map([]),
    experimental_capabilities: Map([]),
    extension_capabilities: Map([]),
    validate_tool_inputs: true,
    validate_tool_outputs: true,
    request_state_verifier: None,
    max_subscriptions: 1024,
    next_subscriber_id: 1,
    event_subscribers: Map([]),
    active_subscription_closers: Map([]),
    tools,
    tool_index,
    app_tool_enabled,
    app_tool_x_mcp_headers,
    cached_modern_tools_json: None,
    cached_legacy_tools_json: None,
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
/// Creates an isolated per-connection `McpSessionState` initialized from this server's
/// default protocol version and minimum log level.
pub fn McpServer::new_session(self : McpServer) -> McpSessionState {
  McpSessionState::McpSessionState(
    protocol_version=self.protocol_version,
    min_log_level=self.min_log_level,
  )
}

///|
/// Registers an active session so `notify_resource_updated` and `send_log` fan out
/// to it according to its isolated subscriptions and log level. Returns an unregister token.
pub fn McpServer::register_session(
  self : McpServer,
  session : McpSessionState,
) -> Int32 {
  let id = self.next_session_id
  self.next_session_id = id + 1
  self.sessions[id] = session
  id
}

///|
/// Unregisters a previously registered session token.
pub fn McpServer::unregister_session(self : McpServer, token : Int32) -> Unit {
  self.sessions.remove(token)
}

///|
/// Removes any exported App tool matching `path` (used automatically by `mount_http`
/// to prevent self-recursive MCP endpoint export on custom mount paths).
pub fn McpServer::exclude_path(self : McpServer, path : String) -> McpServer {
  let to_remove : Array[String] = []
  for t in self.tools {
    if t.path == path {
      to_remove.push(t.name)
    }
  }
  if !to_remove.is_empty() {
    for name in to_remove {
      self.tool_index.remove(name)
      self.app_tool_enabled[name] = false
      self.app_tool_x_mcp_headers.remove(name)
    }
    self.tools.retain(t => t.path != path)
    self.invalidate_tools_cache()
  }
  self
}

///|
fn McpServer::invalidate_tools_cache(self : McpServer) -> Unit {
  self.cached_modern_tools_json = None
  self.cached_legacy_tools_json = None
}

///|
/// Configures an SEP-2549 cache hint for one of the 6 cacheable 2026-07-28 operations
/// (`tools/list`, `prompts/list`, `resources/list`, `resources/templates/list`, `resources/read`, `server/discover`).
pub fn McpServer::set_cache_hint(
  self : McpServer,
  operation : String,
  hint : CacheHint,
) -> McpServer {
  self.cache_hints[operation] = hint
  self
}

///|
/// Configures an SEP-2549 cache hint for a specific resource URI (`resources/read`),
/// taking precedence over the operation-level `resources/read` hint.
pub fn McpServer::set_resource_cache_hint(
  self : McpServer,
  uri : String,
  hint : CacheHint,
) -> McpServer {
  self.resource_cache_hints[uri] = hint
  self
}

///|
/// Advertises an entry under `capabilities.experimental`.
pub fn McpServer::set_experimental_capability(
  self : McpServer,
  key : String,
  value : Json,
) -> McpServer {
  self.experimental_capabilities[key] = value
  self
}

///|
/// Advertises an entry under `capabilities.extensions`.
pub fn McpServer::set_extension_capability(
  self : McpServer,
  key : String,
  value : Json,
) -> McpServer {
  self.extension_capabilities[key] = value
  self
}

///|
/// Enables or disables runtime JSON Schema validation for programmatic `register_tool` arguments (enabled by default).
pub fn McpServer::set_validate_tool_inputs(
  self : McpServer,
  enabled : Bool,
) -> McpServer {
  self.validate_tool_inputs = enabled
  self
}

///|
/// Enables or disables runtime JSON Schema validation of `structuredContent` against `outputSchema` (enabled by default).
pub fn McpServer::set_validate_tool_outputs(
  self : McpServer,
  enabled : Bool,
) -> McpServer {
  self.validate_tool_outputs = enabled
  self
}

///|
/// Registers an optional verifier for echoed 2026-07-28 multi-round-trip `params.requestState`
/// values (e.g. wrapping `RequestStateCodec::verify`). When verification returns `false`,
/// the request is rejected with `-32602 Invalid params` before entering the handler.
pub fn McpServer::set_request_state_verifier(
  self : McpServer,
  verifier : (String, McpRequestContext) -> Bool,
) -> McpServer {
  self.request_state_verifier = Some(verifier)
  self
}

///|
/// Configures the maximum number of concurrent `subscriptions/listen` streams (default 1024).
pub fn McpServer::set_max_subscriptions(
  self : McpServer,
  max : Int32,
) -> McpServer {
  self.max_subscriptions = if max > 0 { max } else { 1 }
  self
}

///|
/// Returns the configured maximum number of concurrent `subscriptions/listen` streams.
pub fn McpServer::max_subscriptions(self : McpServer) -> Int32 {
  self.max_subscriptions
}

///|
/// Returns the server's advertised `capabilities` JSON object.
pub fn McpServer::capabilities_json(self : McpServer) -> Json {
  self.build_capabilities()
}

///|
/// Returns the JSON `inputSchema` of a registered tool by name (custom tools take precedence).
pub fn McpServer::tool_input_schema_json(
  self : McpServer,
  name : String,
) -> Json? {
  match self.custom_tool_index.get(name) {
    Some(idx) if self.custom_tools[idx].enabled =>
      return Some(self.custom_tools[idx].input_schema)
    _ => ()
  }
  match self.tool_index.get(name) {
    Some(t) if self.app_tool_enabled.get(name).unwrap_or(true) =>
      Some(t.input_schema)
    _ => None
  }
}

///|
/// Returns the pre-scanned `CompiledXMcpHeaders` of an active registered tool in O(1),
/// avoiding per-request JSON Schema traversal during `POST /mcp` `tools/call`.
pub fn McpServer::tool_compiled_x_mcp_headers(
  self : McpServer,
  name : String,
) -> CompiledXMcpHeaders? {
  match self.custom_tool_index.get(name) {
    Some(idx) if self.custom_tools[idx].enabled =>
      return Some(self.custom_tools[idx].x_mcp_headers)
    _ => ()
  }
  if self.app_tool_enabled.get(name).unwrap_or(false) {
    return self.app_tool_x_mcp_headers.get(name)
  }
  None
}

///|
/// Registers an internal event-bus listener (used by `subscriptions/listen` routers).
/// Returns an integer subscription token that can be passed to `unsubscribe_events`.
pub fn McpServer::subscribe_events(
  self : McpServer,
  listener : (ServerEvent) -> Unit,
) -> Int32 {
  let id = self.next_subscriber_id
  self.next_subscriber_id = id + 1
  self.event_subscribers[id] = listener
  id
}

///|
/// Removes a previously registered event-bus listener.
pub fn McpServer::unsubscribe_events(self : McpServer, id : Int32) -> Unit {
  self.event_subscribers.remove(id)
}

///|
/// Publishes a `ServerEvent` to all active `subscriptions/listen` subscribers.
pub fn McpServer::publish_event(self : McpServer, event : ServerEvent) -> Unit {
  let listeners : Array[(ServerEvent) -> Unit] = []
  self.event_subscribers.each((_id, f) => listeners.push(f))
  for f in listeners {
    f(event)
  }
}

///|
/// Gracefully closes every active HTTP `subscriptions/listen` SSE stream,
/// emitting the terminal `SubscriptionsListenResult` frame before closing.
pub fn McpServer::close_subscriptions(self : McpServer) -> Unit {
  let closers : Array[() -> Unit] = []
  self.active_subscription_closers.each((_id, c) => closers.push(c))
  self.active_subscription_closers.clear()
  for close_fn in closers {
    close_fn()
  }
}

///|
/// Returns the number of currently open HTTP `subscriptions/listen` streams.
pub fn McpServer::open_subscription_count(self : McpServer) -> Int32 {
  self.active_subscription_closers.length()
}

///|
/// Returns the server's configured default protocol revision string.
pub fn McpServer::protocol_version(self : McpServer) -> String {
  self.protocol_version
}

///|
/// Registers a transport subscription closer up to `max_subscriptions`.
/// Returns `false` if the subscription capacity limit has been reached.
pub fn McpServer::try_register_subscription_closer(
  self : McpServer,
  key : Int32,
  closer : () -> Unit,
) -> Bool {
  if self.active_subscription_closers.length() >= self.max_subscriptions {
    return false
  }
  self.active_subscription_closers[key] = closer
  true
}

///|
/// Unregisters a transport subscription closer by key.
pub fn McpServer::unregister_subscription_closer(
  self : McpServer,
  key : Int32,
) -> Unit {
  self.active_subscription_closers.remove(key)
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
fn McpServer::emit_legacy_sink_only(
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
fn McpServer::emit_notification(
  self : McpServer,
  meth : String,
  params? : Json,
) -> Unit {
  self.emit_legacy_sink_only(meth, params?)
  self.sessions.each((_id, session) => session.emit_notification(meth, params?))
}

///|
/// Emits `notifications/resources/updated` to subscribed legacy clients AND
/// publishes `ServerEvent::ResourceUpdated(uri)` to 2026 `subscriptions/listen` streams.
pub fn McpServer::notify_resource_updated(
  self : McpServer,
  uri : String,
) -> Unit {
  let params = Json::object(Map([("uri", Json::string(uri))]))
  if self.is_subscribed(uri) {
    self.emit_legacy_sink_only("notifications/resources/updated", params~)
  }
  self.sessions.each((_id, session) => {
    if session.is_subscribed(uri) {
      session.emit_notification("notifications/resources/updated", params~)
    }
  })
  self.publish_event(ServerEvent::ResourceUpdated(uri))
}

///|
/// Emits `notifications/message` via the active transport notification sink if `level >= min_log_level`.
pub fn McpServer::send_log(
  self : McpServer,
  level : McpLogLevel,
  data : Json,
  logger? : String,
) -> Unit {
  let p : Map[String, Json] = Map([
    ("level", Json::string(level.as_str())),
    ("data", data),
  ])
  match logger {
    Some(l) => p["logger"] = Json::string(l)
    None => ()
  }
  let payload = Json::object(p)
  if level.rank() >= self.min_log_level.rank() {
    self.emit_legacy_sink_only("notifications/message", params=payload)
  }
  self.sessions.each((_id, session) => {
    if level.rank() >= session.min_log_level.rank() {
      session.emit_notification("notifications/message", params=payload)
    }
  })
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
    x_mcp_headers: compile_x_mcp_headers(input_schema),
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
  self.invalidate_tools_cache()
  self.emit_notification("notifications/tools/list_changed")
  self.publish_event(ServerEvent::ToolsListChanged)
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
    self.invalidate_tools_cache()
    self.emit_notification("notifications/tools/list_changed")
    self.publish_event(ServerEvent::ToolsListChanged)
  }
  updated
}

///|
pub fn McpServer::remove_tool(self : McpServer, name : String) -> Bool {
  let mut removed = false
  match self.custom_tool_index.get(name) {
    Some(idx) => {
      ignore(self.custom_tools.remove(idx))
      self.custom_tool_index.clear()
      for i = 0; i < self.custom_tools.length(); i = i + 1 {
        self.custom_tool_index[self.custom_tools[i].name] = i
      }
      removed = true
    }
    None => ()
  }
  if self.tool_index.contains(name) {
    self.tool_index.remove(name)
    self.app_tool_enabled.remove(name)
    self.app_tool_x_mcp_headers.remove(name)
    for i = self.tools.length() - 1; i >= 0; i = i - 1 {
      if self.tools[i].name == name {
        ignore(self.tools.remove(i))
      }
    }
    removed = true
  }
  if removed {
    self.invalidate_tools_cache()
    self.emit_notification("notifications/tools/list_changed")
    self.publish_event(ServerEvent::ToolsListChanged)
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
  self.publish_event(ServerEvent::ResourcesListChanged)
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
      self.publish_event(ServerEvent::ResourcesListChanged)
      true
    }
    None => false
  }
}

///|
pub fn McpServer::remove_resource(self : McpServer, uri : String) -> Bool {
  match self.resource_index.get(uri) {
    Some(idx) => {
      ignore(self.resources.remove(idx))
      self.resource_index.clear()
      for i = 0; i < self.resources.length(); i = i + 1 {
        self.resource_index[self.resources[i].info.uri] = i
      }
      self.emit_notification("notifications/resources/list_changed")
      self.publish_event(ServerEvent::ResourcesListChanged)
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
  self.publish_event(ServerEvent::ResourcesListChanged)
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
      self.publish_event(ServerEvent::ResourcesListChanged)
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
      ignore(self.resource_templates.remove(idx))
      self.template_index.clear()
      for i = 0; i < self.resource_templates.length(); i = i + 1 {
        self.template_index[self.resource_templates[i].info.uri_template] = i
      }
      self.emit_notification("notifications/resources/list_changed")
      self.publish_event(ServerEvent::ResourcesListChanged)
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
  self.publish_event(ServerEvent::PromptsListChanged)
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
      self.publish_event(ServerEvent::PromptsListChanged)
      true
    }
    None => false
  }
}

///|
pub fn McpServer::remove_prompt(self : McpServer, name : String) -> Bool {
  match self.prompt_index.get(name) {
    Some(idx) => {
      ignore(self.prompts.remove(idx))
      self.prompt_index.clear()
      for i = 0; i < self.prompts.length(); i = i + 1 {
        self.prompt_index[self.prompts[i].name] = i
      }
      self.emit_notification("notifications/prompts/list_changed")
      self.publish_event(ServerEvent::PromptsListChanged)
      true
    }
    None => false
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
    "tools/call" => {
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
              jsonrpc_err(
                id, err_invalid_params, "tools/call missing tool name",
              ),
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
              Err(
                McpProtocolError::ProtocolError(code~, message~, data~) as perr,
              ) if code == err_url_elicitation_required ||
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
            Some(
              jsonrpc_err(id, err_invalid_params, "Unknown tool: \{tool_name}"),
            ),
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
        let err_detail = resp.body.read_all_text(
          max_bytes=self.max_response_bytes,
        ) catch {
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
    "resources/read" => {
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
              jsonrpc_err(
                id, err_invalid_params, "resources/read requires params",
              ),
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
          jsonrpc_from_protocol_error(
            id,
            McpProtocolError::resource_not_found(uri),
          ),
        ),
        200,
        None,
      )
    }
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
    "prompts/get" => {
      let params = match params_opt {
        Some(p) => p
        None =>
          return (
            Some(
              jsonrpc_err(id, err_invalid_params, "prompts/get requires params"),
            ),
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
    "completion/complete" => {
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
              jsonrpc_err(
                id, err_invalid_params, "completion/complete missing ref",
              ),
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
                Some(
                  jsonrpc_err(id, err_invalid_params, "ref/prompt missing name"),
                ),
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
                None =>
                  (Some(jsonrpc_ok(id, empty_result.to_json())), 200, None)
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
                  jsonrpc_err(
                    id, err_invalid_params, "ref/resource missing uri",
                  ),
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
                None =>
                  (Some(jsonrpc_ok(id, empty_result.to_json())), 200, None)
              }
            _ => (Some(jsonrpc_ok(id, empty_result.to_json())), 200, None)
          }
        }
        _ =>
          (
            Some(
              jsonrpc_err(
                id, err_invalid_params, "Unsupported completion ref type",
              ),
            ),
            200,
            None,
          )
      }
    }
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
