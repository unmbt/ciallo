///|
test "RespDecoder cursor buffer handles large pipelined batch with compaction and partial splits" {
  let dec = @resp.RespDecoder::RespDecoder()
  let stream = Buffer()
  let count = 1000
  for i in 0..<count {
    let payload = @utf8.encode("value-\{i}-padding-bytes")
    let encoded = @resp.encode_value(@resp.RespValue::BulkString(payload))
    stream.write_bytesview(encoded[:])
  }
  let all = stream.to_bytes()
  // Feed in 3 uneven chunks splitting mid-frame across compaction boundaries (> 4096 bytes)
  let c1 = 5000
  let c2 = 12000
  dec.feed(all[:c1])
  let decoded : Array[@resp.RespValue] = []
  for ;; {
    match dec.next_frame() {
      Some(v) => decoded.push(v)
      None => break
    }
  }
  assert_true(decoded.length() > 100)
  dec.feed(all[c1:c2])
  for ;; {
    match dec.next_frame() {
      Some(v) => decoded.push(v)
      None => break
    }
  }
  dec.feed(all[c2:])
  for ;; {
    match dec.next_frame() {
      Some(v) => decoded.push(v)
      None => break
    }
  }
  assert_eq(decoded.length(), count)
  assert_eq(decoded[0], @resp.RespValue::BulkString(b"value-0-padding-bytes"))
  assert_eq(
    decoded[count - 1],
    @resp.RespValue::BulkString(b"value-999-padding-bytes"),
  )
  // After draining all frames, buffer resets cleanly and accepts new frames
  dec.feed(@resp.encode_value(@resp.RespValue::SimpleString("PONG"))[:])
  assert_eq(dec.next_frame(), Some(@resp.RespValue::SimpleString("PONG")))
  assert_eq(dec.next_frame(), None)
}

///|
test "RespDecoder rejects huge declared aggregate counts on short buffers without OOM allocation" {
  let dec_arr = @resp.RespDecoder::RespDecoder()
  dec_arr.feed(b"*1000000000\r\n"[:])
  let arr_rejected = try {
    ignore(dec_arr.next_frame())
    false
  } catch {
    @codec.DataError::ProtocolError(_) => true
    _ => false
  }
  assert_true(arr_rejected)

  let dec_map = @resp.RespDecoder::RespDecoder()
  dec_map.feed(b"%1000000000\r\n"[:])
  let map_rejected = try {
    ignore(dec_map.next_frame())
    false
  } catch {
    @codec.DataError::ProtocolError(_) => true
    _ => false
  }
  assert_true(map_rejected)

  // Bounded incomplete aggregate still returns None without premature allocation
  let dec_partial = @resp.RespDecoder::RespDecoder()
  dec_partial.feed(b"*100\r\n"[:])
  assert_eq(dec_partial.next_frame(), None)
}
