///|
let weekday_names : FixedArray[String] = [
  "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed",
]

///|
let month_names : FixedArray[String] = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
]

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
fn pad4(n : Int32) -> String {
  if n < 10 {
    "000\{n}"
  } else if n < 100 {
    "00\{n}"
  } else if n < 1000 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
/// Formats a Unix timestamp (seconds since 1970-01-01T00:00:00Z) as an RFC 9110 IMF-fixdate.
pub fn format_http_date(unix_secs : Int64) -> String {
  let secs = if unix_secs < 0L { 0L } else { unix_secs }
  let days = secs / 86400L
  let rem = (secs % 86400L).to_int()
  let hour = rem / 3600
  let minute = rem % 3600 / 60
  let second = rem % 60
  let wday = (days % 7L).to_int()
  // Howard Hinnant civil-from-days algorithm
  let z = days + 719468L
  let era = (if z >= 0L { z } else { z - 146096L }) / 146097L
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = (doy - (153L * mp + 2L) / 5L + 1L).to_int()
  let m = (if mp < 10L { mp + 3L } else { mp - 9L }).to_int()
  let year = (if m <= 2 { y + 1L } else { y }).to_int()
  let wname = weekday_names[wday]
  let mname = month_names[m - 1]
  "\{wname}, \{pad2(d)} \{mname} \{pad4(year)} \{pad2(hour)}:\{pad2(minute)}:\{pad2(second)} GMT"
}

///|
fn parse_month_name(s : StringView) -> Int32? {
  for i in 0..<12 {
    if month_names[i] == s.to_owned() {
      return Some(i + 1)
    }
  }
  None
}

///|
fn is_leap_year(year : Int32) -> Bool {
  (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

///|
fn days_in_month(year : Int32, month : Int32) -> Int32 {
  match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if is_leap_year(year) { 29 } else { 28 }
    _ => 0
  }
}

///|
fn parse_ascii_digits_i32(s : StringView) -> Int32? {
  if s.is_empty() {
    return None
  }
  let mut acc : Int64 = 0L
  for ch in s {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    acc = acc * 10L + (c - 48).to_int64()
    if acc > 2147483647L {
      return None
    }
  }
  Some(acc.to_int())
}

///|
fn parse_ascii_digits_i64(s : StringView) -> Int64? {
  if s.is_empty() {
    return None
  }
  let mut acc : Int64 = 0L
  for ch in s {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    let digit = (c - 48).to_int64()
    if acc > (9223372036854775807L - digit) / 10L {
      return None
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
fn days_from_civil(year : Int64, month : Int64, day : Int64) -> Int64 {
  let y = if month <= 2L { year - 1L } else { year }
  let era = (if y >= 0L { y } else { y - 399L }) / 400L
  let yoe = y - era * 400L
  let m_adj = if month > 2L { month - 3L } else { month + 9L }
  let doy = (153L * m_adj + 2L) / 5L + day - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
fn assemble_http_timestamp(
  year : Int32,
  month : Int32,
  day : Int32,
  hour : Int32,
  minute : Int32,
  second : Int32,
) -> Int64? {
  if year < 1970 ||
    month < 1 ||
    month > 12 ||
    day < 1 ||
    day > days_in_month(year, month) ||
    hour < 0 ||
    hour > 23 ||
    minute < 0 ||
    minute > 59 ||
    second < 0 ||
    second > 60 {
    return None
  }
  let days = days_from_civil(year.to_int64(), month.to_int64(), day.to_int64())
  Some(
    days * 86400L +
    hour.to_int64() * 3600L +
    minute.to_int64() * 60L +
    second.to_int64(),
  )
}

///|
/// Parses an RFC 9110 §5.6.7 HTTP-date (IMF-fixdate, obsolete RFC 850, or ANSI C asctime)
/// into Unix epoch seconds, rejecting invalid calendar dates and non-digit signs.
pub fn parse_http_date(raw : StringView) -> Int64? {
  let s = raw.trim().to_owned()
  // 1. IMF-fixdate: "Sun, 06 Nov 1994 08:49:37 GMT"
  if s.length() == 29 &&
    s.has_suffix(" GMT") &&
    s.code_unit_at(3) == ',' &&
    s.code_unit_at(4) == ' ' &&
    s.code_unit_at(7) == ' ' &&
    s.code_unit_at(11) == ' ' &&
    s.code_unit_at(16) == ' ' &&
    s.code_unit_at(19) == ':' &&
    s.code_unit_at(22) == ':' {
    let day = match parse_ascii_digits_i32(s[5:7]) {
      Some(v) => v
      None => return None
    }
    let month = match parse_month_name(s[8:11]) {
      Some(m) => m
      None => return None
    }
    let year = match parse_ascii_digits_i32(s[12:16]) {
      Some(v) => v
      None => return None
    }
    let hour = match parse_ascii_digits_i32(s[17:19]) {
      Some(v) => v
      None => return None
    }
    let minute = match parse_ascii_digits_i32(s[20:22]) {
      Some(v) => v
      None => return None
    }
    let second = match parse_ascii_digits_i32(s[23:25]) {
      Some(v) => v
      None => return None
    }
    return assemble_http_timestamp(year, month, day, hour, minute, second)
  }
  // 2. Obsolete RFC 850: "Sunday, 06-Nov-94 08:49:37 GMT"
  if s.has_suffix(" GMT") {
    match s.find(", ") {
      Some(comma) => {
        let rest = s[comma + 2:].to_owned()
        if rest.length() == 22 &&
          rest.code_unit_at(2) == '-' &&
          rest.code_unit_at(6) == '-' &&
          rest.code_unit_at(9) == ' ' &&
          rest.code_unit_at(12) == ':' &&
          rest.code_unit_at(15) == ':' {
          let day = match parse_ascii_digits_i32(rest[0:2]) {
            Some(v) => v
            None => return None
          }
          let month = match parse_month_name(rest[3:6]) {
            Some(m) => m
            None => return None
          }
          let yy = match parse_ascii_digits_i32(rest[7:9]) {
            Some(v) => v
            None => return None
          }
          let year = if yy >= 70 { 1900 + yy } else { 2000 + yy }
          let hour = match parse_ascii_digits_i32(rest[10:12]) {
            Some(v) => v
            None => return None
          }
          let minute = match parse_ascii_digits_i32(rest[13:15]) {
            Some(v) => v
            None => return None
          }
          let second = match parse_ascii_digits_i32(rest[16:18]) {
            Some(v) => v
            None => return None
          }
          return assemble_http_timestamp(year, month, day, hour, minute, second)
        }
      }
      None => ()
    }
  }
  // 3. ANSI C asctime: "Sun Nov  6 08:49:37 1994" (length 24)
  if s.length() == 24 &&
    s.code_unit_at(3) == ' ' &&
    s.code_unit_at(7) == ' ' &&
    s.code_unit_at(10) == ' ' &&
    s.code_unit_at(13) == ':' &&
    s.code_unit_at(16) == ':' &&
    s.code_unit_at(19) == ' ' {
    let month = match parse_month_name(s[4:7]) {
      Some(m) => m
      None => return None
    }
    let day = match parse_ascii_digits_i32(s[8:10].trim()) {
      Some(v) => v
      None => return None
    }
    let hour = match parse_ascii_digits_i32(s[11:13]) {
      Some(v) => v
      None => return None
    }
    let minute = match parse_ascii_digits_i32(s[14:16]) {
      Some(v) => v
      None => return None
    }
    let second = match parse_ascii_digits_i32(s[17:19]) {
      Some(v) => v
      None => return None
    }
    let year = match parse_ascii_digits_i32(s[20:24]) {
      Some(v) => v
      None => return None
    }
    return assemble_http_timestamp(year, month, day, hour, minute, second)
  }
  None
}

///|
fn strip_weak_prefix(tag : StringView) -> String {
  let t = tag.trim().to_owned()
  if t.has_prefix("W/") {
    t[2:].to_owned()
  } else {
    t
  }
}

///|
fn is_weak_etag(tag : StringView) -> Bool {
  tag.trim().has_prefix("W/")
}

///|
/// RFC 9110 §13.1.2 `If-None-Match` evaluation using weak ETag comparison.
pub fn if_none_match_matches(header : StringView, etag : StringView) -> Bool {
  let trimmed = header.trim()
  if trimmed == "*" {
    return true
  }
  let target = strip_weak_prefix(etag)
  if target.is_empty() {
    return false
  }
  let mut in_quotes = false
  let cur = StringBuilder()
  for ch in trimmed {
    if ch == '"' {
      in_quotes = !in_quotes
      cur.write_char(ch)
    } else if ch == ',' && !in_quotes {
      let cand = cur.to_string().trim()
      if cand == "*" || strip_weak_prefix(cand) == target {
        return true
      }
      cur.reset()
    } else {
      cur.write_char(ch)
    }
  }
  let last = cur.to_string().trim()
  last == "*" || strip_weak_prefix(last) == target
}

///|
/// RFC 9110 §13.1.5 `If-Range` evaluation:
/// - If header starts with `"` or `W/`, performs STRONG ETag comparison (weak tags never match).
/// - Otherwise parses as HTTP-date and requires exact second match against `last_modified_secs`.
pub fn if_range_matches(
  header : StringView,
  etag : StringView,
  last_modified_secs : Int64?,
) -> Bool {
  let h = header.trim()
  if h.is_empty() {
    return true
  }
  if h.has_prefix("\"") || h.has_prefix("W/") {
    if is_weak_etag(h) || is_weak_etag(etag) {
      return false
    }
    return h.to_owned() == etag.trim().to_owned()
  }
  match (parse_http_date(h), last_modified_secs) {
    (Some(cond_sec), Some(lm_sec)) => cond_sec == lm_sec
    _ => false
  }
}

///|
#derive(Debug, Eq)
pub(all) struct ByteRange {
  start : Int64
  end : Int64
}

///|
#derive(Debug, Eq)
pub(all) enum RangeParseResult {
  Valid(ByteRange)
  Unsatisfiable
  Invalid
}

///|
/// Parses a single RFC 9110 §14.1.2 byte range (`bytes=start-end`, `bytes=start-`, `bytes=-suffix`).
/// Range-unit is matched case-insensitively (`Bytes=`, `bytes=`, `BYTES=`), and only ASCII digits
/// are accepted (rejecting signs like `bytes=--5` or `bytes=+0-+5` as `Invalid`).
/// Multi-range specs return `Invalid` so the caller safely falls back to full `200 OK`.
pub fn parse_single_byte_range(
  header : StringView,
  total_len : Int64,
) -> RangeParseResult {
  let h = header.trim().to_owned()
  if h.length() < 6 || h[:6].to_lower() != "bytes=" {
    return Invalid
  }
  let spec = h[6:].trim().to_owned()
  if spec.is_empty() || spec.contains(",") {
    return Invalid
  }
  let dash = match spec.find("-") {
    Some(idx) => idx
    None => return Invalid
  }
  let left = spec[:dash].trim().to_owned()
  let right = spec[dash + 1:].trim().to_owned()
  if left.is_empty() && right.is_empty() {
    return Invalid
  }
  if left.is_empty() {
    // Suffix byte range: bytes=-N (digits only)
    let suffix = match parse_ascii_digits_i64(right[:]) {
      Some(v) => v
      None => return Invalid
    }
    if total_len <= 0L || suffix <= 0L {
      return Unsatisfiable
    }
    let start = if suffix >= total_len { 0L } else { total_len - suffix }
    Valid({ start, end: total_len - 1L, })
  } else if right.is_empty() {
    // Open-ended range: bytes=start-
    let start = match parse_ascii_digits_i64(left[:]) {
      Some(v) => v
      None => return Invalid
    }
    if total_len <= 0L || start >= total_len {
      return Unsatisfiable
    }
    Valid({ start, end: total_len - 1L, })
  } else {
    // Closed range: bytes=start-end
    let start = match parse_ascii_digits_i64(left[:]) {
      Some(v) => v
      None => return Invalid
    }
    let req_end = match parse_ascii_digits_i64(right[:]) {
      Some(v) => v
      None => return Invalid
    }
    if start > req_end {
      return Invalid
    }
    if total_len <= 0L || start >= total_len {
      return Unsatisfiable
    }
    let end = if req_end >= total_len { total_len - 1L } else { req_end }
    Valid({ start, end, })
  }
}

///|
fn parse_q_value(raw : StringView) -> Double {
  let s = raw.trim().to_owned()
  if s.is_empty() {
    return -1.0
  }
  let q = @string.parse_double(s) catch { _ => return -1.0 }
  if q.is_nan() || q < 0.0 || q > 1.0 {
    -1.0
  } else {
    q
  }
}

///|
/// Negotiates the best precompressed encoding (`"br"` or `"gzip"`) from `Accept-Encoding`.
/// Respects RFC 9110 §12.5.3 `q=` weights including `identity;q=...`, `q=0` exclusion,
/// `*` wildcard, and prefers `"br"` over `"gzip"` on equal weights.
pub fn choose_precompressed_encoding(
  accept_encoding : StringView,
  has_br~ : Bool,
  has_gzip~ : Bool,
) -> String? {
  if !has_br && !has_gzip {
    return None
  }
  let mut br_q : Double? = None
  let mut gz_q : Double? = None
  let mut id_q : Double? = None
  let mut star_q : Double? = None
  for item in accept_encoding.split(",") {
    let trimmed = item.trim()
    if trimmed.is_empty() {
      continue
    }
    let mut name = ""
    let mut q = 1.0
    let mut first = true
    for part in trimmed.split(";") {
      let p = part.trim()
      if first {
        name = p.to_lower().to_owned()
        first = false
      } else if p.has_prefix("q=") || p.has_prefix("Q=") {
        q = parse_q_value(p[2:])
      }
    }
    if q < 0.0 {
      continue
    }
    if name == "br" {
      br_q = Some(q)
    } else if name == "gzip" || name == "x-gzip" {
      gz_q = Some(q)
    } else if name == "identity" {
      id_q = Some(q)
    } else if name == "*" {
      star_q = Some(q)
    }
  }
  let eff_br = if has_br {
    match br_q {
      Some(q) => q
      None => star_q.unwrap_or(0.0)
    }
  } else {
    0.0
  }
  let eff_gz = if has_gzip {
    match gz_q {
      Some(q) => q
      None => star_q.unwrap_or(0.0)
    }
  } else {
    0.0
  }
  let eff_id = match id_q {
    Some(q) => q
    None => star_q.unwrap_or(0.0)
  }
  let best_compressed = if eff_br >= eff_gz { eff_br } else { eff_gz }
  if best_compressed <= 0.0 || eff_id > best_compressed {
    None
  } else if eff_br >= eff_gz {
    Some("br")
  } else {
    Some("gzip")
  }
}
