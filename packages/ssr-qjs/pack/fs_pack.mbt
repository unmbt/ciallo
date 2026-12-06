///|
fn normalize_fs_path(path : String) -> String {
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
  let r = normalize_fs_path(real_root)
  let t = normalize_fs_path(real_target)
  if t == r {
    return true
  }
  if r == "/" {
    return t.has_prefix("/")
  }
  t.has_prefix("\{r}/")
}

///|
fn should_skip_entry(name : String) -> Bool {
  let lower = name.to_lower()
  lower == "." ||
  lower == ".." ||
  lower == ".git" ||
  lower == ".hg" ||
  lower == ".svn" ||
  lower == ".ds_store" ||
  lower == "thumbs.db" ||
  lower == ".env" ||
  lower.has_prefix(".env.") ||
  lower.has_suffix(".js.map") ||
  lower.has_suffix(".mjs.map") ||
  lower.has_suffix(".cjs.map") ||
  lower.has_suffix(".css.map")
}

///|
fn is_esm_file_name(name : String) -> Bool {
  let lower = name.to_lower()
  lower.has_suffix(".mjs") || lower.has_suffix(".js")
}

///|
async fn walk_directory_recursive(
  real_root : String,
  current_dir : String,
  rel_prefix : String,
  active_ancestors : Map[String, Bool],
  max_file_bytes : Int64,
  only_esm : Bool,
  out_files : Map[String, Bytes],
) -> Unit raise PackError {
  let entries = @fs.readdir(
    current_dir,
    include_hidden=true,
    include_special=false,
    sort=true,
  ) catch {
    err =>
      raise PackError::IoError(
        "failed to read directory '\{current_dir}': \{err}",
      )
  }
  for name in entries {
    if should_skip_entry(name) {
      continue
    }
    let full_path = "\{current_dir}/\{name}"
    let rel_path = if rel_prefix.is_empty() {
      "/\{name}"
    } else {
      "\{rel_prefix}/\{name}"
    }
    let real_target = @fs.realpath(full_path) catch {
      err =>
        raise PackError::IoError(
          "failed to resolve path '\{full_path}': \{err}",
        )
    }
    if !is_contained_in_root(real_root, real_target) {
      raise PackError::IoError(
        "path '\{full_path}' resolves outside root directory '\{real_root}'",
      )
    }
    let kind = @fs.kind(real_target, follow_symlink=true) catch {
      err => raise PackError::IoError("failed to stat '\{real_target}': \{err}")
    }
    match kind {
      @fs.FileKind::Directory => {
        let key = normalize_fs_path(real_target)
        if active_ancestors.contains(key) {
          continue
        }
        active_ancestors[key] = true
        defer active_ancestors.remove(key)
        walk_directory_recursive(
          real_root, real_target, rel_path, active_ancestors, max_file_bytes, only_esm,
          out_files,
        )
      }
      @fs.FileKind::Regular => {
        if only_esm && !is_esm_file_name(name) {
          continue
        }
        let size = @fs.file_size(real_target) catch {
          err =>
            raise PackError::IoError(
              "failed to inspect size of '\{real_target}': \{err}",
            )
        }
        if size < 0L || size > max_file_bytes {
          raise PackError::IoError(
            "file '\{rel_path}' (\{size} bytes) exceeds max_file_bytes (\{max_file_bytes})",
          )
        }
        let bytes = @fs.read_binary(real_target) catch {
          err =>
            raise PackError::IoError(
              "failed to read file '\{real_target}': \{err}",
            )
        }
        out_files[rel_path] = bytes
      }
      _ => ()
    }
  }
}

///|
async fn scan_directory(
  dir : String,
  max_file_bytes : Int64,
  only_esm : Bool,
) -> Map[String, Bytes] raise PackError {
  if dir.is_empty() {
    raise PackError::InvalidArgument("input directory path must not be empty")
  }
  let exists = @fs.exists(dir) catch {
    err => raise PackError::IoError("failed to check '\{dir}': \{err}")
  }
  if !exists {
    raise PackError::IoError("input directory '\{dir}' does not exist")
  }
  let real_root = @fs.realpath(dir) catch {
    err => raise PackError::IoError("failed to resolve '\{dir}': \{err}")
  }
  let root_kind = @fs.kind(real_root, follow_symlink=true) catch {
    err => raise PackError::IoError("failed to stat '\{real_root}': \{err}")
  }
  if root_kind != @fs.FileKind::Directory {
    raise PackError::InvalidArgument("input path '\{dir}' is not a directory")
  }
  let visited : Map[String, Bool] = Map([(normalize_fs_path(real_root), true)])
  let files : Map[String, Bytes] = Map([])
  walk_directory_recursive(
    real_root, real_root, "", visited, max_file_bytes, only_esm, files,
  )
  files
}

