///|
/// Configurable, Unicode-code-point-safe JSON and query-string sanitizer for audit logs
/// and error reporting. Reuses `mask_phone`, `mask_email`, `mask_id_card`, `mask_bank_card`,
/// and `mask_name` for structured PII fields while fully redacting secret-like keys.

///|
fn normalize_sanitizer_key(key : StringView) -> String {
  let sb = StringBuilder(capacity=key.length())
  for ch in key {
    if ch != '_' && ch != '-' && ch != ' ' {
      let c = ch.to_int()
      if c >= 65 && c <= 90 {
        sb.write_char((c + 32).unsafe_to_char())
      } else {
        sb.write_char(ch)
      }
    }
  }
  sb.to_string()
}

///|
fn is_default_full_redact_key(norm : String) -> Bool {
  norm.contains("password") ||
  norm.contains("passwd") ||
  norm.contains("pwd") ||
  norm.contains("secret") ||
  norm.contains("token") ||
  norm.contains("authorization") ||
  norm.contains("cookie") ||
  norm.contains("apikey") ||
  norm.contains("accesskey") ||
  norm.contains("privatekey") ||
  norm.contains("credential") ||
  norm.contains("ciphertext") ||
  norm == "salt"
}

///|
/// Truncates `raw` to at most `max_len` Unicode scalar values (code points), never splitting
/// UTF-16 surrogate pairs. Returns `raw` unchanged when `max_len <= 0` or length is within limit.
pub fn truncate_codepoints(
  raw : StringView,
  max_len : Int32,
  suffix~ : StringView = "...[truncated]",
) -> String {
  if max_len <= 0 {
    return raw.to_owned()
  }
  let sb = StringBuilder(capacity=raw.length())
  let mut count : Int32 = 0
  for ch in raw {
    if count >= max_len {
      sb.write_stringview(suffix)
      return sb.to_string()
    }
    sb.write_char(ch)
    count = count + 1
  }
  raw.to_owned()
}

///|
/// Configurable sanitizer for recursive `Json` values, raw JSON/text payloads, and URL queries.
#derive(Debug, Eq)
pub struct JsonSanitizer {
  max_depth : Int32
  redacted_placeholder : String
  truncated_placeholder : String
  truncated_suffix : String
  extra_redact_keys : Array[String]
  mask_char : Char
}

///|
pub fn JsonSanitizer::JsonSanitizer(
  max_depth~ : Int32 = 8,
  redacted_placeholder~ : String = "***",
  truncated_placeholder~ : String = "[truncated]",
  truncated_suffix~ : String = "...[truncated]",
  extra_redact_keys~ : Array[String] = [],
  mask_char~ : Char = '*',
) -> JsonSanitizer {
  let normalized_extras : Array[String] = []
  for k in extra_redact_keys {
    let nk = normalize_sanitizer_key(k)
    if !nk.is_empty() && !normalized_extras.contains(nk) {
      normalized_extras.push(nk)
    }
  }
  {
    max_depth: if max_depth > 0 {
      max_depth
    } else {
      8
    },
    redacted_placeholder,
    truncated_placeholder,
    truncated_suffix,
    extra_redact_keys: normalized_extras,
    mask_char,
  }
}

///|
fn JsonSanitizer::should_full_redact(
  self : JsonSanitizer,
  norm : String,
) -> Bool {
  if is_default_full_redact_key(norm) {
    return true
  }
  for extra in self.extra_redact_keys {
    if norm.contains(extra) {
      return true
    }
  }
  false
}

///|
fn JsonSanitizer::mask_string(
  self : JsonSanitizer,
  key_norm : String,
  raw : String,
) -> String {
  if raw.is_empty() {
    return raw
  }
  if self.should_full_redact(key_norm) {
    return self.redacted_placeholder
  }
  if raw.has_prefix("Bearer ") || raw.has_prefix("bearer ") {
    return "Bearer \{self.redacted_placeholder}"
  }
  let mc = self.mask_char
  if key_norm.contains("phone") ||
    key_norm.contains("mobile") ||
    key_norm == "tel" {
    return mask_phone(raw, mask_char=mc)
  }
  if key_norm.contains("email") || key_norm == "mail" {
    return mask_email(raw, mask_char=mc)
  }
  if key_norm.contains("idcard") || key_norm.contains("identityno") {
    return mask_id_card(raw, mask_char=mc)
  }
  if key_norm.contains("bankcard") || key_norm.contains("cardno") {
    return mask_bank_card(raw, mask_char=mc)
  }
  if key_norm == "realname" || key_norm == "idname" {
    return mask_name(raw, mask_char=mc)
  }
  raw
}

