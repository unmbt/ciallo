///|
/// RFC 9110 HTTP 头名/值校验错误（防 CRLF / NUL 响应拆分注入）
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror HeaderError {
  InvalidHeaderName(String)
  InvalidHeaderValue(String)
}

///|
/// 大小写不敏感的多值 HTTP 头集合（保留同键多值顺序）
#derive(Debug, Eq)
pub struct Headers {
  priv entries : Array[(String, String)]
}

///|
fn is_rfc9110_tchar(code : Int32) -> Bool {
  (code >= 48 && code <= 57) || // 0-9
  (code >= 65 && code <= 90) || // A-Z
  (code >= 97 && code <= 122) || // a-z
  code == 33 || // !
  code == 35 || // #
  code == 36 || // $
  code == 37 || // %
  code == 38 || // &
  code == 39 || // '
  code == 42 || // *
  code == 43 || // +
  code == 45 || // -
  code == 46 || // .
  code == 94 || // ^
  code == 95 || // _
  code == 96 || // `
  code == 124 || // |
  code == 126 // ~
}

///|
fn is_valid_header_name(name : StringView) -> Bool {
  if name.is_empty() {
    return false
  }
  for ch in name {
    if !is_rfc9110_tchar(ch.to_int()) {
      return false
    }
  }
  true
}

///|
fn is_valid_header_value(value : StringView) -> Bool {
  for ch in value {
    let c = ch.to_int()
    if c == 0 || c == 10 || c == 13 {
      return false
    }
  }
  true
}

