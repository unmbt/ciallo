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
  async fn serve_asset(
    Self,
    req : @http.Request,
    normalized_path : String,
    default_cache_control~ : String?,
    immutable_prefixes~ : Array[String],
    precompressed~ : Bool,
  ) -> @http.Response? = _
}

///|
impl AssetSource with fn serve_asset(
  self,
  req,
  normalized_path,
  default_cache_control~,
  immutable_prefixes~,
  precompressed~,
) -> @http.Response? {
  match self.load_asset(normalized_path) {
    Some(found) =>
      Some(
        @vfs.serve_embedded_asset(
          req,
          found,
          default_cache_control~,
          immutable_prefixes~,
          precompressed~,
        ),
      )
    None => None
  }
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
/// ETag & I/O semantics:
/// - `serve_asset` performs `stat`-first metadata resolution (`304`/`HEAD`/`416` do zero file reads)
///   and emits metadata-derived ETags (`"fs-<size>-<mtime_secs>-<mtime_subsec>[-enc]"`), streaming
///   file bytes asynchronously in 64 KiB chunks.
/// - `load_asset` loads the full `EmbeddedAsset` into memory (defaulting to SHA-256 ETags).
///
/// Target semantics:
/// - Supported on `--target native` and `--target js` (Node.js / Bun host filesystems).
/// - On `--target wasm` (where host filesystem access is not available), `load_asset` and
///   `serve_asset` intentionally return `None`. Wasm / Edge production deployments MUST use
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
pub impl AssetSource for FsAssetSource with fn serve_asset(
  self,
  req,
  normalized_path,
  default_cache_control~,
  immutable_prefixes~,
  precompressed~,
) -> @http.Response? {
  fs_serve_asset_impl(
    self,
    req,
    normalized_path,
    default_cache_control~,
    immutable_prefixes~,
    precompressed~,
  )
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
fn raw_path_matches_prefix(raw_path : String, prefix : String) -> Bool {
  if prefix == "/" {
    return true
  }
  raw_path == prefix || raw_path.has_prefix("\{prefix}/")
}

///|
fn last_segment_has_extension(path : String) -> Bool {
  let len = path.length()
  let mut i = len - 1
  while i >= 0 {
    let cu = path.code_unit_at(i)
    if cu == '/' {
      return false
    }
    if cu == '.' {
      // Treat hidden dotfile without extension as no extension; `.js`, `.css`, `.png` etc. have extension
      return i > 0 && path.code_unit_at(i - 1) != '/' && i < len - 1
    }
    i = i - 1
  }
  false
}

///|
fn accept_media_type_positive(raw : String, target : String) -> Bool {
  for entry in raw.split(",") {
    let trimmed = entry.trim()
    if trimmed.is_empty() {
      continue
    }
    let mut media = ""
    let mut q_positive = true
    let mut first = true
    for part in trimmed.split(";") {
      let p = part.trim()
      if first {
        media = p.to_lower().to_owned()
        first = false
      } else if p.has_prefix("q=") || p.has_prefix("Q=") {
        let q_str = p[2:].trim().to_owned()
        let q = @string.parse_double(q_str) catch { _ => -1.0 }
        if q.is_nan() || q <= 0.0 {
          q_positive = false
        }
      }
    }
    if media == target && q_positive {
      return true
    }
  }
  false
}

///|
fn accepts_html_fallback(req : @http.Request) -> Bool {
  match req.headers.get("accept") {
    None => false
    Some(raw) =>
      accept_media_type_positive(raw, "text/html") ||
      accept_media_type_positive(raw, "application/xhtml+xml")
  }
}

///|
fn path_has_dot_dot_segment(s : String) -> Bool {
  for slash_seg in s.split("/") {
    for seg in slash_seg.split("\\") {
      if seg == ".." {
        return true
      }
    }
  }
  false
}

///|
fn has_dot_dot_traversal(raw_path : String) -> Bool {
  if path_has_dot_dot_segment(raw_path) {
    return true
  }
  match (Some(@url.percent_decode(raw_path[:])) catch { _ => None }) {
    Some(decoded) => path_has_dot_dot_segment(decoded)
    None => false
  }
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
  serve_static_request_internal(
    req,
    source,
    options,
    include_fallback=true,
    strict_root_invalid_path=true,
  )
}

///|
async fn serve_static_request_internal(
  req : @http.Request,
  source : &AssetSource,
  options : StaticOptions,
  include_fallback~ : Bool,
  strict_root_invalid_path~ : Bool,
) -> @http.Response? {
  if req.meth != @http.Method::Get && req.meth != @http.Method::Head {
    return None
  }
  let raw_path = req.url.path
  // KIT-04: Match mount prefix BEFORE global path validation so unrelated API routes
  // are never blocked by static path normalization rules.
  if !raw_path_matches_prefix(raw_path, options.prefix) {
    return None
  }
  let normalized = match @vfs.safe_normalize_path(raw_path[:]) {
    Some(p) => p
    None =>
      if options.prefix == "/" &&
        !strict_root_invalid_path &&
        !has_dot_dot_traversal(raw_path) {
        // Under root prefix "/", let non-traversal special encodings (e.g. %5C in API params)
        // pass through to the application router instead of returning a premature 400.
        return None
      } else {
        return Some(
          @http.Response::text("invalid static asset path", status=400),
        )
      }
  }
  let rel_path = match strip_mount_prefix(normalized, options.prefix) {
    Some(r) => r
    None => return None
  }

  let mut resp = source.serve_asset(
    req,
    rel_path,
    default_cache_control=options.cache_control,
    immutable_prefixes=options.immutable_prefixes,
    precompressed=options.precompressed,
  )
  if resp is None {
    match options.index_file {
      Some(idx) if !idx.is_empty() => {
        let idx_clean = idx.trim(chars="/").to_owned()
        let candidate = if rel_path == "/" {
          "/\{idx_clean}"
        } else {
          "\{rel_path}/\{idx_clean}"
        }
        resp = source.serve_asset(
          req,
          candidate,
          default_cache_control=options.cache_control,
          immutable_prefixes=options.immutable_prefixes,
          precompressed=options.precompressed,
        )
      }
      _ => ()
    }
  }
  if resp is None && include_fallback {
    match options.fallback_file {
      Some(fb) =>
        match @vfs.safe_normalize_path(fb[:]) {
          Some(fb_norm) =>
            resp = source.serve_asset(
              req,
              fb_norm,
              default_cache_control=options.cache_control,
              immutable_prefixes=options.immutable_prefixes,
              precompressed=options.precompressed,
            )
          None => ()
        }
      None => ()
    }
  }
  resp
}

///|
/// `CapabilityBundle` mounting static asset serving onto Stage 1 (`on_request`)
/// and (when `fallback_file` is configured) SPA fallback onto `App::fallback`
/// so API routes are NEVER shadowed by SPA HTML fallback.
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
  // Stage 1: serve real static assets & directory index only (never swallow API routes!)
  ignore(
    app.on_request(ctx => {
      serve_static_request_internal(
        ctx.request(),
        source,
        options,
        include_fallback=false,
        strict_root_invalid_path=false,
      )
    }),
  )
  // Stage 5 fallback: serve SPA fallback_file ONLY for unmatched HTML navigation requests under prefix
  match options.fallback_file {
    Some(fb) =>
      ignore(
        app.fallback(ctx => {
          let req = ctx.request()
          if (req.meth == @http.Method::Get || req.meth == @http.Method::Head) &&
            raw_path_matches_prefix(req.url.path, options.prefix) &&
            accepts_html_fallback(req) {
            match @vfs.safe_normalize_path(req.url.path[:]) {
              Some(norm_path) =>
                if !last_segment_has_extension(norm_path) {
                  match @vfs.safe_normalize_path(fb[:]) {
                    Some(fb_norm) =>
                      match
                        source.serve_asset(
                          req,
                          fb_norm,
                          default_cache_control=options.cache_control,
                          immutable_prefixes=options.immutable_prefixes,
                          precompressed=options.precompressed,
                        ) {
                        Some(found_resp) => return found_resp
                        None => ()
                      }
                    None => ()
                  }
                }
              None =>
                return @http.Response::text(
                  "invalid static asset path",
                  status=400,
                )
            }
          }
          raise @core.HttpError::not_found("Route not found: \{req.url.path}")
        }),
      )
    None => ()
  }
}
