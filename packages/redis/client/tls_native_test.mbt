///|
/// Native-only tests verifying:
/// 1. `tls=true` actually performs a TLS handshake (first wire byte is 0x16 ClientHello, NEVER plaintext RESP `*`).
/// 2. ACL `username` is sent in both RESP3 (`HELLO 3 AUTH <user> <pass>`) and RESP2 (`AUTH <user> <pass>`).
async test "RedisClient Native tls=true initiates TLS ClientHello instead of plaintext AUTH" {
  let srv = @socket.TcpServer::TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer srv.close()
  let port = srv.local_addr().port.to_int()
  let first_byte : Ref[Byte] = { val: b'\x00', }
  @async.with_task_group(group => {
    group.spawn_bg(allow_failure=true, () => {
      let conn = srv.accept()
      defer conn.close()
      match conn.read() {
        Some(bytes) if !bytes.is_empty() => first_byte.val = bytes[0]
        _ => ()
      }
      // Close immediately so TLS handshake aborts deterministically without hanging
    })
    let failed = try {
      ignore(
        @client.RedisClient::connect(
          config=@client.RedisConfig::RedisConfig(
            host="127.0.0.1",
            port~,
            username="alice",
            password="secret-password",
            tls=true,
            connect_timeout_ms=2000,
          ),
        ),
      )
      false
    } catch {
      @codec.DataError::ConnectionFailed(msg) => msg.contains("TLS")
      _ => false
    }
    assert_true(failed)
  })
  // 0x16 = TLS Handshake record (ClientHello); NEVER 0x2A ('*' RESP plaintext)!
  assert_eq(first_byte.val, b'\x16')
}

///|
async test "RedisClient sends ACL username in RESP3 HELLO 3 AUTH and RESP2 AUTH" {
  let srv = @socket.TcpServer::TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  defer srv.close()
  let port = srv.local_addr().port.to_int()
  let captured_cmds : Array[Array[String]] = []
  @async.with_task_group(group => {
    let server_task = group.spawn(allow_failure=true, () => {
      for _ in 0..<2 {
        let conn = srv.accept()
        let dec = @resp.RespDecoder::RespDecoder()
        let mut got_auth = false
        while !got_auth {
          match conn.read() {
            Some(chunk) => {
              dec.feed(chunk[:])
              while true {
                match dec.next_frame() {
                  Some(@resp.RespValue::Array(items)) => {
                    let parts : Array[String] = []
                    for it in items {
                      match it {
                        @resp.RespValue::BulkString(b) =>
                          parts.push(@utf8.decode(b) catch { _ => "" })
                        _ => ()
                      }
                    }
                    captured_cmds.push(parts)
                    conn.write(b"+OK\r\n")
                    got_auth = true
                  }
                  Some(_) => ()
                  None => break
                }
              }
            }
            None => break
          }
        }
        conn.close()
      }
    })
    // 1. RESP3 with explicit ACL username
    let c3 = @client.RedisClient::connect(
      config=@client.RedisConfig::RedisConfig(
        host="127.0.0.1",
        port~,
        username="svc_worker",
        password="p3",
        protocol_version=3,
      ),
    )
    c3.close()
    // 2. RESP2 with explicit ACL username
    let c2 = @client.RedisClient::connect(
      config=@client.RedisConfig::RedisConfig(
        host="127.0.0.1",
        port~,
        username="legacy_user",
        password="p2",
        protocol_version=2,
      ),
    )
    c2.close()
    ignore(server_task.wait())
  })
  assert_eq(captured_cmds.length(), 2)
  assert_eq(captured_cmds[0], ["HELLO", "3", "AUTH", "svc_worker", "p3"])
  assert_eq(captured_cmds[1], ["AUTH", "legacy_user", "p2"])
}
