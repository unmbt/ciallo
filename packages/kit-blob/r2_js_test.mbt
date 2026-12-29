///|
#external
priv type MockCfEnv

///|
extern "js" fn make_mock_r2_env() -> MockCfEnv =
  #| () => {
  #|   const map = new Map();
  #|   const bucket = {
  #|     async put(key, data, opts) {
  #|       const copy = new Uint8Array(data);
  #|       map.set(key, {
  #|         data: copy,
  #|         httpMetadata: { contentType: opts?.httpMetadata?.contentType || "application/octet-stream" },
  #|       });
  #|     },
  #|     async get(key) {
  #|       const item = map.get(key);
  #|       if (!item) return null;
  #|       return {
  #|         httpMetadata: item.httpMetadata,
  #|         async arrayBuffer() {
  #|           return item.data.buffer.slice(item.data.byteOffset, item.data.byteOffset + item.data.byteLength);
  #|         },
  #|       };
  #|     },
  #|     async delete(key) {
  #|       map.delete(key);
  #|     },
  #|   };
  #|   return { BLOBS: bucket, NOT_A_BUCKET: { foo: 1 } };
  #| }

///|
async test "R2BlobStore from_js_env extraction, prototype safety, roundtrip, and validation" {
  let env = make_mock_r2_env()

  // Missing or invalid binding returns None; prototype keys rejected
  assert_true(@blob.R2BlobStore::from_js_env(env, key="MISSING") is None)
  assert_true(@blob.R2BlobStore::from_js_env(env, key="NOT_A_BUCKET") is None)
  assert_true(@blob.R2BlobStore::from_js_env(env, key="toString") is None)

  let r2 = match
    @blob.R2BlobStore::from_js_env(env, key="BLOBS", max_bytes=32L) {
    Some(s) => s
    None => abort("expected R2BlobStore from mock CF env")
  }
  let store : &@blob.BlobStore = r2

  assert_eq(store.get(key="uploads/hello.txt"), None)
  store.put(
    key="uploads/hello.txt",
    content_type="text/plain; charset=utf-8",
    data=b"r2 payload",
  )
  assert_eq(
    store.get(key="uploads/hello.txt"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="text/plain; charset=utf-8",
        data=b"r2 payload",
      ),
    ),
  )

  // head + get_stream with Range
  match store.head(key="uploads/hello.txt") {
    Some(meta) => {
      assert_eq(meta.size, 10L)
      assert_eq(meta.content_type, "text/plain; charset=utf-8")
    }
    None => fail("expected r2 head")
  }
  match
    store.get_stream(
      key="uploads/hello.txt",
      range=@http.ByteRange::ByteRange(start=3L, end=9L),
    ) {
    Some((meta, stream)) => {
      assert_eq(meta.size, 10L)
      let out : Array[Byte] = []
      for ;; {
        match (stream.next_chunk)() {
          None => break
          Some(c) =>
            for i in 0..<c.length() {
              out.push(c[i])
            }
        }
      }
      assert_eq(Bytes::from_array(out), b"payload")
    }
    None => fail("expected r2 get_stream")
  }

  store.delete(key="uploads/hello.txt")
  assert_eq(store.get(key="uploads/hello.txt"), None)

  // Key validation enforced before hitting R2
  let bad_key = try {
    store.put(key="../escape", content_type="text/plain", data=b"x")
    false
  } catch {
    @blob.BlobError::InvalidKey(_) => true
    _ => false
  }
  assert_true(bad_key)

  // max_bytes enforced
  let too_big = try {
    store.put(
      key="too_big.bin",
      content_type="application/octet-stream",
      data=Bytes::make(33, b'Z'),
    )
    false
  } catch {
    @blob.BlobError::TooLarge(33L) => true
    _ => false
  }
  assert_true(too_big)
}

