///|
fn be_i32(buf : Array[Byte], v : Int32) -> Unit {
  buf.push(((v >> 24) & 0xFF).to_byte())
  buf.push(((v >> 16) & 0xFF).to_byte())
  buf.push(((v >> 8) & 0xFF).to_byte())
  buf.push((v & 0xFF).to_byte())
}

///|
fn be_i16(buf : Array[Byte], v : Int32) -> Unit {
  buf.push(((v >> 8) & 0xFF).to_byte())
  buf.push((v & 0xFF).to_byte())
}

///|
fn push_cstr(buf : Array[Byte], s : String) -> Unit {
  for b in @utf8.encode(s) {
    buf.push(b)
  }
  buf.push(b'\x00')
}

///|
fn server_frame(tag : Byte, payload : Array[Byte]) -> Bytes {
  let out : Array[Byte] = [tag]
  be_i32(out, payload.length() + 4)
  for b in payload {
    out.push(b)
  }
  Bytes::from_array(out)
}

///|
fn msg_auth_ok() -> Bytes {
  let p : Array[Byte] = []
  be_i32(p, 0)
  server_frame(b'R', p)
}

///|
fn msg_backend_key(pid : Int32, secret : Int32) -> Bytes {
  let p : Array[Byte] = []
  be_i32(p, pid)
  be_i32(p, secret)
  server_frame(b'K', p)
}

///|
fn msg_ready(status : Byte) -> Bytes {
  server_frame(b'Z', [status])
}

///|
fn msg_parse_complete() -> Bytes {
  server_frame(b'1', [])
}

///|
fn msg_bind_complete() -> Bytes {
  server_frame(b'2', [])
}

///|
fn msg_row_desc_id_name() -> Bytes {
  let p : Array[Byte] = []
  be_i16(p, 2)
  // column 0: id (int8, oid=20)
  push_cstr(p, "id")
  be_i32(p, 0)
  be_i16(p, 1)
  be_i32(p, 20)
  be_i16(p, 8)
  be_i32(p, -1)
  be_i16(p, 0)
  // column 1: name (text, oid=25)
  push_cstr(p, "name")
  be_i32(p, 0)
  be_i16(p, 2)
  be_i32(p, 25)
  be_i16(p, -1)
  be_i32(p, -1)
  be_i16(p, 0)
  server_frame(b'T', p)
}

///|
fn msg_data_row(vals : Array[String]) -> Bytes {
  let p : Array[Byte] = []
  be_i16(p, vals.length())
  for v in vals {
    let b = @utf8.encode(v)
    be_i32(p, b.length())
    for byte in b {
      p.push(byte)
    }
  }
  server_frame(b'D', p)
}

///|
fn msg_command_complete(tag : String) -> Bytes {
  let p : Array[Byte] = []
  push_cstr(p, tag)
  server_frame(b'C', p)
}

///|
fn join_bytes(chunks : Array[Bytes]) -> Bytes {
  let buf = Buffer()
  for c in chunks {
    buf.write_bytesview(c[:])
  }
  buf.to_bytes()
}

///|
test "PgConfig::from_url parses credentials, port, IPv6, and sslmode" {
  let cfg = @pg.PgConfig::from_url(
    "postgres://alice:s%40cret@db.example.com:6432/prod_db?sslmode=require&application_name=api",
  )
  inspect(cfg.user, content="alice")
  inspect(cfg.password, content="s@cret")
  inspect(cfg.host, content="db.example.com")
  inspect(cfg.port, content="6432")
  inspect(cfg.database, content="prod_db")
  debug_inspect(cfg.ssl_mode, content="Require")
  inspect(cfg.application_name, content="api")

  let v6 = @pg.PgConfig::from_url(
    "postgresql://[::1]:5433/local?sslmode=disable",
  )
  inspect(v6.host, content="::1")
  inspect(v6.port, content="5433")
  debug_inspect(v6.ssl_mode, content="Disable")
}