///|
fn JsonSanitizer::sanitize_inner(
  self : JsonSanitizer,
  val : Json,
  key_norm : String,
  depth : Int32,
) -> Json {
  if depth <= 0 {
    return Json::string(self.truncated_placeholder)
  }
  match val {
    String(s) => Json::string(self.mask_string(key_norm, s))
    Object(m) => {
      let out : Map[String, Json] = Map([])
      m.each((k, v) => {
        let kn = normalize_sanitizer_key(k)
        if self.should_full_redact(kn) {
          out[k] = Json::string(self.redacted_placeholder)
        } else {
          out[k] = self.sanitize_inner(v, kn, depth - 1)
        }
      })
      Json::object(out)
    }
    Array(arr) => {
      let out : Array[Json] = Array(capacity=arr.length())
      for item in arr {
        out.push(self.sanitize_inner(item, key_norm, depth - 1))
      }
      Json::array(out)
    }
    other =>
      if self.should_full_redact(key_norm) {
        Json::string(self.redacted_placeholder)
      } else {
        other
      }
  }
}

///|
/// Recursively sanitizes and masks sensitive keys/values inside a `Json` payload.
pub fn JsonSanitizer::sanitize_value(self : JsonSanitizer, val : Json) -> Json {
  self.sanitize_inner(val, "", self.max_depth)
}

///|
/// Sanitizes a JSON text payload and caps output length to `max_len` Unicode code points.
/// Non-JSON text containing sensitive keywords is replaced with `"[redacted non-json payload]"`;
/// otherwise it is truncated by Unicode code points.
pub fn JsonSanitizer::sanitize_text(
  self : JsonSanitizer,
  raw : StringView,
  max_len~ : Int32 = 8192,
) -> String {
  let trimmed = raw.trim().to_owned()
  if trimmed.is_empty() {
    return ""
  }
  let parsed : Json? = Some(@json.parse(trimmed)) catch { _ => None }
  match parsed {
    Some(j) =>
      truncate_codepoints(
        self.sanitize_value(j).stringify(),
        max_len,
        suffix=self.truncated_suffix,
      )
    None => {
      let norm = normalize_sanitizer_key(trimmed)
      if self.should_full_redact(norm) {
        "[redacted non-json payload]"
      } else {
        truncate_codepoints(trimmed, max_len, suffix=self.truncated_suffix)
      }
    }
  }
}

///|
/// Sanitizes URL query parameters (`k=v&...`, with optional leading `?`) into a masked JSON object.
pub fn JsonSanitizer::sanitize_query(
  self : JsonSanitizer,
  raw_query : StringView,
) -> Json? {
  let trimmed0 = raw_query.trim().to_owned()
  let trimmed = if trimmed0.has_prefix("?") {
    trimmed0[1:].to_owned()
  } else {
    trimmed0
  }
  if trimmed.is_empty() {
    return None
  }
  let out : Map[String, Json] = Map([])
  for pair in trimmed.split("&") {
    let p = pair.to_owned()
    if p.is_empty() {
      continue
    }
    match p.find("=") {
      Some(idx) => {
        let k = p[:idx].to_owned()
        let v = p[idx + 1:].to_owned()
        let kn = normalize_sanitizer_key(k)
        out[k] = Json::string(self.mask_string(kn, v))
      }
      None => out[p] = Json::string("")
    }
  }
  if out.is_empty() {
    None
  } else {
    Some(Json::object(out))
  }
}

///|
/// Convenience wrapper over `JsonSanitizer::sanitize_value` with default rules.
pub fn sanitize_json_value(val : Json, max_depth~ : Int32 = 8) -> Json {
  JsonSanitizer::JsonSanitizer(max_depth~).sanitize_value(val)
}

///|
/// Convenience wrapper over `JsonSanitizer::sanitize_text` with default rules.
pub fn sanitize_json_text(raw : StringView, max_len~ : Int32 = 8192) -> String {
  JsonSanitizer::JsonSanitizer().sanitize_text(raw, max_len~)
}

///|
/// Convenience wrapper over `JsonSanitizer::sanitize_query` with default rules.
pub fn sanitize_query_string(raw_query : StringView) -> Json? {
  JsonSanitizer::JsonSanitizer().sanitize_query(raw_query)
}
