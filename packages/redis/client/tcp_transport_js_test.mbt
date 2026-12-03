///|
extern "js" fn js_start_mock_resp_tcp_server() -> @js_async.Promise[
  (Int32, () -> Unit),
] =
  #| async () => {
  #|   const netMod = await import("node:net");
  #|   const net = netMod.default || netMod;
  #|   const server = net.createServer((sock) => {
  #|     let buf = "";
  #|     sock.on("data", (chunk) => {
  #|       buf += chunk.toString("utf8");
  #|       while (buf.includes("\r\n")) {
  #|         if (buf.includes("HELLO")) {
  #|           buf = "";
  #|           sock.write("%1\r\n$6\r\nserver\r\n$5\r\nredis\r\n");
  #|         } else if (buf.includes("PING")) {
  #|           buf = "";
  #|           sock.write("+PONG\r\n");
  #|         } else if (buf.includes("GET")) {
  #|           buf = "";
  #|           sock.write("$5\r\nhello\r\n");
  #|         } else {
  #|           break;
  #|         }
  #|       }
  #|     });
  #|   });
  #|   await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));
  #|   const port = server.address().port;
  #|   return { _0: port | 0, _1: () => { try { server.close(); } catch (_) {} } };
  #| }

///|
async test "JS TCP Redis transport connects over node:net and executes PING/GET" {
  let (port, stop_server) = js_start_mock_resp_tcp_server().wait()
  defer stop_server()
  let redis = @client.RedisClient::connect(
    config=@client.RedisConfig::RedisConfig(
      host="127.0.0.1",
      port~,
      protocol_version=3,
    ),
  )
  defer @async.protect_from_cancel(() => redis.close())
  inspect(redis.ping(), content="PONG")
  debug_inspect(redis.get("greeting"), content="Some(\"hello\")")
}