///|
extern "js" fn make_streaming_r2_env() -> MockCfEnv =
  #| () => {
  #|   const map = new Map();
  #|   const state = { cancelled: 0, arrayBufferCalls: 0, lastRange: null };
  #|   const bucket = {
  #|     __state: state,
  #|     async put(key, data, opts) {
  #|       map.set(key, {
  #|         data: new Uint8Array(data),
  #|         httpMetadata: { contentType: opts?.httpMetadata?.contentType || "application/octet-stream" },
  #|         httpEtag: '"r2-etag-1"',
  #|         uploaded: new Date(1700000000000),
  #|       });
  #|     },
  #|     async get(key, opts) {
  #|       const item = map.get(key);
  #|       if (!item) return null;
  #|       state.lastRange = opts?.range || null;
  #|       let slice = item.data;
  #|       if (opts?.range) {
  #|         const start = Math.max(0, Math.trunc(opts.range.offset || 0));
  #|         const len = Math.max(0, Math.trunc(opts.range.length || 0));
  #|         slice = item.data.subarray(start, Math.min(item.data.byteLength, start + len));
  #|       }
  #|       let pos = 0;
  #|       const body = new ReadableStream({
  #|         pull(controller) {
  #|           if (pos >= slice.byteLength) {
  #|             controller.close();
  #|             return;
  #|           }
  #|           const end = Math.min(slice.byteLength, pos + 4);
  #|           controller.enqueue(slice.subarray(pos, end));
  #|           pos = end;
  #|         },
  #|         cancel() {
  #|           state.cancelled += 1;
  #|         },
  #|       });
  #|       return {
  #|         size: item.data.byteLength,
  #|         httpEtag: item.httpEtag,
  #|         uploaded: item.uploaded,
  #|         httpMetadata: item.httpMetadata,
  #|         body,
  #|         async arrayBuffer() {
  #|           state.arrayBufferCalls += 1;
  #|           return item.data.buffer.slice(item.data.byteOffset, item.data.byteOffset + item.data.byteLength);
  #|         },
  #|       };
  #|     },
  #|     async delete(key) {
  #|       map.delete(key);
  #|     },
  #|   };
  #|   return { BLOBS: bucket };
  #| }

///|
extern "js" fn r2_stream_state_ab_calls(env : MockCfEnv) -> Int32 =
  #| (env) => env.BLOBS.__state.arrayBufferCalls | 0

///|
extern "js" fn r2_stream_state_cancelled(env : MockCfEnv) -> Int32 =
  #| (env) => env.BLOBS.__state.cancelled | 0

///|
async test "R2BlobStore get_stream streams lazily from R2ObjectBody.body ReadableStream with range pushdown and cancel cleanup" {
  let env = make_streaming_r2_env()
  let r2 = match @blob.R2BlobStore::from_js_env(env, key="BLOBS") {
    Some(s) => s
    None => fail("expected R2BlobStore")
  }
  let store : &@blob.BlobStore = r2
  store.put(
    key="video/clip.bin",
    content_type="application/octet-stream",
    data=b"0123456789abcdef",
  )

  // Full streaming read never calls arrayBuffer()
  match store.get_stream(key="video/clip.bin") {
    Some((meta, stream)) => {
      assert_eq(meta.size, 16L)
      assert_eq(meta.etag, Some("\"r2-etag-1\""))
      assert_eq(meta.last_modified_ms, Some(1700000000000L))
      let chunks : Array[Bytes] = []
      for ;; {
        match (stream.next_chunk)() {
          None => break
          Some(c) => chunks.push(c)
        }
      }
      assert_eq(chunks, [b"0123", b"4567", b"89ab", b"cdef"])
      assert_eq(r2_stream_state_ab_calls(env), 0)
    }
    None => fail("expected streaming R2 object")
  }

  // Range pushdown streams only requested slice
  match
    store.get_stream(
      key="video/clip.bin",
      range=@http.ByteRange::ByteRange(start=4L, end=11L),
    ) {
    Some((meta, stream)) => {
      assert_eq(meta.size, 16L)
      let out : Array[Byte] = []
      for ;; {
        match (stream.next_chunk)() {
          None => break
          Some(c) =>
            for i in 0..<c.length() {
              out.push(c[i])
            }
        }
      }
      assert_eq(Bytes::from_array(out), b"456789ab")
      assert_eq(r2_stream_state_ab_calls(env), 0)
    }
    None => fail("expected range streaming R2 object")
  }

  // Early cancellation triggers ReadableStream reader.cancel()
  let before_cancel = r2_stream_state_cancelled(env)
  match store.get_stream(key="video/clip.bin") {
    Some((_, stream)) => {
      assert_eq((stream.next_chunk)(), Some(b"0123"))
      (stream.cancel)("client_disconnected")
      assert_true(r2_stream_state_cancelled(env) > before_cancel)
    }
    None => fail("expected streaming R2 object for cancel")
  }
}
