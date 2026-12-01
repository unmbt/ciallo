///|
/// Latest standard MCP protocol version supported by `unmbt/ciallo-mcp`.
pub let latest_protocol_version : String = "2025-11-25"

///|
/// Protocol versions accepted during `initialize` negotiation (newest first).
pub let supported_protocol_versions : Array[String] = [
  "2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05",
]

///|
/// Modern stateless discovery protocol versions (`server/discover`).
pub let modern_protocol_versions : Array[String] = ["2026-07-28"]

///|
/// Standard JSON-RPC 2.0 & MCP protocol error codes.
pub let err_parse_error : Int32 = -32700

///|
pub let err_invalid_request : Int32 = -32600

///|
pub let err_method_not_found : Int32 = -32601

///|
pub let err_invalid_params : Int32 = -32602

///|
pub let err_internal_error : Int32 = -32603

///|
pub let err_server_overloaded : Int32 = -32000

///|
pub let err_url_elicitation_required : Int32 = -32042

///|
/// Structured MCP JSON-RPC protocol error raised by handlers or client RPCs.
#derive(Debug, Eq)
pub(all) suberror McpProtocolError {
  ProtocolError(code~ : Int32, message~ : String, data~ : Json?)
}

///|
pub fn McpProtocolError::invalid_params(
  message : String,
  data? : Json,
) -> McpProtocolError {
  ProtocolError(code=err_invalid_params, message~, data~)
}

///|
/// MCP 2025-11-25 spec: missing resource emits `-32602` with `data: { "uri": uri }`.
pub fn McpProtocolError::resource_not_found(uri : String) -> McpProtocolError {
  ProtocolError(
    code=err_invalid_params,
    message="Resource not found: \{uri}",
    data=Some(Json::object(Map([("uri", Json::string(uri))]))),
  )
}

///|
pub fn McpProtocolError::method_not_found(meth : String) -> McpProtocolError {
  ProtocolError(
    code=err_method_not_found,
    message="Method not found: \{meth}",
    data=None,
  )
}

///|
pub fn McpProtocolError::internal_error(
  message : String,
  data? : Json,
) -> McpProtocolError {
  ProtocolError(code=err_internal_error, message~, data~)
}

///|
pub fn McpProtocolError::unsupported_protocol_version(
  version : String,
) -> McpProtocolError {
  ProtocolError(
    code=err_invalid_params,
    message="Unsupported protocol version: \{version}",
    data=Some(
      Json::object(
        Map([
          (
            "supported",
            Json::array(supported_protocol_versions.map(v => Json::string(v))),
          ),
          ("requested", Json::string(version)),
        ]),
      ),
    ),
  )
}

///|
pub fn McpProtocolError::url_elicitation_required(
  message : String,
  elicitations : Array[ElicitUrlParams],
) -> McpProtocolError {
  ProtocolError(
    code=err_url_elicitation_required,
    message~,
    data=Some(
      Json::object(
        Map([("elicitations", Json::array(elicitations.map(e => e.to_json())))]),
      ),
    ),
  )
}

///|
/// Identifies the active MCP transport executing a request.
#derive(Debug, Eq)
pub(all) enum McpTransport {
  Stdio
  StreamableHttp
}

///|
/// ContextKey bound into `@runtime.Env` so route handlers can distinguish
/// `McpTransport::Stdio` vs `McpTransport::StreamableHttp`.
pub let mcp_transport_key : @runtime.ContextKey[McpTransport] = @runtime.ContextKey::ContextKey(
  "ciallo.mcp.transport",
)

///|
#derive(Debug, Eq)
pub(all) enum IconTheme {
  Light
  Dark
}

///|
pub fn IconTheme::as_str(self : IconTheme) -> String {
  match self {
    Light => "light"
    Dark => "dark"
  }
}

///|
#derive(Debug, Eq)
pub(all) struct McpIcon {
  src : String
  mime_type : String?
  sizes : Array[String]
  theme : IconTheme?
}

///|
pub fn McpIcon::McpIcon(
  src~ : String,
  mime_type? : String,
  sizes~ : Array[String] = [],
  theme? : IconTheme,
) -> McpIcon {
  { src, mime_type, sizes, theme, }
}

///|
pub fn McpIcon::to_json(self : McpIcon) -> Json {
  let m : Map[String, Json] = Map([("src", Json::string(self.src))])
  match self.mime_type {
    Some(mt) => m["mimeType"] = Json::string(mt)
    None => ()
  }
  if !self.sizes.is_empty() {
    m["sizes"] = Json::array(self.sizes.map(s => Json::string(s)))
  }
  match self.theme {
    Some(t) => m["theme"] = Json::string(t.as_str())
    None => ()
  }
  Json::object(m)
}

