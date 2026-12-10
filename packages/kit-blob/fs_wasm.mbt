///|
/// On `--target wasm`, direct host filesystem blob storage is unavailable.
/// Use `MemoryBlobStore` (tests) or `R2BlobStore` (Cloudflare Workers `--target js`).
fn fs_blob_put_impl(
  _root_dir : String,
  _key : String,
  _content_type : String,
  _data : Bytes,
) -> Unit raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore",
  )
}

///|
fn fs_blob_get_impl(
  _root_dir : String,
  _key : String,
) -> BlobObject? raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore",
  )
}

///|
fn fs_blob_delete_impl(
  _root_dir : String,
  _key : String,
) -> Unit raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore",
  )
}