///|
async test "PgDriver prepared statement LRU cache skips Parse on repeated query" {
  let parse_count = Ref(0)
  let bind_count = Ref(0)
  let connector = @pg.PgConnector::PgConnector(open=_cfg => {
    let step = Ref(0)
    let transport = @pg.MockPgTransport::MockPgTransport(responder=frame => {
      if step.val == 0 {
        step.val = 1
        return [
          join_bytes([
            msg_auth_ok(),
            msg_backend_key(4242, 9988),
            msg_ready(b'I'),
          ]),
        ]
      }
      // Count leading Parse ('P') vs Bind ('B') in the extended pipeline batch
      if frame.length() > 0 && frame[0] == b'P' {
        parse_count.val += 1
        bind_count.val += 1
        [
          join_bytes([
            msg_parse_complete(),
            msg_row_desc_id_name(),
            msg_bind_complete(),
            msg_data_row(["7", "Ada"]),
            msg_command_complete("SELECT 1"),
            msg_ready(b'I'),
          ]),
        ]
      } else if frame.length() > 0 && frame[0] == b'B' {
        bind_count.val += 1
        [
          join_bytes([
            msg_bind_complete(),
            msg_data_row(["8", "Grace"]),
            msg_command_complete("SELECT 1"),
            msg_ready(b'I'),
          ]),
        ]
      } else {
        [msg_ready(b'I')]
      }
    })
    transport as &@pg.PgTransport
  })
  let cfg = @pg.PgConfig::PgConfig(ssl_mode=@pg.SslMode::Disable)
  let driver = @pg.PgDriver::with_connector(cfg, connector)
  defer @async.protect_from_cancel(() => driver.close())

  let r1 = @driver.SqlDriver::query_rows(
    driver,
    "SELECT id, name FROM users WHERE id = $1",
    [@orm_schema.SqlValue::Int64(7L)],
  )
  inspect(r1.length(), content="1")
  debug_inspect(r1[0].get_at(0), content="Int64(7)")
  debug_inspect(r1[0].get_at(1), content="Text(\"Ada\")")

  // Second identical SQL hits the prepared statement cache and skips Parse/Describe
  let r2 = @driver.SqlDriver::query_rows(
    driver,
    "SELECT id, name FROM users WHERE id = $1",
    [@orm_schema.SqlValue::Int64(8L)],
  )
  inspect(r2.length(), content="1")
  debug_inspect(r2[0].get_at(1), content="Text(\"Grace\")")
  inspect(parse_count.val, content="1")
  inspect(bind_count.val, content="2")
}

///|
async test "PgDriver cancellation propagation taints lease and sends CancelRequest" {
  let cancelled_keys : Array[(Int32, Int32)] = []
  let created_transports : Array[@pg.MockPgTransport] = []
  let connector = @pg.PgConnector::PgConnector(
    open=_cfg => {
      let step = Ref(0)
      let t = @pg.MockPgTransport::MockPgTransport(responder=_frame => {
        if step.val == 0 {
          step.val = 1
          return [
            join_bytes([
              msg_auth_ok(),
              msg_backend_key(777, 1337),
              msg_ready(b'I'),
            ]),
          ]
        }
        // Return no data so read_chunk terminates / simulates protocol failure mid-flight
        []
      })
      created_transports.push(t)
      t as &@pg.PgTransport
    },
    cancel=(_cfg, pid, secret) => cancelled_keys.push((pid, secret)),
  )
  let cfg = @pg.PgConfig::PgConfig(ssl_mode=@pg.SslMode::Disable)
  let driver = @pg.PgDriver::with_connector(cfg, connector)
  defer @async.protect_from_cancel(() => driver.close())

  try
    ignore(@driver.SqlDriver::query_rows(driver, "SELECT pg_sleep(60)", []))
  catch {
    _ => ()
  } noraise {
    _ => fail("expected failure")
  }
  inspect(cancelled_keys.length(), content="1")
  inspect(cancelled_keys[0].0, content="777")
  inspect(cancelled_keys[0].1, content="1337")
  inspect(created_transports[0].is_closed(), content="true")
}

///|
async test "PgDriver transaction supports savepoint, commit, and rollback" {
  let simple_sqls : Array[String] = []
  let connector = @pg.PgConnector::PgConnector(open=_cfg => {
    let step = Ref(0)
    let t = @pg.MockPgTransport::MockPgTransport(responder=frame => {
      if step.val == 0 {
        step.val = 1
        return [
          join_bytes([msg_auth_ok(), msg_backend_key(10, 20), msg_ready(b'I')]),
        ]
      }
      if frame.length() > 5 && frame[0] == b'Q' {
        let sql = @utf8.decode(frame[5:frame.length() - 1]) catch { _ => "" }
        simple_sqls.push(sql)
        return [join_bytes([msg_command_complete(sql), msg_ready(b'T')])]
      }
      [
        join_bytes([
          msg_parse_complete(),
          server_frame(b'n', []),
          msg_bind_complete(),
          msg_command_complete("INSERT 0 1"),
          msg_ready(b'T'),
        ]),
      ]
    })
    t as &@pg.PgTransport
  })
  let driver = @pg.PgDriver::with_connector(
    @pg.PgConfig::PgConfig(ssl_mode=@pg.SslMode::Disable),
    connector,
  )
  defer @async.protect_from_cancel(() => driver.close())

  let tx = @driver.SqlDriver::begin_tx(driver)
  let res = tx.execute("INSERT INTO logs(msg) VALUES ($1)", [
    @orm_schema.SqlValue::Text("ok"),
  ])
  inspect(res.rows_affected, content="1")
  tx.savepoint("sp_1")
  tx.rollback_to_savepoint("sp_1")
  tx.commit()
  inspect(simple_sqls.length(), content="4")
  inspect(simple_sqls[0], content="BEGIN")
  inspect(simple_sqls[1], content="SAVEPOINT sp_1")
  inspect(simple_sqls[2], content="ROLLBACK TO SAVEPOINT sp_1")
  inspect(simple_sqls[3], content="COMMIT")
}

