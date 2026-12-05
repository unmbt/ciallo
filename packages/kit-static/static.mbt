///|
pub using @vfs {
  type EmbeddedAsset,
  type MemoryAssetSource,
  type ByteRange,
  type RangeParseResult,
  safe_normalize_path,
  validate_normalized_path,
  mime_for_path,
  is_immutable_asset_path,
  format_http_date,
  parse_http_date,
  if_none_match_matches,
  if_range_matches,
  parse_single_byte_range,
  choose_precompressed_encoding,
  compute_strong_etag,
  serve_embedded_asset,
}

///|
/// Unified static asset source abstraction implemented by both `MemoryAssetSource`
/// (compiled/embedded assets) and `FsAssetSource` (local filesystem on Native & Node/Bun).
pub(open) trait AssetSource {
  async fn load_asset(Self, normalized_path : String) -> @vfs.EmbeddedAsset?
}

///|
pub impl AssetSource for @vfs.MemoryAssetSource with fn load_asset(
  self,
  normalized_path,
) -> @vfs.EmbeddedAsset? {
  self.get(normalized_path)
}

///|
/// Filesystem-backed `AssetSource` with symlink-escape containment checks
/// and optional precompressed `.br`/`.gz` sibling lookup.
///
/// Target semantics:
/// - Supported on `--target native` and `--target js` (Node.js / Bun host filesystems).
/// - On `--target wasm` (where host filesystem access is not available), `load_asset`
///   intentionally returns `None`. Wasm / Edge production deployments MUST use
///   `MemoryAssetSource` with embedded precompressed assets instead.
pub struct FsAssetSource {
  root : String
  precompressed : Bool
  max_file_bytes : Int64
}

///|
pub fn FsAssetSource::FsAssetSource(
  root~ : String,
  precompressed~ : Bool = true,
  max_file_bytes~ : Int64 = 67_108_864L,
) -> FsAssetSource {
  { root, precompressed, max_file_bytes, }
}

///|
pub impl AssetSource for FsAssetSource with fn load_asset(self, normalized_path) -> @vfs.EmbeddedAsset? {
  fs_load_asset_impl(self, normalized_path)
}

///|
/// Static file middleware configuration.
#derive(Debug, Eq)
pub(all) struct StaticOptions {
  /// Mount URL prefix (default `"/"`).
  prefix : String
  /// Default file appended when a directory/root path is requested (default `Some("index.html")`).
  index_file : String?
  /// Optional SPA fallback asset path (e.g. `Some("/index.html")`) served when no asset matches.
  fallback_file : String?
  /// Default `Cache-Control` for non-immutable assets.
  cache_control : String?
  /// Prefixes automatically receiving `Cache-Control: public, max-age=31536000, immutable`.
  immutable_prefixes : Array[String]
  /// Whether to negotiate and serve precompressed `.br` / `.gz` variants.
  precompressed : Bool
}

///|
pub fn StaticOptions::StaticOptions(
  prefix~ : String = "/",
  index_file~ : String? = Some("index.html"),
  fallback_file? : String,
  cache_control~ : String? = Some("public, max-age=0, must-revalidate"),
  immutable_prefixes~ : Array[String] = [
    "/_nuxt/", "/_next/static/", "/assets/",
  ],
  precompressed~ : Bool = true,
) -> StaticOptions {
  let clean_prefix = match @vfs.safe_normalize_path(prefix[:]) {
    Some(p) => p
    None => "/"
  }
  {
    prefix: clean_prefix,
    index_file,
    fallback_file,
    cache_control,
    immutable_prefixes,
    precompressed,
  }
}

///|
fn strip_mount_prefix(normalized_path : String, prefix : String) -> String? {
  if prefix == "/" {
    return Some(normalized_path)
  }
  if normalized_path == prefix {
    return Some("/")
  }
  if normalized_path.has_prefix("\{prefix}/") {
    return Some(normalized_path[prefix.length():].to_owned())
  }
  None
}

///|
/// Attempts to serve a `GET`/`HEAD` request from `source` according to `options`.
/// Returns `None` when the method is not `GET`/`HEAD`, the path does not match `prefix`,
/// or no asset exists (allowing downstream API routes to handle the request).
/// Returns `400 Bad Request` when a path traversal or malformed encoding is detected under `prefix`.
pub async fn serve_static_request(
  req : @http.Request,
  source : &AssetSource,
  options~ : StaticOptions = StaticOptions::StaticOptions(),
) -> @http.Response? {
  if req.meth != @http.Method::Get && req.meth != @http.Method::Head {
    return None
  }
  let raw_path = req.url.path
  let normalized = match @vfs.safe_normalize_path(raw_path[:]) {
    Some(p) => p
    None =>
      return Some(@http.Response::text("invalid static asset path", status=400))
  }
  let rel_path = match strip_mount_prefix(normalized, options.prefix) {
    Some(r) => r
    None => return None
  }

  let mut asset = source.load_asset(rel_path)
  if asset is None {
    match options.index_file {
      Some(idx) if !idx.is_empty() => {
        let idx_clean = idx.trim(chars="/").to_owned()
        let candidate = if rel_path == "/" {
          "/\{idx_clean}"
        } else {
          "\{rel_path}/\{idx_clean}"
        }
        asset = source.load_asset(candidate)
      }
      _ => ()
    }
  }
  if asset is None {
    match options.fallback_file {
      Some(fb) =>
        match @vfs.safe_normalize_path(fb[:]) {
          Some(fb_norm) => asset = source.load_asset(fb_norm)
          None => ()
        }
      None => ()
    }
  }
  match asset {
    Some(found) =>
      Some(
        @vfs.serve_embedded_asset(
          req,
          found,
          default_cache_control=options.cache_control,
          immutable_prefixes=options.immutable_prefixes,
          precompressed=options.precompressed,
        ),
      )
    None => None
  }
}

///|
/// `CapabilityBundle` mounting static asset serving onto Stage 1 (`on_request`).
pub struct StaticBundle {
  source : &AssetSource
  options : StaticOptions
}

///|
pub fn StaticBundle::StaticBundle(
  source~ : &AssetSource,
  options~ : StaticOptions = StaticOptions::StaticOptions(),
) -> StaticBundle {
  { source, options, }
}

///|
pub impl @core.CapabilityBundle for StaticBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-static")
}

///|
pub impl @core.CapabilityBundle for StaticBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  let source = self.source
  let options = self.options
  ignore(
    app.on_request(ctx => serve_static_request(ctx.request(), source, options~)),
  )
}
