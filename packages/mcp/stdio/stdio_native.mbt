///|
/// Starts the MCP Stdio server bound to process `stdin` / `stdout` (Native & Wasm targets).
pub async fn serve_stdio(
  server : @ciallo_mcp.McpServer,
  options~ : StdioServerOptions = StdioServerOptions::StdioServerOptions(),
  env? : @runtime.Env,
) -> Unit {
  if options.install_signal_handlers {
    install_shutdown_signals()
  }
  let resolved_env = match env {
    Some(e) => e
    None => env_from_process()
  }
  serve_io(
    server,
    @async_stdio.stdin,
    @async_stdio.stdout,
    options~,
    env=resolved_env,
  )
}
