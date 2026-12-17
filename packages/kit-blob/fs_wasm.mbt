///|
/// On `--target wasm`, direct host filesystem blob storage is unavailable.
/// Use `MemoryBlobStore` (tests), `S3BlobStore`, or `R2BlobStore` (Cloudflare Workers `--target js`).
fn fs_blob_put_impl(
  _root_dir : String,
  _key : String,
  _content_type : String,
  _data : Bytes,
) -> Unit raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore or S3BlobStore",
  )
}

///|
fn fs_blob_get_impl(
  _root_dir : String,
  _key : String,
) -> BlobObject? raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore or S3BlobStore",
  )
}

///|
fn fs_blob_head_impl(
  _root_dir : String,
  _key : String,
) -> BlobMeta? raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore or S3BlobStore",
  )
}

///|
fn fs_blob_put_stream_impl(
  _root_dir : String,
  _key : String,
  _content_type : String,
  _max_bytes : Int64?,
  _content_length : Int64?,
  stream : @http.ByteStream,
) -> BlobMeta raise BlobError {
  (stream.cancel)("fs not supported on wasm")
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore or S3BlobStore",
  )
}

///|
fn fs_blob_get_stream_impl(
  _root_dir : String,
  _key : String,
  _range : @http.ByteRange?,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore or S3BlobStore",
  )
}

///|
fn fs_blob_delete_impl(
  _root_dir : String,
  _key : String,
) -> Unit raise BlobError {
  raise BlobError::StorageFailure(
    "FsBlobStore is not supported on wasm target; use MemoryBlobStore or S3BlobStore",
  )
}
