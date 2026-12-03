///|
test "RESP2/3 encode_command, encode_value, and fragmented RespDecoder roundtrip" {
  let cmd = @resp.encode_command([b"SET", b"hello", b"world"])
  let dec = @resp.RespDecoder::RespDecoder()
  // Feed 1 byte at a time to stress-test arbitrary TCP fragmentation
  for i in 0..<cmd.length() {
    dec.feed(cmd[i:i + 1])
    if i < cmd.length() - 1 {
      assert_eq(dec.next_frame(), None)
    }
  }
  let frame = dec.next_frame()
  assert_eq(
    frame,
    Some(
      @resp.RespValue::Array([
        @resp.RespValue::BulkString(b"SET"),
        @resp.RespValue::BulkString(b"hello"),
        @resp.RespValue::BulkString(b"world"),
      ]),
    ),
  )

  // RESP3 Map, Boolean, Double, Null, Push, Set
  let resp3_val = @resp.RespValue::Map([
    (@resp.RespValue::SimpleString("ok"), @resp.RespValue::Boolean(true)),
    (@resp.RespValue::SimpleString("score"), @resp.RespValue::Double(3.5)),
    (@resp.RespValue::SimpleString("nil"), @resp.RespValue::Null),
    (
      @resp.RespValue::SimpleString("tags"),
      @resp.RespValue::Set([@resp.RespValue::Integer(1L)]),
    ),
  ])
  let wire = @resp.encode_value(resp3_val)
  let (decoded, consumed) = @resp.decode_resp(wire[:]).unwrap()
  assert_eq(consumed, wire.length())
  assert_eq(decoded, resp3_val)

  // RESP3 BlobError (!), VerbatimString (=), BigNumber ((), and Attribute (|)
  let blob_err = @resp.RespValue::BlobError("SYNTAX invalid syntax")
  let blob_wire = @resp.encode_value(blob_err)
  assert_eq(@resp.decode_resp(blob_wire[:]).unwrap().0, blob_err)

  let verb = @resp.RespValue::VerbatimString(
    encoding="txt",
    data=b"hello\nworld",
  )
  let verb_wire = @resp.encode_value(verb)
  assert_eq(@resp.decode_resp(verb_wire[:]).unwrap().0, verb)

  let big = @resp.RespValue::BigNumber(
    "3492890328409238509324850943850943825024385",
  )
  let big_wire = @resp.encode_value(big)
  assert_eq(@resp.decode_resp(big_wire[:]).unwrap().0, big)

  // Attribute frame prefixing a BulkString must decode transparently to the BulkString
  let attr_framed = b"|1\r\n+key-popularity\r\n%1\r\n$1\r\na\r\n,0.1923\r\n$3\r\nbar\r\n"
  let (attr_val, attr_consumed) = @resp.decode_resp(attr_framed[:]).unwrap()
  assert_eq(attr_val, @resp.RespValue::BulkString(b"bar"))
  assert_eq(attr_consumed, attr_framed.length())
}
