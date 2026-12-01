///|
/// Synchronous `@ciallo_log.LogSink` that bridges structured `ciallo-log` records
/// into MCP `notifications/message` frames (respecting `logging/setLevel`),
/// never writing raw text to `stdout`.
pub struct McpLogSink {
  priv mut server_opt : @ciallo_mcp.McpServer?
  priv logger_name : String?
}

///|
pub fn McpLogSink::McpLogSink(
  server? : @ciallo_mcp.McpServer,
  logger? : String,
) -> McpLogSink {
  { server_opt: server, logger_name: logger, }
}

///|
/// Attaches (or rebinds) this sink to an `McpServer` after `McpServer::from_app`.
pub fn McpLogSink::bind(
  self : McpLogSink,
  server : @ciallo_mcp.McpServer,
) -> Unit {
  self.server_opt = Some(server)
}

///|
fn map_ciallo_level_to_mcp(level_str : String) -> @ciallo_mcp.McpLogLevel {
  match level_str.to_upper() {
    "TRACE" | "DEBUG" => @ciallo_mcp.McpLogLevel::Debug
    "INFO" => @ciallo_mcp.McpLogLevel::Info
    "WARN" | "WARNING" => @ciallo_mcp.McpLogLevel::Warning
    "ERROR" => @ciallo_mcp.McpLogLevel::Error
    _ => @ciallo_mcp.McpLogLevel::Info
  }
}

///|
pub impl @ciallo_log.LogSink for McpLogSink with fn write(self, line) -> Unit {
  match self.server_opt {
    None => ()
    Some(server) => {
      let parsed_opt : Json? = Some(@json.parse(line)) catch { _ => None }
      match parsed_opt {
        Some(Object(m)) => {
          let level = match m.get("level") {
            Some(String(s)) => map_ciallo_level_to_mcp(s)
            _ => @ciallo_mcp.McpLogLevel::Info
          }
          server.send_log(level, Json::object(m), logger?=self.logger_name)
        }
        Some(other) =>
          server.send_log(
            @ciallo_mcp.McpLogLevel::Info,
            other,
            logger?=self.logger_name,
          )
        None =>
          server.send_log(
            @ciallo_mcp.McpLogLevel::Info,
            Json::string(line),
            logger?=self.logger_name,
          )
      }
    }
  }
}
