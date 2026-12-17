///|
fn normalize_fs_sep(path : String) -> String {
  let sb = StringBuilder(capacity=path.length())
  for ch in path {
    if ch == '\\' {
      sb.write_char('/')
    } else {
      sb.write_char(ch)
    }
  }
  let mut out = sb.to_string()
  while out.length() > 1 && out.has_suffix("/") {
    out = out[:out.length() - 1].to_owned()
  }
  out
}

///|
fn is_windows_path(path : String) -> Bool {
  if path.has_prefix("//") {
    return true
  }
  if path.length() < 2 {
    return false
  }
  let c0 = path.code_unit_at(0).to_int()
  let is_alpha = (c0 >= 65 && c0 <= 90) || (c0 >= 97 && c0 <= 122)
  is_alpha && path.code_unit_at(1) == ':'
}

///|
fn is_contained_in_root(real_root : String, real_target : String) -> Bool {
  let r_raw = normalize_fs_sep(real_root)
  let t_raw = normalize_fs_sep(real_target)
  let (r, t) = if is_windows_path(r_raw) {
    (r_raw.to_lower(), t_raw.to_lower())
  } else {
    (r_raw, t_raw)
  }
  if t == r {
    return true
  }
  if r == "/" {
    return t.has_prefix("/")
  }
  t.has_prefix("\{r}/")
}

///|
fn join_child(parent : String, child : String) -> String {
  let p = normalize_fs_sep(parent)
  if p == "/" {
    "/\{child}"
  } else {
    "\{p}/\{child}"
  }
}

///|
/// Calls `lstat` (`follow_symlink=false`) directly without calling `exists()` first,
/// so dangling symlinks are detected as `Some(FileKind::SymLink)` instead of `None`.
async fn lstat_kind_opt(path : String) -> @fs.FileKind? raise BlobError {
  Some(@fs.kind(path, follow_symlink=false)) catch {
    @os_error.OsError(@os_error.Kind::NotFound, ..)
    | @os_error.OsError(@os_error.Kind::NotDirectory, ..) => None
    err => raise BlobError::StorageFailure("lstat failed: \{err}")
  }
}

///|
/// Ensures a single child directory segment exists under `real_parent` without ever
/// following symlinks or calling recursive `mkdir` across untrusted ancestors.
async fn ensure_subdir_component(
  real_base : String,
  real_parent : String,
  seg : String,
  key : String,
) -> String raise BlobError {
  let child = join_child(real_parent, seg)
  match lstat_kind_opt(child) {
    None => {
      @fs.mkdir(child, permission=0o755, recursive=false, allow_existing=true) catch {
        err => raise BlobError::StorageFailure("mkdir failed: \{err}")
      }
      match lstat_kind_opt(child) {
        Some(@fs.FileKind::Directory) => ()
        Some(_) => raise BlobError::InvalidKey(key)
        None =>
          raise BlobError::StorageFailure("directory vanished after mkdir")
      }
    }
    Some(@fs.FileKind::Directory) => ()
    Some(@fs.FileKind::SymLink) => raise BlobError::InvalidKey(key)
    Some(_) =>
      raise BlobError::StorageFailure(
        "path segment '\{seg}' conflicts with existing non-directory entry",
      )
  }
  let real_child = @fs.realpath(child) catch {
    err => raise BlobError::StorageFailure("realpath failed: \{err}")
  }
  if !is_contained_in_root(real_base, real_child) {
    raise BlobError::InvalidKey(key)
  }
  real_child
}

///|
/// Walks existing directory segments without creating anything.
/// Returns `None` if any directory segment is missing or blocked by a regular file.
/// Raises `InvalidKey` if any segment is a symlink or escapes `real_base`.
async fn walk_existing_dir_segments(
  real_base : String,
  start_dir : String,
  segments : Array[String],
  count : Int32,
  key : String,
) -> String? raise BlobError {
  let mut cur = start_dir
  for i in 0..<count {
    let seg = segments[i]
    let next = join_child(cur, seg)
    match lstat_kind_opt(next) {
      None | Some(@fs.FileKind::Regular) => return None
      Some(@fs.FileKind::Directory) => {
        let real_next = @fs.realpath(next) catch {
          err => raise BlobError::StorageFailure("realpath failed: \{err}")
        }
        if !is_contained_in_root(real_base, real_next) {
          raise BlobError::InvalidKey(key)
        }
        cur = real_next
      }
      Some(_) => raise BlobError::InvalidKey(key)
    }
  }
  Some(cur)
}

