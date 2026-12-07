///|
test "startup, ssl, and cancel request wire framing" {
  let ssl = @proto.encode_ssl_request()
  inspect(ssl.length(), content="8")
  inspect(ssl[4].to_int(), content="4")
  inspect(ssl[5].to_int(), content="210")
  inspect(ssl[6].to_int(), content="22")
  inspect(ssl[7].to_int(), content="47")

  let cancel = @proto.encode_cancel_request(process_id=12345, secret_key=67890)
  inspect(cancel.length(), content="16")
  // 80877102 = 0x04D2162E
  inspect(cancel[4].to_int(), content="4")
  inspect(cancel[7].to_int(), content="46")

  let startup = @proto.encode_startup(user="postgres", database="app_db")
  inspect(startup.length() > 20, content="true")
}

///|
test "incremental decoder handles fragmented backend messages" {
  // Build ReadyForQuery ('Z', len=5, 'I') + CommandComplete ('C', len=13, "UPDATE 2\0")
  let frame : Array[Byte] = [
    b'Z', b'\x00', b'\x00', b'\x00', b'\x05', b'I', b'C', b'\x00', b'\x00', b'\x00',
    b'\x0d', b'U', b'P', b'D', b'A', b'T', b'E', b' ', b'2', b'\x00',
  ]
  let dec = @proto.PgDecoder::PgDecoder()
  dec.feed(Bytes::from_array(frame[:3])[:])
  inspect(dec.next_message() is None, content="true")
  dec.feed(Bytes::from_array(frame[3:8])[:])
  match dec.next_message() {
    Some(@proto.BackendMessage::ReadyForQuery(status=b'I')) => ()
    other => fail("unexpected message: \{Repr(other)}")
  }
  inspect(dec.next_message() is None, content="true")
  dec.feed(Bytes::from_array(frame[8:])[:])
  match dec.next_message() {
    Some(@proto.BackendMessage::CommandComplete(tag)) => {
      inspect(tag, content="UPDATE 2")
      inspect(@proto.parse_command_complete_rows(tag), content="2")
    }
    other => fail("unexpected message: \{Repr(other)}")
  }
}

///|
test "SCRAM-SHA-256 RFC 7677 test vector handshake" {
  // RFC 7677 Section 3 official test vector
  let client = @proto.ScramClient::ScramClient(
    user="user",
    password="pencil",
    client_nonce="rOprNGfwEbeRWgbNEkqO",
  )
  let c_first = @utf8.decode(client.client_first_message()[:])
  inspect(c_first, content="n,,n=user,r=rOprNGfwEbeRWgbNEkqO")
  let server_first = "r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,s=W22ZaJ0SNY7soEsUEjb6gQ==,i=4096"
  let c_final = @utf8.decode(
    client.process_server_first(@utf8.encode(server_first)[:])[:],
  )
  inspect(
    c_final,
    content="c=biws,r=rOprNGfwEbeRWgbNEkqO%hvYDpWUa2RaTCAfuxFIlj)hNlF$k0,p=dHzbZapWIk4jUhN+Ute9ytag9zjfMHgsqmmiz7AndVQ=",
  )
  client.verify_server_final(
    @utf8.encode("v=6rriTRBi23WpRR/wtup+mMhUZUn/dB5nLTJRsjl95G4=")[:],
  )
}

///|
test "SQLSTATE error mapping and OID value codecs" {
  let uq = @proto.map_pg_error({
    severity: "ERROR",
    code: "23505",
    message: "duplicate key value",
    detail: Some("Key (email)=(a@b.com) already exists."),
    constraint: Some("users_email_key"),
    table: Some("users"),
  })
  inspect(uq.code(), content="DATA_UNIQUE_VIOLATION")

  let fk = @proto.map_pg_error({
    severity: "ERROR",
    code: "23503",
    message: "violates fk",
    detail: None,
    constraint: Some("posts_user_id_fkey"),
    table: Some("posts"),
  })
  inspect(fk.code(), content="DATA_FOREIGN_KEY_VIOLATION")

  let ser = @proto.map_pg_error({
    severity: "ERROR",
    code: "40001",
    message: "could not serialize access",
    detail: None,
    constraint: None,
    table: None,
  })
  inspect(ser.code(), content="DATA_SERIALIZATION_FAILURE")

  // Bytea round-trip
  let raw_bytes = Bytes::from_array([b'\xde', b'\xad', b'\xbe', b'\xef'])
  let encoded = @proto.encode_sql_param(@orm_schema.SqlValue::Bytes(raw_bytes))
  let field : @proto.FieldDesc = {
    name: "payload",
    table_oid: 0,
    column_attr: 1,
    type_oid: @proto.oid_bytea,
    type_size: -1,
    type_modifier: -1,
    format_code: 0,
  }
  let decoded = @proto.decode_sql_cell(field, encoded)
  inspect(decoded == @orm_schema.SqlValue::Bytes(raw_bytes), content="true")
}

///|
test "encode_parse and encode_bind reject parameter counts exceeding pg_max_bind_params" {
  assert_eq(@proto.pg_max_bind_params, 32767)
  let too_many_oids : Array[Int32] = Array::make(32768, 25)
  let parse_rejected = try {
    ignore(
      @proto.encode_parse(
        stmt_name="",
        sql="SELECT 1",
        param_oids=too_many_oids,
      ),
    )
    false
  } catch {
    @codec.DataError::ProtocolError(_) => true
    _ => false
  }
  assert_true(parse_rejected)

  let too_many_params : Array[Bytes?] = Array::make(32768, None)
  let bind_rejected = try {
    ignore(
      @proto.encode_bind(portal_name="", stmt_name="", params=too_many_params),
    )
    false
  } catch {
    @codec.DataError::ProtocolError(_) => true
    _ => false
  }
  assert_true(bind_rejected)

  // Boundary 32767 succeeds
  let ok_params : Array[Bytes?] = Array::make(32767, None)
  let ok_frame = @proto.encode_bind(
    portal_name="",
    stmt_name="",
    params=ok_params,
  )
  assert_true(ok_frame.length() > 32767 * 4)
}
