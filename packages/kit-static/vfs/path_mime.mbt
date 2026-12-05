///|
fn has_control_or_backslash(s : StringView) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if c < 32 || c == 127 || ch == '\\' {
      return true
    }
  }
  false
}

///|
fn is_windows_reserved_segment(seg : String) -> Bool {
  if seg.is_empty() {
    return false
  }
  if seg.contains(":") || seg.has_suffix(".") || seg.has_suffix(" ") {
    return true
  }
  let raw_stem = match seg.find(".") {
    Some(dot) => seg[:dot].to_upper().to_owned()
    None => seg.to_upper()
  }
  let stem = raw_stem.trim_end(chars=" ").to_owned()
  match stem {
    "CON"
    | "CONIN$"
    | "CONOUT$"
    | "PRN"
    | "AUX"
    | "NUL"
    | "COM0"
    | "COM1"
    | "COM2"
    | "COM3"
    | "COM4"
    | "COM5"
    | "COM6"
    | "COM7"
    | "COM8"
    | "COM9"
    | "LPT0"
    | "LPT1"
    | "LPT2"
    | "LPT3"
    | "LPT4"
    | "LPT5"
    | "LPT6"
    | "LPT7"
    | "LPT8"
    | "LPT9" => true
    _ => false
  }
}

///|
/// Validates and normalizes an already-decoded path WITHOUT performing percent-decoding.
/// Rejects NUL/control chars, backslashes, and `..` segments.
/// When `strict_fs=true`, also rejects Windows NTFS alternate data streams (`:`),
/// trailing dots/spaces, and reserved DOS device names (`CON`, `NUL`, `COM1`, etc.).
pub fn validate_normalized_path(
  path : StringView,
  strict_fs~ : Bool = false,
) -> String? {
  if has_control_or_backslash(path) {
    return None
  }
  let segs : Array[String] = []
  for part in path.split("/") {
    if part.is_empty() || part == "." {
      continue
    }
    if part == ".." {
      return None
    }
    let seg = part.to_owned()
    if strict_fs && is_windows_reserved_segment(seg) {
      return None
    }
    segs.push(seg)
  }
  if segs.is_empty() {
    Some("/")
  } else {
    let joined = segs.join("/")
    Some("/\{joined}")
  }
}

///|
/// Safely decodes (once) and normalizes a raw HTTP URL path for static asset lookup.
/// Rejects NUL bytes, control chars, backslashes, malformed percent-encoding,
/// and any `..` traversal segments (both raw and percent-decoded).
/// Always returns a canonical leading-slash path (e.g. `"/assets/app.js"` or `"/"`).
pub fn safe_normalize_path(raw_path : StringView) -> String? {
  if has_control_or_backslash(raw_path) {
    return None
  }
  let decoded = @url.percent_decode(raw_path) catch { _ => return None }
  validate_normalized_path(decoded[:], strict_fs=false)
}

///|
fn ascii_lower_ext(s : StringView) -> String {
  let sb = StringBuilder(capacity=s.length())
  for ch in s {
    let code = ch.to_int()
    if code >= 65 && code <= 90 {
      sb.write_char((code + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Resolves a standard MIME `Content-Type` from a file path extension.
pub fn mime_for_path(path : StringView) -> String {
  let p = path.to_owned()
  let last_slash = p.rev_find("/").unwrap_or(-1)
  let base = if last_slash >= 0 { p[last_slash + 1:] } else { p[:] }
  let dot = match base.rev_find(".") {
    Some(i) if i + 1 < base.length() => i
    _ => return "application/octet-stream"
  }
  let ext = ascii_lower_ext(base[dot + 1:])
  match ext {
    "html" | "htm" => "text/html; charset=utf-8"
    "css" => "text/css; charset=utf-8"
    "js" | "mjs" | "cjs" => "text/javascript; charset=utf-8"
    "json" => "application/json; charset=utf-8"
    "map" => "application/json; charset=utf-8"
    "xml" => "application/xml; charset=utf-8"
    "txt" | "log" => "text/plain; charset=utf-8"
    "md" | "markdown" => "text/markdown; charset=utf-8"
    "csv" => "text/csv; charset=utf-8"
    "svg" => "image/svg+xml"
    "png" => "image/png"
    "jpg" | "jpeg" => "image/jpeg"
    "gif" => "image/gif"
    "webp" => "image/webp"
    "avif" => "image/avif"
    "ico" => "image/x-icon"
    "woff" => "font/woff"
    "woff2" => "font/woff2"
    "ttf" => "font/ttf"
    "otf" => "font/otf"
    "eot" => "application/vnd.ms-fontobject"
    "wasm" => "application/wasm"
    "pdf" => "application/pdf"
    "mp4" => "video/mp4"
    "webm" => "video/webm"
    "mp3" => "audio/mpeg"
    "ogg" | "oga" => "audio/ogg"
    "wav" => "audio/wav"
    "zip" => "application/zip"
    "gz" => "application/gzip"
    "br" => "application/x-br"
    "webmanifest" => "application/manifest+json; charset=utf-8"
    _ => "application/octet-stream"
  }
}

///|
/// Checks whether `path` falls under one of the fingerprinted immutable asset prefixes
/// (e.g. `"/_nuxt/"`, `"/_next/static/"`, `"/assets/"`).
pub fn is_immutable_asset_path(
  path : StringView,
  prefixes : Array[String],
) -> Bool {
  for p in prefixes {
    if !p.is_empty() && path.has_prefix(p) {
      return true
    }
  }
  false
}