///|
/// Rich MCP server / client Implementation descriptor (2025-11-25).
#derive(Debug, Eq)
pub(all) struct McpImplementation {
  name : String
  version : String
  title : String?
  description : String?
  website_url : String?
  icons : Array[McpIcon]
}

///|
pub fn McpImplementation::McpImplementation(
  name~ : String,
  version~ : String,
  title? : String,
  description? : String,
  website_url? : String,
  icons~ : Array[McpIcon] = [],
) -> McpImplementation {
  { name, version, title, description, website_url, icons, }
}

///|
pub fn McpImplementation::from_openapi(
  info : @openapi.OpenApiInfo,
) -> McpImplementation {
  {
    name: info.title,
    version: info.version,
    title: Some(info.title),
    description: info.description,
    website_url: None,
    icons: [],
  }
}

///|
pub fn McpImplementation::to_json(self : McpImplementation) -> Json {
  let m : Map[String, Json] = Map([
    ("name", Json::string(self.name)),
    ("version", Json::string(self.version)),
  ])
  match self.title {
    Some(t) => m["title"] = Json::string(t)
    None => ()
  }
  match self.description {
    Some(d) => m["description"] = Json::string(d)
    None => ()
  }
  match self.website_url {
    Some(u) => m["websiteUrl"] = Json::string(u)
    None => ()
  }
  if !self.icons.is_empty() {
    m["icons"] = Json::array(self.icons.map(i => i.to_json()))
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) enum PromptRole {
  User
  Assistant
}

///|
pub fn PromptRole::as_str(self : PromptRole) -> String {
  match self {
    User => "user"
    Assistant => "assistant"
  }
}

///|
pub fn PromptRole::parse(s : StringView) -> PromptRole? {
  match s {
    "user" => Some(User)
    "assistant" => Some(Assistant)
    _ => None
  }
}

///|
/// MCP content / resource annotations (`audience`, `priority`, `lastModified`).
#derive(Debug, Eq)
pub(all) struct McpAnnotations {
  audience : Array[PromptRole]?
  priority : Double?
  last_modified : String?
}

///|
pub fn McpAnnotations::McpAnnotations(
  audience? : Array[PromptRole],
  priority? : Double,
  last_modified? : String,
) -> McpAnnotations {
  { audience, priority, last_modified, }
}

///|
pub fn McpAnnotations::to_json(self : McpAnnotations) -> Json {
  let m : Map[String, Json] = Map([])
  match self.audience {
    Some(aud) =>
      m["audience"] = Json::array(aud.map(r => Json::string(r.as_str())))
    None => ()
  }
  match self.priority {
    Some(p) => m["priority"] = Json::number(p)
    None => ()
  }
  match self.last_modified {
    Some(lm) => m["lastModified"] = Json::string(lm)
    None => ()
  }
  Json::object(m)
}

///|
/// MCP 2025-11-25 ToolAnnotations behavioral hints for LLM hosts.
#derive(Debug, Eq)
pub(all) struct ToolAnnotations {
  title : String?
  read_only_hint : Bool?
  destructive_hint : Bool?
  idempotent_hint : Bool?
  open_world_hint : Bool?
}

///|
pub fn ToolAnnotations::ToolAnnotations(
  title? : String,
  read_only_hint? : Bool,
  destructive_hint? : Bool,
  idempotent_hint? : Bool,
  open_world_hint? : Bool,
) -> ToolAnnotations {
  { title, read_only_hint, destructive_hint, idempotent_hint, open_world_hint, }
}

///|
pub fn ToolAnnotations::to_json(self : ToolAnnotations) -> Json {
  let m : Map[String, Json] = Map([])
  match self.title {
    Some(t) => m["title"] = Json::string(t)
    None => ()
  }
  match self.read_only_hint {
    Some(v) => m["readOnlyHint"] = Json::boolean(v)
    None => ()
  }
  match self.destructive_hint {
    Some(v) => m["destructiveHint"] = Json::boolean(v)
    None => ()
  }
  match self.idempotent_hint {
    Some(v) => m["idempotentHint"] = Json::boolean(v)
    None => ()
  }
  match self.open_world_hint {
    Some(v) => m["openWorldHint"] = Json::boolean(v)
    None => ()
  }
  Json::object(m)
}

///|
/// Text or Base64-encoded binary resource contents.
#derive(Debug, Eq)
pub(all) enum ResourceContents {
  Text(
    uri~ : String,
    mime_type~ : String?,
    text~ : String,
    meta~ : Map[String, Json]?,
  )
  Blob(
    uri~ : String,
    mime_type~ : String?,
    blob~ : String,
    meta~ : Map[String, Json]?,
  )
}

///|
pub fn ResourceContents::text(
  uri~ : String,
  text~ : String,
  mime_type? : String,
  meta? : Map[String, Json],
) -> ResourceContents {
  Text(uri~, mime_type~, text~, meta~)
}

///|
pub fn ResourceContents::blob(
  uri~ : String,
  blob~ : String,
  mime_type? : String,
  meta? : Map[String, Json],
) -> ResourceContents {
  Blob(uri~, mime_type~, blob~, meta~)
}

///|
pub fn ResourceContents::blob_bytes(
  uri~ : String,
  bytes~ : Bytes,
  mime_type? : String,
  meta? : Map[String, Json],
) -> ResourceContents {
  Blob(uri~, mime_type~, blob=@base64.encode(bytes), meta~)
}

///|
pub fn ResourceContents::to_json(self : ResourceContents) -> Json {
  match self {
    Text(uri~, mime_type~, text~, meta~) => {
      let m : Map[String, Json] = Map([
        ("uri", Json::string(uri)),
        ("text", Json::string(text)),
      ])
      match mime_type {
        Some(mt) => m["mimeType"] = Json::string(mt)
        None => ()
      }
      match meta {
        Some(mt) => m["_meta"] = Json::object(mt)
        None => ()
      }
      Json::object(m)
    }
    Blob(uri~, mime_type~, blob~, meta~) => {
      let m : Map[String, Json] = Map([
        ("uri", Json::string(uri)),
        ("blob", Json::string(blob)),
      ])
      match mime_type {
        Some(mt) => m["mimeType"] = Json::string(mt)
        None => ()
      }
      match meta {
        Some(mt) => m["_meta"] = Json::object(mt)
        None => ()
      }
      Json::object(m)
    }
  }
}

///|
/// Static or listed MCP Resource metadata descriptor.
#derive(Debug, Eq)
pub(all) struct McpResourceInfo {
  uri : String
  name : String
  title : String?
  description : String?
  mime_type : String?
  size : Int64?
  icons : Array[McpIcon]
  annotations : McpAnnotations?
  meta : Map[String, Json]?
}

///|
pub fn McpResourceInfo::McpResourceInfo(
  uri~ : String,
  name~ : String,
  title? : String,
  description? : String,
  mime_type? : String,
  size? : Int64,
  icons~ : Array[McpIcon] = [],
  annotations? : McpAnnotations,
  meta? : Map[String, Json],
) -> McpResourceInfo {
  { uri, name, title, description, mime_type, size, icons, annotations, meta, }
}

///|
pub fn McpResourceInfo::to_json(self : McpResourceInfo) -> Json {
  let m : Map[String, Json] = Map([
    ("uri", Json::string(self.uri)),
    ("name", Json::string(self.name)),
  ])
  match self.title {
    Some(t) => m["title"] = Json::string(t)
    None => ()
  }
  match self.description {
    Some(d) => m["description"] = Json::string(d)
    None => ()
  }
  match self.mime_type {
    Some(mt) => m["mimeType"] = Json::string(mt)
    None => ()
  }
  match self.size {
    Some(sz) => m["size"] = Json::number(sz.to_double())
    None => ()
  }
  if !self.icons.is_empty() {
    m["icons"] = Json::array(self.icons.map(i => i.to_json()))
  }
  match self.annotations {
    Some(a) => m["annotations"] = a.to_json()
    None => ()
  }
  match self.meta {
    Some(mt) => m["_meta"] = Json::object(mt)
    None => ()
  }
  Json::object(m)
}

///|
/// RFC 6570 Resource Template metadata descriptor.
#derive(Debug, Eq)
pub(all) struct McpResourceTemplateInfo {
  uri_template : String
  name : String
  title : String?
  description : String?
  mime_type : String?
  icons : Array[McpIcon]
  annotations : McpAnnotations?
  meta : Map[String, Json]?
}

///|
pub fn McpResourceTemplateInfo::McpResourceTemplateInfo(
  uri_template~ : String,
  name~ : String,
  title? : String,
  description? : String,
  mime_type? : String,
  icons~ : Array[McpIcon] = [],
  annotations? : McpAnnotations,
  meta? : Map[String, Json],
) -> McpResourceTemplateInfo {
  {
    uri_template,
    name,
    title,
    description,
    mime_type,
    icons,
    annotations,
    meta,
  }
}

///|
pub fn McpResourceTemplateInfo::to_json(self : McpResourceTemplateInfo) -> Json {
  let m : Map[String, Json] = Map([
    ("uriTemplate", Json::string(self.uri_template)),
    ("name", Json::string(self.name)),
  ])
  match self.title {
    Some(t) => m["title"] = Json::string(t)
    None => ()
  }
  match self.description {
    Some(d) => m["description"] = Json::string(d)
    None => ()
  }
  match self.mime_type {
    Some(mt) => m["mimeType"] = Json::string(mt)
    None => ()
  }
  if !self.icons.is_empty() {
    m["icons"] = Json::array(self.icons.map(i => i.to_json()))
  }
  match self.annotations {
    Some(a) => m["annotations"] = a.to_json()
    None => ()
  }
  match self.meta {
    Some(mt) => m["_meta"] = Json::object(mt)
    None => ()
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct ReadResourceResult {
  contents : Array[ResourceContents]
  meta : Map[String, Json]?
}

///|
pub fn ReadResourceResult::ReadResourceResult(
  contents : Array[ResourceContents],
  meta? : Map[String, Json],
) -> ReadResourceResult {
  { contents, meta, }
}

///|
pub fn ReadResourceResult::to_json(self : ReadResourceResult) -> Json {
  let m : Map[String, Json] = Map([
    ("contents", Json::array(self.contents.map(c => c.to_json()))),
  ])
  match self.meta {
    Some(mt) => m["_meta"] = Json::object(mt)
    None => ()
  }
  Json::object(m)
}

///|
/// Multimodal MCP 2025-11-25 ContentBlock union (`text`, `image`, `audio`, `resource_link`, `resource`).
#derive(Debug, Eq)
pub(all) enum ContentBlock {
  Text(
    text~ : String,
    annotations~ : McpAnnotations?,
    meta~ : Map[String, Json]?,
  )
  Image(
    data~ : String,
    mime_type~ : String,
    annotations~ : McpAnnotations?,
    meta~ : Map[String, Json]?,
  )
  Audio(
    data~ : String,
    mime_type~ : String,
    annotations~ : McpAnnotations?,
    meta~ : Map[String, Json]?,
  )
  ResourceLink(
    uri~ : String,
    name~ : String,
    title~ : String?,
    description~ : String?,
    mime_type~ : String?,
    size~ : Int64?,
    icons~ : Array[McpIcon],
    annotations~ : McpAnnotations?,
    meta~ : Map[String, Json]?,
  )
  EmbeddedResource(
    resource~ : ResourceContents,
    annotations~ : McpAnnotations?,
    meta~ : Map[String, Json]?,
  )
}

///|
pub fn ContentBlock::text(
  text : String,
  annotations? : McpAnnotations,
  meta? : Map[String, Json],
) -> ContentBlock {
  Text(text~, annotations~, meta~)
}

///|
pub fn ContentBlock::image_bytes(
  bytes : Bytes,
  mime_type~ : String,
  annotations? : McpAnnotations,
  meta? : Map[String, Json],
) -> ContentBlock {
  Image(data=@base64.encode(bytes), mime_type~, annotations~, meta~)
}

///|
pub fn ContentBlock::audio_bytes(
  bytes : Bytes,
  mime_type~ : String,
  annotations? : McpAnnotations,
  meta? : Map[String, Json],
) -> ContentBlock {
  Audio(data=@base64.encode(bytes), mime_type~, annotations~, meta~)
}

///|
pub fn ContentBlock::resource_link(
  uri~ : String,
  name~ : String,
  title? : String,
  description? : String,
  mime_type? : String,
  size? : Int64,
  icons~ : Array[McpIcon] = [],
  annotations? : McpAnnotations,
  meta? : Map[String, Json],
) -> ContentBlock {
  ResourceLink(
    uri~,
    name~,
    title~,
    description~,
    mime_type~,
    size~,
    icons~,
    annotations~,
    meta~,
  )
}

///|
pub fn ContentBlock::embedded_resource(
  resource : ResourceContents,
  annotations? : McpAnnotations,
  meta? : Map[String, Json],
) -> ContentBlock {
  EmbeddedResource(resource~, annotations~, meta~)
}

///|
pub fn ContentBlock::to_json(self : ContentBlock) -> Json {
  match self {
    Text(text~, annotations~, meta~) => {
      let m : Map[String, Json] = Map([
        ("type", Json::string("text")),
        ("text", Json::string(text)),
      ])
      match annotations {
        Some(a) => m["annotations"] = a.to_json()
        None => ()
      }
      match meta {
        Some(mt) => m["_meta"] = Json::object(mt)
        None => ()
      }
      Json::object(m)
    }
    Image(data~, mime_type~, annotations~, meta~) => {
      let m : Map[String, Json] = Map([
        ("type", Json::string("image")),
        ("data", Json::string(data)),
        ("mimeType", Json::string(mime_type)),
      ])
      match annotations {
        Some(a) => m["annotations"] = a.to_json()
        None => ()
      }
      match meta {
        Some(mt) => m["_meta"] = Json::object(mt)
        None => ()
      }
      Json::object(m)
    }
    Audio(data~, mime_type~, annotations~, meta~) => {
      let m : Map[String, Json] = Map([
        ("type", Json::string("audio")),
        ("data", Json::string(data)),
        ("mimeType", Json::string(mime_type)),
      ])
      match annotations {
        Some(a) => m["annotations"] = a.to_json()
        None => ()
      }
      match meta {
        Some(mt) => m["_meta"] = Json::object(mt)
        None => ()
      }
      Json::object(m)
    }
    ResourceLink(
      uri~,
      name~,
      title~,
      description~,
      mime_type~,
      size~,
      icons~,
      annotations~,
      meta~,
    ) => {
      let m : Map[String, Json] = Map([
        ("type", Json::string("resource_link")),
        ("uri", Json::string(uri)),
        ("name", Json::string(name)),
      ])
      match title {
        Some(t) => m["title"] = Json::string(t)
        None => ()
      }
      match description {
        Some(d) => m["description"] = Json::string(d)
        None => ()
      }
      match mime_type {
        Some(mt) => m["mimeType"] = Json::string(mt)
        None => ()
      }
      match size {
        Some(sz) => m["size"] = Json::number(sz.to_double())
        None => ()
      }
      if !icons.is_empty() {
        m["icons"] = Json::array(icons.map(i => i.to_json()))
      }
      match annotations {
        Some(a) => m["annotations"] = a.to_json()
        None => ()
      }
      match meta {
        Some(mt) => m["_meta"] = Json::object(mt)
        None => ()
      }
      Json::object(m)
    }
    EmbeddedResource(resource~, annotations~, meta~) => {
      let m : Map[String, Json] = Map([
        ("type", Json::string("resource")),
        ("resource", resource.to_json()),
      ])
      match annotations {
        Some(a) => m["annotations"] = a.to_json()
        None => ()
      }
      match meta {
        Some(mt) => m["_meta"] = Json::object(mt)
        None => ()
      }
      Json::object(m)
    }
  }
}

///|
/// Result of executing a tool (`tools/call`).
#derive(Debug, Eq)
pub(all) struct CallToolResult {
  content : Array[ContentBlock]
  structured_content : Json?
  is_error : Bool
  meta : Map[String, Json]?
}

///|
pub fn CallToolResult::CallToolResult(
  content : Array[ContentBlock],
  structured_content? : Json,
  is_error~ : Bool = false,
  meta? : Map[String, Json],
) -> CallToolResult {
  { content, structured_content, is_error, meta, }
}

///|
pub fn CallToolResult::text(
  text : String,
  is_error~ : Bool = false,
  structured_content? : Json,
) -> CallToolResult {
  {
    content: [ContentBlock::text(text)],
    structured_content,
    is_error,
    meta: None,
  }
}

///|
pub fn CallToolResult::json(
  value : Json,
  is_error~ : Bool = false,
) -> CallToolResult {
  {
    content: [ContentBlock::text(value.stringify())],
    structured_content: Some(value),
    is_error,
    meta: None,
  }
}

///|
pub fn CallToolResult::to_json(self : CallToolResult) -> Json {
  let m : Map[String, Json] = Map([
    ("content", Json::array(self.content.map(b => b.to_json()))),
    ("isError", Json::boolean(self.is_error)),
  ])
  match self.structured_content {
    Some(sc) => m["structuredContent"] = sc
    None => ()
  }
  match self.meta {
    Some(mt) => m["_meta"] = Json::object(mt)
    None => ()
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct PromptArgument {
  name : String
  description : String?
  required : Bool
}

///|
pub fn PromptArgument::PromptArgument(
  name~ : String,
  description? : String,
  required~ : Bool = false,
) -> PromptArgument {
  { name, description, required, }
}

///|
pub fn PromptArgument::to_json(self : PromptArgument) -> Json {
  let m : Map[String, Json] = Map([("name", Json::string(self.name))])
  match self.description {
    Some(d) => m["description"] = Json::string(d)
    None => ()
  }
  if self.required {
    m["required"] = Json::boolean(true)
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct PromptMessage {
  role : PromptRole
  content : ContentBlock
}

///|
pub fn PromptMessage::PromptMessage(
  role~ : PromptRole,
  content~ : ContentBlock,
) -> PromptMessage {
  { role, content, }
}

///|
pub fn PromptMessage::user_text(text : String) -> PromptMessage {
  { role: PromptRole::User, content: ContentBlock::text(text), }
}

///|
pub fn PromptMessage::assistant_text(text : String) -> PromptMessage {
  { role: PromptRole::Assistant, content: ContentBlock::text(text), }
}

///|
pub fn PromptMessage::to_json(self : PromptMessage) -> Json {
  Json::object(
    Map([
      ("role", Json::string(self.role.as_str())),
      ("content", self.content.to_json()),
    ]),
  )
}

///|
#derive(Debug, Eq)
pub(all) struct GetPromptResult {
  description : String?
  messages : Array[PromptMessage]
  meta : Map[String, Json]?
}

///|
pub fn GetPromptResult::GetPromptResult(
  messages : Array[PromptMessage],
  description? : String,
  meta? : Map[String, Json],
) -> GetPromptResult {
  { description, messages, meta, }
}

///|
pub fn GetPromptResult::to_json(self : GetPromptResult) -> Json {
  let m : Map[String, Json] = Map([
    ("messages", Json::array(self.messages.map(msg => msg.to_json()))),
  ])
  match self.description {
    Some(d) => m["description"] = Json::string(d)
    None => ()
  }
  match self.meta {
    Some(mt) => m["_meta"] = Json::object(mt)
    None => ()
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct CompleteContext {
  arguments : Map[String, String]
}

///|
pub fn CompleteContext::CompleteContext(
  arguments~ : Map[String, String] = Map([]),
) -> CompleteContext {
  { arguments, }
}

///|
#derive(Debug, Eq)
pub(all) struct CompleteResult {
  values : Array[String]
  total : Int32?
  has_more : Bool?
}

///|
pub fn CompleteResult::CompleteResult(
  values : Array[String],
  total? : Int32,
  has_more? : Bool,
) -> CompleteResult {
  { values, total, has_more, }
}

///|
/// MCP spec caps `completion.values` at 100 items and adjusts `total` / `hasMore`.
pub fn CompleteResult::to_json(self : CompleteResult) -> Json {
  let total_count = match self.total {
    Some(t) => t
    None => self.values.length()
  }
  let capped : Array[String] = []
  let limit = if self.values.length() > 100 {
    100
  } else {
    self.values.length()
  }
  for i = 0; i < limit; i = i + 1 {
    capped.push(self.values[i])
  }
  let effective_has_more = match self.has_more {
    Some(hm) => hm || self.values.length() > 100
    None => total_count > capped.length()
  }
  let comp : Map[String, Json] = Map([
    ("values", Json::array(capped.map(v => Json::string(v)))),
    ("total", Json::number(total_count.to_double())),
    ("hasMore", Json::boolean(effective_has_more)),
  ])
  Json::object(Map([("completion", Json::object(comp))]))
}

///|
/// RFC-5424 8-level MCP Logging severity.
#derive(Debug, Eq)
pub(all) enum McpLogLevel {
  Debug
  Info
  Notice
  Warning
  Error
  Critical
  Alert
  Emergency
}

///|
pub fn McpLogLevel::as_str(self : McpLogLevel) -> String {
  match self {
    Debug => "debug"
    Info => "info"
    Notice => "notice"
    Warning => "warning"
    Error => "error"
    Critical => "critical"
    Alert => "alert"
    Emergency => "emergency"
  }
}

///|
pub fn McpLogLevel::rank(self : McpLogLevel) -> Int32 {
  match self {
    Debug => 0
    Info => 1
    Notice => 2
    Warning => 3
    Error => 4
    Critical => 5
    Alert => 6
    Emergency => 7
  }
}

///|
pub fn McpLogLevel::parse(s : StringView) -> McpLogLevel? {
  match s {
    "debug" => Some(Debug)
    "info" => Some(Info)
    "notice" => Some(Notice)
    "warning" => Some(Warning)
    "error" => Some(Error)
    "critical" => Some(Critical)
    "alert" => Some(Alert)
    "emergency" => Some(Emergency)
    _ => None
  }
}

///|
/// Client filesystem / workspace root returned by `roots/list`.
#derive(Debug, Eq)
pub(all) struct McpRoot {
  uri : String
  name : String?
}

///|
pub fn McpRoot::McpRoot(uri~ : String, name? : String) -> McpRoot {
  { uri, name, }
}

///|
pub fn McpRoot::to_json(self : McpRoot) -> Json {
  let m : Map[String, Json] = Map([("uri", Json::string(self.uri))])
  match self.name {
    Some(n) => m["name"] = Json::string(n)
    None => ()
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct ModelHint {
  name : String?
}

///|
pub fn ModelHint::ModelHint(name? : String) -> ModelHint {
  { name, }
}

///|
pub fn ModelHint::to_json(self : ModelHint) -> Json {
  let m : Map[String, Json] = Map([])
  match self.name {
    Some(n) => m["name"] = Json::string(n)
    None => ()
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct ModelPreferences {
  hints : Array[ModelHint]
  cost_priority : Double?
  speed_priority : Double?
  intelligence_priority : Double?
}

///|
pub fn ModelPreferences::ModelPreferences(
  hints~ : Array[ModelHint] = [],
  cost_priority? : Double,
  speed_priority? : Double,
  intelligence_priority? : Double,
) -> ModelPreferences {
  { hints, cost_priority, speed_priority, intelligence_priority, }
}

///|
pub fn ModelPreferences::to_json(self : ModelPreferences) -> Json {
  let m : Map[String, Json] = Map([])
  if !self.hints.is_empty() {
    m["hints"] = Json::array(self.hints.map(h => h.to_json()))
  }
  match self.cost_priority {
    Some(v) => m["costPriority"] = Json::number(v)
    None => ()
  }
  match self.speed_priority {
    Some(v) => m["speedPriority"] = Json::number(v)
    None => ()
  }
  match self.intelligence_priority {
    Some(v) => m["intelligencePriority"] = Json::number(v)
    None => ()
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct SamplingMessage {
  role : PromptRole
  content : ContentBlock
}

///|
pub fn SamplingMessage::SamplingMessage(
  role~ : PromptRole,
  content~ : ContentBlock,
) -> SamplingMessage {
  { role, content, }
}

///|
pub fn SamplingMessage::to_json(self : SamplingMessage) -> Json {
  Json::object(
    Map([
      ("role", Json::string(self.role.as_str())),
      ("content", self.content.to_json()),
    ]),
  )
}

///|
#derive(Debug, Eq)
pub(all) struct CreateMessageParams {
  messages : Array[SamplingMessage]
  max_tokens : Int32
  system_prompt : String?
  model_preferences : ModelPreferences?
  temperature : Double?
  stop_sequences : Array[String]
  include_context : String?
  metadata : Json?
}

///|
pub fn CreateMessageParams::CreateMessageParams(
  messages~ : Array[SamplingMessage],
  max_tokens~ : Int32,
  system_prompt? : String,
  model_preferences? : ModelPreferences,
  temperature? : Double,
  stop_sequences~ : Array[String] = [],
  include_context? : String,
  metadata? : Json,
) -> CreateMessageParams {
  {
    messages,
    max_tokens,
    system_prompt,
    model_preferences,
    temperature,
    stop_sequences,
    include_context,
    metadata,
  }
}

///|
pub fn CreateMessageParams::to_json(self : CreateMessageParams) -> Json {
  let m : Map[String, Json] = Map([
    ("messages", Json::array(self.messages.map(msg => msg.to_json()))),
    ("maxTokens", Json::number(self.max_tokens.to_double())),
  ])
  match self.system_prompt {
    Some(sp) => m["systemPrompt"] = Json::string(sp)
    None => ()
  }
  match self.model_preferences {
    Some(mp) => m["modelPreferences"] = mp.to_json()
    None => ()
  }
  match self.temperature {
    Some(t) => m["temperature"] = Json::number(t)
    None => ()
  }
  if !self.stop_sequences.is_empty() {
    m["stopSequences"] = Json::array(
      self.stop_sequences.map(s => Json::string(s)),
    )
  }
  match self.include_context {
    Some(ic) => m["includeContext"] = Json::string(ic)
    None => ()
  }
  match self.metadata {
    Some(md) => m["metadata"] = md
    None => ()
  }
  Json::object(m)
}

///|
#derive(Debug, Eq)
pub(all) struct CreateMessageResult {
  role : PromptRole
  content : ContentBlock
  model : String
  stop_reason : String?
}

///|
#derive(Debug, Eq)
pub(all) enum ElicitAction {
  Accept
  Decline
  Cancel
}

///|
pub fn ElicitAction::as_str(self : ElicitAction) -> String {
  match self {
    Accept => "accept"
    Decline => "decline"
    Cancel => "cancel"
  }
}

///|
pub fn ElicitAction::parse(s : StringView) -> ElicitAction? {
  match s {
    "accept" => Some(Accept)
    "decline" => Some(Decline)
    "cancel" => Some(Cancel)
    _ => None
  }
}

///|
#derive(Debug, Eq)
pub(all) struct ElicitFormParams {
  message : String
  requested_schema : Json
}

///|
pub fn ElicitFormParams::ElicitFormParams(
  message~ : String,
  requested_schema~ : Json,
) -> ElicitFormParams {
  { message, requested_schema, }
}

///|
pub fn ElicitFormParams::to_json(self : ElicitFormParams) -> Json {
  Json::object(
    Map([
      ("mode", Json::string("form")),
      ("message", Json::string(self.message)),
      ("requestedSchema", self.requested_schema),
    ]),
  )
}

///|
#derive(Debug, Eq)
pub(all) struct ElicitUrlParams {
  message : String
  elicitation_id : String
  url : String
}

///|
pub fn ElicitUrlParams::ElicitUrlParams(
  message~ : String,
  elicitation_id~ : String,
  url~ : String,
) -> ElicitUrlParams {
  { message, elicitation_id, url, }
}

///|
pub fn ElicitUrlParams::to_json(self : ElicitUrlParams) -> Json {
  Json::object(
    Map([
      ("mode", Json::string("url")),
      ("message", Json::string(self.message)),
      ("elicitationId", Json::string(self.elicitation_id)),
      ("url", Json::string(self.url)),
    ]),
  )
}

///|
#derive(Debug, Eq)
pub(all) struct ElicitResult {
  action : ElicitAction
  content : Map[String, Json]?
}

///|
fn parse_content_block(raw : Json) -> ContentBlock raise McpProtocolError {
  match raw {
    Object(m) =>
      match m.get("type") {
        Some(String("text")) => {
          let text = match m.get("text") {
            Some(String(s)) => s
            _ => ""
          }
          ContentBlock::text(text)
        }
        Some(String("image")) => {
          let data = match m.get("data") {
            Some(String(s)) => s
            _ => ""
          }
          let mime_type = match m.get("mimeType") {
            Some(String(s)) => s
            _ => "application/octet-stream"
          }
          ContentBlock::Image(data~, mime_type~, annotations=None, meta=None)
        }
        Some(String("audio")) => {
          let data = match m.get("data") {
            Some(String(s)) => s
            _ => ""
          }
          let mime_type = match m.get("mimeType") {
            Some(String(s)) => s
            _ => "application/octet-stream"
          }
          ContentBlock::Audio(data~, mime_type~, annotations=None, meta=None)
        }
        _ => ContentBlock::text(raw.stringify())
      }
    _ =>
      raise McpProtocolError::internal_error(
        "Invalid ContentBlock in client response",
      )
  }
}

///|
/// Per-request execution context passed to custom Tool, Resource, and Prompt handlers.
/// Supports progress notifications, log notifications, and bidirectional server->client RPC.
pub struct McpRequestContext {
  env : @runtime.Env
  exec_ctx : @runtime.ExecutionContext
  headers : @http.Headers
  transport : McpTransport
  progress_token : Json?
  meta : Map[String, Json]?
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
/// Emit `notifications/message` respecting the server's active `logging/setLevel` threshold.
pub fn McpRequestContext::send_log(
  self : McpRequestContext,
  level : McpLogLevel,
  data : Json,
  logger? : String,
) -> Unit {
  let min_level = (self.get_min_log_level)()
  if level.rank() < min_level.rank() {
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
/// Send a raw server->client JSON-RPC request over a bidirectional transport (e.g. stdio).
pub async fn McpRequestContext::send_client_request(
  self : McpRequestContext,
  meth : String,
  params? : Json,
) -> Json raise McpProtocolError {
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
  match result {
    Object(m) =>
      match m.get("roots") {
        Some(Array(items)) => {
          let out : Array[McpRoot] = []
          for item in items {
            match item {
              Object(ro) =>
                match ro.get("uri") {
                  Some(String(uri)) => {
                    let name = match ro.get("name") {
                      Some(String(n)) => Some(n)
                      _ => None
                    }
                    out.push({ uri, name, })
                  }
                  _ => ()
                }
              _ => ()
            }
          }
          out
        }
        _ => []
      }
    _ =>
      raise McpProtocolError::internal_error(
        "Invalid roots/list response from client",
      )
  }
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
  match result {
    Object(m) => {
      let role = match m.get("role") {
        Some(String(r)) => PromptRole::parse(r).unwrap_or(PromptRole::Assistant)
        _ => PromptRole::Assistant
      }
      let content = match m.get("content") {
        Some(c) => parse_content_block(c)
        None => ContentBlock::text("")
      }
      let model = match m.get("model") {
        Some(String(s)) => s
        _ => ""
      }
      let stop_reason = match m.get("stopReason") {
        Some(String(s)) => Some(s)
        _ => None
      }
      { role, content, model, stop_reason, }
    }
    _ =>
      raise McpProtocolError::internal_error(
        "Invalid sampling/createMessage response from client",
      )
  }
}

///|
fn parse_elicit_result(result : Json) -> ElicitResult raise McpProtocolError {
  match result {
    Object(m) => {
      let action = match m.get("action") {
        Some(String(a)) =>
          match ElicitAction::parse(a) {
            Some(parsed) => parsed
            None =>
              raise McpProtocolError::internal_error(
                "Unknown elicitation action: \{a}",
              )
          }
        _ =>
          raise McpProtocolError::internal_error(
            "Missing action in elicitation/create response",
          )
      }
      let content = match m.get("content") {
        Some(Object(c)) => Some(c)
        _ => None
      }
      { action, content, }
    }
    _ =>
      raise McpProtocolError::internal_error(
        "Invalid elicitation/create response from client",
      )
  }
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
