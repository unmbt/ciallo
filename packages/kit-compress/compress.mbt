///|
pub using @codec {
  type CompressError,
  crc32,
  crc32_update,
  adler32,
  adler32_update,
  deflate_raw,
  inflate_raw,
  gzip_compress,
  gzip_decompress,
  zlib_compress,
  zlib_decompress,
  type GzipStreamEncoder,
  type ZlibStreamEncoder,
  type InflateStreamDecoder,
}

///|
/// Supported HTTP `Content-Encoding` algorithms ordered by priority (`Br > Gzip > Deflate > Identity`).
/// Note: `ContentEncoding::Br` is included for `Accept-Encoding` negotiation parity (`negotiate_encoding`)
/// and build-time precompressed `.br` static serving via `unmbt/ciallo-static`. Runtime dynamic
/// `compress_response` encodes `Gzip` and `Deflate` only.
#derive(Debug, Eq)
pub(all) enum ContentEncoding {
  Br
  Gzip
  Deflate
  Identity
}

///|
pub fn ContentEncoding::as_header_value(self : ContentEncoding) -> String {
  match self {
    Br => "br"
    Gzip => "gzip"
    Deflate => "deflate"
    Identity => "identity"
  }
}

///|
fn encoding_priority(enc : ContentEncoding) -> Int32 {
  match enc {
    Br => 4
    Gzip => 3
    Deflate => 2
    Identity => 1
  }
}

