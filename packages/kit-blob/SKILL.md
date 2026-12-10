---
name: unmbt-ciallo-blob
description: Cross-target writable blob/attachment storage (BlobStore, MemoryBlobStore, FsBlobStore, Cloudflare R2BlobStore, BlobBundle) with strict key validation, symlink containment, and RFC 9457 error mapping for unmbt/ciallo.
---

# unmbt/ciallo-blob

## Quick Usage

- Use `MemoryBlobStore::MemoryBlobStore()` for tests across `native`, `js`, and `wasm`.
- Use `FsBlobStore::FsBlobStore(root_dir="./data/blobs", max_bytes=10L * 1024L * 1024L)` on Native and Node/Bun.
- On Cloudflare Workers (`--target js`), extract an R2 bucket with `@blob.R2BlobStore::from_js_env(env, key="BLOBS")` and bind it via `EnvBuilder::bind(@blob.blob_store_key, store as &@blob.BlobStore)`.
- Mount `@blob.bundle(store)` (singleton) or `@blob.bundle_per_request()` (Workers per-request Env) via `app.use_bundle(...)`, then read with `ctx.require(@blob.blob_store_key)`.