///|
async fn check_writable_leaf(
  real_base : String,
  leaf_path : String,
  key : String,
) -> Bool raise BlobError {
  match lstat_kind_opt(leaf_path) {
    None => false
    Some(@fs.FileKind::Regular) => {
      let real_target = @fs.realpath(leaf_path) catch {
        err => raise BlobError::StorageFailure("realpath failed: \{err}")
      }
      if !is_contained_in_root(real_base, real_target) {
        raise BlobError::InvalidKey(key)
      }
      true
    }
    Some(@fs.FileKind::SymLink) => raise BlobError::InvalidKey(key)
    Some(_) =>
      raise BlobError::StorageFailure(
        "blob key '\{key}' conflicts with existing non-regular entry",
      )
  }
}

///|
fn split_key_segments(key : String) -> Array[String] {
  let out : Array[String] = []
  for seg in key.split("/") {
    out.push(seg.to_owned())
  }
  out
}

///|
async fn prepare_writable_paths(
  root_dir : String,
  key : String,
) -> (String, String, Bool) raise BlobError {
  if root_dir.is_empty() {
    raise BlobError::StorageFailure("root_dir must not be empty")
  }
  @fs.mkdir(root_dir, permission=0o755, recursive=true, allow_existing=true) catch {
    err => raise BlobError::StorageFailure("mkdir root failed: \{err}")
  }
  let real_root = @fs.realpath(root_dir) catch {
    err => raise BlobError::StorageFailure("realpath root failed: \{err}")
  }
  let real_data_root = ensure_subdir_component(
    real_root, real_root, "data", key,
  )
  let real_meta_root = ensure_subdir_component(
    real_root, real_root, "meta", key,
  )

  let segs = split_key_segments(key)
  let parent_count = segs.length() - 1
  let leaf = segs[parent_count]

  let mut cur_data = real_data_root
  let mut cur_meta = real_meta_root
  for i in 0..<parent_count {
    cur_data = ensure_subdir_component(real_data_root, cur_data, segs[i], key)
    cur_meta = ensure_subdir_component(real_meta_root, cur_meta, segs[i], key)
  }

  let data_path = join_child(cur_data, leaf)
  let meta_path = join_child(cur_meta, "\{leaf}.ct")
  let data_existed = check_writable_leaf(real_data_root, data_path, key)
  ignore(check_writable_leaf(real_meta_root, meta_path, key))
  (data_path, meta_path, data_existed)
}

