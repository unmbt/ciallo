///|
#borrow(buf)
extern "c" fn c_qjs_random_fill(buf : FixedArray[Byte], len : Int32) -> Int32 = "ciallo_qjs_random_fill"

///|
fn host_random_bytes(len : Int32) -> Result[Bytes, String] {
  if len < 0 || len > 65536 {
    return Err("QuotaExceededError: getRandomValues length must be 0..65536")
  }
  if len == 0 {
    return Ok(b"")
  }
  let buf : FixedArray[Byte] = FixedArray::make(len, b'\x00')
  if c_qjs_random_fill(buf, len) == 0 {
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
fn host_random_uuid() -> Result[String, String] {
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
fn collapse_dot_segments(path : String) -> String {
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
fn has_url_scheme_prefix(s : String) -> Bool {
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
fn resolve_url_against_base(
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

///|
fn install_host_bindings(ctx : @qjs.Context) -> Result[Unit, String] {
  // 1. UTF-8 encode (native webstd/core UTF-8)
  if !ctx.define_function("__ciallo_host.utf8_encode", fn(c, _this, args) {
      let text = if args.is_empty() {
        ""
      } else {
        match c.try_to_string(args[0]) {
          Ok(s) => s
          Err(e) => return Err(e.message())
        }
      }
      Ok(c.new_uint8_array(@utf8.encode(text)))
    }) {
    return Err("failed to define __ciallo_host.utf8_encode")
  }

  // 2. UTF-8 decode (fatal or lossy)
  if !ctx.define_function("__ciallo_host.utf8_decode", fn(c, _this, args) {
      if args.is_empty() {
        return Ok(c.new_string(""))
      }
      let bytes = match args[0].to_bytes(c) {
        Ok(b) => b
        Err(e) => return Err("TypeError: expected binary view: \{e.message()}")
      }
      let fatal = if args.length() > 1 {
        match args[1].try_to_bool(c) {
          Ok(b) => b
          Err(e) => return Err(e.message())
        }
      } else {
        false
      }
      let decoded = if fatal {
        @utf8.decode(bytes) catch {
          _ => return Err("TypeError: The encoded data was not valid utf-8")
        }
      } else {
        @utf8.decode_lossy(bytes)
      }
      Ok(c.new_string(decoded))
    }) {
    return Err("failed to define __ciallo_host.utf8_decode")
  }

  // 3. WHATWG URL parser backed by unmbt/webstd/url
  if !ctx.define_function("__ciallo_host.parse_url", fn(c, _this, args) {
      if args.is_empty() {
        return Err("TypeError: URL requires input string")
      }
      let raw = match c.try_to_string(args[0]) {
        Ok(s) => s
        Err(e) => return Err(e.message())
      }
      let base_opt : String? = if args.length() > 1 &&
        !args[1].is_undefined() &&
        !args[1].is_null() {
        match c.try_to_string(args[1]) {
          Ok(s) => Some(s)
          Err(e) => return Err(e.message())
        }
      } else {
        None
      }
      let (parsed, hash) = match resolve_url_against_base(raw, base_opt) {
        Ok(pair) => pair
        Err(msg) => return Err(msg)
      }
      let arr = c.new_array()
      if arr.is_exception() {
        arr.destroy()
        return Err(c.exception_message())
      }
      let parts : Array[String] = [
        parsed.scheme,
        parsed.host,
        parsed.hostname(),
        parsed.port(),
        parsed.path,
        if parsed.raw_query.is_empty() {
          ""
        } else {
          "?\{parsed.raw_query}"
        },
        hash,
      ]
      for i in 0..<parts.length() {
        let s = c.new_string(parts[i])
        if s.is_exception() {
          s.destroy()
          arr.destroy()
          return Err(c.exception_message())
        }
        let st = arr.set_index(c, i.reinterpret_as_uint(), s)
        s.destroy()
        if st < 0 {
          arr.destroy()
          return Err(c.exception_message())
        }
      }
      Ok(arr)
    }) {
    return Err("failed to define __ciallo_host.parse_url")
  }

  // 4. CSPRNG random bytes
  if !ctx.define_function("__ciallo_host.random_bytes", fn(c, _this, args) {
      let n = if args.is_empty() {
        0
      } else {
        match args[0].try_to_int32(c) {
          Ok(v) => v
          Err(e) => return Err(e.message())
        }
      }
      match host_random_bytes(n) {
        Ok(bytes) => Ok(c.new_uint8_array(bytes))
        Err(msg) => Err(msg)
      }
    }) {
    return Err("failed to define __ciallo_host.random_bytes")
  }

  // 5. CSPRNG RFC 4122 v4 UUID
  if !ctx.define_function("__ciallo_host.random_uuid", fn(c, _this, _args) {
      match host_random_uuid() {
        Ok(id) => Ok(c.new_string(id))
        Err(msg) => Err(msg)
      }
    }) {
    return Err("failed to define __ciallo_host.random_uuid")
  }

  // 6. SHA-256 / SHA-512 backed by unmbt/webstd/crypto
  if !ctx.define_function("__ciallo_host.digest", fn(c, _this, args) {
      if args.length() < 2 {
        return Err("TypeError: digest requires algorithm and data")
      }
      let alg = match c.try_to_string(args[0]) {
        Ok(s) => s.to_upper()
        Err(e) => return Err(e.message())
      }
      let data = match args[1].to_bytes(c) {
        Ok(b) => b
        Err(e) => return Err("TypeError: expected binary view: \{e.message()}")
      }
      match alg {
        "SHA-256" => Ok(c.new_uint8_array(@crypto.sha256(data)))
        "SHA-512" => Ok(c.new_uint8_array(@crypto.sha512(data)))
        _ => Err("NotSupportedError: unsupported digest algorithm: \{alg}")
      }
    }) {
    return Err("failed to define __ciallo_host.digest")
  }

  // 7. HMAC-SHA256 sign/verify backed by unmbt/webstd/crypto
  if !ctx.define_function("__ciallo_host.hmac_sha256", fn(c, _this, args) {
      if args.length() < 2 {
        return Err("TypeError: hmac_sha256 requires key and data")
      }
      let key = match args[0].to_bytes(c) {
        Ok(b) => b
        Err(e) => return Err("TypeError: invalid key bytes: \{e.message()}")
      }
      let data = match args[1].to_bytes(c) {
        Ok(b) => b
        Err(e) => return Err("TypeError: invalid data bytes: \{e.message()}")
      }
      Ok(c.new_uint8_array(@crypto.hmac_sha256(key~, data~)))
    }) {
    return Err("failed to define __ciallo_host.hmac_sha256")
  }

  if !ctx.define_function("__ciallo_host.ct_equal", fn(c, _this, args) {
      if args.length() < 2 {
        return Ok(c.new_bool(false))
      }
      let a = match args[0].to_bytes(c) {
        Ok(b) => b
        Err(_) => return Ok(c.new_bool(false))
      }
      let b = match args[1].to_bytes(c) {
        Ok(b) => b
        Err(_) => return Ok(c.new_bool(false))
      }
      Ok(c.new_bool(@crypto.constant_time_equal(a, b)))
    }) {
    return Err("failed to define __ciallo_host.ct_equal")
  }

  // 8. Base64 encode/decode (for btoa / atob)
  if !ctx.define_function("__ciallo_host.base64_encode", fn(c, _this, args) {
      let bytes = if args.is_empty() {
        b""
      } else {
        match args[0].to_bytes(c) {
          Ok(b) => b
          Err(e) => return Err("TypeError: invalid bytes: \{e.message()}")
        }
      }
      Ok(c.new_string(@base64.encode(bytes)))
    }) {
    return Err("failed to define __ciallo_host.base64_encode")
  }

  if !ctx.define_function("__ciallo_host.base64_decode", fn(c, _this, args) {
      if args.is_empty() {
        return Ok(c.new_uint8_array(b""))
      }
      let encoded = match c.try_to_string(args[0]) {
        Ok(s) => s
        Err(e) => return Err(e.message())
      }
      let decoded = @base64.decode(encoded) catch {
        _ => return Err("InvalidCharacterError: invalid base64 string")
      }
      Ok(c.new_uint8_array(decoded))
    }) {
    return Err("failed to define __ciallo_host.base64_decode")
  }

  // 9. Monotonic clock in milliseconds (drives performance.now() and JS timer queue)
  if !ctx.define_function("__ciallo_host.now_ms", fn(c, _this, _args) {
      Ok(c.new_float64(@async.now().to_double()))
    }) {
    return Err("failed to define __ciallo_host.now_ms")
  }

  // 10. Silent console sink (never pollutes stdout/MCP streams)
  if !ctx.define_function("__ciallo_host.console_log", fn(c, _this, _args) {
      Ok(c.undefined())
    }) {
    return Err("failed to define __ciallo_host.console_log")
  }

  Ok(())
}