///|
fn parse_q(raw : StringView) -> Double {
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
/// RFC 9110 §12.5.3 `Accept-Encoding` quality-value negotiation.
/// Respects explicit `q=0` rejections, `*` wildcards, and breaks ties using `br > gzip > deflate > identity`.
pub fn negotiate_encoding(
  accept_encoding : StringView,
  supported~ : Array[ContentEncoding] = [Gzip, Deflate],
) -> ContentEncoding? {
  if accept_encoding.trim().is_empty() || supported.is_empty() {
    return None
  }
  let explicit : Map[String, Double] = Map([])
  let mut star_q : Double? = None
  for item in accept_encoding.split(",") {
    let trimmed = item.trim()
    if trimmed.is_empty() {
      continue
    }
    let mut token = ""
    let mut q = 1.0
    let mut first = true
    for part in trimmed.split(";") {
      let p = part.trim()
      if first {
        token = p.to_lower().to_owned()
        first = false
      } else if p.has_prefix("q=") || p.has_prefix("Q=") {
        q = parse_q(p[2:])
      }
    }
    if q < 0.0 || token.is_empty() {
      continue
    }
    if token == "*" {
      star_q = Some(q)
    } else if token == "x-gzip" {
      explicit["gzip"] = q
    } else {
      explicit[token] = q
    }
  }
  let mut best : ContentEncoding? = None
  let mut best_q = 0.0
  let mut best_prio = -1
  for cand in supported {
    if cand == Identity {
      continue
    }
    let key = cand.as_header_value()
    let eff_q = match explicit.get(key) {
      Some(q) => q
      None => star_q.unwrap_or(0.0)
    }
    if eff_q <= 0.0 {
      continue
    }
    let prio = encoding_priority(cand)
    if eff_q > best_q || (eff_q == best_q && prio > best_prio) {
      best = Some(cand)
      best_q = eff_q
      best_prio = prio
    }
  }
  let eff_identity = match explicit.get("identity") {
    Some(q) => q
    None => star_q.unwrap_or(0.0)
  }
  if eff_identity > best_q {
    return None
  }
  best
}

///|
/// Response compression policy options.
///
/// Dynamic compression encodes `Gzip` and `Deflate` at runtime (including streaming `Z_SYNC_FLUSH`).
/// Brotli (`ContentEncoding::Br`) is not dynamically encoded at runtime; precompressed `.br` assets
/// are served with zero CPU overhead via `unmbt/ciallo-static`.
#derive(Debug, Eq)
pub(all) struct CompressOptions {
  /// Minimum payload byte threshold for buffered responses (default `1024`).
  min_bytes : Int32
  /// Enabled server-side dynamic encodings (default `[Gzip, Deflate]`; `Br` is ignored by runtime encoders).
  encodings : Array[ContentEncoding]
  /// Whether to compress `Body::Stream` incrementally with `Z_SYNC_FLUSH` (default `true`).
  compress_streams : Bool
  /// Whether to compress `text/event-stream` (SSE) streams using per-chunk `Z_SYNC_FLUSH` (default `false`).
  compress_sse : Bool
  /// Anti-BREACH protection: skips compressing dynamic responses carrying `Set-Cookie` or
  /// non-public responses to requests carrying `Cookie`/`Authorization` (default `true`).
  breach_protection : Bool
}

///|
pub fn CompressOptions::CompressOptions(
  min_bytes~ : Int32 = 1024,
  encodings~ : Array[ContentEncoding] = [Gzip, Deflate],
  compress_streams~ : Bool = true,
  compress_sse~ : Bool = false,
  breach_protection~ : Bool = true,
) -> CompressOptions {
  {
    min_bytes: if min_bytes < 0 {
      0
    } else {
      min_bytes
    },
    encodings: encodings.copy(),
    compress_streams,
    compress_sse,
    breach_protection,
  }
}

///|
fn extract_media_type(ct : String) -> String {
  let lower = ct.to_lower()
  match lower.find(";") {
    Some(idx) => lower[:idx].trim().to_owned()
    None => lower.trim().to_owned()
  }
}

///|
fn is_incompressible_mime(media : String) -> Bool {
  if media.is_empty() {
    return false
  }
  if media == "image/svg+xml" {
    return false
  }
  media.has_prefix("image/") ||
  media.has_prefix("audio/") ||
  media.has_prefix("video/") ||
  media.has_prefix("font/") ||
  media == "application/wasm" ||
  media == "application/zip" ||
  media == "application/gzip" ||
  media == "application/x-gzip" ||
  media == "application/x-br" ||
  media == "application/zstd" ||
  media == "application/pdf" ||
  media == "application/octet-stream"
}

///|
fn cache_control_has_directive(cc : String, target : String) -> Bool {
  let low = cc.to_lower()
  for part in low.split(",") {
    let dir = part.trim().to_owned()
    if dir == target || dir.has_prefix("\{target}=") {
      return true
    }
  }
  false
}

///|
fn is_breach_sensitive(req : @http.Request, resp : @http.Response) -> Bool {
  if !resp.cookies.is_empty() || resp.headers.has("set-cookie") {
    return true
  }
  let has_auth_or_cookie = req.headers.has("cookie") ||
    req.headers.has("authorization")
  if !has_auth_or_cookie {
    return false
  }
  // Explicitly public cacheable assets are safe to compress even if the browser sends a Cookie
  match resp.headers.get("cache-control") {
    Some(cc) if cache_control_has_directive(cc, "public") => false
    _ => true
  }
}

///|
fn weaken_etag_if_strong(headers : @http.Headers) -> Unit {
  match headers.get("etag") {
    Some(tag) => {
      let trimmed = tag.trim().to_owned()
      if trimmed.has_prefix("\"") && !trimmed.has_prefix("W/") {
        headers.set("etag", "W/\{trimmed}")
      }
    }
    None => ()
  }
}

///|
fn wrap_compressed_stream(
  stream : @http.ByteStream,
  encoding : ContentEncoding,
) -> @http.ByteStream {
  let done : Ref[Bool] = { val: false, }
  match encoding {
    Gzip => {
      let enc = @codec.GzipStreamEncoder::GzipStreamEncoder()
      @http.ByteStream::ByteStream(
        next_chunk=() => {
          if done.val {
            return None
          }
          for ;; {
            match (stream.next_chunk)() {
              Some(chunk) =>
                if chunk.is_empty() {
                  continue
                } else {
                  let out = enc.push(chunk[:])
                  if !out.is_empty() {
                    return Some(out)
                  }
                }
              None => {
                done.val = true
                let trailer = enc.finish()
                return if trailer.is_empty() { None } else { Some(trailer) }
              }
            }
          }
        },
        cancel=reason => {
          done.val = true
          (stream.cancel)(reason)
        },
      )
    }
    _ => {
      let enc = @codec.ZlibStreamEncoder::ZlibStreamEncoder()
      @http.ByteStream::ByteStream(
        next_chunk=() => {
          if done.val {
            return None
          }
          for ;; {
            match (stream.next_chunk)() {
              Some(chunk) =>
                if chunk.is_empty() {
                  continue
                } else {
                  let out = enc.push(chunk[:])
                  if !out.is_empty() {
                    return Some(out)
                  }
                }
              None => {
                done.val = true
                let trailer = enc.finish()
                return if trailer.is_empty() { None } else { Some(trailer) }
              }
            }
          }
        },
        cancel=reason => {
          done.val = true
          (stream.cancel)(reason)
        },
      )
    }
  }
}

///|
/// Applies HTTP response compression to `resp` according to `req` headers and `options`.
pub fn compress_response(
  req : @http.Request,
  resp : @http.Response,
  options~ : CompressOptions = CompressOptions::CompressOptions(),
) -> @http.Response {
  // Never compress 1xx, 204, 206 Partial Content, 304, or Content-Range responses
  if resp.status < 200 ||
    resp.status == 204 ||
    resp.status == 206 ||
    resp.status == 304 ||
    resp.headers.has("content-range") {
    return resp
  }
  if req.meth != @http.Method::Head && resp.body.is_empty() {
    return resp
  }
  // Never double-compress
  match resp.headers.get("content-encoding") {
    Some(ce) => {
      let low = ce.trim().to_lower()
      if !low.is_empty() && low != "identity" {
        return resp
      }
    }
    None => ()
  }
  // Respect Cache-Control: no-transform
  match resp.headers.get("cache-control") {
    Some(cc) if cache_control_has_directive(cc, "no-transform") => return resp
    _ => ()
  }
  // Inspect media type (skip SSE unless explicitly enabled; skip high-entropy binary MIME)
  let media = match resp.headers.get("content-type") {
    Some(ct) => extract_media_type(ct)
    None => ""
  }
  if media == "text/event-stream" && !options.compress_sse {
    return resp
  }
  if is_incompressible_mime(media) {
    return resp
  }
  // Anti-BREACH guard for sensitive responses
  if options.breach_protection && is_breach_sensitive(req, resp) {
    return resp
  }

  // Supported algorithms that have a runtime encoder (gzip / deflate)
  let available : Array[ContentEncoding] = []
  for enc in options.encodings {
    match enc {
      Gzip | Deflate => available.push(enc)
      Br | Identity => ()
    }
  }
  if available.is_empty() {
    return resp
  }

  // RFC 9110 §9.3.2: HEAD responses keep Vary: Accept-Encoding aligned with GET without altering the body
  if req.meth == @http.Method::Head {
    let below_min = match resp.headers.get("content-length") {
      Some(cl) => {
        let n = @string.parse_int(cl.trim().to_owned()) catch {
          _ => options.min_bytes
        }
        n < options.min_bytes
      }
      None => false
    }
    if below_min {
      return resp
    }
    let headers = resp.headers.clone()
    headers.append_vary("Accept-Encoding")
    return @http.Response::Response(
      status=resp.status,
      headers~,
      cookies=resp.cookies.copy(),
      body=resp.body,
      normalized=resp.normalized,
    )
  }

  let negotiated = match req.headers.get("accept-encoding") {
    Some(ae) => negotiate_encoding(ae[:], supported=available)
    None => None
  }

  // Always add deduplicated Vary: Accept-Encoding when representation is eligible for negotiation
  match resp.body {
    @http.Body::Empty => resp
    @http.Body::Bytes(raw) => {
      if raw.length() < options.min_bytes {
        return resp
      }
      let headers = resp.headers.clone()
      headers.append_vary("Accept-Encoding")
      match negotiated {
        None =>
          @http.Response::Response(
            status=resp.status,
            headers~,
            cookies=resp.cookies.copy(),
            body=resp.body,
            normalized=resp.normalized,
          )
        Some(enc) => {
          let compressed = match enc {
            Gzip => @codec.gzip_compress(raw[:])
            _ => @codec.zlib_compress(raw[:])
          }
          if compressed.length() >= raw.length() {
            return @http.Response::Response(
              status=resp.status,
              headers~,
              cookies=resp.cookies.copy(),
              body=resp.body,
              normalized=resp.normalized,
            )
          }
          headers.set("content-encoding", enc.as_header_value())
          headers.set("content-length", compressed.length().to_string())
          weaken_etag_if_strong(headers)
          @http.Response::Response(
            status=resp.status,
            headers~,
            cookies=resp.cookies.copy(),
            body=@http.Body::Bytes(compressed),
            normalized=resp.normalized,
          )
        }
      }
    }
    @http.Body::Text(s) => {
      let raw = @utf8.encode(s)
      if raw.length() < options.min_bytes {
        return resp
      }
      let headers = resp.headers.clone()
      headers.append_vary("Accept-Encoding")
      match negotiated {
        None =>
          @http.Response::Response(
            status=resp.status,
            headers~,
            cookies=resp.cookies.copy(),
            body=resp.body,
            normalized=resp.normalized,
          )
        Some(enc) => {
          let compressed = match enc {
            Gzip => @codec.gzip_compress(raw[:])
            _ => @codec.zlib_compress(raw[:])
          }
          if compressed.length() >= raw.length() {
            return @http.Response::Response(
              status=resp.status,
              headers~,
              cookies=resp.cookies.copy(),
              body=resp.body,
              normalized=resp.normalized,
            )
          }
          headers.set("content-encoding", enc.as_header_value())
          headers.set("content-length", compressed.length().to_string())
          weaken_etag_if_strong(headers)
          @http.Response::Response(
            status=resp.status,
            headers~,
            cookies=resp.cookies.copy(),
            body=@http.Body::Bytes(compressed),
            normalized=resp.normalized,
          )
        }
      }
    }
    @http.Body::Stream(stream) => {
      if !options.compress_streams {
        return resp
      }
      let headers = resp.headers.clone()
      headers.append_vary("Accept-Encoding")
      match negotiated {
        None =>
          @http.Response::Response(
            status=resp.status,
            headers~,
            cookies=resp.cookies.copy(),
            body=resp.body,
            normalized=resp.normalized,
          )
        Some(enc) => {
          headers.set("content-encoding", enc.as_header_value())
          headers.remove("content-length")
          weaken_etag_if_strong(headers)
          @http.Response::Response(
            status=resp.status,
            headers~,
            cookies=resp.cookies.copy(),
            body=@http.Body::Stream(wrap_compressed_stream(stream, enc)),
            normalized=resp.normalized,
          )
        }
      }
    }
  }
}

///|
/// Stage 7 (`MapResponse`) `CapabilityBundle` enabling transparent buffered and streaming
/// HTTP response compression with deduplicated `Vary` and anti-BREACH protection.
pub struct CompressBundle {
  options : CompressOptions
}

///|
pub fn CompressBundle::CompressBundle(
  options~ : CompressOptions = CompressOptions::CompressOptions(),
) -> CompressBundle {
  { options, }
}

///|
pub impl @core.CapabilityBundle for CompressBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-compress")
}

