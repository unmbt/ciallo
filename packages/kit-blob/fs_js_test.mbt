///|
extern "js" fn js_blob_test_rm_rf(dir : String) -> @js_async.Promise[Unit] =
  #| async (dir) => {
  #|   const fsp = await import("node:fs/promises");
  #|   await fsp.rm(dir, { recursive: true, force: true });
  #| }

///|
extern "js" fn js_blob_test_make_tmp_dir() -> @js_async.Promise[String] =
  #| async () => {
  #|   const fsp = await import("node:fs/promises");
  #|   const os = await import("node:os");
  #|   const path = await import("node:path");
  #|   return await fsp.mkdtemp(path.join(os.tmpdir(), "ciallo-blob-js-"));
  #| }

///|
extern "js" fn js_blob_test_make_dir_link(
  target : String,
  link_path : String,
) -> @js_async.Promise[Bool] =
  #| async (target, linkPath) => {
  #|   const fsp = await import("node:fs/promises");
  #|   const path = await import("node:path");
  #|   const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|   await fsp.mkdir(path.dirname(linkPath), { recursive: true });
  #|   try {
  #|     await fsp.symlink(path.resolve(target), linkPath, isWin ? "junction" : "dir");
  #|     return true;
  #|   } catch (_) {
  #|     return false;
  #|   }
  #| }

///|
extern "js" fn js_blob_test_make_file_link(
  target : String,
  link_path : String,
) -> @js_async.Promise[Bool] =
  #| async (target, linkPath) => {
  #|   const fsp = await import("node:fs/promises");
  #|   const path = await import("node:path");
  #|   await fsp.mkdir(path.dirname(linkPath), { recursive: true });
  #|   try {
  #|     await fsp.symlink(path.resolve(target), linkPath, "file");
  #|     return true;
  #|   } catch (_) {
  #|     return false;
  #|   }
  #| }

///|
extern "js" fn js_blob_test_exists(p : String) -> @js_async.Promise[Bool] =
  #| async (p) => {
  #|   const fsp = await import("node:fs/promises");
  #|   try {
  #|     await fsp.lstat(p);
  #|     return true;
  #|   } catch (_) {
  #|     return false;
  #|   }
  #| }

///|
async test "FsBlobStore js roundtrip, directory prefix, sidecar isolation, symlink escape, and key rejection" {
  let root = js_blob_test_make_tmp_dir().wait()
  defer @async.protect_from_cancel(() => {
    js_blob_test_rm_rf(root).wait() catch {
      _ => ()
    }
  })

  let store : &@blob.BlobStore = @blob.FsBlobStore::FsBlobStore(
    root_dir=root,
    max_bytes=64L,
  )

  assert_eq(store.get(key="users/u1/avatar.png"), None)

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

  // Directory prefix get/delete returns None / no-op without deleting children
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

  // Sidecar isolation ("doc" vs "doc.ct")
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

  // Overwrite + delete
  store.put(key="doc", content_type="text/markdown", data=b"# hi")
  assert_eq(
    store.get(key="doc"),
    Some(
      @blob.BlobObject::BlobObject(content_type="text/markdown", data=b"# hi"),
    ),
  )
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
  for bad in ["../escape", "/abs", "a\\b", "a:b", ""] {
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
  let big = Bytes::make(65, b'B')
  let too_big = try {
    store.put(key="big.bin", content_type="application/octet-stream", data=big)
    false
  } catch {
    @blob.BlobError::TooLarge(65L) => true
    _ => false
  }
  assert_true(too_big)

  // Directory symlink / Windows junction escape MUST NOT create subdirs outside root
  let outside = js_blob_test_make_tmp_dir().wait()
  defer @async.protect_from_cancel(() => {
    js_blob_test_rm_rf(outside).wait() catch {
      _ => ()
    }
  })
  let dir_linked = js_blob_test_make_dir_link(
    outside,
    "\{root}/data/escape_dir",
  ).wait()
  assert_true(dir_linked)
  let rej_dir_escape = try {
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
  assert_true(rej_dir_escape)
  assert_false(js_blob_test_exists("\{outside}/sub1").wait())

  // Dangling file symlink (when OS permits file symlinks) must not write outside root
  let dangling_target = "\{outside}/dangling_pwn.txt"
  let file_linked = js_blob_test_make_file_link(
    dangling_target,
    "\{root}/data/dangling",
  ).wait()
  if file_linked {
    let rej_file_escape = try {
      store.put(key="dangling", content_type="text/plain", data=b"pwned")
      false
    } catch {
      @blob.BlobError::InvalidKey(_) => true
      _ => false
    }
    assert_true(rej_file_escape)
    assert_false(js_blob_test_exists(dangling_target).wait())
  }
}

///|
async test "FsBlobStore js head, 64KiB bounded put_stream/get_stream, Range, early cancel, and max_bytes abort" {
  let root = js_blob_test_make_tmp_dir().wait()
  defer @async.protect_from_cancel(() => {
    js_blob_test_rm_rf(root).wait() catch {
      _ => ()
    }
  })

  let store = @blob.FsBlobStore::FsBlobStore(root_dir=root, max_bytes=200_000L)
  assert_eq(store.head(key="stream/big.bin"), None)

  let big = Bytes::makei(184_320, i => ((i * 23 + 11) & 0xFF).to_byte())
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
  assert_true(meta.etag is Some(_))
  assert_true(meta.last_modified_ms is Some(_))

  match store.head(key="stream/big.bin") {
    Some(h) => {
      assert_eq(h.size, 184_320L)
      assert_eq(h.content_type, "application/octet-stream")
    }
    None => fail("expected js fs head")
  }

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
    None => fail("expected js fs stream")
  }

  match
    store.get_stream(
      key="stream/big.bin",
      range=@http.ByteRange::ByteRange(start=70_000L, end=140_000L),
    ) {
    Some((gm, stream)) => {
      assert_eq(gm.size, 184_320L)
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
      assert_eq(Bytes::from_array(out), big[70_000:140_001].to_owned())
    }
    None => fail("expected ranged js fs stream")
  }

  // Early cancel closes handle cleanly
  match store.get_stream(key="stream/big.bin") {
    Some((_, stream)) => {
      assert_true((stream.next_chunk)() is Some(_))
      (stream.cancel)("early stop")
      assert_true((stream.next_chunk)() is None)
    }
    None => fail("expected js fs stream for early cancel")
  }
  store.delete(key="stream/big.bin")
  assert_eq(store.head(key="stream/big.bin"), None)

  // Streaming upload exceeding max_bytes aborts and removes partial file
  let too_big = try {
    ignore(
      store.put_stream(
        key="stream/oversized.bin",
        content_type="application/octet-stream",
        stream=@http.ByteStream::from_chunks([
          Bytes::make(120_000, b'C'),
          Bytes::make(120_000, b'D'),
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
