///|
fn build_pipelined_resp_batch(frame_count : Int32) -> Bytes {
  let buf = Buffer()
  for i in 0..<frame_count {
    let frame = encode_value(
      RespValue::BulkString(@utf8.encode("session-payload-value-\{i}")),
    )
    buf.write_bytesview(frame[:])
  }
  buf.to_bytes()
}

///|
test "bench RESP cursor decoder batch and command encoding" (b : @bench.T) {
  let batch = build_pipelined_resp_batch(256)
  let args : Array[Bytes] = [
    b"SET", b"v1:user:42", b"{\"id\":\"42\",\"name\":\"Ciallo\"}", b"EX", b"300",
  ]

  b.bench(name="resp::RespDecoder/batch_256", () => {
    let dec = RespDecoder::RespDecoder()
    dec.feed(batch[:])
    let mut count = 0
    for ;; {
      match (dec.next_frame() catch { _ => None }) {
        Some(_) => count += 1
        None => break
      }
    }
    b.keep(count)
  })
  b.bench(name="resp::encode_command/SET_EX", () => b.keep(encode_command(args)))
}