///|
/// Recursively scans `dir` for `.mjs`/`.js` ES modules, compiles them via the locked
/// `unmbt/quickjs` compiler, and generates deterministic `EmbeddedQjsBundle` code
/// (plus optional C `.rodata` bytecode arrays when `options.c_symbol_prefix` is set).
pub async fn pack_esm_dir(
  dir~ : String,
  options~ : EsmPackOptions = EsmPackOptions::EsmPackOptions(),
) -> GeneratedQjsBundle raise PackError {
  let raw_files = scan_directory(dir, options.max_file_bytes, true)
  if raw_files.is_empty() {
    raise PackError::EmptyInput(
      "no .mjs or .js modules found in directory '\{dir}'",
    )
  }
  let modules : Map[String, String] = Map([])
  for spec, bytes in raw_files {
    let text = @utf8.decode(bytes[:]) catch {
      _ =>
        raise PackError::IoError(
          "module '\{spec}' is not valid UTF-8 source text",
        )
    }
    modules[spec] = text
  }
  pack_esm_sources(modules~, options~)
}

///|
/// Recursively scans `dir` for static web assets, pairs companion `.br`/`.gz` files,
/// computes strong `ETag` and beneficial gzip precompression, and generates a
/// deterministic cross-target `MemoryAssetSource` MoonBit file.
pub async fn pack_assets_dir(
  dir~ : String,
  options~ : AssetsPackOptions = AssetsPackOptions::AssetsPackOptions(),
) -> GeneratedAssets raise PackError {
  let raw_files = scan_directory(dir, options.max_file_bytes, false)
  if raw_files.is_empty() {
    raise PackError::EmptyInput("no static assets found in directory '\{dir}'")
  }
  pack_assets_from_map(files=raw_files, options~)
}

///|
fn is_windows_drive_root(p : String) -> Bool {
  if p.length() != 2 {
    return false
  }
  let mut idx = 0
  let mut first_alpha = false
  let mut second_colon = false
  for ch in p {
    if idx == 0 {
      first_alpha = is_ascii_alpha(ch)
    } else if idx == 1 {
      second_colon = ch == ':'
    }
    idx = idx + 1
  }
  first_alpha && second_colon
}

///|
fn parent_dir_of(path : String) -> String? {
  let norm = normalize_fs_path(path)
  match norm.rev_find("/") {
    Some(idx) if idx > 0 => {
      let parent = norm[:idx].to_owned()
      if is_windows_drive_root(parent) {
        None
      } else {
        Some(parent)
      }
    }
    _ => None
  }
}

///|
/// Writes `content` to `path` (creating parent directories if needed), or in
/// `check_only=true` mode verifies byte-exact match against the existing file on disk.
/// Raises `PackError::DriftDetected` when `check_only=true` and the file is missing or differs.
pub async fn write_or_check_file(
  path~ : String,
  content~ : String,
  check_only~ : Bool = false,
) -> Bool raise PackError {
  if path.is_empty() {
    raise PackError::InvalidArgument("output file path must not be empty")
  }
  if check_only {
    let exists = @fs.exists(path) catch {
      err => raise PackError::IoError("failed to check '\{path}': \{err}")
    }
    if !exists {
      raise PackError::DriftDetected(path~, reason="missing file")
    }
    let existing = @fs.read_text(path) catch {
      err => raise PackError::IoError("failed to read '\{path}': \{err}")
    }
    if existing != content {
      raise PackError::DriftDetected(
        path~,
        reason="generated output does not match file on disk",
      )
    }
    return true
  }
  match parent_dir_of(path) {
    Some(parent) =>
      @fs.mkdir(parent, recursive=true, allow_existing=true) catch {
        err =>
          raise PackError::IoError(
            "failed to create parent directory '\{parent}': \{err}",
          )
      }
    None => ()
  }
  @fs.write_text(path, content) catch {
    err => raise PackError::IoError("failed to write '\{path}': \{err}")
  }
  true
}
