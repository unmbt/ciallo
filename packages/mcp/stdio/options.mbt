///|
/// How `serve_io` / `serve_stdio` handles a 2025-era (envelope-less) opening exchange
/// (matches `@modelcontextprotocol/server/stdio` `ServeStdioOptions.legacy`).
#derive(Debug, Eq)
#non_exhaustive
pub(all) enum LegacyStdioMode {
  Serve
  Reject
}

///|
/// Configuration for the production MCP Stdio transport (`serve_io` / `serve_stdio`).
pub(all) struct StdioServerOptions {
  max_concurrency : Int32
  max_pending : Int32
  max_message_bytes : Int32
  request_timeout_ms : Int32?
  client_request_timeout_ms : Int32
  shutdown_timeout_ms : Int32
  install_signal_handlers : Bool
  bearer_token_env : String?
  base_headers : @http.Headers
  legacy_mode : LegacyStdioMode
  max_subscriptions : Int32?
}

///|
pub fn StdioServerOptions::StdioServerOptions(
  max_concurrency~ : Int32 = 16,
  max_pending~ : Int32 = 64,
  max_message_bytes~ : Int32 = 4 * 1024 * 1024,
  request_timeout_ms? : Int32,
  client_request_timeout_ms~ : Int32 = 30_000,
  shutdown_timeout_ms~ : Int32 = 5000,
  install_signal_handlers~ : Bool = true,
  bearer_token_env? : String,
  base_headers~ : @http.Headers = @http.Headers::Headers(),
  legacy_mode~ : LegacyStdioMode = LegacyStdioMode::Serve,
  max_subscriptions? : Int32,
) -> StdioServerOptions {
  {
    max_concurrency: if max_concurrency > 0 {
      max_concurrency
    } else {
      1
    },
    max_pending: if max_pending > 0 {
      max_pending
    } else {
      1
    },
    max_message_bytes: if max_message_bytes > 0 {
      max_message_bytes
    } else {
      1024
    },
    request_timeout_ms: match request_timeout_ms {
      Some(ms) if ms > 0 => Some(ms)
      _ => None
    },
    client_request_timeout_ms: if client_request_timeout_ms > 0 {
      client_request_timeout_ms
    } else {
      30_000
    },
    shutdown_timeout_ms: if shutdown_timeout_ms > 0 {
      shutdown_timeout_ms
    } else {
      1
    },
    install_signal_handlers,
    bearer_token_env,
    base_headers,
    legacy_mode,
    max_subscriptions,
  }
}

///|
/// Captures current process environment variables into a `@runtime.Env`
/// across Native, Node.js, Bun, and Wasm runtimes.
pub fn env_from_process() -> @runtime.Env {
  @runtime.Env::Env(vars=@env.get_env_vars())
}
