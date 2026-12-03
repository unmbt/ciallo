///|
/// Wasm-only guard test: `tls=true` MUST explicitly reject instead of silently downgrading to plaintext.
async test "RedisClient on Wasm rejects tls=true with explicit ConnectionFailed error" {
  let caught = try {
    ignore(
      @client.RedisClient::connect(
        config=@client.RedisConfig::RedisConfig(
          host="127.0.0.1",
          port=6379,
          password="secret",
          tls=true,
        ),
      ),
    )
    false
  } catch {
    @codec.DataError::ConnectionFailed(msg) =>
      msg == "TLS is not supported on Wasm raw socket; use JS/Edge or TLS proxy"
    _ => false
  }
  assert_true(caught)
}