///|
async fn resolve_existing_data_and_ct(
  root_dir : String,
  key : String,
) -> (String, String)? raise BlobError {
  if root_dir.is_empty() {
    return None
  }
  match lstat_kind_opt(root_dir) {
    None => return None
    Some(_) => ()
  }
  let real_root = @fs.realpath(root_dir) catch {
    @os_error.OsError(@os_error.Kind::NotFound, ..) => return None
    err => raise BlobError::StorageFailure("realpath root failed: \{err}")
  }
  let data_root_opt = walk_existing_dir_segments(
    real_root,
    real_root,
    ["data"],
    1,
    key,
  )
  let real_data_root = match data_root_opt {
    Some(d) => d
    None => return None
  }

  let segs = split_key_segments(key)
  let parent_count = segs.length() - 1
  let leaf = segs[parent_count]

  let data_parent = match
    walk_existing_dir_segments(
      real_data_root, real_data_root, segs, parent_count, key,
    ) {
    Some(d) => d
    None => return None
  }
  let data_path = join_child(data_parent, leaf)
  let real_data = match lstat_kind_opt(data_path) {
    None => return None
    Some(@fs.FileKind::Directory) => {
      let real_dir = @fs.realpath(data_path) catch {
        err => raise BlobError::StorageFailure("realpath failed: \{err}")
      }
      if !is_contained_in_root(real_data_root, real_dir) {
        raise BlobError::InvalidKey(key)
      }
      return None
    }
    Some(@fs.FileKind::Regular) => {
      let rt = @fs.realpath(data_path) catch {
        err => raise BlobError::StorageFailure("realpath blob failed: \{err}")
      }
      if !is_contained_in_root(real_data_root, rt) {
        raise BlobError::InvalidKey(key)
      }
      rt
    }
    Some(_) => raise BlobError::InvalidKey(key)
  }

  let mut content_type = "application/octet-stream"
  let meta_root_opt = walk_existing_dir_segments(
    real_root,
    real_root,
    ["meta"],
    1,
    key,
  ) catch {
    _ => None
  }
  match meta_root_opt {
    Some(real_meta_root) => {
      let meta_parent_opt = walk_existing_dir_segments(
        real_meta_root, real_meta_root, segs, parent_count, key,
      ) catch {
        _ => None
      }
      match meta_parent_opt {
        Some(meta_parent) => {
          let meta_path = join_child(meta_parent, "\{leaf}.ct")
          match (lstat_kind_opt(meta_path) catch { _ => None }) {
            Some(@fs.FileKind::Regular) => {
              let real_meta = @fs.realpath(meta_path) catch { _ => "" }
              if !real_meta.is_empty() &&
                is_contained_in_root(real_meta_root, real_meta) {
                let raw = @fs.read_binary(real_meta) catch { _ => b"" }
                if !raw.is_empty() {
                  content_type = sanitize_read_content_type(
                    @utf8.decode_lossy(raw),
                  )
                }
              }
            }
            _ => ()
          }
        }
        None => ()
      }
    }
    None => ()
  }
  Some((real_data, content_type))
}

///|
async fn fs_blob_put_impl(
  root_dir : String,
  key : String,
  content_type : String,
  data : Bytes,
) -> Unit raise BlobError {
  let (data_path, meta_path, data_existed) = prepare_writable_paths(
    root_dir, key,
  )
  @fs.write_binary(data_path, data[:]) catch {
    err => raise BlobError::StorageFailure("write blob failed: \{err}")
  }
  @fs.write_text(meta_path, content_type[:]) catch {
    err => {
      if !data_existed {
        @fs.remove(data_path, allow_missing=true) catch {
          _ => ()
        }
      }
      raise BlobError::StorageFailure("write content_type failed: \{err}")
    }
  }
}

///|
async fn fs_blob_get_impl(
  root_dir : String,
  key : String,
) -> BlobObject? raise BlobError {
  let (real_data, content_type) = match
    resolve_existing_data_and_ct(root_dir, key) {
    Some(pair) => pair
    None => return None
  }
  let data = @fs.read_binary(real_data) catch {
    err => raise BlobError::StorageFailure("read blob failed: \{err}")
  }
  Some({ content_type, data, })
}

///|
async fn fs_blob_head_impl(
  root_dir : String,
  key : String,
) -> BlobMeta? raise BlobError {
  let (real_data, content_type) = match
    resolve_existing_data_and_ct(root_dir, key) {
    Some(pair) => pair
    None => return None
  }
  let file = @fs.open(real_data, mode=@fs.Mode::ReadOnly) catch {
    @os_error.OsError(@os_error.Kind::NotFound, ..) => return None
    err => raise BlobError::StorageFailure("open blob failed: \{err}")
  }
  defer file.close()
  let size = file.size() catch {
    err => raise BlobError::StorageFailure("stat size failed: \{err}")
  }
  let mtime_ms = (file.mtime() catch {
    err => raise BlobError::StorageFailure("stat mtime failed: \{err}")
  }).msec()
  Some(
    BlobMeta::BlobMeta(
      content_type~,
      size~,
      etag="W/\"\{size}-\{mtime_ms}\"",
      last_modified_ms=mtime_ms,
    ),
  )
}

