///|
async test "UpstashHttpTransport pipelines multiple RESP commands in one HTTP POST" {
  let seen_urls : Array[String] = []
  let seen_bodies : Array[String] = []
  let transport = @client.UpstashHttpTransport::UpstashHttpTransport(
    url="https://demo.upstash.io/",
    token="secret-token",
    post=(url, headers, body) => {
      seen_urls.push(url)
      let mut auth_ok = false
      for h in headers {
        if h.0 == "authorization" && h.1 == "Bearer secret-token" {
          auth_ok = true
        }
      }
      if !auth_ok {
        raise @codec.DataError::AuthFailed("missing bearer header")
      }
      let txt = @utf8.decode(body[:]) catch { _ => "" }
      seen_bodies.push(txt)
      (200, @utf8.encode("[{\"result\":\"OK\"},{\"result\":\"42\"}]"))
    },
  )
  let redis = @client.RedisClient::from_transport(transport)
  let (set_ok, val) = redis.pipe2(
    @client.cmd_set("k1", "42"),
    @client.cmd_get("k1"),
  )
  inspect(set_ok, content="true")
  debug_inspect(val, content="Some(\"42\")")
  inspect(seen_urls[0], content="https://demo.upstash.io/pipeline")
  inspect(seen_bodies[0], content="[[\"SET\",\"k1\",\"42\"],[\"GET\",\"k1\"]]")
}
