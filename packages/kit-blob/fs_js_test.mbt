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
