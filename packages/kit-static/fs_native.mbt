///|
const FS_STREAM_CHUNK_BYTES : Int32 = 65536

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
  if path.has_prefix("//?/") || path.has_prefix("//./") {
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
fn join_root_and_rel(root_trim : String, clean_rel : String) -> String {
  if root_trim == "/" {
    clean_rel
  } else {
    "\{root_trim}\{clean_rel}"
  }
}

///|
async fn stat_checked_regular_file(
  real_root : String,
  candidate_path : String,
  max_file_bytes : Int64,
) -> FsFileStat? {
  let exists = @fs.exists(candidate_path) catch { _ => return None }
  if !exists {
    return None
  }
  let real_target = @fs.realpath(candidate_path) catch { _ => return None }
  if !is_contained_in_root(real_root, real_target) {
    return None
  }
  let kind = @fs.kind(real_target) catch { _ => return None }
  if kind != @fs.FileKind::Regular {
    return None
  }
  let size = @fs.file_size(real_target) catch { _ => return None }
  if size < 0L || size > max_file_bytes {
    return None
  }
  let mtime = @fs.mtime(real_target) catch { _ => return None }
  Some({
    real_path: real_target,
    size,
    mtime_secs: mtime.sec(),
    mtime_subsec: mtime.subsec_nanos().to_int64(),
  })
}

///|
async fn read_checked_regular_file(
  real_root : String,
  candidate_path : String,
  max_file_bytes : Int64,
) -> (Bytes, Int64)? {
  let st = match
    stat_checked_regular_file(real_root, candidate_path, max_file_bytes) {
    Some(s) => s
    None => return None
  }
  let bytes = @fs.read_binary(st.real_path) catch { _ => return None }
  Some((bytes, st.mtime_secs))
}

///|
async fn open_native_file_stream(
  real_path : String,
  range_start : Int64,
  range_len : Int64,
) -> @http.Body? {
  let file = @fs.open(real_path[:], mode=@fs.Mode::ReadOnly) catch {
    _ => return None
  }
  let view = file.at(range_start)
  let remaining : Ref[Int64] = { val: range_len, }
  let closed : Ref[Bool] = { val: false, }
  let close_once : () -> Unit = () => {
    if !closed.val {
      closed.val = true
      file.close()
    }
  }
  let buf_cap = if range_len < FS_STREAM_CHUNK_BYTES.to_int64() {
    let n = range_len.to_int()
    if n < 1 {
      1
    } else {
      n
    }
  } else {
    FS_STREAM_CHUNK_BYTES
  }
  let read_buf : FixedArray[Byte] = FixedArray::make(buf_cap, b'\x00')
  let stream = @http.ByteStream::ByteStream(
    next_chunk=async fn() -> Bytes? {
      if closed.val || remaining.val <= 0L {
        close_once()
        return None
      }
      let want = if remaining.val < buf_cap.to_int64() {
        remaining.val.to_int()
      } else {
        buf_cap
      }
      let n = view.read_into(read_buf.mut_view(start=0, end=want)) catch {
        _ => {
          close_once()
          raise @http.StreamError::StreamReadError(
            "failed to read static file chunk",
          )
        }
      }
      if n <= 0 {
        close_once()
        return None
      }
      remaining.val = remaining.val - n.to_int64()
      let chunk = Bytes::makei(n, i => read_buf[i])
      if remaining.val <= 0L {
        close_once()
      }
      Some(chunk)
    },
    cancel=_ => close_once(),
  )
  Some(@http.Body::stream_with_cleanup(stream, close_once))
}

///|
async fn fs_serve_asset_impl(
  source : FsAssetSource,
  req : @http.Request,
  normalized_path : String,
  default_cache_control~ : String?,
  immutable_prefixes~ : Array[String],
  precompressed~ : Bool,
) -> @http.Response? {
  let clean_rel = match
    @vfs.validate_normalized_path(normalized_path[:], strict_fs=true) {
    Some(p) => p
    None => return None
  }
  if clean_rel == "/" {
    return None
  }
  let real_root = @fs.realpath(source.root) catch { _ => return None }
  let root_trim = normalize_fs_sep(real_root)
  let full_path = join_root_and_rel(root_trim, clean_rel)
  let main_stat = match
    stat_checked_regular_file(real_root, full_path, source.max_file_bytes) {
    Some(s) => s
    None => return None
  }
  let allow_pre = source.precompressed && precompressed
  let br_stat = if allow_pre {
    stat_checked_regular_file(
      real_root,
      "\{full_path}.br",
      source.max_file_bytes,
    )
  } else {
    None
  }
  let gz_stat = if allow_pre {
    stat_checked_regular_file(
      real_root,
      "\{full_path}.gz",
      source.max_file_bytes,
    )
  } else {
    None
  }
  build_fs_stream_response(
    req,
    clean_rel,
    main_stat,
    br_stat,
    gz_stat,
    default_cache_control~,
    immutable_prefixes~,
    precompressed=allow_pre,
    open_stream=open_native_file_stream,
  )
}

///|
async fn fs_load_asset_impl(
  source : FsAssetSource,
  normalized_path : String,
) -> @vfs.EmbeddedAsset? {
  let clean_rel = match
    @vfs.validate_normalized_path(normalized_path[:], strict_fs=true) {
    Some(p) => p
    None => return None
  }
  if clean_rel == "/" {
    return None
  }
  let real_root = @fs.realpath(source.root) catch { _ => return None }
  let root_trim = normalize_fs_sep(real_root)
  let full_path = join_root_and_rel(root_trim, clean_rel)
  let (bytes, mtime_secs) = match
    read_checked_regular_file(real_root, full_path, source.max_file_bytes) {
    Some(v) => v
    None => return None
  }
  let br_bytes : Bytes? = if source.precompressed {
    match
      read_checked_regular_file(
        real_root,
        "\{full_path}.br",
        source.max_file_bytes,
      ) {
      Some((b, _)) => Some(b)
      None => None
    }
  } else {
    None
  }
  let gzip_bytes : Bytes? = if source.precompressed {
    match
      read_checked_regular_file(
        real_root,
        "\{full_path}.gz",
        source.max_file_bytes,
      ) {
      Some((b, _)) => Some(b)
      None => None
    }
  } else {
    None
  }
  Some(
    @vfs.EmbeddedAsset::EmbeddedAsset(
      path=clean_rel,
      bytes~,
      last_modified_secs=mtime_secs,
      br_bytes?,
      gzip_bytes?,
    ),
  )
}
