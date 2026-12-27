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
      let (parsed, hash) = match
        @wintertc.resolve_url_against_base(raw, base_opt) {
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
      match @wintertc.host_random_bytes(n) {
        Ok(bytes) => Ok(c.new_uint8_array(bytes))
        Err(msg) => Err(msg)
      }
    }) {
    return Err("failed to define __ciallo_host.random_bytes")
  }

  // 5. CSPRNG RFC 4122 v4 UUID
  if !ctx.define_function("__ciallo_host.random_uuid", fn(c, _this, _args) {
      match @wintertc.host_random_uuid() {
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