///|
pub impl @core.CapabilityBundle for CompressBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  let options = self.options
  ignore(
    app.on_map_response(scope=@core.Scope::Global, (ctx, resp) => {
      compress_response(ctx.request(), resp, options~)
    }),
  )
}

///|
/// Inbound HTTP request body decompression policy options with Zip Bomb protection.
#derive(Debug, Eq)
pub(all) struct RequestDecompressOptions {
  /// Maximum compressed inbound request bytes read before aborting with `413` (default `2 MiB`).
  max_compressed_bytes : Int64
  /// Maximum decompressed output bytes allowed before aborting with `413` (default `10 MiB`).
  max_output_bytes : Int32
  /// Maximum expansion ratio (`output_bytes / compressed_bytes`, default `100`; `0` disables ratio cap).
  max_ratio : Int32
  /// Accepted inbound `Content-Encoding` algorithms (default `[Gzip, Deflate]`).
  encodings : Array[ContentEncoding]
}

///|
pub fn RequestDecompressOptions::RequestDecompressOptions(
  max_compressed_bytes~ : Int64 = 2_097_152L,
  max_output_bytes~ : Int32 = 10_485_760,
  max_ratio~ : Int32 = 100,
  encodings~ : Array[ContentEncoding] = [Gzip, Deflate],
) -> RequestDecompressOptions {
  {
    max_compressed_bytes: if max_compressed_bytes < 0L {
      0L
    } else {
      max_compressed_bytes
    },
    max_output_bytes: if max_output_bytes < 0 {
      0
    } else {
      max_output_bytes
    },
    max_ratio: if max_ratio < 0 {
      0
    } else {
      max_ratio
    },
    encodings: encodings.copy(),
  }
}

