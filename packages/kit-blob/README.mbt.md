# unmbt/ciallo-blob

Cross-target writable blob and attachment storage (`BlobStore`, `MemoryBlobStore`, `FsBlobStore`, Cloudflare `R2BlobStore`, `BlobBundle`) for `unmbt/ciallo`.

## Features

- Platform-neutral `BlobStore` trait (`put`, `get`, `delete`), `BlobObject`, `BlobError`, and strict `validate_blob_key` path-traversal guard.
- `MemoryBlobStore` across `native`, `js`, and `wasm` targets for unit and integration tests.
- `FsBlobStore` on Native (`moonbitlang/core/async/fs`) and Node/Bun (`node:fs/promises`) with isolated `data/` + `meta/` sidecar layout and `realpath`/symlink containment checks.
- `R2BlobStore` on JS target with zero-dependency Cloudflare Workers `env` binding extraction (`R2BlobStore::from_js_env`).
- Dual-mode `BlobBundle` supporting both singleton `&BlobStore` injection and per-request `EnvBuilder::bind(blob_store_key, store)` bindings, with automatic RFC 9457 error mapping (`blob_error_mapper`).
