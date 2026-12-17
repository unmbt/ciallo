///|
async test "FsBlobStore native roundtrip, sidecar isolation, overwrite, max_bytes, and key rejection" {
  let root = "_build/tmp_kit_blob_native_test"
  @fs.remove(root, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  defer (@fs.remove(root, recursive=true, allow_missing=true) catch { _ => () })

  let store : &@blob.BlobStore = @blob.FsBlobStore::FsBlobStore(
    root_dir=root,
    max_bytes=64L,
  )

  // Missing root/key returns None
  assert_eq(store.get(key="users/u1/avatar.png"), None)

  // Put nested key and verify Content-Type + binary payload preserved
  store.put(
    key="users/u1/avatar.png",
    content_type="image/png",
    data=b"\x89PNG\r\n\x1a\nhello",
  )
  assert_eq(
    store.get(key="users/u1/avatar.png"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="image/png",
        data=b"\x89PNG\r\n\x1a\nhello",
      ),
    ),
  )

  // Directory prefix get/delete behaves like MemoryBlobStore/R2 (None / no-op, not InvalidKey)
  assert_eq(store.get(key="users/u1"), None)
  store.delete(key="users/u1")
  assert_eq(
    store.get(key="users/u1/avatar.png"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="image/png",
        data=b"\x89PNG\r\n\x1a\nhello",
      ),
    ),
  )

  // Sidecar collision resistance: "doc" and "doc.ct" coexist independently
  store.put(key="doc", content_type="text/plain", data=b"plain-doc")
  store.put(key="doc.ct", content_type="application/json", data=b"{\"k\":1}")
  assert_eq(
    store.get(key="doc"),
    Some(
      @blob.BlobObject::BlobObject(content_type="text/plain", data=b"plain-doc"),
    ),
  )
  assert_eq(
    store.get(key="doc.ct"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="application/json",
        data=b"{\"k\":1}",
      ),
    ),
  )

  // Overwrite with shorter content truncates cleanly and updates content_type
  store.put(key="doc", content_type="text/markdown", data=b"# hi")
  assert_eq(
    store.get(key="doc"),
    Some(
      @blob.BlobObject::BlobObject(content_type="text/markdown", data=b"# hi"),
    ),
  )

  // Delete removes only target key and is idempotent
  store.delete(key="doc")
  assert_eq(store.get(key="doc"), None)
  store.delete(key="doc")
  assert_eq(
    store.get(key="doc.ct"),
    Some(
      @blob.BlobObject::BlobObject(
        content_type="application/json",
        data=b"{\"k\":1}",
      ),
    ),
  )

  // Path traversal rejected
  for bad in ["../escape", "/abs", "a\\b", "a:b", "a/../../b", ""] {
    let rej = try {
      store.put(key=bad, content_type="text/plain", data=b"x")
      false
    } catch {
      @blob.BlobError::InvalidKey(_) => true
      _ => false
    }
    assert_true(rej)
  }

  // TooLarge rejected
  let big = Bytes::make(65, b'A')
  let too_big = try {
    store.put(
      key="too_big.bin",
      content_type="application/octet-stream",
      data=big,
    )
    false
  } catch {
    @blob.BlobError::TooLarge(65L) => true
    _ => false
  }
  assert_true(too_big)
}

