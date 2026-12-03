///|
/// Native TLS RESP transport over `moonbitlang/core/async/tls`.
/// Retains the underlying `@socket.Tcp` handle so `close()` closes TLS strictly before TCP.
priv struct TlsRedisTransport {
  tcp : @socket.Tcp
  tls : @tls.Tls
  decoder : @resp.RespDecoder
}

///|
impl RedisTransport for TlsRedisTransport with fn send_raw(self, payload) -> Unit raise @codec.DataError {
  self.tls.write(payload[:]) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "Redis TLS write failed: \{Repr(err)}",
      )
  }
}

///|
impl RedisTransport for TlsRedisTransport with fn recv_resp(self) -> @resp.RespValue raise @codec.DataError {
  for ;; {
    match self.decoder.next_frame() {
      Some(frame) => return frame
      None => {
        let chunk = self.tls.read() catch {
          err =>
            raise @codec.DataError::ConnectionFailed(
              "Redis TLS read failed: \{Repr(err)}",
            )
        }
        match chunk {
          Some(bytes) => self.decoder.feed(bytes[:])
          None =>
            raise @codec.DataError::ConnectionFailed(
              "Redis TLS server closed connection unexpectedly",
            )
        }
      }
    }
  }
}

///|
impl RedisTransport for TlsRedisTransport with fn close(self) -> Unit {
  // Always close TLS strictly BEFORE underlying TCP socket, even under sticky cancellation.
  defer {
    self.tls.close()
    self.tcp.close()
  }
  @async.pause()
}

///|
fn check_redis_tls_supported(_config : RedisConfig) -> @codec.DataError? {
  None
}

///|
async fn upgrade_redis_tcp_to_tls(
  tcp : @socket.Tcp,
  config : RedisConfig,
) -> &RedisTransport raise @codec.DataError {
  errdefer tcp.close()
  let tls_conn = @async.with_timeout(config.connect_timeout_ms, () => {
    @tls.Tls::client(tcp, host=config.host, sni=true)
  }) catch {
    err =>
      raise @codec.DataError::ConnectionFailed(
        "Redis TLS handshake failed for \{config.host}:\{config.port}: \{Repr(err)}",
      )
  }
  let t : TlsRedisTransport = {
    tcp,
    tls: tls_conn,
    decoder: @resp.RespDecoder::RespDecoder(),
  }
  t as &RedisTransport
}
