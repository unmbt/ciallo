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
