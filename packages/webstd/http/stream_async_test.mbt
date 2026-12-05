///|
async test "Body::read_all_bytes streams chunks and enforces max_bytes" {
  @async.pause()
  let stream = @http.ByteStream::from_chunks([b"hello ", b"world"])
  let body = @http.Body::Stream(stream)
  let all = body.read_all_bytes(max_bytes=16L)
  assert_eq(all, b"hello world")
  let stream2 = @http.ByteStream::from_chunks([b"12345", b"67890"])
  let body2 = @http.Body::Stream(stream2)
  try body2.read_all_bytes(max_bytes=8L) catch {
    @http.StreamError::PayloadTooLarge(limit) => assert_eq(limit, 8L)
    other => fail("expected PayloadTooLarge, got \{Repr(other)}")
  } noraise {
    _ => fail("expected PayloadTooLarge")
  }
}

///|
async test "Response::sse_events and Response::ndjson produce decodable streams" {
  @async.pause()
  let idx : Ref[Int32] = { val: 0, }
  let resp = @http.Response::sse_events(() => {
    let i = idx.val
    idx.val = i + 1
    if i == 0 {
      Some(@http.SseEvent::SseEvent(event="tok", data="hello"))
    } else if i == 1 {
      Some(@http.SseEvent::SseEvent(event="tok", data="ciallo"))
    } else {
      None
    }
  })
  let raw = resp.body.read_all_bytes()
  let dec = @http.SseDecoder::SseDecoder()
  let evs = dec.feed(raw)
  assert_eq(evs.length(), 2)
  assert_eq(evs[0].data, "hello")
  assert_eq(evs[1].data, "ciallo")

  let nidx : Ref[Int32] = { val: 0, }
  let nresp = @http.Response::ndjson(() => {
    let i = nidx.val
    nidx.val = i + 1
    if i < 2 {
      Some({ "i": i })
    } else {
      None
    }
  })
  let nraw = nresp.body.read_all_bytes()
  let ndec = @http.NdjsonDecoder::NdjsonDecoder()
  let items = ndec.feed(nraw)
  assert_eq(items.length(), 2)
  assert_eq(items[0], { "i": 0 })
  assert_eq(items[1], { "i": 1 })
}

///|
async test "ByteStream::with_cleanup runs exactly once on EOF, error, cancel, and max_bytes" {
  @async.pause()

  // 1. Normal EOF triggers cleanup once; trailing next_chunk/cancel are no-ops
  let eof_events : Array[String] = []
  let eof_base = @http.ByteStream::from_chunks([b"ab", b"cd"])
  let eof_wrapped = @http.ByteStream::ByteStream(
    next_chunk=eof_base.next_chunk,
    cancel=reason => {
      eof_events.push("inner_cancel:\{reason}")
      (eof_base.cancel)(reason)
    },
  ).with_cleanup(() => eof_events.push("cleanup"))
  let eof_data = @http.Body::Stream(eof_wrapped).read_all_bytes()
  assert_eq(eof_data, b"abcd")
  assert_eq((eof_wrapped.next_chunk)(), None)
  (eof_wrapped.cancel)("after_eof")
  debug_inspect(eof_events, content="[\"cleanup\"]")

  // 2. next_chunk error runs cleanup before propagating original error
  let err_count : Ref[Int32] = { val: 0, }
  let step : Ref[Int32] = { val: 0, }
  let err_stream = @http.ByteStream::ByteStream(next_chunk=() => {
    let cur = step.val
    step.val = cur + 1
    if cur == 0 {
      Some(b"part1")
    } else {
      raise @http.StreamError::StreamReadError("upstream boom")
    }
  }).with_cleanup(() => err_count.val = err_count.val + 1)
  try @http.Body::Stream(err_stream).read_all_bytes() catch {
    @http.StreamError::StreamReadError(msg) => {
      assert_eq(msg, "upstream boom")
      assert_eq(err_count.val, 1)
    }
    other => fail("expected StreamReadError, got \{Repr(other)}")
  } noraise {
    _ => fail("expected StreamReadError")
  }
  // Subsequent cancel and next_chunk must remain idempotent
  (err_stream.cancel)("post_error")
  assert_eq((err_stream.next_chunk)(), None)
  assert_eq(err_count.val, 1)

  // 3. Active mid-stream cancel calls underlying cancel before cleanup and short-circuits next_chunk
  let cancel_events : Array[String] = []
  let underlying_pulls : Ref[Int32] = { val: 0, }
  let cancel_stream = @http.ByteStream::ByteStream(
    next_chunk=() => {
      underlying_pulls.val = underlying_pulls.val + 1
      Some(b"chunk")
    },
    cancel=reason => cancel_events.push("inner:\{reason}"),
  ).with_cleanup(() => cancel_events.push("cleanup"))
  assert_eq((cancel_stream.next_chunk)(), Some(b"chunk"))
  assert_eq(cancel_events.length(), 0)
  (cancel_stream.cancel)("client_abort")
  (cancel_stream.cancel)("duplicate")
  assert_eq((cancel_stream.next_chunk)(), None)
  assert_eq(underlying_pulls.val, 1)
  debug_inspect(cancel_events, content="[\"inner:client_abort\", \"cleanup\"]")

  // 4. Body::stream_with_cleanup + read_all_bytes(max_bytes) triggers single cleanup on overflow
  let limit_count : Ref[Int32] = { val: 0, }
  let limit_body = @http.Body::stream_with_cleanup(
    @http.ByteStream::from_chunks([b"12345", b"67890"]),
    () => limit_count.val = limit_count.val + 1,
  )
  try limit_body.read_all_bytes(max_bytes=6L) catch {
    @http.StreamError::PayloadTooLarge(limit) => {
      assert_eq(limit, 6L)
      assert_eq(limit_count.val, 1)
    }
    other => fail("expected PayloadTooLarge, got \{Repr(other)}")
  } noraise {
    _ => fail("expected PayloadTooLarge")
  }

  // 5. Coroutine task cancellation while suspended in next_chunk still runs cleanup once
  let task_cancel_count : Ref[Int32] = { val: 0, }
  let slow_stream = @http.ByteStream::ByteStream(next_chunk=() => {
    @async.sleep(10_000)
    Some(b"late")
  }).with_cleanup(() => task_cancel_count.val = task_cancel_count.val + 1)
  @async.with_task_group(group => {
    let reader = group.spawn(allow_failure=true, () => {
      ignore((slow_stream.next_chunk)())
    })
    @async.sleep(20)
    reader.cancel()
    reader.wait() catch {
      _ => ()
    }
  })
  assert_eq(task_cancel_count.val, 1)
  (slow_stream.cancel)("post_task_cancel")
  assert_eq(task_cancel_count.val, 1)

  // 6. Concurrent cancel while suspended in next_chunk prevents yielding stale chunk after cleanup
  let race_events : Array[String] = []
  let race_stream = @http.ByteStream::ByteStream(
    next_chunk=() => {
      @async.sleep(30)
      Some(b"stale")
    },
    cancel=reason => race_events.push("inner:\{reason}"),
  ).with_cleanup(() => race_events.push("cleanup"))
  let got_chunk : Ref[Bytes?] = { val: Some(b"init"), }
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      @async.sleep(10)
      (race_stream.cancel)("race_abort")
    })
    got_chunk.val = (race_stream.next_chunk)()
  })
  assert_eq(got_chunk.val, None)
  debug_inspect(race_events, content="[\"inner:race_abort\", \"cleanup\"]")
}
