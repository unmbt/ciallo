///|
priv struct PluginMockTransport {
  kv : Map[String, String]
  scripts : Map[String, String]
  outbox : Array[@resp.RespValue]
  mut evalsha_calls : Int32
  mut eval_calls : Int32
  mut closed : Bool
}

///|
impl @redis_client.RedisTransport for PluginMockTransport with fn send_raw(
  self,
  payload,
) -> Unit raise @codec.DataError {
  @async.pause()
  let dec = @resp.RespDecoder::RespDecoder()
  dec.feed(payload[:])
  while true {
    match dec.next_frame() {
      None => break
      Some(@resp.RespValue::Array(items)) => {
        let parts : Array[String] = []
        for it in items {
          match it {
            @resp.RespValue::BulkString(b) =>
              parts.push(@utf8.decode(b) catch { _ => "" })
            @resp.RespValue::SimpleString(s) => parts.push(s)
            _ => ()
          }
        }
        if !parts.is_empty() && parts[0] == "PING" {
          self.outbox.push(@resp.RespValue::SimpleString("PONG"))
        } else if !parts.is_empty() && parts[0] == "SET" && parts.length() >= 3 {
          self.kv[parts[1]] = parts[2]
          self.outbox.push(@resp.RespValue::SimpleString("OK"))
        } else if !parts.is_empty() && parts[0] == "GET" && parts.length() >= 2 {
          match self.kv.get(parts[1]) {
            Some(v) =>
              self.outbox.push(@resp.RespValue::BulkString(@utf8.encode(v)))
            None => self.outbox.push(@resp.RespValue::Null)
          }
        } else if !parts.is_empty() && parts[0] == "DEL" && parts.length() >= 2 {
          self.kv.remove(parts[1])
          self.outbox.push(@resp.RespValue::Integer(1L))
        } else if !parts.is_empty() &&
          parts[0] == "EVALSHA" &&
          parts.length() >= 3 {
          self.evalsha_calls += 1
          let sha = parts[1]
          match self.scripts.get(sha) {
            None =>
              self.outbox.push(
                @resp.RespValue::SimpleError("NOSCRIPT No matching script"),
              )
            Some(src) =>
              if src.contains("DEL") && parts.length() >= 5 {
                let key = parts[3]
                let expected = parts[4]
                match self.kv.get(key) {
                  Some(cur) if cur == expected => {
                    self.kv.remove(key)
                    self.outbox.push(@resp.RespValue::Integer(1L))
                  }
                  _ => self.outbox.push(@resp.RespValue::Integer(0L))
                }
              } else {
                self.outbox.push(
                  @resp.RespValue::Array([
                    @resp.RespValue::Integer(1L),
                    @resp.RespValue::Integer(9L),
                    @resp.RespValue::Integer(20000L),
                    @resp.RespValue::Integer(0L),
                  ]),
                )
              }
          }
        } else if !parts.is_empty() && parts[0] == "EVAL" && parts.length() >= 3 {
          self.eval_calls += 1
          let src = parts[1]
          self.scripts[@redis_client.sha1_str_hex(src)] = src
          if src.contains("DEL") && parts.length() >= 5 {
            let key = parts[3]
            let expected = parts[4]
            match self.kv.get(key) {
              Some(cur) if cur == expected => {
                self.kv.remove(key)
                self.outbox.push(@resp.RespValue::Integer(1L))
              }
              _ => self.outbox.push(@resp.RespValue::Integer(0L))
            }
          } else {
            self.outbox.push(
              @resp.RespValue::Array([
                @resp.RespValue::Integer(1L),
                @resp.RespValue::Integer(9L),
                @resp.RespValue::Integer(20000L),
                @resp.RespValue::Integer(0L),
              ]),
            )
          }
        } else {
          self.outbox.push(@resp.RespValue::SimpleString("OK"))
        }
      }
      Some(_) => ()
    }
  }
}

///|
impl @redis_client.RedisTransport for PluginMockTransport with fn recv_resp(
  self,
) -> @resp.RespValue raise @codec.DataError {
  @async.pause()
  let first = self.outbox[0]
  let rest : Array[@resp.RespValue] = []
  for i in 1..<self.outbox.length() {
    rest.push(self.outbox[i])
  }
  self.outbox.clear()
  for x in rest {
    self.outbox.push(x)
  }
  first
}

///|
impl @redis_client.RedisTransport for PluginMockTransport with fn close(self) -> Unit {
  @async.pause()
  self.closed = true
}

///|
async test "RedisKvStore and CapabilityBundle integrate cleanly with ciallo App" {
  let mock : PluginMockTransport = {
    kv: Map([]),
    scripts: Map([]),
    outbox: [],
    evalsha_calls: 0,
    eval_calls: 0,
    closed: false,
  }
  let client = @redis_client.RedisClient::from_transport(
    mock as &@redis_client.RedisTransport,
  )
  let app = @core.App::App()
    .use_bundle(@redis_plugin.bundle_client(client, namespace_prefix="app:"))
    .get("/kv", ctx => {
      let kv = ctx.state(@redis_plugin.kv_key)
      kv.put("hello", "world", ttl_sec=60)
      let v = kv.get("hello").unwrap_or("missing")
      let wrong_del = kv.delete_if_equals("hello", "other")
      let right_del = kv.delete_if_equals("hello", "world")
      let after = kv.get("hello").unwrap_or("deleted")
      @http.Response::text("\{v}|\{wrong_del}|\{right_del}|\{after}")
    })

  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="/kv",
    headers=@http.Headers::Headers(),
    body=@http.Body::Empty,
  )
  let resp = app.fetch(req)
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "world|false|true|deleted")
  // First delete_if_equals fell back to EVAL once after NOSCRIPT; second used hot EVALSHA
  assert_eq(mock.evalsha_calls, 2)
  assert_eq(mock.eval_calls, 1)

  // PERF-02: redis_eval_lua bridges RedisClient -> EVALSHA-cached evaluator
  let eval_fn = @redis_plugin.redis_eval_lua(client)
  let r1 = eval_fn("return {1, 9, 20000, 0}", ["rl:k"], ["10", "60000"])
  let r2 = eval_fn("return {1, 9, 20000, 0}", ["rl:k"], ["10", "60000"])
  assert_eq(r1, [1L, 9L, 20000L, 0L])
  assert_eq(r2, [1L, 9L, 20000L, 0L])
  assert_eq(mock.evalsha_calls, 4)
  assert_eq(mock.eval_calls, 2)

  let checks = app.health_checks()
  assert_eq(checks.length(), 1)
  let hs = checks[0].check()
  assert_true(hs.ok)
  assert_eq(hs.detail, Some("PONG"))

  // PERF-01: RedisLifecycle::run_background activates dedicated background flusher
  @async.with_task_group(group => {
    app.start_lifecycles(group~)
    @async.pause()
    assert_true(client.is_background_flusher_active())
    assert_eq(client.ping(), "PONG")
    app.stop_lifecycles()
  })
  assert_true(mock.closed)
}