///|
async test "PgConnection rejects SCRAM server that skips SaslFinal verification" {
  let step = Ref(0)
  let transport = @pg.MockPgTransport::MockPgTransport(responder=_frame => {
    let s = step.val
    step.val = s + 1
    if s == 0 {
      let p : Array[Byte] = []
      be_i32(p, 10)
      push_cstr(p, "SCRAM-SHA-256")
      p.push(b'\x00')
      [server_frame(b'R', p)]
    } else {
      // Malicious/broken server skips SaslContinue & SaslFinal and sends AuthOk + ReadyForQuery
      [join_bytes([msg_auth_ok(), msg_ready(b'I')])]
    }
  })
  let mut got_auth_failed = false
  ignore(
    @pg.PgConnection::handshake(
      transport as &@pg.PgTransport,
      @pg.PgConfig::PgConfig(ssl_mode=@pg.SslMode::Disable),
    ),
  ) catch {
    @codec.DataError::AuthFailed(_) => got_auth_failed = true
    err => fail("expected AuthFailed, got \{Repr(err)}")
  }
  assert_true(got_auth_failed)
}

///|
async test "PgDriver SQL UniqueViolation does not taint pooled connection or fire CancelRequest" {
  let open_count = Ref(0)
  let cancel_count = Ref(0)
  let connector = @pg.PgConnector::PgConnector(
    open=_cfg => {
      open_count.val += 1
      let step = Ref(0)
      let t = @pg.MockPgTransport::MockPgTransport(responder=_frame => {
        let s = step.val
        step.val = s + 1
        if s == 0 {
          [
            join_bytes([msg_auth_ok(), msg_backend_key(77, 88), msg_ready(b'I')]),
          ]
        } else if s == 1 {
          let err_payload : Array[Byte] = []
          err_payload.push(b'S')
          push_cstr(err_payload, "ERROR")
          err_payload.push(b'C')
          push_cstr(err_payload, "23505")
          err_payload.push(b'M')
          push_cstr(err_payload, "duplicate key")
          err_payload.push(b'n')
          push_cstr(err_payload, "users_email_key")
          err_payload.push(b'\x00')
          [join_bytes([server_frame(b'E', err_payload), msg_ready(b'I')])]
        } else {
          [
            join_bytes([
              msg_parse_complete(),
              server_frame(b'n', []),
              msg_bind_complete(),
              msg_command_complete("INSERT 0 1"),
              msg_ready(b'I'),
            ]),
          ]
        }
      })
      t as &@pg.PgTransport
    },
    cancel=(_cfg, _pid, _secret) => cancel_count.val += 1,
  )
  let driver = @pg.PgDriver::with_connector(
    @pg.PgConfig::PgConfig(ssl_mode=@pg.SslMode::Disable),
    connector,
  )
  defer @async.protect_from_cancel(() => driver.close())

  let mut got_unique = false
  ignore(
    @driver.SqlDriver::execute(driver, "INSERT INTO users(email) VALUES ($1)", [
      @orm_schema.SqlValue::Text("dup@example.com"),
    ]),
  ) catch {
    @codec.DataError::UniqueViolation(..) => got_unique = true
    err => fail("expected UniqueViolation, got \{Repr(err)}")
  }
  assert_true(got_unique)
  assert_eq(cancel_count.val, 0)
  // Second query must reuse the same healthy pooled connection (open_count stays 1)
  let second = @driver.SqlDriver::execute(
    driver,
    "INSERT INTO users(email) VALUES ($1)",
    [@orm_schema.SqlValue::Text("ok@example.com")],
  )
  assert_eq(second.rows_affected, 1L)
  assert_eq(open_count.val, 1)
  assert_eq(cancel_count.val, 0)
}

