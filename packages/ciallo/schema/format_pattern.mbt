///|
fn is_ascii_digit(c : Int32) -> Bool {
  c >= 48 && c <= 57
}

///|
fn is_ascii_hex(c : Int32) -> Bool {
  (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
}

///|
fn is_ascii_alpha(c : Int32) -> Bool {
  (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

///|
fn is_ascii_alnum(c : Int32) -> Bool {
  is_ascii_alpha(c) || is_ascii_digit(c)
}

///|
fn parse_uint_range(s : String, start : Int32, len : Int32) -> Int32? {
  if start < 0 || start + len > s.length() || len <= 0 {
    return None
  }
  let mut acc = 0
  for i in 0..<len {
    let c = s.code_unit_at(start + i).to_int()
    if !is_ascii_digit(c) {
      return None
    }
    acc = acc * 10 + (c - 48)
  }
  Some(acc)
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
fn is_valid_date_part(s : String, offset : Int32) -> Bool {
  if offset + 10 > s.length() {
    return false
  }
  if s.code_unit_at(offset + 4) != '-' || s.code_unit_at(offset + 7) != '-' {
    return false
  }
  match
    (
      parse_uint_range(s, offset, 4),
      parse_uint_range(s, offset + 5, 2),
      parse_uint_range(s, offset + 8, 2),
    ) {
    (Some(y), Some(m), Some(d)) =>
      m >= 1 && m <= 12 && d >= 1 && d <= days_in_month(y, m)
    _ => false
  }
}

///|
fn is_valid_date(s : String) -> Bool {
  s.length() == 10 && is_valid_date_part(s, 0)
}

///|
/// RFC 3339 date-time: YYYY-MM-DD[T|t]HH:MM:SS(.frac)?(Z|z|[+-]HH:MM)
fn is_valid_date_time(s : String) -> Bool {
  if s.length() < 20 || !is_valid_date_part(s, 0) {
    return false
  }
  let sep = s.code_unit_at(10).to_int()
  if sep != 84 && sep != 116 {
    // 'T' or 't'
    return false
  }
  if s.code_unit_at(13) != ':' || s.code_unit_at(16) != ':' {
    return false
  }
  match
    (
      parse_uint_range(s, 11, 2),
      parse_uint_range(s, 14, 2),
      parse_uint_range(s, 17, 2),
    ) {
    (Some(hh), Some(mm), Some(ss)) =>
      if hh > 23 || mm > 59 || ss > 60 {
        return false
      }
    _ => return false
  }
  let mut idx = 19
  if idx < s.length() && s.code_unit_at(idx) == '.' {
    idx += 1
    let frac_start = idx
    while idx < s.length() && is_ascii_digit(s.code_unit_at(idx).to_int()) {
      idx += 1
    }
    if idx == frac_start {
      return false
    }
  }
  if idx >= s.length() {
    return false
  }
  let tz = s.code_unit_at(idx).to_int()
  if tz == 90 || tz == 122 {
    // 'Z' or 'z'
    return idx + 1 == s.length()
  }
  if tz == 43 || tz == 45 {
    // '+' or '-'
    if idx + 6 != s.length() || s.code_unit_at(idx + 3) != ':' {
      return false
    }
    match (parse_uint_range(s, idx + 1, 2), parse_uint_range(s, idx + 4, 2)) {
      (Some(th), Some(tm)) => th <= 23 && tm <= 59
      _ => false
    }
  } else {
    false
  }
}

///|
/// RFC 9562 / 4122 UUID: 8-4-4-4-12 hex
fn is_valid_uuid(s : String) -> Bool {
  if s.length() != 36 {
    return false
  }
  for i in 0..<36 {
    let c = s.code_unit_at(i).to_int()
    if i == 8 || i == 13 || i == 18 || i == 23 {
      if c != 45 {
        return false
      }
    } else if !is_ascii_hex(c) {
      return false
    }
  }
  true
}

///|
fn is_valid_email_local_char(c : Int32) -> Bool {
  is_ascii_alnum(c) ||
  c == 46 || // '.'
  c == 33 || // '!'
  c == 35 || // '#'
  c == 36 || // '$'
  c == 37 || // '%'
  c == 38 || // '&'
  c == 39 || // '\''
  c == 42 || // '*'
  c == 43 || // '+'
  c == 45 || // '-'
  c == 47 || // '/'
  c == 61 || // '='
  c == 63 || // '?'
  c == 94 || // '^'
  c == 95 || // '_'
  c == 96 || // '`'
  c == 123 || // '{'
  c == 124 || // '|'
  c == 125 || // '}'
  c == 126 // '~'
}

///|
/// RFC 5322 simplified zero-backtracking email check
fn is_valid_email(s : String) -> Bool {
  let len = s.length()
  if len < 3 || len > 254 {
    return false
  }
  let mut at_pos = -1
  for i in 0..<len {
    let c = s.code_unit_at(i).to_int()
    if c <= 32 || c >= 127 {
      return false
    }
    if c == 64 {
      if at_pos != -1 {
        return false
      }
      at_pos = i
    }
  }
  if at_pos <= 0 || at_pos > 64 || at_pos >= len - 1 {
    return false
  }
  // Local part: no leading/trailing dot, no consecutive dots
  if s.code_unit_at(0) == '.' || s.code_unit_at(at_pos - 1) == '.' {
    return false
  }
  let mut prev_dot = false
  for i in 0..<at_pos {
    let c = s.code_unit_at(i).to_int()
    if !is_valid_email_local_char(c) {
      return false
    }
    if c == 46 {
      if prev_dot {
        return false
      }
      prev_dot = true
    } else {
      prev_dot = false
    }
  }
  // Domain part: at least one dot, valid LDH labels, TLD >= 2 alpha
  let dom_start = at_pos + 1
  let dom_len = len - dom_start
  if dom_len > 253 {
    return false
  }
  let mut label_start = dom_start
  let mut label_count = 0
  let mut last_label_start = dom_start
  let mut last_label_end = dom_start
  for i in dom_start..<=len {
    if i == len || s.code_unit_at(i) == '.' {
      let l_len = i - label_start
      if l_len < 1 || l_len > 63 {
        return false
      }
      if s.code_unit_at(label_start) == '-' || s.code_unit_at(i - 1) == '-' {
        return false
      }
      for j in label_start..<i {
        let c = s.code_unit_at(j).to_int()
        if !is_ascii_alnum(c) && c != 45 {
          return false
        }
      }
      last_label_start = label_start
      last_label_end = i
      label_count += 1
      label_start = i + 1
    }
  }
  if label_count < 2 {
    return false
  }
  let tld_len = last_label_end - last_label_start
  if tld_len < 2 {
    return false
  }
  for j in last_label_start..<last_label_end {
    if !is_ascii_alpha(s.code_unit_at(j).to_int()) {
      return false
    }
  }
  true
}

///|
fn is_valid_ipv4_slice(s : String, start : Int32, end : Int32) -> Bool {
  let mut parts = 0
  let mut seg_start = start
  for i in start..<=end {
    if i == end || s.code_unit_at(i) == '.' {
      let seg_len = i - seg_start
      if seg_len < 1 || seg_len > 3 {
        return false
      }
      if seg_len > 1 && s.code_unit_at(seg_start) == '0' {
        return false
      }
      match parse_uint_range(s, seg_start, seg_len) {
        Some(v) if v >= 0 && v <= 255 => ()
        _ => return false
      }
      parts += 1
      seg_start = i + 1
    }
  }
  parts == 4
}

///|
fn is_valid_ipv4(s : String) -> Bool {
  is_valid_ipv4_slice(s, 0, s.length())
}

///|
fn is_valid_ipv6(s : String) -> Bool {
  let len = s.length()
  if len < 2 || len > 45 {
    return false
  }
  let mut seen_double_colon = false
  let mut groups = 0
  let mut i = 0
  if s.code_unit_at(0) == ':' {
    if len < 2 || s.code_unit_at(1) != ':' {
      return false
    }
    seen_double_colon = true
    i = 2
    if i == len {
      return true
    }
  }
  while i < len {
    // Check if remainder is an embedded IPv4 address
    let mut has_dot = false
    let mut next_colon = len
    for j in i..<len {
      let c = s.code_unit_at(j)
      if c == ':' {
        next_colon = j
        break
      }
      if c == '.' {
        has_dot = true
      }
    }
    if has_dot {
      if next_colon != len || !is_valid_ipv4_slice(s, i, len) {
        return false
      }
      groups += 2
      i = len
      break
    }
    let seg_len = next_colon - i
    if seg_len < 1 || seg_len > 4 {
      return false
    }
    for j in i..<next_colon {
      if !is_ascii_hex(s.code_unit_at(j).to_int()) {
        return false
      }
    }
    groups += 1
    if next_colon == len {
      break
    }
    // Consume ':'
    i = next_colon + 1
    if i == len {
      return false
    }
    if s.code_unit_at(i) == ':' {
      if seen_double_colon {
        return false
      }
      seen_double_colon = true
      i += 1
      if i == len {
        break
      }
    }
  }
  if seen_double_colon {
    groups < 8
  } else {
    groups == 8
  }
}

///|
/// RFC 3986 URI check: scheme ":" hier-part (no whitespace/CTLs/disallowed delimiters,
/// and non-empty authority host when `://` is present).
fn is_valid_uri(s : String) -> Bool {
  let len = s.length()
  if len < 3 {
    return false
  }
  let mut colon = -1
  for i in 0..<len {
    let c = s.code_unit_at(i).to_int()
    if c <= 32 ||
      c >= 127 ||
      c == '<'.to_int() ||
      c == '>'.to_int() ||
      c == '"'.to_int() ||
      c == '{'.to_int() ||
      c == '}'.to_int() ||
      c == '|'.to_int() ||
      c == '\\'.to_int() ||
      c == '^'.to_int() ||
      c == '`'.to_int() {
      return false
    }
    if colon == -1 && c == 58 {
      colon = i
    }
  }
  if colon <= 0 || colon >= len - 1 {
    return false
  }
  if !is_ascii_alpha(s.code_unit_at(0).to_int()) {
    return false
  }
  for i in 1..<colon {
    let c = s.code_unit_at(i).to_int()
    if !is_ascii_alnum(c) && c != 43 && c != 45 && c != 46 {
      return false
    }
  }
  // If authority prefix `://` is present, verify a non-empty host (and balanced IPv6 brackets / valid port)
  if colon + 2 < len &&
    s.code_unit_at(colon + 1) == '/' &&
    s.code_unit_at(colon + 2) == '/' {
    let auth_start = colon + 3
    let mut auth_end = len
    for i in auth_start..<len {
      let c = s.code_unit_at(i)
      if c == '/' || c == '?' || c == '#' {
        auth_end = i
        break
      }
    }
    if auth_end <= auth_start {
      return false
    }
    let mut host_start = auth_start
    for i in auth_start..<auth_end {
      if s.code_unit_at(i) == '@' {
        host_start = i + 1
      }
    }
    if host_start >= auth_end {
      return false
    }
    let hostport = s[host_start:auth_end].to_owned()
    if hostport.has_prefix("[") {
      match hostport.find("]") {
        Some(rb) if rb > 1 => {
          let inner = hostport[1:rb].to_owned()
          if !is_valid_ipv6(inner) {
            return false
          }
          if rb + 1 < hostport.length() {
            if hostport.code_unit_at(rb + 1) != ':' {
              return false
            }
            let port_str = hostport[rb + 2:]
            if port_str.is_empty() {
              return false
            }
            let p = @string.parse_int(port_str) catch { _ => -1 }
            if p < 0 || p > 65535 {
              return false
            }
          }
        }
        _ => return false
      }
    } else {
      match hostport.find(":") {
        Some(ci) => {
          if ci == 0 {
            return false
          }
          let port_str = hostport[ci + 1:]
          if port_str.is_empty() {
            return false
          }
          let p = @string.parse_int(port_str) catch { _ => -1 }
          if p < 0 || p > 65535 {
            return false
          }
        }
        None => ()
      }
    }
  }
  true
}

///|
fn validate_string_format(
  s : String,
  fmt : String,
  path : String,
  issues : Array[ValidationIssue],
) -> Unit {
  match fmt {
    "byte" => {
      let ok = try {
        ignore(@base64.decode(s))
        true
      } catch {
        _ => false
      }
      if !ok {
        issues.push({
          path,
          message: "invalid base64 string",
          expected: "base64",
        })
      }
    }
    "email" =>
      if !is_valid_email(s) {
        issues.push({
          path,
          message: "invalid email format",
          expected: "email",
        })
      }
    "uuid" =>
      if !is_valid_uuid(s) {
        issues.push({ path, message: "invalid uuid format", expected: "uuid", })
      }
    "date" =>
      if !is_valid_date(s) {
        issues.push({
          path,
          message: "invalid RFC 3339 date format",
          expected: "date",
        })
      }
    "date-time" =>
      if !is_valid_date_time(s) {
        issues.push({
          path,
          message: "invalid RFC 3339 date-time format",
          expected: "date-time",
        })
      }
    "ipv4" =>
      if !is_valid_ipv4(s) {
        issues.push({ path, message: "invalid ipv4 address", expected: "ipv4", })
      }
    "ipv6" =>
      if !is_valid_ipv6(s) {
        issues.push({ path, message: "invalid ipv6 address", expected: "ipv6", })
      }
    "uri" | "url" =>
      if !is_valid_uri(s) {
        issues.push({ path, message: "invalid uri format", expected: "uri", })
      }
    _ => ()
  }
}

///|
priv enum CharClassItem {
  Single(Char)
  Range(Char, Char)
  Digit
  NonDigit
  Word
  NonWord
  Space
  NonSpace
}

///|
priv enum NfaInst {
  Char(Char, Int32)
  Any(Int32)
  Class(Array[CharClassItem], Bool, Int32)
  StartAnchor(Int32)
  EndAnchor(Int32)
  Split(Int32, Int32)
  Jump(Int32)
  Match
}

///|
priv struct RegexParser {
  chars : Array[Char]
  mut pos : Int32
  insts : Array[NfaInst]
}

///|
fn RegexParser::peek(self : RegexParser) -> Char? {
  if self.pos < self.chars.length() {
    Some(self.chars[self.pos])
  } else {
    None
  }
}

///|
fn RegexParser::next(self : RegexParser) -> Char? {
  if self.pos < self.chars.length() {
    let c = self.chars[self.pos]
    self.pos += 1
    Some(c)
  } else {
    None
  }
}

///|
fn RegexParser::emit(self : RegexParser, inst : NfaInst) -> Int32 {
  let id = self.insts.length()
  self.insts.push(inst)
  id
}

///|
fn patch_exit(insts : Array[NfaInst], pc : Int32, target : Int32) -> Unit {
  match insts[pc] {
    Char(c, _) => insts[pc] = Char(c, target)
    Any(_) => insts[pc] = Any(target)
    Class(items, neg, _) => insts[pc] = Class(items, neg, target)
    StartAnchor(_) => insts[pc] = StartAnchor(target)
    EndAnchor(_) => insts[pc] = EndAnchor(target)
    Jump(_) => insts[pc] = Jump(target)
    Split(a, b) =>
      if a == -1 {
        insts[pc] = Split(target, b)
      } else if b == -1 {
        insts[pc] = Split(a, target)
      }
    Match => ()
  }
}

///|
priv struct Frag {
  start : Int32
  outs : Array[Int32]
}

///|
fn patch_all(
  insts : Array[NfaInst],
  outs : Array[Int32],
  target : Int32,
) -> Unit {
  for pc in outs {
    patch_exit(insts, pc, target)
  }
}

///|
fn clone_frag(
  insts : Array[NfaInst],
  orig_insts : Array[NfaInst],
  orig_start : Int32,
  orig_entry : Int32,
) -> Frag {
  let base = insts.length()
  let delta = base - orig_start
  let outs : Array[Int32] = []
  let remap = (t : Int32) => if t == -1 { -1 } else { t + delta }
  for raw in orig_insts {
    let cloned = match raw {
      Char(c, n) => Char(c, remap(n))
      Any(n) => Any(remap(n))
      Class(items, neg, n) => Class(items, neg, remap(n))
      StartAnchor(n) => StartAnchor(remap(n))
      EndAnchor(n) => EndAnchor(remap(n))
      Jump(n) => Jump(remap(n))
      Split(a, b) => Split(remap(a), remap(b))
      Match => Match
    }
    let new_pc = insts.length()
    insts.push(cloned)
    match cloned {
      Char(_, -1)
      | Any(-1)
      | Class(_, _, -1)
      | StartAnchor(-1)
      | EndAnchor(-1)
      | Jump(-1) => outs.push(new_pc)
      Split(-1, -1) => {
        outs.push(new_pc)
        outs.push(new_pc)
      }
      Split(-1, _) | Split(_, -1) => outs.push(new_pc)
      _ => ()
    }
  }
  { start: orig_entry + delta, outs, }
}

///|
fn RegexParser::parse_escape_item(self : RegexParser) -> CharClassItem? {
  match self.next() {
    None => None
    Some('d') => Some(Digit)
    Some('D') => Some(NonDigit)
    Some('w') => Some(Word)
    Some('W') => Some(NonWord)
    Some('s') => Some(Space)
    Some('S') => Some(NonSpace)
    Some('n') => Some(Single('\n'))
    Some('r') => Some(Single('\r'))
    Some('t') => Some(Single('\t'))
    // Unsupported ECMA-262 escapes (word boundary, hex/unicode/property/backref/control):
    // bail out so matches_pattern gracefully falls back instead of falsely matching literal letters.
    Some('b')
    | Some('B')
    | Some('x')
    | Some('u')
    | Some('p')
    | Some('P')
    | Some('k')
    | Some('c')
    | Some('0')
    | Some('1')
    | Some('2')
    | Some('3')
    | Some('4')
    | Some('5')
    | Some('6')
    | Some('7')
    | Some('8')
    | Some('9') => None
    Some(c) => Some(Single(c))
  }
}

///|
fn RegexParser::parse_char_class(self : RegexParser) -> Frag? {
  let negated = match self.peek() {
    Some('^') => {
      ignore(self.next())
      true
    }
    _ => false
  }
  let items : Array[CharClassItem] = []
  let mut first = true
  for ;; {
    match self.next() {
      None => return None
      Some(']') if !first => break
      Some(c) => {
        first = false
        let item = if c == '\\' {
          match self.parse_escape_item() {
            Some(it) => it
            None => return None
          }
        } else {
          Single(c)
        }
        match item {
          Single(lo) =>
            if self.peek() == Some('-') &&
              self.pos + 1 < self.chars.length() &&
              self.chars[self.pos + 1] != ']' {
              ignore(self.next())
              let hi = match self.next() {
                Some('\\') =>
                  match self.parse_escape_item() {
                    Some(Single(hc)) => hc
                    _ => return None
                  }
                Some(hc) => hc
                None => return None
              }
              items.push(Range(lo, hi))
            } else {
              items.push(Single(lo))
            }
          other => items.push(other)
        }
      }
    }
  }
  let pc = self.emit(Class(items, negated, -1))
  Some({ start: pc, outs: [pc], })
}

///|
fn RegexParser::parse_brace_quantifier(self : RegexParser) -> (Int32, Int32?)? {
  let saved = self.pos
  ignore(self.next()) // consume '{'
  let mut min_n = 0
  let mut has_min = false
  while self.pos < self.chars.length() {
    let ch = self.chars[self.pos]
    let code = ch.to_int()
    if is_ascii_digit(code) {
      has_min = true
      min_n = min_n * 10 + (code - 48)
      if min_n > 256 {
        self.pos = saved
        return None
      }
      self.pos += 1
    } else {
      break
    }
  }
  if !has_min {
    self.pos = saved
    return None
  }
  match self.peek() {
    Some('}') => {
      ignore(self.next())
      Some((min_n, Some(min_n)))
    }
    Some(',') => {
      ignore(self.next())
      match self.peek() {
        Some('}') => {
          ignore(self.next())
          Some((min_n, None))
        }
        _ => {
          let mut max_n = 0
          let mut has_max = false
          while self.pos < self.chars.length() {
            let code = self.chars[self.pos].to_int()
            if is_ascii_digit(code) {
              has_max = true
              max_n = max_n * 10 + (code - 48)
              if max_n > 256 {
                self.pos = saved
                return None
              }
              self.pos += 1
            } else {
              break
            }
          }
          if !has_max || self.peek() != Some('}') || max_n < min_n {
            self.pos = saved
            return None
          }
          ignore(self.next())
          Some((min_n, Some(max_n)))
        }
      }
    }
    _ => {
      self.pos = saved
      return None
    }
  }
}

///|
fn RegexParser::parse_atom(self : RegexParser) -> (Frag, Int32, Int32)? {
  let inst_start = self.insts.length()
  let frag : Frag? = match self.peek() {
    None | Some('|') | Some(')') => return None
    Some('^') => {
      ignore(self.next())
      let pc = self.emit(StartAnchor(-1))
      Some({ start: pc, outs: [pc], })
    }
    Some('$') => {
      ignore(self.next())
      let pc = self.emit(EndAnchor(-1))
      Some({ start: pc, outs: [pc], })
    }
    Some('.') => {
      ignore(self.next())
      let pc = self.emit(Any(-1))
      Some({ start: pc, outs: [pc], })
    }
    Some('[') => {
      ignore(self.next())
      self.parse_char_class()
    }
    Some('(') => {
      ignore(self.next())
      // Support non-capturing group (?:...)
      if self.pos + 1 < self.chars.length() &&
        self.chars[self.pos] == '?' &&
        self.chars[self.pos + 1] == ':' {
        self.pos += 2
      }
      match self.parse_alt() {
        Some(inner) =>
          if self.peek() == Some(')') {
            ignore(self.next())
            Some(inner)
          } else {
            None
          }
        None => None
      }
    }
    Some('\\') => {
      ignore(self.next())
      match self.parse_escape_item() {
        Some(Single(c)) => {
          let pc = self.emit(Char(c, -1))
          Some({ start: pc, outs: [pc], })
        }
        Some(it) => {
          let pc = self.emit(Class([it], false, -1))
          Some({ start: pc, outs: [pc], })
        }
        None => None
      }
    }
    Some('*') | Some('+') | Some('?') => return None
    Some(c) => {
      ignore(self.next())
      let pc = self.emit(Char(c, -1))
      Some({ start: pc, outs: [pc], })
    }
  }
  match frag {
    Some(f) => Some((f, inst_start, self.insts.length()))
    None => None
  }
}

///|
fn RegexParser::parse_factor(self : RegexParser) -> Frag? {
  guard self.parse_atom() is Some((atom, orig_start, orig_end)) else {
    return None
  }
  let mut cur = atom
  match self.peek() {
    Some('*') => {
      ignore(self.next())
      if self.peek() == Some('?') {
        ignore(self.next())
      }
      let sp = self.emit(Split(cur.start, -1))
      patch_all(self.insts, cur.outs, sp)
      cur = { start: sp, outs: [sp], }
    }
    Some('+') => {
      ignore(self.next())
      if self.peek() == Some('?') {
        ignore(self.next())
      }
      let sp = self.emit(Split(cur.start, -1))
      patch_all(self.insts, cur.outs, sp)
      cur = { start: cur.start, outs: [sp], }
    }
    Some('?') => {
      ignore(self.next())
      if self.peek() == Some('?') {
        ignore(self.next())
      }
      let sp = self.emit(Split(cur.start, -1))
      let outs = cur.outs.copy()
      outs.push(sp)
      cur = { start: sp, outs, }
    }
    Some('{') =>
      match self.parse_brace_quantifier() {
        Some((min_n, max_opt)) => {
          if self.peek() == Some('?') {
            ignore(self.next())
          }
          // Snapshot unpatched atom instructions before any patching
          let orig_insts : Array[NfaInst] = []
          for pc in orig_start..<orig_end {
            orig_insts.push(self.insts[pc])
          }
          // Build min_n required copies + optional/unbounded tail
          if min_n == 0 {
            match max_opt {
              Some(0) => {
                let j = self.emit(Jump(-1))
                cur = { start: j, outs: [j], }
              }
              None => {
                let sp = self.emit(Split(cur.start, -1))
                patch_all(self.insts, cur.outs, sp)
                cur = { start: sp, outs: [sp], }
              }
              Some(max_n) => {
                let sp0 = self.emit(Split(cur.start, -1))
                let outs = cur.outs.copy()
                outs.push(sp0)
                let mut acc : Frag = { start: sp0, outs, }
                for _i in 1..<max_n {
                  let dup = clone_frag(
                    self.insts,
                    orig_insts,
                    orig_start,
                    cur.start,
                  )
                  let sp = self.emit(Split(dup.start, -1))
                  patch_all(self.insts, acc.outs, sp)
                  let next_outs = dup.outs.copy()
                  next_outs.push(sp)
                  acc = { start: acc.start, outs: next_outs, }
                }
                cur = acc
              }
            }
          } else {
            let mut acc = cur
            for _i in 1..<min_n {
              let dup = clone_frag(
                self.insts,
                orig_insts,
                orig_start,
                cur.start,
              )
              patch_all(self.insts, acc.outs, dup.start)
              acc = { start: acc.start, outs: dup.outs, }
            }
            match max_opt {
              None => {
                let dup = clone_frag(
                  self.insts,
                  orig_insts,
                  orig_start,
                  cur.start,
                )
                let sp = self.emit(Split(dup.start, -1))
                patch_all(self.insts, acc.outs, sp)
                patch_all(self.insts, dup.outs, sp)
                acc = { start: acc.start, outs: [sp], }
              }
              Some(max_n) =>
                for _i in min_n..<max_n {
                  let dup = clone_frag(
                    self.insts,
                    orig_insts,
                    orig_start,
                    cur.start,
                  )
                  let sp = self.emit(Split(dup.start, -1))
                  patch_all(self.insts, acc.outs, sp)
                  let next_outs = dup.outs.copy()
                  next_outs.push(sp)
                  acc = { start: acc.start, outs: next_outs, }
                }
            }
            cur = acc
          }
        }
        None => ()
      }
    _ => ()
  }
  Some(cur)
}

///|
fn RegexParser::parse_concat(self : RegexParser) -> Frag? {
  let mut acc : Frag? = None
  for ;; {
    match self.peek() {
      None | Some('|') | Some(')') => break
      _ =>
        match self.parse_factor() {
          Some(f) =>
            match acc {
              None => acc = Some(f)
              Some(prev) => {
                patch_all(self.insts, prev.outs, f.start)
                acc = Some({ start: prev.start, outs: f.outs, })
              }
            }
          None => return None
        }
    }
  }
  match acc {
    Some(f) => Some(f)
    None => {
      let j = self.emit(Jump(-1))
      Some({ start: j, outs: [j], })
    }
  }
}

///|
fn RegexParser::parse_alt(self : RegexParser) -> Frag? {
  guard self.parse_concat() is Some(first) else { return None }
  let mut acc = first
  while self.peek() == Some('|') {
    ignore(self.next())
    guard self.parse_concat() is Some(rhs) else { return None }
    let sp = self.emit(Split(acc.start, rhs.start))
    let outs = acc.outs.copy()
    for o in rhs.outs {
      outs.push(o)
    }
    acc = { start: sp, outs, }
  }
  Some(acc)
}

///|
fn char_matches_item(c : Char, item : CharClassItem) -> Bool {
  let code = c.to_int()
  match item {
    Single(target) => c == target
    Range(lo, hi) => c >= lo && c <= hi
    Digit => code >= 48 && code <= 57
    NonDigit => !(code >= 48 && code <= 57)
    Word =>
      (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 95
    NonWord =>
      !((code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 95)
    Space => code == 32 || code == 9 || code == 10 || code == 13 || code == 12
    NonSpace =>
      !(code == 32 || code == 9 || code == 10 || code == 13 || code == 12)
  }
}

///|
fn char_matches_class(
  c : Char,
  items : Array[CharClassItem],
  negated : Bool,
) -> Bool {
  let mut hit = false
  for it in items {
    if char_matches_item(c, it) {
      hit = true
      break
    }
  }
  if negated {
    !hit
  } else {
    hit
  }
}

///|
fn add_nfa_state_gen(
  insts : Array[NfaInst],
  states : Array[Int32],
  visited : Array[Int32],
  gen : Int32,
  pc : Int32,
  pos : Int32,
  len : Int32,
) -> Unit {
  if pc < 0 || pc >= insts.length() || visited[pc] == gen {
    return
  }
  visited[pc] = gen
  match insts[pc] {
    Jump(next) => add_nfa_state_gen(insts, states, visited, gen, next, pos, len)
    Split(a, b) => {
      add_nfa_state_gen(insts, states, visited, gen, a, pos, len)
      add_nfa_state_gen(insts, states, visited, gen, b, pos, len)
    }
    StartAnchor(next) =>
      if pos == 0 {
        add_nfa_state_gen(insts, states, visited, gen, next, pos, len)
      }
    EndAnchor(next) =>
      if pos == len {
        add_nfa_state_gen(insts, states, visited, gen, next, pos, len)
      }
    _ => states.push(pc)
  }
}

///|
/// Precompiled linear-time Thompson NFA automaton for JSON Schema `pattern` validation.
/// Built once during `CompiledSchema::compile` (`App::freeze`) so request-time matching
/// never re-parses the regex string.
priv struct CompiledPattern {
  raw : String
  insts : Array[NfaInst]
  start : Int32
  supported : Bool
  start_anchored : Bool
}

///|
fn all_epsilon_paths_start_anchored(
  insts : Array[NfaInst],
  pc : Int32,
  visited : Array[Bool],
) -> Bool {
  if pc < 0 || pc >= insts.length() || visited[pc] {
    return true
  }
  visited[pc] = true
  match insts[pc] {
    StartAnchor(_) => true
    Jump(next) => all_epsilon_paths_start_anchored(insts, next, visited)
    Split(a, b) =>
      all_epsilon_paths_start_anchored(insts, a, visited) &&
      all_epsilon_paths_start_anchored(insts, b, visited)
    _ => false
  }
}

///|
fn compile_pattern(pattern : String) -> CompiledPattern {
  let pat_chars : Array[Char] = []
  for ch in pattern {
    pat_chars.push(ch)
  }
  let parser : RegexParser = { chars: pat_chars, pos: 0, insts: [], }
  guard parser.parse_alt() is Some(frag) else {
    return {
      raw: pattern,
      insts: [],
      start: 0,
      supported: false,
      start_anchored: false,
    }
  }
  if parser.pos != pat_chars.length() {
    return {
      raw: pattern,
      insts: [],
      start: 0,
      supported: false,
      start_anchored: false,
    }
  }
  let match_pc = parser.emit(Match)
  patch_all(parser.insts, frag.outs, match_pc)
  let visited = Array::make(parser.insts.length(), false)
  let start_anchored = all_epsilon_paths_start_anchored(
    parser.insts,
    frag.start,
    visited,
  )
  {
    raw: pattern,
    insts: parser.insts,
    start: frag.start,
    supported: true,
    start_anchored,
  }
}

///|
fn CompiledPattern::matches(self : CompiledPattern, input : String) -> Bool {
  if !self.supported {
    return true
  }
  let insts = self.insts
  let num_insts = insts.length()
  let cu_len = input.length()
  let mut ascii_fast = true
  for k in 0..<cu_len {
    if input.code_unit_at(k).to_int() >= 128 {
      ascii_fast = false
      break
    }
  }

  let input_chars : Array[Char] = if ascii_fast {
    []
  } else {
    let arr : Array[Char] = Array(capacity=cu_len)
    for ch in input {
      arr.push(ch)
    }
    arr
  }
  let n = if ascii_fast { cu_len } else { input_chars.length() }

  // Simulate NFA with generation-stamped visited array and swapped state buffers.
  // For `^`-anchored patterns, short-circuit immediately as soon as active states empty.
  let visited = Array::make(num_insts, 0)
  let mut gen = 1
  let mut cur : Array[Int32] = []
  let mut next_states : Array[Int32] = []
  add_nfa_state_gen(insts, cur, visited, gen, self.start, 0, n)
  for pc in cur {
    if insts[pc] is Match {
      return true
    }
  }
  for i in 0..<n {
    if self.start_anchored && cur.is_empty() {
      return false
    }
    let ch = if ascii_fast {
      input.code_unit_at(i).to_int().unsafe_to_char()
    } else {
      input_chars[i]
    }
    gen += 1
    next_states.clear()
    for pc in cur {
      match insts[pc] {
        Char(expected, target) =>
          if ch == expected {
            add_nfa_state_gen(
              insts,
              next_states,
              visited,
              gen,
              target,
              i + 1,
              n,
            )
          }
        Any(target) =>
          if ch != '\n' && ch != '\r' {
            add_nfa_state_gen(
              insts,
              next_states,
              visited,
              gen,
              target,
              i + 1,
              n,
            )
          }
        Class(items, neg, target) =>
          if char_matches_class(ch, items, neg) {
            add_nfa_state_gen(
              insts,
              next_states,
              visited,
              gen,
              target,
              i + 1,
              n,
            )
          }
        _ => ()
      }
    }
    if !self.start_anchored {
      // Allow starting a new unanchored match at i + 1
      add_nfa_state_gen(insts, next_states, visited, gen, self.start, i + 1, n)
    }
    for pc in next_states {
      if insts[pc] is Match {
        return true
      }
    }
    let tmp = cur
    cur = next_states
    next_states = tmp
  }
  false
}

///|
/// Linear-time Thompson NFA regex matcher for JSON Schema `pattern` validation.
/// Returns `true` if `pattern` matches anywhere in `input` (respecting `^`/`$` anchors).
/// If `pattern` uses unsupported syntax, gracefully returns `true` to avoid false positives.
fn matches_pattern(input : String, pattern : String) -> Bool {
  compile_pattern(pattern).matches(input)
}
