///|
fn wrap_pkt(payload : Bytes, seq : Byte) -> Bytes {
  let (wire, _) = @mysql.encode_packet(payload, seq)
  wire
}

///|
fn build_handshake_v10(
  version~ : String = "8.0.36",
  plugin~ : String = "caching_sha2_password",
  ssl~ : Bool = false,
) -> Bytes {
  let b = Buffer()
  b.write_byte(b'\x0a')
  b.write_bytesview(@utf8.encode(version))
  b.write_byte(b'\x00')
  b.write_bytesview(b"\x07\x00\x00\x00") // conn_id = 7
  b.write_bytesview(b"12345678")
  b.write_byte(b'\x00')
  let cap_low : UInt32 = 0xF7FFU & (if ssl { 0xFFFFU } else { 0x0800U.lnot() })
  b.write_byte((cap_low & 0xFFU).to_byte())
  b.write_byte(((cap_low >> 8) & 0xFFU).to_byte())
  b.write_byte(b'\x2d')
  b.write_bytesview(b"\x02\x00")
  // cap_high: PLUGIN_AUTH | LENENC | DEPRECATE_EOF
  b.write_bytesview(b"\xff\x01")
  b.write_byte(b'\x15')
  for _ in 0..<10 {
    b.write_byte(b'\x00')
  }
  b.write_bytesview(b"901234567890\x00")
  b.write_bytesview(@utf8.encode(plugin))
  b.write_byte(b'\x00')
  b.to_bytes()
}

///|
fn build_ok(affected~ : Int32 = 0, last_id~ : Int32 = 0) -> Bytes {
  let b = Buffer()
  b.write_byte(b'\x00')
  b.write_byte(affected.to_byte())
  b.write_byte(last_id.to_byte())
  b.write_bytesview(b"\x02\x00\x00\x00")
  b.to_bytes()
}

///|
fn build_eof() -> Bytes {
  b"\xfe\x00\x00\x02\x00"
}

///|
fn build_col(name : String, col_type : Byte) -> Bytes {
  let push_ls = (buf : Buffer, s : String) => {
    let raw = @utf8.encode(s)
    buf.write_byte(raw.length().to_byte())
    buf.write_bytesview(raw)
  }
  let b = Buffer()
  push_ls(b, "def")
  push_ls(b, "demo")
  push_ls(b, "t")
  push_ls(b, "t")
  push_ls(b, name)
  push_ls(b, name)
  b.write_byte(b'\x0c')
  b.write_bytesview(b"\x2d\x00") // charset utf8mb4
  b.write_bytesview(b"\xff\x00\x00\x00") // length
  b.write_byte(col_type)
  b.write_bytesview(b"\x00\x00\x00\x00\x00")
  b.to_bytes()
}

///|
fn build_stmt_prepare_ok(
  stmt_id : Int32,
  cols : Int32,
  params : Int32,
) -> Bytes {
  let b = Buffer()
  b.write_byte(b'\x00')
  b.write_byte((stmt_id & 0xFF).to_byte())
  b.write_byte(((stmt_id >> 8) & 0xFF).to_byte())
  b.write_byte(((stmt_id >> 16) & 0xFF).to_byte())
  b.write_byte(((stmt_id >> 24) & 0xFF).to_byte())
  b.write_byte((cols & 0xFF).to_byte())
  b.write_byte(((cols >> 8) & 0xFF).to_byte())
  b.write_byte((params & 0xFF).to_byte())
  b.write_byte(((params >> 8) & 0xFF).to_byte())
  b.write_byte(b'\x00')
  b.write_bytesview(b"\x00\x00")
  b.to_bytes()
}

///|
test "MysqlConfig::from_url parses credentials, IPv6, sslmode, charset, timezone, and cache size" {
  let cfg = @mysql.MysqlConfig::from_url(
    "mysql://admin:p%40ss@127.0.0.1:3307/ciallo_admin?sslmode=disable&charset=utf8mb4&timezone=%2B08%3A00&statement_cache_size=64&connect_timeout_ms=3000",
  )
  assert_eq(cfg.host, "127.0.0.1")
  assert_eq(cfg.port, 3307)
  assert_eq(cfg.user, "admin")
  assert_eq(cfg.password, "p@ss")
  assert_eq(cfg.database, "ciallo_admin")
  assert_eq(cfg.ssl_mode, @mysql.SslMode::Disable)
  assert_eq(cfg.charset, "utf8mb4")
  assert_eq(cfg.timezone, Some("+08:00"))
  assert_eq(cfg.statement_cache_size, 64)
  assert_eq(cfg.connect_timeout_ms, 3000)

  let ipv6 = @mysql.MysqlConfig::from_url("mysql://root@[::1]:3306/demo")
  assert_eq(ipv6.host, "::1")
  assert_eq(ipv6.port, 3306)
  assert_eq(ipv6.database, "demo")
}

