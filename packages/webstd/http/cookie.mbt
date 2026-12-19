///|
#derive(Debug, Eq)
pub(all) enum SameSite {
  Lax
  Strict
  None
}

///|
#derive(Debug, Eq)
pub(all) struct CookieOptions {
  path : String?
  domain : String?
  max_age : Int64?
  expires : String?
  http_only : Bool
  secure : Bool
  same_site : SameSite?
  partitioned : Bool
}

///|
pub fn CookieOptions::CookieOptions(
  path? : String,
  domain? : String,
  max_age? : Int64,
  expires? : String,
  http_only~ : Bool = false,
  secure~ : Bool = false,
  same_site? : SameSite,
  partitioned~ : Bool = false,
) -> CookieOptions {
  { path, domain, max_age, expires, http_only, secure, same_site, partitioned, }
}

///|
/// 一等公民结构化 Cookie（支撑 ciallo-native 1:1 零重解析映射至 @std_http.Cookie，及 ciallo-js append("set-cookie")；序列化时严格拒绝含 \r / \n / ; 控制字符以防头注入）
#derive(Debug, Eq)
pub(all) struct Cookie {
  name : String
  value : String
  path : String?
  domain : String?
  max_age : Int64?
  expires : String?
  http_only : Bool
  secure : Bool
  same_site : SameSite?
  partitioned : Bool
}

///|
pub fn Cookie::Cookie(
  name : String,
  value : String,
  options~ : CookieOptions = CookieOptions::CookieOptions(),
) -> Cookie {
  {
    name,
    value,
    path: options.path,
    domain: options.domain,
    max_age: options.max_age,
    expires: options.expires,
    http_only: options.http_only,
    secure: options.secure,
    same_site: options.same_site,
    partitioned: options.partitioned,
  }
}

///|
fn has_forbidden_cookie_chars(s : StringView) -> Bool {
  for ch in s {
    let code = ch.to_int()
    if code < 32 || code == 127 || ch == ';' {
      return true
    }
  }
  false
}

///|
fn is_valid_cookie_name(name : StringView) -> Bool {
  is_valid_header_name(name)
}

///|
/// Structured error returned by `Cookie::validate` / `Cookie::to_set_cookie_header_checked`.
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror CookieError {
  InvalidName(String)
  InvalidPrefix(name~ : String, reason~ : String)
  ForbiddenChars(field~ : String)
}

///|
fn is_valid_cookie_prefix(cookie : Cookie) -> Bool {
  try {
    validate_cookie_prefix(cookie)
    true
  } catch {
    _ => false
  }
}

///|
fn validate_cookie_prefix(cookie : Cookie) -> Unit raise CookieError {
  let lower_name = ascii_lower(cookie.name[:])
  if lower_name.has_prefix("__host-") {
    let domain_empty = match cookie.domain {
      None => true
      Some(d) => d.is_empty()
    }
    if !cookie.secure {
      raise CookieError::InvalidPrefix(
        name=cookie.name,
        reason="__Host- cookies require Secure=true",
      )
    }
    if cookie.path != Some("/") {
      raise CookieError::InvalidPrefix(
        name=cookie.name,
        reason="__Host- cookies require Path=/",
      )
    }
    if !domain_empty {
      raise CookieError::InvalidPrefix(
        name=cookie.name,
        reason="__Host- cookies must not set Domain",
      )
    }
    return
  }
  if lower_name.has_prefix("__secure-") && !cookie.secure {
    raise CookieError::InvalidPrefix(
      name=cookie.name,
      reason="__Secure- cookies require Secure=true",
    )
  }
}

///|
/// Validates cookie name, RFC 6265bis `__Host-` / `__Secure-` prefix invariants, and
/// absence of CR/LF/NUL/`;` header-injection characters.
pub fn Cookie::validate(self : Cookie) -> Unit raise CookieError {
  if !is_valid_cookie_name(self.name[:]) {
    raise CookieError::InvalidName(self.name)
  }
  validate_cookie_prefix(self)
  if has_forbidden_cookie_chars(self.value) {
    raise CookieError::ForbiddenChars(field="value")
  }
  match self.path {
    Some(p) =>
      if has_forbidden_cookie_chars(p) {
        raise CookieError::ForbiddenChars(field="path")
      }
    None => ()
  }
  match self.domain {
    Some(d) =>
      if has_forbidden_cookie_chars(d) {
        raise CookieError::ForbiddenChars(field="domain")
      }
    None => ()
  }
  match self.expires {
    Some(e) =>
      if has_forbidden_cookie_chars(e) {
        raise CookieError::ForbiddenChars(field="expires")
      }
    None => ()
  }
}

///|
/// Validates and serializes this cookie into a `Set-Cookie` header value, raising
/// `CookieError` with the exact reason if invalid (unlike `to_set_cookie_header` which returns `""`).
pub fn Cookie::to_set_cookie_header_checked(
  self : Cookie,
) -> String raise CookieError {
  self.validate()
  self.to_set_cookie_header()
}