///|
priv enum InboundEncodingDecision {
  PassThrough
  Decode(ContentEncoding)
  Unsupported(String)
}

///|
fn parse_inbound_content_encoding(
  raw : String,
  allowed : Array[ContentEncoding],
) -> InboundEncodingDecision {
  let low = raw.trim().to_lower().to_owned()
  if low.is_empty() || low == "identity" {
    return InboundEncodingDecision::PassThrough
  }
  let cand : ContentEncoding? = match low {
    "gzip" | "x-gzip" => Some(ContentEncoding::Gzip)
    "deflate" => Some(ContentEncoding::Deflate)
    _ => None
  }
  match cand {
    Some(enc) =>
      if allowed.contains(enc) {
        InboundEncodingDecision::Decode(enc)
      } else {
        InboundEncodingDecision::Unsupported(raw.trim().to_owned())
      }
    None => InboundEncodingDecision::Unsupported(raw.trim().to_owned())
  }
}

///|
/// Stage 1 (`Request`) `CapabilityBundle` that transparently decompresses `Content-Encoding: gzip | deflate`
/// request bodies before routing & JSON/Schema extraction, enforcing `max_compressed_bytes`,
/// `max_output_bytes`, and `max_ratio` (returning RFC 9457 `413` on zip bombs, `415` on unsupported/multi-layer
/// `Content-Encoding`, and `400` on corrupt streams).
pub struct RequestDecompressBundle {
  options : RequestDecompressOptions
}