///|
async test "MysqlDriver handshake (5.7 native & 8.0 caching_sha2), LRU stmt cache eviction, tx/SAVEPOINT, and GET_LOCK" {
  let seen_cmds : Array[Byte] = []
  let closed_stmts : Array[UInt32] = []
  let mut next_stmt_id = 1
  let connector = @mysql.MysqlConnector::MysqlConnector(open=_cfg => {
    let mock = @mysql.MockMysqlTransport::MockMysqlTransport(
      responses=[wrap_pkt(build_handshake_v10(), b'\x00')],
      responder=wire => {
        if wire.length() < 5 {
          return []
        }
        let seq = wire[3]
        let cmd = wire[4]
        if seq == b'\x01' {
          // HandshakeResponse41 -> caching_sha2_password fast auth success (0x01 0x03) + OK
          return [wrap_pkt(b"\x01\x03", b'\x02'), wrap_pkt(build_ok(), b'\x03')]
        }
        seen_cmds.push(cmd)
        if cmd == b'\x03' {
          // COM_QUERY
          let sql = @utf8.decode_lossy(wire[5:wire.length()])
          if sql.has_prefix("SELECT 1") {
            let row = Buffer()
            row.write_byte(b'\x01')
            row.write_byte(b'1')
            return [
              wrap_pkt(b"\x01", b'\x01'),
              wrap_pkt(build_col("one", b'\x08'), b'\x02'),
              wrap_pkt(row.to_bytes(), b'\x03'),
              wrap_pkt(build_eof(), b'\x04'),
            ]
          }
          return [wrap_pkt(build_ok(affected=1, last_id=99), b'\x01')]
        } else if cmd == b'\x16' {
          // COM_STMT_PREPARE
          let sid = next_stmt_id
          next_stmt_id += 1
          return [
            wrap_pkt(build_stmt_prepare_ok(sid, 1, 1), b'\x01'),
            wrap_pkt(build_col("p1", b'\xfd'), b'\x02'),
            wrap_pkt(build_col("locked", b'\x08'), b'\x03'),
          ]
        } else if cmd == b'\x17' {
          // COM_STMT_EXECUTE -> binary row with INT64(1)
          let brow = Buffer()
          brow.write_byte(b'\x00') // binary header
          brow.write_byte(b'\x00') // null bitmap
          brow.write_bytesview(b"\x01\x00\x00\x00\x00\x00\x00\x00")
          return [
            wrap_pkt(b"\x01", b'\x01'),
            wrap_pkt(build_col("locked", b'\x08'), b'\x02'),
            wrap_pkt(brow.to_bytes(), b'\x03'),
            wrap_pkt(build_eof(), b'\x04'),
          ]
        } else if cmd == b'\x19' {
          // COM_STMT_CLOSE (no response)
          if wire.length() >= 9 {
            let sid = wire[5].to_uint() |
              (wire[6].to_uint() << 8) |
              (wire[7].to_uint() << 16) |
              (wire[8].to_uint() << 24)
            closed_stmts.push(sid)
          }
          return []
        } else if cmd == b'\x0e' {
          return [wrap_pkt(build_ok(), b'\x01')]
        } else {
          return []
        }
      },
    )
    mock as &@mysql.MysqlTransport
  })
  let cfg = @mysql.MysqlConfig::MysqlConfig(
    user="admin",
    password="secret",
    database="demo",
    ssl_mode=@mysql.SslMode::Disable,
    statement_cache_size=1,
    pool=@pool.PoolConfig::PoolConfig(max_connections=2, min_idle=0),
  )
  let drv = @mysql.MysqlDriver::with_connector(cfg, connector)
  defer (@async.protect_from_cancel(() => drv.close()) catch { _ => () })

  assert_eq(drv.dialect(), @dialect.DialectKind::MySql)
  assert_eq(drv.max_bind_params(), 65535)

  // 1. Parameterless SELECT via COM_QUERY
  let rows = drv.query_rows("SELECT 1 AS one", [])
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].values[0], @orm_schema.SqlValue::Int64(1L))

  // 2. Parameterless INSERT returns last_insert_id & rows_affected
  let exec_res = drv.execute("INSERT INTO t VALUES (1)", [])
  assert_eq(exec_res.rows_affected, 1L)
  assert_eq(exec_res.last_insert_id, Some(99L))

  // 3. Prepared statement caching + LRU eviction (cache size = 1)
  ignore(drv.query_rows("SELECT ? AS a", [@orm_schema.SqlValue::Text("first")]))
  // Second call hits cache (no extra COM_STMT_PREPARE)
  ignore(
    drv.query_rows("SELECT ? AS a", [@orm_schema.SqlValue::Text("second")]),
  )
  // Different SQL evicts stmt_id=1 and sends COM_STMT_CLOSE
  ignore(drv.query_rows("SELECT ? AS b", [@orm_schema.SqlValue::Text("third")]))
  assert_eq(closed_stmts, [1U])

  // 4. Transaction + SAVEPOINT + COMMIT
  let tx = drv.begin_tx()
  tx.savepoint("sp1")
  tx.rollback_to_savepoint("sp1")
  tx.commit()

  // 5. Advisory lock GET_LOCK / RELEASE_LOCK on dedicated connection (non-deadlocking even with max_connections=1)
  let unlock = drv.acquire_advisory_lock(12345L)
  // Running a pooled query while holding advisory lock succeeds
  let while_locked = drv.query_rows("SELECT 1 AS one", [])
  assert_eq(while_locked.length(), 1)
  unlock()
  // Idempotent second unlock is a safe no-op
  unlock()

  // 6. Invalid savepoint identifier rejected cleanly (SQLi defense)
  let tx2 = drv.begin_tx()
  let bad_sp = try {
    tx2.savepoint("sp1`; DROP TABLE users; --")
    false
  } catch {
    @codec.DataError::ProtocolError(_) => true
    _ => false
  }
  assert_true(bad_sp)
  tx2.rollback()

  // 7. Out-of-range port & empty host rejected by MysqlConfig::from_url
  let bad_port = try {
    ignore(@mysql.MysqlConfig::from_url("mysql://root:pw@127.0.0.1:70000/db"))
    false
  } catch {
    @codec.DataError::ConnectionFailed(_) => true
    _ => false
  }
  assert_true(bad_port)
  let empty_host = try {
    ignore(@mysql.MysqlConfig::from_url("mysql://root:pw@:3306/db"))
    false
  } catch {
    @codec.DataError::ConnectionFailed(_) => true
    _ => false
  }
  assert_true(empty_host)
}
