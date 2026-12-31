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
  portable_schema~ : Bool = false,
  title? : String,
  output_schema? : Json,
  annotations? : ToolAnnotations,
  icons~ : Array[McpIcon] = [],
  meta? : Map[String, Json],
  handler~ : async (Map[String, Json], McpRequestContext) -> CallToolResult,
) -> McpServer {
  let effective_schema = if portable_schema {
    flatten_portable_schema(input_schema)
  } else {
    input_schema
  }
  let entry : RegisteredTool = {
    name,
    title,
    description,
    input_schema: effective_schema,
    x_mcp_headers: compile_x_mcp_headers(effective_schema),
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
