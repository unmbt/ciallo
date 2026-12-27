///|
#borrow(buf)
extern "c" fn c_wintertc_random_fill(
  buf : FixedArray[Byte],
  len : Int32,
) -> Int32 = "ciallo_wintertc_random_fill"

///|
/// Fills `len` cryptographically secure random bytes using the OS CSPRNG
/// (`rand_s` on Windows, `/dev/urandom` on Unix). Enforces Web Crypto's
/// 65,536-byte `QuotaExceededError` limit.
pub fn host_random_bytes(len : Int32) -> Result[Bytes, String] {
  if len < 0 || len > 65536 {
    return Err("QuotaExceededError: getRandomValues length must be 0..65536")
  }
  if len == 0 {
    return Ok(b"")
  }
  let buf : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  if c_wintertc_random_fill(buf, len) == 0 {
    return Err("OS CSPRNG unavailable")
  }
  Ok(Bytes::from_array(buf))
}

///|
fn hex_nibble(n : Int32) -> Char {
  if n < 10 {
    (48 + n).unsafe_to_char()
  } else {
    (87 + n).unsafe_to_char()
  }
}

///|
/// Generates an RFC 4122 version 4 UUID backed by the OS CSPRNG.
pub fn host_random_uuid() -> Result[String, String] {
  let raw = match host_random_bytes(16) {
    Ok(b) => b
    Err(e) => return Err(e)
  }
  let bytes : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  for i in 0..<16 {
    bytes[i] = raw[i]
  }
  // RFC 4122 version 4 & variant 10xx
  bytes[6] = ((bytes[6].to_int() & 0x0F) | 0x40).to_byte()
  bytes[8] = ((bytes[8].to_int() & 0x3F) | 0x80).to_byte()
  let sb = StringBuilder(capacity=36)
  for i in 0..<16 {
    if i == 4 || i == 6 || i == 8 || i == 10 {
      sb.write_char('-')
    }
    let b = bytes[i].to_int()
    sb.write_char(hex_nibble((b >> 4) & 0x0F))
    sb.write_char(hex_nibble(b & 0x0F))
  }
  Ok(sb.to_string())
}

///|
/// Normalizes `.` and `..` path segments according to RFC 3986 / WHATWG URL rules.
pub fn collapse_dot_segments(path : String) -> String {
  let out : Array[String] = []
  let trailing_slash = path.has_suffix("/") ||
    path.has_suffix("/.") ||
    path.has_suffix("/..")
  for part in path.split("/") {
    let seg = part.to_owned()
    if seg.is_empty() || seg == "." {
      continue
    }
    if seg == ".." {
      if !out.is_empty() {
        let _ = out.pop()
      }
      continue
    }
    out.push(seg)
  }
  if out.is_empty() {
    "/"
  } else if trailing_slash {
    "/" + out.join("/") + "/"
  } else {
    "/" + out.join("/")
  }
}

///|
/// Returns `true` only if `s` starts with an RFC 3986 scheme followed by `://`
/// (ensuring `://` in query or path segments like `/redirect?next=https://...`
/// is NOT mistaken for an absolute URL scheme).
pub fn has_url_scheme_prefix(s : String) -> Bool {
  match s.find("://") {
    None => false
    Some(idx) => {
      if idx <= 0 {
        return false
      }
      let first = s.code_unit_at(0).to_int()
      let first_alpha = (first >= 65 && first <= 90) ||
        (first >= 97 && first <= 122)
      if !first_alpha {
        return false
      }
      for i in 1..<idx {
        let c = s.code_unit_at(i).to_int()
        let ok = (c >= 65 && c <= 90) ||
          (c >= 97 && c <= 122) ||
          (c >= 48 && c <= 57) ||
          c == 43 ||
          c == 45 ||
          c == 46
        if !ok {
          return false
        }
      }
      true
    }
  }
}

///|
/// Parses `raw_input` against an optional `base_opt` URL using `unmbt/webstd/url`,
/// returning `(parsed_url, hash_fragment)`.
pub fn resolve_url_against_base(
  raw_input : String,
  base_opt : String?,
) -> Result[(@url.Url, String), String] {
  let (without_hash, hash) = match raw_input.find("#") {
    Some(idx) => (raw_input[:idx].to_owned(), raw_input[idx:].to_owned())
    None => (raw_input, "")
  }
  if has_url_scheme_prefix(without_hash) {
    let parsed = @url.Url::parse(without_hash) catch {
      err => return Err("TypeError: Invalid URL: \{@debug.to_string(err)}")
    }
    let norm_path = collapse_dot_segments(parsed.path)
    return Ok(({ ..parsed, path: norm_path, }, hash))
  }
  let base_str = match base_opt {
    Some(b) if !b.is_empty() => b
    _ => return Err("TypeError: Invalid URL: \{raw_input}")
  }
  let base_without_hash = match base_str.find("#") {
    Some(idx) => base_str[:idx].to_owned()
    None => base_str
  }
  let base = @url.Url::parse(base_without_hash) catch {
    err => return Err("TypeError: Invalid base URL: \{@debug.to_string(err)}")
  }
  if base.scheme.is_empty() || base.host.is_empty() {
    return Err("TypeError: Base URL must be absolute: \{base_str}")
  }
  if without_hash.is_empty() {
    return Ok((base, hash))
  }
  if without_hash.has_prefix("//") {
    let full = "\{base.scheme}:\{without_hash}"
    let parsed = @url.Url::parse(full) catch {
      err => return Err("TypeError: Invalid URL: \{@debug.to_string(err)}")
    }
    return Ok(({ ..parsed, path: collapse_dot_segments(parsed.path), }, hash))
  }
  if without_hash.has_prefix("?") {
    return Ok(({ ..base, raw_query: without_hash[1:].to_owned(), }, hash))
  }
  let (rel_path, rel_query) = match without_hash.find("?") {
    Some(idx) =>
      (without_hash[:idx].to_owned(), without_hash[idx + 1:].to_owned())
    None => (without_hash, "")
  }
  let resolved_path = if rel_path.has_prefix("/") {
    collapse_dot_segments(rel_path)
  } else {
    let base_dir = match base.path.rev_find("/") {
      Some(idx) => base.path[:idx + 1].to_owned()
      None => "/"
    }
    collapse_dot_segments(base_dir + rel_path)
  }
  Ok(({ ..base, path: resolved_path, raw_query: rel_query, }, hash))
}