///|
fn is_valid_cookie(cookie : Cookie) -> Bool {
  if !is_valid_cookie_name(cookie.name[:]) {
    return false
  }
  if !is_valid_cookie_prefix(cookie) {
    return false
  }
  if has_forbidden_cookie_chars(cookie.value) {
    return false
  }
  match cookie.path {
    Some(p) => if has_forbidden_cookie_chars(p) { return false }
    None => ()
  }
  match cookie.domain {
    Some(d) => if has_forbidden_cookie_chars(d) { return false }
    None => ()
  }
  match cookie.expires {
    Some(e) => if has_forbidden_cookie_chars(e) { return false }
    None => ()
  }
  true
}

///|
/// 序列化为标准 Set-Cookie 头值；若含非法控制字符（\r / \n / \0）或 `;` 注入字符，则严格拒绝并返回空字符串 `""`
pub fn Cookie::to_set_cookie_header(self : Cookie) -> String {
  if !is_valid_cookie(self) {
    return ""
  }
  let sb = StringBuilder()
  sb.write_string(self.name)
  sb.write_char('=')
  sb.write_string(self.value)
  match self.path {
    Some(p) => {
      sb.write_string("; Path=")
      sb.write_string(p)
    }
    None => ()
  }
  match self.domain {
    Some(d) if !d.is_empty() => {
      sb.write_string("; Domain=")
      sb.write_string(d)
    }
    _ => ()
  }
  match self.max_age {
    Some(age) => {
      sb.write_string("; Max-Age=")
      sb.write_string(age.to_string())
    }
    None => ()
  }
  match self.expires {
    Some(exp) => {
      sb.write_string("; Expires=")
      sb.write_string(exp)
    }
    None => ()
  }
  if self.http_only {
    sb.write_string("; HttpOnly")
  }
  if self.secure {
    sb.write_string("; Secure")
  }
  match self.same_site {
    Some(Lax) => sb.write_string("; SameSite=Lax")
    Some(Strict) => sb.write_string("; SameSite=Strict")
    Some(None) => sb.write_string("; SameSite=None")
    None => ()
  }
  if self.partitioned {
    sb.write_string("; Partitioned")
  }
  sb.to_string()
}

///|
fn trim_ascii_ws(s : StringView) -> String {
  s.trim().to_owned()
}

///|
/// 仅在业务向 Response.headers 手工塞入裸 "set-cookie" 字符串时供 ciallo-native 兜底解析
pub fn Cookie::parse_set_cookie(line : StringView) -> Cookie? {
  for ch in line {
    let code = ch.to_int()
    if code < 32 || code == 127 {
      return None
    }
  }
  let parts : Array[String] = []
  for part in line.split(";") {
    parts.push(trim_ascii_ws(part))
  }
  if parts.is_empty() {
    return None
  }
  let first = parts[0]
  let eq_idx = match first.find("=") {
    Some(idx) => idx
    None => return None
  }
  let name = trim_ascii_ws(first[:eq_idx])
  let value = trim_ascii_ws(first[eq_idx + 1:])
  if !is_valid_cookie_name(name[:]) {
    return None
  }
  let mut path : String? = None
  let mut domain : String? = None
  let mut max_age : Int64? = None
  let mut expires : String? = None
  let mut http_only = false
  let mut secure = false
  let mut same_site : SameSite? = None
  let mut partitioned = false
  for i in 1..<parts.length() {
    let attr = parts[i]
    if attr.is_empty() {
      continue
    }
    match attr.find("=") {
      Some(idx) => {
        let attr_k = ascii_lower(trim_ascii_ws(attr[:idx]))
        let attr_v = trim_ascii_ws(attr[idx + 1:])
        match attr_k {
          "path" => path = Some(attr_v)
          // RFC 6265bis §5.2.3: empty Domain= attribute MUST be ignored (never clears an earlier Domain)
          "domain" => if !attr_v.is_empty() { domain = Some(attr_v) }
          "expires" => expires = Some(attr_v)
          "max-age" =>
            max_age = Some(@string.parse_int64(attr_v)) catch { _ => None }
          "samesite" =>
            match ascii_lower(attr_v) {
              "lax" => same_site = Some(SameSite::Lax)
              "strict" => same_site = Some(SameSite::Strict)
              "none" => same_site = Some(SameSite::None)
              _ => ()
            }
          _ => ()
        }
      }
      None =>
        match ascii_lower(attr) {
          "httponly" => http_only = true
          "secure" => secure = true
          "partitioned" => partitioned = true
          _ => ()
        }
    }
  }
  let cookie : Cookie = {
    name,
    value,
    path,
    domain,
    max_age,
    expires,
    http_only,
    secure,
    same_site,
    partitioned,
  }
  if !is_valid_cookie(cookie) {
    return None
  }
  Some(cookie)
}

///|
pub fn parse_cookies(header_value : StringView) -> Map[String, String] {
  let out : Map[String, String] = Map([])
  for part in header_value.split(";") {
    let trimmed = trim_ascii_ws(part)
    if trimmed.is_empty() {
      continue
    }
    match trimmed.find("=") {
      Some(idx) => {
        let name = trim_ascii_ws(trimmed[:idx])
        let value = trim_ascii_ws(trimmed[idx + 1:])
        if !name.is_empty() {
          out[name] = value
        }
      }
      None => ()
    }
  }
  out
}

///|
pub fn format_set_cookie(
  name : StringView,
  value : StringView,
  options~ : CookieOptions = CookieOptions::CookieOptions(),
) -> String {
  Cookie::Cookie(name.to_owned(), value.to_owned(), options~).to_set_cookie_header()
}