///|
pub fn RequestDecompressBundle::RequestDecompressBundle(
  options~ : RequestDecompressOptions = RequestDecompressOptions::RequestDecompressOptions(),
) -> RequestDecompressBundle {
  { options, }
}

///|
pub impl @core.CapabilityBundle for RequestDecompressBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-request-decompress")
}

///|
pub impl @core.CapabilityBundle for RequestDecompressBundle with fn install(
  self,
  app,
) -> Unit raise @core.AppBuildError {
  let options = self.options
  ignore(
    app.on_request(ctx => {
      let raw_ce = match ctx.header("content-encoding") {
        Some(v) => v
        None => return None
      }
      let enc = match
        parse_inbound_content_encoding(raw_ce, options.encodings) {
        InboundEncodingDecision::PassThrough => return None
        InboundEncodingDecision::Decode(e) => e
        InboundEncodingDecision::Unsupported(coding) =>
          raise @core.HttpError::unsupported_media_type(
            "unsupported Content-Encoding: \{coding}",
          )
      }
      let compressed = ctx.bytes(max_bytes=options.max_compressed_bytes)
      if compressed.is_empty() {
        ctx.replace_request_body(
          @http.Body::Empty,
          remove_content_encoding=true,
        )
        return None
      }
      let decompressed = try {
        match enc {
          ContentEncoding::Gzip =>
            @codec.gzip_decompress(
              compressed[:],
              max_output_bytes=options.max_output_bytes,
              max_ratio=options.max_ratio,
            )
          _ =>
            @codec.zlib_decompress(
              compressed[:],
              max_output_bytes=options.max_output_bytes,
              max_ratio=options.max_ratio,
            )
        }
      } catch {
        @codec.CompressError::OutputLimitExceeded(limit~) =>
          raise @core.HttpError::payload_too_large(limit.to_int64())
        @codec.CompressError::InvalidHeader(msg) =>
          raise @core.HttpError::bad_request(
            "invalid \{enc.as_header_value()} request header: \{msg}",
          )
        @codec.CompressError::CorruptStream(msg) =>
          raise @core.HttpError::bad_request(
            "corrupt \{enc.as_header_value()} request body: \{msg}",
          )
        @codec.CompressError::ChecksumMismatch(..) =>
          raise @core.HttpError::bad_request(
            "\{enc.as_header_value()} request body checksum mismatch",
          )
        @codec.CompressError::.. =>
          raise @core.HttpError::bad_request(
            "failed to decompress \{enc.as_header_value()} request body",
          )
      }
      ctx.replace_request_body(
        @http.Body::Bytes(decompressed),
        remove_content_encoding=true,
      )
      None
    }),
  )
}
