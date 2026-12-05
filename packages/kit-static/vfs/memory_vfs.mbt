///|
/// Immutable static asset entry supporting raw bytes, precompressed `.br`/`.gz` variants,
/// strong ETag, last-modified epoch seconds, and optional per-asset `Cache-Control`.
#derive(Debug, Eq)
pub(all) struct EmbeddedAsset {
  path : String
  bytes : Bytes
  content_type : String
  etag : String
  last_modified_secs : Int64?
  br_bytes : Bytes?
  gzip_bytes : Bytes?
  cache_control : String?
}

///|
/// Computes a strong RFC 9110 ETag `"\"sha256-...\""` from raw bytes.
pub fn compute_strong_etag(data : BytesView) -> String {
  let digest = @crypto.sha256_hex(data)
  "\"sha256-\{digest[:32]}\""
}

///|
pub fn EmbeddedAsset::EmbeddedAsset(
  path~ : String,
  bytes~ : Bytes,
  content_type? : String,
  etag? : String,
  last_modified_secs? : Int64,
  br_bytes? : Bytes,
  gzip_bytes? : Bytes,
  cache_control? : String,
) -> EmbeddedAsset {
  let norm = validate_normalized_path(path[:]).unwrap_or(path)
  let ct = match content_type {
    Some(c) => c
    None => mime_for_path(norm[:])
  }
  let tag = match etag {
    Some(e) => e
    None => compute_strong_etag(bytes[:])
  }
  {
    path: norm,
    bytes,
    content_type: ct,
    etag: tag,
    last_modified_secs,
    br_bytes,
    gzip_bytes,
    cache_control,
  }
}

///|
/// Convenience constructor for UTF-8 text embedded assets (HTML, JS, CSS, JSON, SVG).
pub fn EmbeddedAsset::from_text(
  path~ : String,
  text~ : String,
  content_type? : String,
  etag? : String,
  last_modified_secs? : Int64,
  br_bytes? : Bytes,
  gzip_bytes? : Bytes,
  cache_control? : String,
) -> EmbeddedAsset {
  EmbeddedAsset::EmbeddedAsset(
    path~,
    bytes=@utf8.encode(text),
    content_type?,
    etag?,
    last_modified_secs?,
    br_bytes?,
    gzip_bytes?,
    cache_control?,
  )
}

///|
/// Four-target pure-core in-memory asset store backed by a normalized path map.
#derive(Debug, Eq)
pub struct MemoryAssetSource {
  priv assets : Map[String, EmbeddedAsset]
}

///|
pub fn MemoryAssetSource::MemoryAssetSource(
  assets~ : Array[EmbeddedAsset] = [],
) -> MemoryAssetSource {
  let map : Map[String, EmbeddedAsset] = Map([])
  for asset in assets {
    let key = validate_normalized_path(asset.path[:]).unwrap_or(asset.path)
    map[key] = { ..asset, path: key, }
  }
  { assets: map, }
}

///|
pub fn MemoryAssetSource::from_map(
  assets : Map[String, EmbeddedAsset],
) -> MemoryAssetSource {
  let map : Map[String, EmbeddedAsset] = Map([])
  assets.each((k, v) => {
    let key = validate_normalized_path(k[:]).unwrap_or(k)
    map[key] = { ..v, path: key, }
  })
  { assets: map, }
}

///|
pub fn MemoryAssetSource::with_asset(
  self : MemoryAssetSource,
  asset : EmbeddedAsset,
) -> MemoryAssetSource {
  let key = validate_normalized_path(asset.path[:]).unwrap_or(asset.path)
  self.assets[key] = { ..asset, path: key, }
  self
}

///|
pub fn MemoryAssetSource::get(
  self : MemoryAssetSource,
  normalized_path : String,
) -> EmbeddedAsset? {
  self.assets.get(normalized_path)
}

///|
pub fn MemoryAssetSource::has(
  self : MemoryAssetSource,
  normalized_path : String,
) -> Bool {
  self.assets.contains(normalized_path)
}

///|
pub fn MemoryAssetSource::paths(self : MemoryAssetSource) -> Array[String] {
  let out : Array[String] = []
  self.assets.each((k, _) => out.push(k))
  out
}

///|
fn variant_etag(base_etag : String, encoding : String?) -> String {
  match encoding {
    None => base_etag
    Some(enc) =>
      if base_etag.length() >= 2 &&
        base_etag.has_prefix("\"") &&
        base_etag.has_suffix("\"") {
        let inner = base_etag[:base_etag.length() - 1].to_owned()
        "\{inner}-\{enc}\""
      } else {
        base_etag
      }
  }
}

