///|
/// On `--target wasm`, direct host filesystem access is unavailable; `FsAssetSource`
/// intentionally returns `None`. Use `MemoryAssetSource` for Wasm / Edge production assets.
fn fs_load_asset_impl(
  _source : FsAssetSource,
  _normalized_path : String,
) -> @vfs.EmbeddedAsset? {
  None
}

///|
fn fs_serve_asset_impl(
  _source : FsAssetSource,
  _req : @http.Request,
  _normalized_path : String,
  default_cache_control~ : String?,
  immutable_prefixes~ : Array[String],
  precompressed~ : Bool,
) -> @http.Response? {
  ignore(default_cache_control)
  ignore(immutable_prefixes)
  ignore(precompressed)
  None
}