///|
async fn fs_blob_put_stream_impl(
  root_dir : String,
  key : String,
  content_type : String,
  max_bytes : Int64?,
  content_length : Int64?,
  stream : @http.ByteStream,
) -> BlobMeta raise BlobError {
  match content_length {
    Some(len) if len < 0L => {
      (stream.cancel)("negative content_length")
      raise BlobError::StorageFailure("content_length must not be negative")
    }
    Some(len) =>
      match max_bytes {
        Some(limit) if limit < 0L || len > limit => {
          (stream.cancel)("payload too large")
          raise BlobError::TooLarge(len)
        }
        _ => ()
      }
    None => ()
  }
  let mut stream_done = false
  errdefer (if !stream_done { (stream.cancel)("fs put_stream aborted") })
  let (data_path, meta_path, data_existed) = prepare_writable_paths(
    root_dir, key,
  )
  let file = @fs.open(
    data_path,
    mode=@fs.Mode::WriteOnly,
    create_mode=@fs.CreateMode::CreateOrTruncate,
    permission=0o644,
  ) catch {
    err => {
      (stream.cancel)("open write failed")
      raise BlobError::StorageFailure("open blob for write failed: \{err}")
    }
  }
  let mut closed = false
  let mut written : Int64 = 0L
  let mut succeeded = false
  defer {
    if !closed {
      closed = true
      file.close()
    }
    if !succeeded && !data_existed {
      @fs.remove(data_path, allow_missing=true) catch {
        _ => ()
      }
    }
  }
  for ;; {
    let chunk_opt = (stream.next_chunk)() catch {
      err => {
        (stream.cancel)("stream read failed")
        raise BlobError::StorageFailure("read upload stream failed: \{err}")
      }
    }
    match chunk_opt {
      None => break
      Some(chunk) => {
        if chunk.is_empty() {
          continue
        }
        written += chunk.length().to_int64()
        match max_bytes {
          Some(limit) if limit < 0L || written > limit => {
            (stream.cancel)("payload too large")
            raise BlobError::TooLarge(written)
          }
          _ => ()
        }
        file.write(chunk[:]) catch {
          err => {
            let msg = (err : Error).to_string()
            raise BlobError::StorageFailure("write blob chunk failed: \{msg}")
          }
        }
      }
    }
  }
  stream_done = true
  let mtime_ms = (file.mtime() catch {
    err => raise BlobError::StorageFailure("stat mtime failed: \{err}")
  }).msec()
  closed = true
  file.close()
  @fs.write_text(meta_path, content_type[:]) catch {
    err => raise BlobError::StorageFailure("write content_type failed: \{err}")
  }
  succeeded = true
  BlobMeta::BlobMeta(
    content_type~,
    size=written,
    etag="W/\"\{written}-\{mtime_ms}\"",
    last_modified_ms=mtime_ms,
  )
}

///|
async fn fs_blob_get_stream_impl(
  root_dir : String,
  key : String,
  range : @http.ByteRange?,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  let (real_data, content_type) = match
    resolve_existing_data_and_ct(root_dir, key) {
    Some(pair) => pair
    None => return None
  }
  let file = @fs.open(real_data, mode=@fs.Mode::ReadOnly) catch {
    @os_error.OsError(@os_error.Kind::NotFound, ..) => return None
    err => raise BlobError::StorageFailure("open blob failed: \{err}")
  }
  let total_size = file.size() catch {
    err => {
      file.close()
      raise BlobError::StorageFailure("stat size failed: \{err}")
    }
  }
  let mtime_ms = (file.mtime() catch {
    err => {
      file.close()
      raise BlobError::StorageFailure("stat mtime failed: \{err}")
    }
  }).msec()
  let meta = BlobMeta::BlobMeta(
    content_type~,
    size=total_size,
    etag="W/\"\{total_size}-\{mtime_ms}\"",
    last_modified_ms=mtime_ms,
  )
  let (start, len) = clamp_range_bounds(total_size, range)
  let view = file.at(start)
  let remaining : Ref[Int64] = { val: len, }
  let closed : Ref[Bool] = { val: false, }
  let buf = FixedArray::make(BLOB_STREAM_CHUNK_SIZE, b'\x00')
  let close_file = () => {
    if !closed.val {
      closed.val = true
      file.close()
    }
  }
  let raw_stream = @http.ByteStream::ByteStream(
    next_chunk=() => {
      if closed.val || remaining.val <= 0L {
        close_file()
        return None
      }
      let to_read = if remaining.val > BLOB_STREAM_CHUNK_SIZE.to_int64() {
        BLOB_STREAM_CHUNK_SIZE
      } else {
        remaining.val.to_int()
      }
      let n = view.read_into(buf.mut_view(end=to_read)) catch {
        err => {
          close_file()
          let msg = (err : Error).to_string()
          raise @http.StreamError::StreamReadError(
            "fs blob stream read failed: \{msg}",
          )
        }
      }
      if n <= 0 {
        remaining.val = 0L
        close_file()
        return None
      }
      remaining.val = remaining.val - n.to_int64()
      let chunk = Bytes::makei(n, i => buf[i])
      if remaining.val <= 0L {
        close_file()
      }
      Some(chunk)
    },
    cancel=_ => close_file(),
  )
  Some((meta, raw_stream.with_cleanup(close_file)))
}

