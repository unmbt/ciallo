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
