///|
fn v8_runtime_err(message : String) -> @v8.V8Error {
  @v8.V8Error::RuntimeError(message~, stack="", line=-1, column=-1)
}

///|
fn set_host_fn(
  ctx : @v8.Context,
  obj : @v8.V8Value,
  name : String,
  handler : (@v8.Context, Array[@v8.V8Value]) -> @v8.V8Value raise @v8.V8Error,
) -> Unit raise @v8.V8Error {
  let f = ctx.new_value_fn(name~, handler)
  defer f.dispose()
  obj.set_property(ctx, name, f)
}

///|
/// Constructs a private JS object carrying all host-accelerated WinterTC
/// callbacks (`utf8_encode`, `utf8_decode`, `parse_url`, `random_bytes`,
/// `random_uuid`, `digest`, `hmac_sha256`, `ct_equal`, `base64_encode`,
/// `base64_decode`, `now_ms`, `console_log`) without ever touching `globalThis`.
fn build_v8_host_object(ctx : @v8.Context) -> @v8.V8Value raise @v8.V8Error {
  let obj = ctx.new_object()
  let mut keep = false
  defer (if !keep { obj.dispose() })

  // 1. UTF-8 encode (native core/encoding/utf8)
  set_host_fn(ctx, obj, "utf8_encode", (c, args) => {
    let text = if args.is_empty() { "" } else { args[0].to_string(c) }
    c.new_uint8_array(@utf8.encode(text))
  })

  // 2. UTF-8 decode (fatal or lossy)
  set_host_fn(ctx, obj, "utf8_decode", (c, args) => {
    if args.is_empty() {
      return c.new_string("")
    }
    let bytes = args[0].to_bytes(c)
    let fatal = if args.length() > 1 { args[1].to_bool(c) } else { false }
    let decoded = if fatal {
      @utf8.decode(bytes) catch {
        _ =>
          raise v8_runtime_err(
            "TypeError: The encoded data was not valid utf-8",
          )
      }
    } else {
      @utf8.decode_lossy(bytes)
    }
    c.new_string(decoded)
  })

  // 3. WHATWG URL parser backed by unmbt/webstd/url via ciallo-ssr-wintertc
  set_host_fn(ctx, obj, "parse_url", (c, args) => {
    if args.is_empty() {
      raise v8_runtime_err("TypeError: URL requires input string")
    }
    let raw = args[0].to_string(c)
    let base_opt : String? = if args.length() > 1 {
      match args[1].kind() {
        @v8.V8ValueKind::Undefined | @v8.V8ValueKind::Null => None
        _ => Some(args[1].to_string(c))
      }
    } else {
      None
    }
    let (parsed, hash) = match
      @wintertc.resolve_url_against_base(raw, base_opt) {
      Ok(pair) => pair
      Err(msg) => raise v8_runtime_err(msg)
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
    let arr = c.new_array(length=parts.length())
    let mut keep_arr = false
    defer (if !keep_arr { arr.dispose() })
    for i in 0..<parts.length() {
      let s = c.new_string(parts[i])
      defer s.dispose()
      arr.set_index(c, i, s)
    }
    keep_arr = true
    arr
  })

  // 4. CSPRNG random bytes
  set_host_fn(ctx, obj, "random_bytes", (c, args) => {
    let n = if args.is_empty() { 0 } else { args[0].to_int32(c) }
    match @wintertc.host_random_bytes(n) {
      Ok(bytes) => c.new_uint8_array(bytes)
      Err(msg) => raise v8_runtime_err(msg)
    }
  })

  // 5. CSPRNG RFC 4122 v4 UUID
  set_host_fn(ctx, obj, "random_uuid", (c, _args) => {
    match @wintertc.host_random_uuid() {
      Ok(id) => c.new_string(id)
      Err(msg) => raise v8_runtime_err(msg)
    }
  })

  // 6. SHA-256 / SHA-512 backed by unmbt/webstd/crypto
  set_host_fn(ctx, obj, "digest", (c, args) => {
    if args.length() < 2 {
      raise v8_runtime_err("TypeError: digest requires algorithm and data")
    }
    let alg = args[0].to_string(c).to_upper()
    let data = args[1].to_bytes(c)
    match alg {
      "SHA-256" => c.new_uint8_array(@crypto.sha256(data))
      "SHA-512" => c.new_uint8_array(@crypto.sha512(data))
      _ =>
        raise v8_runtime_err(
          "NotSupportedError: unsupported digest algorithm: \{alg}",
        )
    }
  })

  // 7. HMAC-SHA256 sign/verify backed by unmbt/webstd/crypto
  set_host_fn(ctx, obj, "hmac_sha256", (c, args) => {
    if args.length() < 2 {
      raise v8_runtime_err("TypeError: hmac_sha256 requires key and data")
    }
    let key = args[0].to_bytes(c)
    let data = args[1].to_bytes(c)
    c.new_uint8_array(@crypto.hmac_sha256(key~, data~))
  })

  set_host_fn(ctx, obj, "ct_equal", (c, args) => {
    if args.length() < 2 {
      return c.new_bool(false)
    }
    let a = args[0].to_bytes(c) catch { _ => return c.new_bool(false) }
    let b = args[1].to_bytes(c) catch { _ => return c.new_bool(false) }
    c.new_bool(@crypto.constant_time_equal(a, b))
  })

  // 8. Base64 encode/decode (for btoa / atob)
  set_host_fn(ctx, obj, "base64_encode", (c, args) => {
    let bytes = if args.is_empty() { b"" } else { args[0].to_bytes(c) }
    c.new_string(@base64.encode(bytes))
  })

  set_host_fn(ctx, obj, "base64_decode", (c, args) => {
    if args.is_empty() {
      return c.new_uint8_array(b"")
    }
    let encoded = args[0].to_string(c)
    let decoded = @base64.decode(encoded) catch {
      _ => raise v8_runtime_err("InvalidCharacterError: invalid base64 string")
    }
    c.new_uint8_array(decoded)
  })

  // 9. Monotonic clock in milliseconds (drives performance.now() and JS timer queue)
  set_host_fn(ctx, obj, "now_ms", (c, _args) => {
    c.new_number(@async.now().to_double())
  })

  // 10. Silent console sink (never pollutes stdout/MCP streams)
  set_host_fn(ctx, obj, "console_log", (c, _args) => c.undefined())

  keep = true
  obj
}