///|
async test "PgDriver::acquire_advisory_lock uses dedicated session, unlocks idempotently, and never deadlocks max_connections=1" {
  let open_count = Ref(0)
  let lock_sqls : Array[String] = []
  let connector = @pg.PgConnector::PgConnector(open=_cfg => {
    let conn_idx = open_count.val
    open_count.val += 1
    let step = Ref(0)
    let t = @pg.MockPgTransport::MockPgTransport(responder=frame => {
      if step.val == 0 {
        step.val = 1
        return [
          join_bytes([msg_auth_ok(), msg_backend_key(10, 20), msg_ready(b'I')]),
        ]
      }
      if frame.length() > 5 && frame[0] == b'Q' {
        let sql = @utf8.decode(frame[5:frame.length() - 1]) catch { _ => "" }
        return [join_bytes([msg_command_complete(sql), msg_ready(b'T')])]
      }
      if frame.length() > 5 && frame[0] == b'P' {
        // Parse frame: 'P' + len(4) + stmt_name\0 + query\0
        let mut z1 = 5
        while z1 < frame.length() && frame[z1] != b'\x00' {
          z1 += 1
        }
        let q_start = z1 + 1
        let mut z2 = q_start
        while z2 < frame.length() && frame[z2] != b'\x00' {
          z2 += 1
        }
        let sql = @utf8.decode(frame[q_start:z2]) catch { _ => "" }
        lock_sqls.push("\{conn_idx}:\{sql}")
      }
      [
        join_bytes([
          msg_parse_complete(),
          server_frame(b'n', []),
          msg_bind_complete(),
          msg_command_complete("SELECT 1"),
          msg_ready(b'I'),
        ]),
      ]
    })
    t as &@pg.PgTransport
  })
  let driver = @pg.PgDriver::with_connector(
    @pg.PgConfig::PgConfig(
      ssl_mode=@pg.SslMode::Disable,
      pool=@pool.PoolConfig::PoolConfig(max_connections=1),
    ),
    connector,
  )
  defer @async.protect_from_cancel(() => driver.close())

  // Acquire advisory lock on dedicated connection 0, then begin_tx on connection 1 (must NOT deadlock max_connections=1!)
  let unlock = @driver.SqlDriver::acquire_advisory_lock(driver, 42L)
  let tx = @driver.SqlDriver::begin_tx(driver)
  tx.commit()
  // Unlock twice to prove idempotency; unlock MUST run on the exact same dedicated session (conn 0)
  unlock()
  unlock()
  assert_eq(open_count.val, 2)
  assert_eq(lock_sqls, [
    "0:SELECT pg_advisory_lock($1::bigint)", "0:SELECT pg_advisory_unlock($1::bigint)",
  ])
}

///|
async test "PgDriver rejects > 32767 bind params before writing to wire and keeps connection healthy" {
  let wire_writes = Ref(0)
  let connector = @pg.PgConnector::PgConnector(open=_cfg => {
    let step = Ref(0)
    let t = @pg.MockPgTransport::MockPgTransport(responder=_frame => {
      if step.val == 0 {
        step.val = 1
        return [
          join_bytes([msg_auth_ok(), msg_backend_key(10, 20), msg_ready(b'I')]),
        ]
      }
      wire_writes.val += 1
      [
        join_bytes([
          msg_parse_complete(),
          msg_row_desc_id_name(),
          msg_bind_complete(),
          msg_data_row(["1", "healthy"]),
          msg_command_complete("SELECT 1"),
          msg_ready(b'I'),
        ]),
      ]
    })
    t as &@pg.PgTransport
  })
  let driver = @pg.PgDriver::with_connector(
    @pg.PgConfig::PgConfig(ssl_mode=@pg.SslMode::Disable),
    connector,
  )
  defer @async.protect_from_cancel(() => driver.close())

  // 1. Over-limit bind params fail with ProtocolError BEFORE writing anything to wire
  let too_many : Array[@orm_schema.SqlValue] = Array::make(
    32768,
    @orm_schema.SqlValue::Null,
  )
  let rejected = try {
    ignore(@driver.SqlDriver::query_rows(driver, "SELECT 1", too_many))
    false
  } catch {
    @codec.DataError::ProtocolError(_) => true
    _ => false
  }
  assert_true(rejected)
  assert_eq(wire_writes.val, 0)

  // 2. Subsequent normal query still succeeds on the synced connection
  let rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT id, name FROM users",
    [],
  )
  assert_eq(rows.length(), 1)
  assert_eq(wire_writes.val, 1)
}