///|
fn sanitize_header_value(value : StringView) -> String {
  if is_valid_header_value(value) {
    return value.to_owned()
  }
  let sb = StringBuilder()
  for ch in value {
    let c = ch.to_int()
    if c != 0 && c != 10 && c != 13 {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn is_all_ascii_lower(s : StringView) -> Bool {
  for i in 0..<s.length() {
    let code = s.code_unit_at(i).to_int()
    if code >= 65 && code <= 90 {
      return false
    }
  }
  true
}

///|
fn ascii_lower(s : StringView) -> String {
  if is_all_ascii_lower(s) {
    return s.to_owned()
  }
  let sb = StringBuilder(capacity=s.length())
  for i in 0..<s.length() {
    let code = s.code_unit_at(i).to_int()
    if code >= 65 && code <= 90 {
      sb.write_char((code + 32).unsafe_to_char())
    } else {
      sb.write_char(code.unsafe_to_char())
    }
  }
  sb.to_string()
}

///|
fn ascii_lower_string(s : String) -> String {
  if is_all_ascii_lower(s[:]) {
    return s
  }
  ascii_lower(s[:])
}

///|
fn sanitize_header_value_string(value : String) -> String {
  if is_valid_header_value(value[:]) {
    return value
  }
  sanitize_header_value(value[:])
}

///|
/// Zero-allocation case-insensitive comparison against a stored lowercase header key.
fn key_matches_ci(stored_lower : String, query : StringView) -> Bool {
  let len = stored_lower.length()
  if len != query.length() {
    return false
  }
  for i in 0..<len {
    let q = query.code_unit_at(i).to_int()
    let lq = if q >= 65 && q <= 90 { q + 32 } else { q }
    if stored_lower.code_unit_at(i).to_int() != lq {
      return false
    }
  }
  true
}

///|
pub fn Headers::Headers(entries~ : Array[(String, String)] = []) -> Headers {
  let copied : Array[(String, String)] = Array(capacity=entries.length())
  for pair in entries {
    if is_valid_header_name(pair.0[:]) {
      copied.push(
        (ascii_lower_string(pair.0), sanitize_header_value_string(pair.1)),
      )
    }
  }
  { entries: copied, }
}

///|
pub fn Headers::get(self : Headers, name : StringView) -> String? {
  let mut first : String? = None
  let mut multi : StringBuilder? = None
  for pair in self.entries {
    if key_matches_ci(pair.0, name) {
      match multi {
        Some(sb) => {
          sb.write_string(", ")
          sb.write_string(pair.1)
        }
        None =>
          match first {
            None => first = Some(pair.1)
            Some(prev) => {
              let sb = StringBuilder()
              sb.write_string(prev)
              sb.write_string(", ")
              sb.write_string(pair.1)
              multi = Some(sb)
            }
          }
      }
    }
  }
  match multi {
    Some(sb) => Some(sb.to_string())
    None => first
  }
}

///|
pub fn Headers::get_all(self : Headers, name : StringView) -> Array[String] {
  let vals : Array[String] = []
  for pair in self.entries {
    if key_matches_ci(pair.0, name) {
      vals.push(pair.1)
    }
  }
  vals
}

///|
/// 对齐 Fetch 标准 Headers.getSetCookie()
pub fn Headers::get_set_cookie(self : Headers) -> Array[String] {
  self.get_all("set-cookie")
}

///|
pub fn Headers::has(self : Headers, name : StringView) -> Bool {
  for pair in self.entries {
    if key_matches_ci(pair.0, name) {
      return true
    }
  }
  false
}

///|
fn Headers::set_in_place(self : Headers, key : String, val : String) -> Unit {
  let len = self.entries.length()
  let mut write_idx = 0
  let mut replaced = false
  for read_idx in 0..<len {
    let pair = self.entries[read_idx]
    if pair.0 == key {
      if !replaced {
        self.entries[write_idx] = (key, val)
        write_idx = write_idx + 1
        replaced = true
      }
    } else {
      if write_idx != read_idx {
        self.entries[write_idx] = pair
      }
      write_idx = write_idx + 1
    }
  }
  if write_idx < len {
    self.entries.truncate(write_idx)
  }
  if !replaced {
    self.entries.push((key, val))
  }
}

///|
pub fn Headers::try_set(
  self : Headers,
  name : StringView,
  value : StringView,
) -> Unit raise HeaderError {
  if !is_valid_header_name(name) {
    raise HeaderError::InvalidHeaderName(name.to_owned())
  }
  if !is_valid_header_value(value) {
    raise HeaderError::InvalidHeaderValue(
      "header value contains CR, LF, or NUL",
    )
  }
  self.set_in_place(ascii_lower(name), value.to_owned())
}

///|
pub fn Headers::try_append(
  self : Headers,
  name : StringView,
  value : StringView,
) -> Unit raise HeaderError {
  if !is_valid_header_name(name) {
    raise HeaderError::InvalidHeaderName(name.to_owned())
  }
  if !is_valid_header_value(value) {
    raise HeaderError::InvalidHeaderValue(
      "header value contains CR, LF, or NUL",
    )
  }
  self.entries.push((ascii_lower(name), value.to_owned()))
}

///|
pub fn Headers::set(
  self : Headers,
  name : StringView,
  value : StringView,
) -> Unit {
  if !is_valid_header_name(name) {
    return
  }
  self.set_in_place(ascii_lower(name), sanitize_header_value(value))
}

///|
pub fn Headers::append(
  self : Headers,
  name : StringView,
  value : StringView,
) -> Unit {
  if !is_valid_header_name(name) {
    return
  }
  self.entries.push((ascii_lower(name), sanitize_header_value(value)))
}

///|
pub fn Headers::remove(self : Headers, name : StringView) -> Unit {
  let len = self.entries.length()
  let mut write_idx = 0
  for read_idx in 0..<len {
    let pair = self.entries[read_idx]
    if !key_matches_ci(pair.0, name) {
      if write_idx != read_idx {
        self.entries[write_idx] = pair
      }
      write_idx = write_idx + 1
    }
  }
  if write_idx < len {
    self.entries.truncate(write_idx)
  }
}

///|
pub fn Headers::entries(self : Headers) -> Array[(String, String)] {
  self.entries.copy()
}

///|
pub fn Headers::clone(self : Headers) -> Headers {
  { entries: self.entries.copy(), }
}

///|
/// RFC 9110 §12.5.5 deduplicated `Vary` header merge (case-insensitive token match, `*` absorbs all).
pub fn Headers::append_vary(self : Headers, field_name : StringView) -> Unit {
  let clean_input = sanitize_header_value(field_name)
  let incoming : Array[String] = []
  for part in clean_input.split(",") {
    let tok = part.trim().to_owned()
    if !tok.is_empty() && (tok == "*" || is_valid_header_name(tok[:])) {
      incoming.push(tok)
    }
  }
  if incoming.is_empty() {
    return
  }
  let existing : Array[String] = []
  let seen_lower : Map[String, Bool] = Map([])
  for raw in self.get_all("vary") {
    for part in raw.split(",") {
      let tok = part.trim().to_owned()
      if tok.is_empty() {
        continue
      }
      if tok == "*" {
        self.set_in_place("vary", "*")
        return
      }
      let low = ascii_lower_string(tok)
      if !seen_lower.contains(low) {
        seen_lower[low] = true
        existing.push(tok)
      }
    }
  }
  for tok in incoming {
    if tok == "*" {
      self.set_in_place("vary", "*")
      return
    }
    let low = ascii_lower_string(tok)
    if !seen_lower.contains(low) {
      seen_lower[low] = true
      existing.push(tok)
    }
  }
  if !existing.is_empty() {
    self.set_in_place("vary", existing.join(", "))
  }
}
