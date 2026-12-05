///|
/// On `--target wasm`, direct host filesystem access is unavailable; `FsAssetSource`
/// intentionally returns `None`. Use `MemoryAssetSource` for Wasm / Edge production assets.
fn fs_load_asset_impl(
  _source : FsAssetSource,
  _normalized_path : String,
) -> @vfs.EmbeddedAsset? {
  None
}