///|
async fn fs_blob_delete_impl(
  root_dir : String,
  key : String,
) -> Unit raise BlobError {
  if root_dir.is_empty() {
    return
  }
  match lstat_kind_opt(root_dir) {
    None => return
    Some(_) => ()
  }
  let real_root = @fs.realpath(root_dir) catch {
    @os_error.OsError(@os_error.Kind::NotFound, ..) => return
    err => raise BlobError::StorageFailure("realpath root failed: \{err}")
  }
  let segs = split_key_segments(key)
  let parent_count = segs.length() - 1
  let leaf = segs[parent_count]

  match walk_existing_dir_segments(real_root, real_root, ["data"], 1, key) {
    Some(real_data_root) =>
      match
        walk_existing_dir_segments(
          real_data_root, real_data_root, segs, parent_count, key,
        ) {
        Some(data_parent) => {
          let data_path = join_child(data_parent, leaf)
          match lstat_kind_opt(data_path) {
            None => ()
            Some(@fs.FileKind::Directory) => {
              let real_dir = @fs.realpath(data_path) catch {
                err =>
                  raise BlobError::StorageFailure("realpath failed: \{err}")
              }
              if !is_contained_in_root(real_data_root, real_dir) {
                raise BlobError::InvalidKey(key)
              }
            }
            Some(@fs.FileKind::Regular) => {
              let real_data = @fs.realpath(data_path) catch {
                err =>
                  raise BlobError::StorageFailure(
                    "realpath blob failed: \{err}",
                  )
              }
              if !is_contained_in_root(real_data_root, real_data) {
                raise BlobError::InvalidKey(key)
              }
              @fs.remove(data_path, allow_missing=true) catch {
                err =>
                  raise BlobError::StorageFailure("remove blob failed: \{err}")
              }
            }
            Some(_) => raise BlobError::InvalidKey(key)
          }
        }
        None => ()
      }
    None => ()
  }

  let meta_root_opt = walk_existing_dir_segments(
    real_root,
    real_root,
    ["meta"],
    1,
    key,
  ) catch {
    _ => None
  }
  match meta_root_opt {
    Some(real_meta_root) =>
      match
        (walk_existing_dir_segments(
          real_meta_root, real_meta_root, segs, parent_count, key,
        ) catch {
          _ => None
        }) {
        Some(meta_parent) => {
          let meta_path = join_child(meta_parent, "\{leaf}.ct")
          match (lstat_kind_opt(meta_path) catch { _ => None }) {
            Some(@fs.FileKind::Regular) => {
              let real_meta = @fs.realpath(meta_path) catch { _ => "" }
              if !real_meta.is_empty() &&
                is_contained_in_root(real_meta_root, real_meta) {
                @fs.remove(meta_path, allow_missing=true) catch {
                  _ => ()
                }
              }
            }
            _ => ()
          }
        }
        None => ()
      }
    None => ()
  }
}