///|
/// Pure RFC 9110 static response builder supporting:
/// - `GET` & `HEAD`
/// - `ETag` / `If-None-Match` (`304 Not Modified`)
/// - `Last-Modified` / `If-Modified-Since` (`304 Not Modified`)
/// - `Range: bytes=...` + `If-Range` (`206 Partial Content` / `416 Range Not Satisfiable`)
/// - Precompressed `.br` / `.gz` content negotiation + deduplicated `Vary: Accept-Encoding`
/// - Immutable `Cache-Control` for fingerprinted asset prefixes
pub fn serve_embedded_asset(
  req : @http.Request,
  asset : EmbeddedAsset,
  default_cache_control~ : String? = Some("public, max-age=0, must-revalidate"),
  immutable_prefixes~ : Array[String] = [
    "/_nuxt/", "/_next/static/", "/assets/",
  ],
  precompressed~ : Bool = true,
) -> @http.Response {
  let is_head = req.meth == @http.Method::Head
  let headers = @http.Headers::Headers()
  headers.set("content-type", asset.content_type)
  headers.set("accept-ranges", "bytes")

  // Cache-Control resolution: explicit asset override > immutable prefix > default
  match asset.cache_control {
    Some(cc) => headers.set("cache-control", cc)
    None =>
      if is_immutable_asset_path(asset.path[:], immutable_prefixes) {
        headers.set("cache-control", "public, max-age=31536000, immutable")
      } else {
        match default_cache_control {
          Some(cc) => headers.set("cache-control", cc)
          None => ()
        }
      }
  }

  match asset.last_modified_secs {
    Some(lm) => headers.set("last-modified", format_http_date(lm))
    None => ()
  }

  let has_range = req.headers.get("range") is Some(_)
  let has_br = precompressed && asset.br_bytes is Some(_)
  let has_gz = precompressed && asset.gzip_bytes is Some(_)
  if has_br || has_gz {
    headers.append_vary("Accept-Encoding")
  }

  // Only negotiate precompressed variant when not servicing a byte Range request
  // (range offsets are defined on the selected representation; serving uncompressed on Range is standard & safe)
  let chosen_enc : String? = if !has_range && (has_br || has_gz) {
    match req.headers.get("accept-encoding") {
      Some(ae) => choose_precompressed_encoding(ae[:], has_br~, has_gzip=has_gz)
      None => None
    }
  } else {
    None
  }

  let payload : Bytes = match chosen_enc {
    Some("br") => asset.br_bytes.unwrap_or(asset.bytes)
    Some("gzip") => asset.gzip_bytes.unwrap_or(asset.bytes)
    _ => asset.bytes
  }
  match chosen_enc {
    Some(enc) => headers.set("content-encoding", enc)
    None => ()
  }

  let effective_etag = variant_etag(asset.etag, chosen_enc)
  headers.set("etag", effective_etag)

  // RFC 9110 §13.2.2 conditional request precedence:
  // If-None-Match takes precedence over If-Modified-Since and compares strictly against
  // the selected representation's ETag (`effective_etag`).
  match req.headers.get("if-none-match") {
    Some(inm) =>
      if if_none_match_matches(inm[:], effective_etag[:]) {
        return @http.Response::Response(
          status=304,
          headers~,
          body=@http.Body::Empty,
          normalized=true,
        )
      }
    None =>
      match (req.headers.get("if-modified-since"), asset.last_modified_secs) {
        (Some(ims), Some(lm)) =>
          match parse_http_date(ims[:]) {
            Some(ims_secs) if lm <= ims_secs =>
              return @http.Response::Response(
                status=304,
                headers~,
                body=@http.Body::Empty,
                normalized=true,
              )
            _ => ()
          }
        _ => ()
      }
  }

  let total_len = payload.length().to_int64()

  // RFC 9110 §14.2 Range + §13.1.5 If-Range
  match req.headers.get("range") {
    Some(range_hdr) => {
      let range_allowed = match req.headers.get("if-range") {
        Some(ir) =>
          if_range_matches(ir[:], effective_etag[:], asset.last_modified_secs)
        None => true
      }
      if range_allowed {
        match parse_single_byte_range(range_hdr[:], total_len) {
          Valid(r) => {
            let start_i = r.start.to_int()
            let end_i = r.end.to_int()
            let slice = payload[start_i:end_i + 1].to_owned()
            headers.set(
              "content-range",
              "bytes \{r.start}-\{r.end}/\{total_len}",
            )
            headers.set("content-length", slice.length().to_string())
            return @http.Response::Response(
              status=206,
              headers~,
              body=if is_head {
                @http.Body::Empty
              } else {
                @http.Body::Bytes(slice)
              },
              normalized=true,
            )
          }
          Unsatisfiable => {
            headers.set("content-range", "bytes */\{total_len}")
            headers.set("content-length", "0")
            return @http.Response::Response(
              status=416,
              headers~,
              body=@http.Body::Empty,
              normalized=true,
            )
          }
          Invalid => () // Per RFC 9110, ignore malformed/unsupported Range and serve full 200 OK
        }
      }
    }
    None => ()
  }

  headers.set("content-length", payload.length().to_string())
  @http.Response::Response(
    status=200,
    headers~,
    body=if is_head { @http.Body::Empty } else { @http.Body::Bytes(payload) },
    normalized=true,
  )
}
