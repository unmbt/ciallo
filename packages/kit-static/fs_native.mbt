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
fn is_contained_in_root(real_root : String, real_target : String) -> Bool {
  let r = normalize_fs_sep(real_root)
  let t = normalize_fs_sep(real_target)
  if t == r {
    return true
  }
  if r == "/" {
    return t.has_prefix("/")
  }
  t.has_prefix("\{r}/")
}

///|
async fn read_checked_regular_file(
  real_root : String,
  candidate_path : String,
  max_file_bytes : Int64,
) -> (Bytes, Int64)? {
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
  let bytes = @fs.read_binary(real_target) catch { _ => return None }
  Some((bytes, mtime.sec()))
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
  let full_path = "\{root_trim}\{clean_rel}"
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
