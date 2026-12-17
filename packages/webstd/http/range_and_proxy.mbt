///|
/// Inclusive HTTP byte range `[start, end]` (RFC 9110 §14.1.2).
/// `end >= start >= 0`; the covered byte count is `end - start + 1`.
#derive(Debug, Eq)
pub(all) struct ByteRange {
  start : Int64
  end : Int64
}

///|
pub fn ByteRange::ByteRange(start~ : Int64, end~ : Int64) -> ByteRange {
  { start, end, }
}

///|
/// Number of bytes covered by this inclusive range (`end - start + 1`, clamped to `>= 0`).
pub fn ByteRange::length(self : ByteRange) -> Int64 {
  if self.end >= self.start {
    self.end - self.start + 1L
  } else {
    0L
  }
}

///|
/// Formats an RFC 9110 `Range` request header value (e.g. `"bytes=0-499"`).
pub fn ByteRange::to_range_header(self : ByteRange) -> String {
  "bytes=\{self.start}-\{self.end}"
}

///|
/// Formats an RFC 9110 `Content-Range` response header value (e.g. `"bytes 0-499/1000"`).
pub fn ByteRange::to_content_range_header(
  self : ByteRange,
  total_size : Int64,
) -> String {
  "bytes \{self.start}-\{self.end}/\{total_size}"
}

///|
/// Result of parsing an RFC 9110 `Range` request header against a known `total_size`.
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum RangeResult {
  /// No applicable single byte range (empty header, unsupported unit, invalid syntax, or multi-range).
  None
  /// Single satisfiable inclusive byte range `[start, end]`.
  Single(ByteRange)
  /// Syntactically valid `bytes=` range that cannot be satisfied for `total_size` (`416 Range Not Satisfiable`).
  Unsatisfiable
}

///|
fn parse_nonneg_decimal_i64(s : StringView) -> Int64? {
  if s.is_empty() {
    return None
  }
  let max_div10 = 922337203685477580L
  let mut acc = 0L
  for ch in s {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    let digit = (c - 48).to_int64()
    if acc > max_div10 || (acc == max_div10 && digit > 7L) {
      return None
    }
    acc = acc * 10L + digit
  }
  Some(acc)
}

///|
/// Parses an RFC 9110 §14.1.2 `Range` request header against `total_size`.
/// Supports `bytes=start-end`, `bytes=start-`, and suffix `bytes=-suffix_len`.
/// Out-of-bounds or zero-length suffix ranges yield `RangeResult::Unsatisfiable`.
/// Unknown units, malformed syntax, and multi-range headers safely yield `RangeResult::None`.
pub fn parse_byte_range(header : StringView, total_size : Int64) -> RangeResult {
  let trimmed = header.trim().to_owned()
  if trimmed.length() < 6 {
    return RangeResult::None
  }
  if ascii_lower(trimmed[:6]) != "bytes=" {
    return RangeResult::None
  }
  let spec = trimmed[6:].trim().to_owned()
  if spec.is_empty() || spec.contains(",") {
    return RangeResult::None
  }
  let dash = match spec.find("-") {
    Some(idx) => idx
    None => return RangeResult::None
  }
  if spec[dash + 1:].contains("-") {
    return RangeResult::None
  }
  let left = spec[:dash].trim()
  let right = spec[dash + 1:].trim()
  if left.is_empty() && right.is_empty() {
    return RangeResult::None
  }
  if left.is_empty() {
    // Suffix byte range: `bytes=-N`
    let suffix_len = match parse_nonneg_decimal_i64(right) {
      Some(n) => n
      None => return RangeResult::None
    }
    if suffix_len <= 0L || total_size <= 0L {
      return RangeResult::Unsatisfiable
    }
    let actual = if suffix_len >= total_size { total_size } else { suffix_len }
    let start = total_size - actual
    let end = total_size - 1L
    return RangeResult::Single({ start, end, })
  }
  let start = match parse_nonneg_decimal_i64(left) {
    Some(n) => n
    None => return RangeResult::None
  }
  if right.is_empty() {
    // Open-ended range: `bytes=N-`
    if total_size <= 0L || start >= total_size {
      return RangeResult::Unsatisfiable
    }
    return RangeResult::Single({ start, end: total_size - 1L, })
  }
  // Closed range: `bytes=start-end`
  let end_raw = match parse_nonneg_decimal_i64(right) {
    Some(n) => n
    None => return RangeResult::None
  }
  if end_raw < start {
    return RangeResult::None
  }
  if total_size <= 0L || start >= total_size {
    return RangeResult::Unsatisfiable
  }
  let end = if end_raw >= total_size { total_size - 1L } else { end_raw }
  RangeResult::Single({ start, end, })
}

///|
/// Strips RFC 9110 §7.6.1 hop-by-hop headers (`connection`, `keep-alive`,
/// `proxy-authenticate`, `proxy-authorization`, `te`, `trailer`, `transfer-encoding`,
/// `upgrade`), any header field names nominated inside `Connection` values, and any
/// additional names listed in `extra_strip`. Preserves all remaining end-to-end headers
/// and multi-value ordering.
pub fn filter_hop_by_hop_headers(
  headers : Headers,
  extra_strip~ : Array[String] = [],
) -> Headers {
  let strip : Map[String, Bool] = Map([
    ("connection", true),
    ("keep-alive", true),
    ("proxy-authenticate", true),
    ("proxy-authorization", true),
    ("te", true),
    ("trailer", true),
    ("transfer-encoding", true),
    ("upgrade", true),
  ])
  for conn_val in headers.get_all("connection") {
    for part in conn_val.split(",") {
      let tok = part.trim()
      if !tok.is_empty() {
        strip[ascii_lower(tok)] = true
      }
    }
  }
  for name in extra_strip {
    let tok = name.trim()
    if !tok.is_empty() {
      strip[ascii_lower(tok)] = true
    }
  }
  let kept : Array[(String, String)] = []
  for pair in headers.entries() {
    if !strip.contains(pair.0) {
      kept.push(pair)
    }
  }
  { entries: kept, }
}
