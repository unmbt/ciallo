///|
test "PgConfig::from_url parses statement_cache_size, pgbouncer, prepare_statements, and connect_timeout" {
  let c1 = @pg.PgConfig::from_url(
    "postgres://u:p@db.neon.tech:5432/app?sslmode=require&statement_cache_size=0&connect_timeout=5",
  )
  assert_eq(c1.statement_cache_size, 0)
  assert_eq(c1.connect_timeout_ms, 5000)
  assert_eq(c1.ssl_mode, @pg.SslMode::Require)

  let c2 = @pg.PgConfig::from_url(
    "postgresql://u:p@pooler.supabase.com:6543/postgres?pgbouncer=true",
  )
  assert_eq(c2.statement_cache_size, 0)

  let c3 = @pg.PgConfig::from_url(
    "postgres://u:p@localhost/app?prepare_statements=false",
  )
  assert_eq(c3.statement_cache_size, 0)
}

///|
fn build_pg_frame(tag : Byte, payload : Bytes) -> Bytes {
  let len = 4 + payload.length()
  let out : FixedArray[Byte] = FixedArray::make(1 + len, b'\x00')
  out[0] = tag
  out[1] = ((len >> 24) & 0xFF).to_byte()
  out[2] = ((len >> 16) & 0xFF).to_byte()
  out[3] = ((len >> 8) & 0xFF).to_byte()
  out[4] = (len & 0xFF).to_byte()
  for i = 0; i < payload.length(); i = i + 1 {
    out[5 + i] = payload[i]
  }
  Bytes::from_array(out)
}

///|
fn build_pg_auth_ok_ready() -> Array[Bytes] {
  [build_pg_frame(b'R', b"\x00\x00\x00\x00"), build_pg_frame(b'Z', b"I")]
}

///|
async test "PgDriver statement_cache_size=0 uses unnamed statements and 26000 evicts and retries" {
  // 1. statement_cache_size=0 must use unnamed statement ("") and keep cached_statement_count == 0
  let parse_names : Array[String] = []
  let t0 = @pg.MockPgTransport::MockPgTransport(
    responses=build_pg_auth_ok_ready(),
    responder=frame => {
      // Inspect first Parse ('P') message name (null-terminated string starting at byte 5)
      if frame.length() > 5 && frame[0] == b'P' {
        let mut end = 5
        while end < frame.length() && frame[end] != b'\x00' {
          end = end + 1
        }
        let s = @utf8.decode(frame[5:end]) catch { _ => "" }
        parse_names.push(s)
      }
      [
        build_pg_frame(b'1', b""),
        build_pg_frame(b'n', b""),
        build_pg_frame(b'2', b""),
        build_pg_frame(b'C', b"SELECT 0\x00"),
        build_pg_frame(b'Z', b"I"),
      ]
    },
  )
  let cfg0 = @pg.PgConfig::PgConfig(statement_cache_size=0)
  let conn0 = @pg.PgConnection::handshake(t0, cfg0)
  ignore(conn0.run_extended("SELECT 1", []))
  ignore(conn0.run_extended("SELECT 1", []))
  assert_eq(conn0.cached_statement_count(), 0)
  assert_eq(parse_names, ["", ""])
  conn0.close()

  // 2. Cached statement hitting 26000 (invalid_sql_statement_name) evicts cache and retries transparently
  let call_num = Ref(0)
  let t1 = @pg.MockPgTransport::MockPgTransport(
    responses=build_pg_auth_ok_ready(),
    responder=frame => {
      call_num.val = call_num.val + 1
      if call_num.val == 2 && frame.length() > 0 && frame[0] == b'B' {
        // Simulate PgBouncer resetting prepared statements -> 26000 error on Bind
        [
          build_pg_frame(
            b'E', b"SERROR\x00C26000\x00Mprepared statement does not exist\x00\x00",
          ),
          build_pg_frame(b'Z', b"I"),
        ]
      } else {
        [
          build_pg_frame(b'1', b""),
          build_pg_frame(b'n', b""),
          build_pg_frame(b'2', b""),
          build_pg_frame(b'C', b"SELECT 1\x00"),
          build_pg_frame(b'Z', b"I"),
        ]
      }
    },
  )
  let cfg1 = @pg.PgConfig::PgConfig(statement_cache_size=16)
  let conn1 = @pg.PgConnection::handshake(t1, cfg1)
  ignore(conn1.run_extended("SELECT 42", []))
  assert_eq(conn1.cached_statement_count(), 1)
  // Second execution hits Bind -> 26000 -> clears cache & retries with Parse -> succeeds!
  let (_, affected) = conn1.run_extended("SELECT 42", [])
  assert_eq(affected, 1L)
  assert_eq(call_num.val, 3)
  conn1.close()
}

///|
async test "PgConnection strips dynamic SQLCommenter traceparent so prepared statement cache hits 100%" {
  let parse_count = Ref(0)
  let bind_only_count = Ref(0)
  let t = @pg.MockPgTransport::MockPgTransport(
    responses=build_pg_auth_ok_ready(),
    responder=frame => {
      if frame.length() > 0 && frame[0] == b'P' {
        parse_count.val += 1
        [
          build_pg_frame(b'1', b""),
          build_pg_frame(b'n', b""),
          build_pg_frame(b'2', b""),
          build_pg_frame(b'C', b"SELECT 1\x00"),
          build_pg_frame(b'Z', b"I"),
        ]
      } else if frame.length() > 0 && frame[0] == b'B' {
        bind_only_count.val += 1
        [
          build_pg_frame(b'2', b""),
          build_pg_frame(b'C', b"SELECT 1\x00"),
          build_pg_frame(b'Z', b"I"),
        ]
      } else {
        []
      }
    },
  )
  let conn = @pg.PgConnection::handshake(
    t,
    @pg.PgConfig::PgConfig(statement_cache_size=16),
  )
  ignore(
    conn.run_extended(
      "SELECT id FROM users WHERE id = $1 /* route='%2Fusers',loc='users.mbt:10:1',traceparent='00-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-1111111111111111-01' */",
      [@orm_schema.SqlValue::Int64(1L)],
    ),
  )
  ignore(
    conn.run_extended(
      "SELECT id FROM users WHERE id = $1 /* route='%2Fusers',loc='users.mbt:10:1',traceparent='00-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-2222222222222222-01' */",
      [@orm_schema.SqlValue::Int64(2L)],
    ),
  )
  ignore(
    conn.run_extended(
      "SELECT id FROM users WHERE id = $1 /* route='%2Fusers',loc='users.mbt:10:1',traceparent='00-cccccccccccccccccccccccccccccccc-3333333333333333-01' */",
      [@orm_schema.SqlValue::Int64(3L)],
    ),
  )
  assert_eq(conn.cached_statement_count(), 1)
  assert_eq(parse_count.val, 1)
  assert_eq(bind_only_count.val, 2)
  conn.close()
}
