///|
fn bytes_hex(b : Bytes) -> String {
  let hex = "0123456789abcdef"
  let sb = StringBuilder(capacity=b.length() * 2)
  for i in 0..<b.length() {
    let v = b[i].to_int()
    sb.write_char(hex.code_unit_at((v >> 4) & 0xF).to_int().unsafe_to_char())
    sb.write_char(hex.code_unit_at(v & 0xF).to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
fn make_lenenc_str(s : String) -> Bytes {
  let raw = @utf8.encode(s)
  let buf = Buffer(capacity=raw.length() + 4)
  buf.write_byte(raw.length().to_byte())
  buf.write_bytesview(raw)
  buf.to_bytes()
}

///|
fn make_col_def(
  name : String,
  col_type : Byte,
  col_len~ : UInt32 = 255U,
  charset~ : UInt32 = 45U,
  flags~ : UInt32 = 0U,
) -> Bytes {
  let buf = Buffer()
  buf.write_bytesview(make_lenenc_str("def"))
  buf.write_bytesview(make_lenenc_str("demo"))
  buf.write_bytesview(make_lenenc_str("users"))
  buf.write_bytesview(make_lenenc_str("users"))
  buf.write_bytesview(make_lenenc_str(name))
  buf.write_bytesview(make_lenenc_str(name))
  buf.write_byte(b'\x0c') // fixed fields length = 12
  buf.write_byte((charset & 0xFFU).to_byte())
  buf.write_byte(((charset >> 8) & 0xFFU).to_byte())
  buf.write_byte((col_len & 0xFFU).to_byte())
  buf.write_byte(((col_len >> 8) & 0xFFU).to_byte())
  buf.write_byte(((col_len >> 16) & 0xFFU).to_byte())
  buf.write_byte(((col_len >> 24) & 0xFFU).to_byte())
  buf.write_byte(col_type)
  buf.write_byte((flags & 0xFFU).to_byte())
  buf.write_byte(((flags >> 8) & 0xFFU).to_byte())
  buf.write_byte(b'\x00') // decimals
  buf.write_byte(b'\x00')
  buf.write_byte(b'\x00')
  buf.to_bytes()
}

///|
test "SHA-1 RFC 3174 vectors and MySQL 5.7/8.0 auth scrambles" {
  // Empty string
  assert_eq(
    bytes_hex(@proto.sha1(b""[:])),
    "da39a3ee5e6b4b0d3255bfef95601890afd80709",
  )
  // "abc"
  assert_eq(
    bytes_hex(@proto.sha1(b"abc"[:])),
    "a9993e364706816aba3e25717850c26c9cd0d89d",
  )
  // 56-byte two-block vector
  assert_eq(
    bytes_hex(
      @proto.sha1(
        b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"[:],
      ),
    ),
    "84983e441c3bd26ebaae4aa1f95129e5e54670f1",
  )

  // mysql_native_password empty password returns empty bytes
  assert_eq(@proto.mysql_native_password("", b"12345678901234567890"[:]), b"")
  // Deterministic 20-byte scramble output
  let native_resp = @proto.mysql_native_password(
    "123456",
    b"12345678901234567890"[:],
  )
  assert_eq(native_resp.length(), 20)

  // caching_sha2_password empty password returns empty bytes; non-empty returns 32 bytes
  assert_eq(@proto.caching_sha2_password("", b"12345678901234567890"[:]), b"")
  let sha2_resp = @proto.caching_sha2_password(
    "secret",
    b"12345678901234567890"[:],
  )
  assert_eq(sha2_resp.length(), 32)
}

///|
test "MySQL packet framing, fragmented streaming decode, and HandshakeV10 parsing" {
  let (wire1, next_seq) = @proto.encode_packet(b"hello", b'\x00')
  assert_eq(next_seq, b'\x01')
  assert_eq(wire1.length(), 9)
  let dec = @proto.MysqlPacketDecoder::MysqlPacketDecoder()
  // Feed 1 byte at a time
  for i in 0..<wire1.length() {
    dec.feed(wire1[i:i + 1])
  }
  match dec.next_packet() {
    Some((payload, seq)) => {
      assert_eq(payload, b"hello")
      assert_eq(seq, b'\x00')
    }
    None => fail("expected decoded packet")
  }
  assert_true(dec.next_packet() is None)

  // Build MySQL 8.0 Initial Handshake v10 packet
  let hs = Buffer()
  hs.write_byte(b'\x0a') // protocol v10
  hs.write_bytesview(b"8.0.36\x00")
  hs.write_bytesview(b"\x2a\x00\x00\x00") // conn_id = 42
  hs.write_bytesview(b"12345678") // auth_data_1 (8 bytes)
  hs.write_byte(b'\x00') // filler
  hs.write_bytesview(b"\xff\xff") // cap_low
  hs.write_byte(b'\x2d') // utf8mb4
  hs.write_bytesview(b"\x02\x00") // status_flags
  hs.write_bytesview(b"\xff\xc1") // cap_high (includes PLUGIN_AUTH)
  hs.write_byte(b'\x15') // auth_plugin_data_len = 21
  for _ in 0..<10 {
    hs.write_byte(b'\x00')
  }
  hs.write_bytesview(b"901234567890\x00") // auth_data_2 (12 + NUL)
  hs.write_bytesview(b"caching_sha2_password\x00")
  let parsed = @proto.parse_handshake_v10(hs.to_bytes())
  assert_eq(parsed.server_version, "8.0.36")
  assert_eq(parsed.connection_id, 42U)
  assert_eq(parsed.scramble, b"12345678901234567890")
  assert_eq(parsed.auth_plugin_name, "caching_sha2_password")
}

///|
test "MySQL OK/ERR mapping, text row decoding, and binary prepared statement codec" {
  // Error mapping: 1062 Unique, 1451 FK, 1213 Deadlock, 1048 Constraint, 1045 Auth
  let make_err = (code : UInt32, state : String, msg : String) => {
    let b = Buffer()
    b.write_byte(b'\xff')
    b.write_byte((code & 0xFFU).to_byte())
    b.write_byte(((code >> 8) & 0xFFU).to_byte())
    b.write_byte(b'#')
    b.write_bytesview(@utf8.encode(state))
    b.write_bytesview(@utf8.encode(msg))
    @proto.parse_err_packet(b.to_bytes())
  }
  assert_true(
    @proto.map_mysql_error(make_err(1062U, "23000", "Duplicate entry"))
    is @codec.DataError::UniqueViolation(..),
  )
  assert_true(
    @proto.map_mysql_error(make_err(1451U, "23000", "FK constraint"))
    is @codec.DataError::ForeignKeyViolation(..),
  )
  assert_true(
    @proto.map_mysql_error(make_err(1213U, "40001", "Deadlock"))
    is @codec.DataError::SerializationFailure(..),
  )
  assert_true(
    @proto.map_mysql_error(make_err(1048U, "23000", "Column cannot be null"))
    is @codec.DataError::ConstraintViolation(..),
  )
  assert_true(
    @proto.map_mysql_error(make_err(1045U, "28000", "Access denied"))
    is @codec.DataError::AuthFailed(_),
  )

  // Text row decode
  let cols = [
    @proto.parse_column_def(make_col_def("id", @proto.field_type_longlong)),
    @proto.parse_column_def(make_col_def("name", @proto.field_type_var_string)),
    @proto.parse_column_def(
      make_col_def("active", @proto.field_type_tiny, col_len=1U),
    ),
    @proto.parse_column_def(make_col_def("note", @proto.field_type_var_string)),
  ]
  let trow = Buffer()
  trow.write_bytesview(make_lenenc_str("9007199254740993"))
  trow.write_bytesview(make_lenenc_str("admin"))
  trow.write_bytesview(make_lenenc_str("1"))
  trow.write_byte(b'\xfb') // NULL
  let decoded_text = @proto.decode_text_row(trow.to_bytes(), cols)
  assert_eq(decoded_text[0], @orm_schema.SqlValue::Int64(9007199254740993L))
  assert_eq(decoded_text[1], @orm_schema.SqlValue::Text("admin"))
  assert_eq(decoded_text[2], @orm_schema.SqlValue::Bool(true))
  assert_eq(decoded_text[3], @orm_schema.SqlValue::Null)

  // Binary row decode (offset-2 NULL bitmap: col 3 is NULL -> bit 3+2 = 5 -> 0x20)
  let brow = Buffer()
  brow.write_byte(b'\x00') // binary row header
  brow.write_byte(b'\x20') // NULL bitmap: bit 5 set (col index 3)
  // col 0: LONGLONG 42
  brow.write_bytesview(b"\x2a\x00\x00\x00\x00\x00\x00\x00")
  // col 1: VAR_STRING "alice"
  brow.write_bytesview(make_lenenc_str("alice"))
  // col 2: TINY(1) = 0 -> Bool(false)
  brow.write_byte(b'\x00')
  let decoded_bin = @proto.decode_binary_row(brow.to_bytes(), cols)
  assert_eq(decoded_bin[0], @orm_schema.SqlValue::Int64(42L))
  assert_eq(decoded_bin[1], @orm_schema.SqlValue::Text("alice"))
  assert_eq(decoded_bin[2], @orm_schema.SqlValue::Bool(false))
  assert_eq(decoded_bin[3], @orm_schema.SqlValue::Null)

  // COM_STMT_EXECUTE encoding sanity
  let exec_pkt = @proto.encode_com_stmt_execute(7U, [
    @orm_schema.SqlValue::Int64(100L),
    @orm_schema.SqlValue::Null,
    @orm_schema.SqlValue::Text("ok"),
  ])
  assert_eq(exec_pkt[0], @proto.com_stmt_execute)
  assert_eq(exec_pkt[1], b'\x07')
  // NULL bitmap at offset 10: param 1 is NULL -> bit 1 -> 0x02
  assert_eq(exec_pkt[10], b'\x02')
  // new_params_bound_flag = 1 at offset 11
  assert_eq(exec_pkt[11], b'\x01')
}

///|
test "MySQL proto hardening: >=9-byte 0xFE OK terminator, TINYINT(1)=2 parity, invalid binary datetime length" {
  // 1. MySQL 8.0 / RDS / ProxySQL >=9-byte 0xFE OK_Packet with session state tracking
  let ok_fe = b"\xfe\x00\x00\x02\x40\x00\x00\x00\x04\x03\x02\x01\x00"
  assert_true(
    @proto.is_resultset_terminator(ok_fe, deprecate_eof=true, is_binary=false),
  )
  assert_true(
    @proto.is_resultset_terminator(ok_fe, deprecate_eof=true, is_binary=true),
  )
  assert_false(
    @proto.is_resultset_terminator(ok_fe, deprecate_eof=false, is_binary=false),
  )

  // 2. TINYINT(1) holding value 2 decodes as Int32(2) in BOTH text and binary protocols
  let status_col : @proto.ColumnDefPacket = {
    schema: "",
    table: "t",
    org_table: "t",
    name: "status",
    org_name: "status",
    charset: 63U,
    column_length: 1U,
    column_type: @proto.field_type_tiny,
    flags: 0U,
    decimals: b'\x00',
  }
  let text_row = @proto.decode_text_row(b"\x012", [status_col])
  assert_eq(text_row[0], @orm_schema.SqlValue::Int32(2))
  let bin_row = @proto.decode_binary_row(b"\x00\x00\x02", [status_col])
  assert_eq(bin_row[0], @orm_schema.SqlValue::Int32(2))

  // 3. Invalid binary datetime length (e.g. len=3) raises ProtocolError instead of panicking
  let dt_col : @proto.ColumnDefPacket = {
    ..status_col,
    name: "created_at",
    column_type: @proto.field_type_datetime,
  }
  let bad_dt = try {
    ignore(@proto.decode_binary_row(b"\x00\x00\x03\x01\x02\x03", [dt_col]))
    false
  } catch {
    @codec.DataError::ProtocolError(_) => true
    _ => false
  }
  assert_true(bad_dt)

  // 4. BIGINT UNSIGNED > INT64_MAX decodes as Text("18446744073709551615") in binary protocol
  let u64_col : @proto.ColumnDefPacket = {
    ..status_col,
    name: "big_u64",
    column_type: @proto.field_type_longlong,
    flags: 0x0020,
  }
  let u64_row = @proto.decode_binary_row(
    b"\x00\x00\xff\xff\xff\xff\xff\xff\xff\xff",
    [u64_col],
  )
  assert_eq(u64_row[0], @orm_schema.SqlValue::Text("18446744073709551615"))

  // 5. Midnight DATETIME (len=4) keeps " 00:00:00", zero DATE (len=0) omits time, and MEDIUMINT UNSIGNED decodes as Int32
  let dt_midnight = @proto.decode_binary_row(b"\x00\x00\x04\xea\x07\x01\x0f", [
    dt_col,
  ])
  assert_eq(dt_midnight[0], @orm_schema.SqlValue::Text("2026-01-15 00:00:00"))
  let date_col : @proto.ColumnDefPacket = {
    ..status_col,
    name: "d",
    column_type: @proto.field_type_date,
  }
  let zero_date = @proto.decode_binary_row(b"\x00\x00\x00", [date_col])
  assert_eq(zero_date[0], @orm_schema.SqlValue::Text("0000-00-00"))
  let mid_col : @proto.ColumnDefPacket = {
    ..status_col,
    name: "mid",
    column_type: @proto.field_type_int24,
    flags: 0x0020,
  }
  let mid_row = @proto.decode_binary_row(b"\x00\x00\xff\xff\xff\x00", [mid_col])
  assert_eq(mid_row[0], @orm_schema.SqlValue::Int32(16777215))
}