///|
async test "FsBlobStore native blocks dangling symlinks and directory symlink escapes" {
  let base = "_build/tmp_kit_blob_native_symlink_test"
  let root = "\{base}/store"
  let outside = "\{base}/outside"
  @fs.remove(base, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  defer @async.protect_from_cancel(() => {
    @fs.remove(base, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  })
  @fs.mkdir(
    "\{root}/data",
    permission=0o755,
    recursive=true,
    allow_existing=true,
  )
  @fs.mkdir(
    "\{root}/meta",
    permission=0o755,
    recursive=true,
    allow_existing=true,
  )
  @fs.mkdir(outside, permission=0o755, recursive=true, allow_existing=true)
  let real_outside = @fs.realpath(outside)

  let store : &@blob.BlobStore = @blob.FsBlobStore::FsBlobStore(root_dir=root)

  // 1. Intermediate directory symlink must NOT allow mkdir or write outside root
  let dir_link = "\{root}/data/escape_dir"
  let dir_link_created = try {
    @fs.symlink(target=real_outside, dir_link)
    true
  } catch {
    _ => false
  }
  if dir_link_created {
    let rej_put = try {
      store.put(
        key="escape_dir/sub1/pwn.txt",
        content_type="text/plain",
        data=b"pwned",
      )
      false
    } catch {
      @blob.BlobError::InvalidKey(_) => true
      _ => false
    }
    assert_true(rej_put)
    // Verify sub1 was NEVER created outside root_dir
    assert_false(@fs.exists("\{real_outside}/sub1"))
  }

  // 2. Dangling file symlink must NOT allow creating a file outside root
  let dangling_target = "\{real_outside}/dangling_pwn.txt"
  let dangling_link = "\{root}/data/dangling"
  let dangling_created = try {
    @fs.symlink(target=dangling_target, dangling_link)
    true
  } catch {
    _ => false
  }
  if dangling_created {
    let rej_dangling = try {
      store.put(key="dangling", content_type="text/plain", data=b"pwned")
      false
    } catch {
      @blob.BlobError::InvalidKey(_) => true
      _ => false
    }
    assert_true(rej_dangling)
    assert_false(@fs.exists(dangling_target))
  }
}

///|
async test "FsBlobStore native head, 64KiB bounded put_stream/get_stream, Range, early cancel, and max_bytes abort" {
  let root = "_build/tmp_kit_blob_native_stream_test"
  @fs.remove(root, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  defer @async.protect_from_cancel(() => {
    @fs.remove(root, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  })

  let store = @blob.FsBlobStore::FsBlobStore(root_dir=root, max_bytes=200_000L)
  assert_eq(store.head(key="stream/big.bin"), None)

  // 180 KiB multi-chunk streaming write
  let big = Bytes::makei(184_320, i => ((i * 19 + 7) & 0xFF).to_byte())
  let meta = store.put_stream(
    key="stream/big.bin",
    content_type="application/octet-stream",
    content_length=184_320L,
    stream=@http.ByteStream::from_chunks([
      big[0:60_000].to_owned(),
      big[60_000:120_000].to_owned(),
      big[120_000:184_320].to_owned(),
    ]),
  )
  assert_eq(meta.size, 184_320L)
  assert_eq(meta.content_type, "application/octet-stream")
  assert_true(meta.etag is Some(_))
  assert_true(meta.last_modified_ms is Some(_))

  // HEAD matches
  match store.head(key="stream/big.bin") {
    Some(h) => {
      assert_eq(h.size, 184_320L)
      assert_eq(h.content_type, "application/octet-stream")
      assert_eq(h.etag, meta.etag)
    }
    None => fail("expected native fs head")
  }

  // Full get_stream yields strictly <= 64KiB chunks (3 chunks for 180KiB)
  match store.get_stream(key="stream/big.bin") {
    Some((gm, stream)) => {
      assert_eq(gm.size, 184_320L)
      let out : Array[Byte] = []
      let mut chunks = 0
      let mut max_chunk = 0
      for ;; {
        match (stream.next_chunk)() {
          None => break
          Some(c) => {
            chunks += 1
            if c.length() > max_chunk {
              max_chunk = c.length()
            }
            for i in 0..<c.length() {
              out.push(c[i])
            }
          }
        }
      }
      assert_eq(Bytes::from_array(out), big)
      assert_eq(chunks, 3)
      assert_true(max_chunk <= 65536)
    }
    None => fail("expected native fs stream")
  }

  // Range read crossing 64KiB boundary
  match
    store.get_stream(
      key="stream/big.bin",
      range=@http.ByteRange::ByteRange(start=70_000L, end=140_000L),
    ) {
    Some((gm, stream)) => {
      assert_eq(gm.size, 184_320L)
      let out : Array[Byte] = []
      let mut max_chunk = 0
      for ;; {
        match (stream.next_chunk)() {
          None => break
          Some(c) => {
            if c.length() > max_chunk {
              max_chunk = c.length()
            }
            for i in 0..<c.length() {
              out.push(c[i])
            }
          }
        }
      }
      assert_eq(Bytes::from_array(out), big[70_000:140_001].to_owned())
      assert_true(max_chunk <= 65536)
    }
    None => fail("expected ranged native fs stream")
  }

  // Early cancel closes FD immediately (verified by immediate delete succeeding even on Windows)
  match store.get_stream(key="stream/big.bin") {
    Some((_, stream)) => {
      assert_true((stream.next_chunk)() is Some(_))
      (stream.cancel)("early stop")
      assert_true((stream.next_chunk)() is None)
    }
    None => fail("expected stream for early cancel")
  }
  store.delete(key="stream/big.bin")
  assert_eq(store.head(key="stream/big.bin"), None)

  // Streaming upload exceeding max_bytes aborts and leaves no orphan file
  let too_big = try {
    ignore(
      store.put_stream(
        key="stream/oversized.bin",
        content_type="application/octet-stream",
        stream=@http.ByteStream::from_chunks([
          Bytes::make(120_000, b'A'),
          Bytes::make(120_000, b'B'),
        ]),
      ),
    )
    false
  } catch {
    @blob.BlobError::TooLarge(_) => true
    _ => false
  }
  assert_true(too_big)
  assert_eq(store.head(key="stream/oversized.bin"), None)
}
