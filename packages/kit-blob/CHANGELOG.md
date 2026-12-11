# Changelog

## 0.0.0 - 2026-12-10

### Minor Changes

- Initial Tier 2 cross-target writable blob/attachment storage package (`unmbt/ciallo-blob`) providing `BlobStore`, `BlobObject`, `BlobError`, `validate_blob_key`, `MemoryBlobStore`, `FsBlobStore` (Native `@fs` + JS `node:fs/promises`), Cloudflare `R2BlobStore` (`--target js`), and `BlobBundle` with RFC 9457 `blob_error_mapper`.
