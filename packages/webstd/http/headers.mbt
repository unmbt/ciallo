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
fn ascii_lower(s : StringView) -> String {
  let sb = StringBuilder()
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
pub fn Headers::Headers(entries~ : Array[(String, String)] = []) -> Headers {
  let copied : Array[(String, String)] = []
  for pair in entries {
    if is_valid_header_name(pair.0) {
      copied.push((ascii_lower(pair.0), sanitize_header_value(pair.1)))
    }
  }
  { entries: copied, }
}

///|
pub fn Headers::get(self : Headers, name : StringView) -> String? {
  let key = ascii_lower(name)
  let vals : Array[String] = []
  for pair in self.entries {
    if pair.0 == key {
      vals.push(pair.1)
    }
  }
  if vals.is_empty() {
    None
  } else if vals.length() == 1 {
    Some(vals[0])
  } else {
    Some(vals.join(", "))
  }
}

///|
pub fn Headers::get_all(self : Headers, name : StringView) -> Array[String] {
  let key = ascii_lower(name)
  let vals : Array[String] = []
  for pair in self.entries {
    if pair.0 == key {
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
  let key = ascii_lower(name)
  for pair in self.entries {
    if pair.0 == key {
      return true
    }
  }
  false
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
  let key = ascii_lower(name)
  let val = value.to_owned()
  let mut replaced = false
  let kept : Array[(String, String)] = []
  for pair in self.entries {
    if pair.0 == key {
      if !replaced {
        kept.push((key, val))
        replaced = true
      }
    } else {
      kept.push(pair)
    }
  }
  if !replaced {
    kept.push((key, val))
  }
  self.entries.clear()
  for pair in kept {
    self.entries.push(pair)
  }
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
  let key = ascii_lower(name)
  let val = sanitize_header_value(value)
  let mut replaced = false
  let kept : Array[(String, String)] = []
  for pair in self.entries {
    if pair.0 == key {
      if !replaced {
        kept.push((key, val))
        replaced = true
      }
    } else {
      kept.push(pair)
    }
  }
  if !replaced {
    kept.push((key, val))
  }
  self.entries.clear()
  for pair in kept {
    self.entries.push(pair)
  }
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
  let key = ascii_lower(name)
  let kept : Array[(String, String)] = []
  for pair in self.entries {
    if pair.0 != key {
      kept.push(pair)
    }
  }
  self.entries.clear()
  for pair in kept {
    self.entries.push(pair)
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
