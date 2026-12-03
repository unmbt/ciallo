///|
/// Wasm raw-socket TLS guard: strictly forbids silent plaintext downgrade when `tls=true`.
fn check_redis_tls_supported(config : RedisConfig) -> @codec.DataError? {
  if config.tls {
    Some(
      @codec.DataError::ConnectionFailed(
        "TLS is not supported on Wasm raw socket; use JS/Edge or TLS proxy",
      ),
    )
  } else {
    None
  }
}

///|
async fn upgrade_redis_tcp_to_tls(
  tcp : @socket.Tcp,
  _config : RedisConfig,
) -> &RedisTransport raise @codec.DataError {
  @async.pause()
  tcp.close()
  raise @codec.DataError::ConnectionFailed(
    "TLS is not supported on Wasm raw socket; use JS/Edge or TLS proxy",
  )
}
