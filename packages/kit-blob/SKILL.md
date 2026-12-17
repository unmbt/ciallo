---
name: unmbt-ciallo-blob
description: Cross-target writable blob/attachment storage (BlobStore, MemoryBlobStore, FsBlobStore, Cloudflare R2BlobStore, BlobBundle) with strict key validation, symlink containment, and RFC 9457 error mapping for unmbt/ciallo.
---

# unmbt/ciallo-blob

## Quick Usage

- Use `MemoryBlobStore::MemoryBlobStore()` for tests across `native`, `js`, and `wasm`.
- Use `FsBlobStore::FsBlobStore(root_dir="./data/blobs", max_bytes=10L * 1024L * 1024L)` on Native and Node/Bun.
- On Cloudflare Workers (`--target js`), extract an R2 bucket with `@blob.R2BlobStore::from_js_env(env, key="BLOBS")` and bind it via `EnvBuilder::bind(@blob.blob_store_key, store as &@blob.BlobStore)`.
- Use `S3BlobStore::S3BlobStore(client~, endpoint~, region~, bucket~, access_key_id~, secret_access_key~, path_style~)` for AWS S3 / MinIO / OSS / COS / R2 over any `@runtime.HttpClient` across `native`, `js`, and `wasm`.
- Use `head`, `put_stream`, and `get_stream(key~, range?)` for bounded 64KiB streaming I/O and RFC 9110 Range downloads.
- Use `BlobRegistry` (`blob_registry_key`) to manage multiple named storage instances and switch defaults without breaking historical file references.
- Mount `@blob.bundle(store)` (singleton) or `@blob.bundle_per_request()` (Workers per-request Env) via `app.use_bundle(...)`, then read with `ctx.require(@blob.blob_store_key)`.
