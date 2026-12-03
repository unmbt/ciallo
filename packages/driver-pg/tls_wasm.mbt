///|
/// Wasm target TLS stub (Wasm builds connect over plain VPC socket/PgBouncer or require Native/JS TLS).
async fn upgrade_tcp_to_tls(
  tcp : @socket.Tcp,
  host : String,
) -> &PgTransport raise @codec.DataError {
  @async.pause()
  tcp.close()
  raise @codec.DataError::ConnectionFailed(
    "PG TLS upgrade is not supported on wasm target for \{host}; set ssl_mode=Disable or use PgBouncer/Native",
  )
}
