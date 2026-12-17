# unmbt/ciallo-blob

Cross-target writable blob and attachment storage (`BlobStore`, `MemoryBlobStore`, `FsBlobStore`, Cloudflare `R2BlobStore`, `BlobBundle`) for `unmbt/ciallo`.

## Features

- Platform-neutral `BlobStore` trait (`put`, `get`, `delete`, plus streaming/metadata extensions `head`, `put_stream`, `get_stream` with bounded 64KiB chunks & HTTP `ByteRange`), `BlobObject`, `BlobMeta`, `BlobError`, and strict `validate_blob_key` path-traversal guard.
- `S3BlobStore` with pure MoonBit AWS SigV4 (`sign_aws_v4`, `UNSIGNED-PAYLOAD` streaming upload, `path_style` & virtual-hosted modes) over `@runtime.HttpClient` (`send_with_options`), supporting AWS S3, MinIO, Aliyun OSS, Tencent COS, and Cloudflare R2 across `native`, `js`, and `wasm`.
- `BlobRegistry` for multi-instance `&BlobStore` management with runtime default-instance switching and historical `instance_id` resolution.
- `MemoryBlobStore` across `native`, `js`, and `wasm` targets for unit and integration tests.
- `FsBlobStore` on Native (`moonbitlang/core/async/fs`) and Node/Bun (`node:fs/promises`) with isolated `data/` + `meta/` sidecar layout and `realpath`/symlink containment checks.
- `R2BlobStore` on JS target with zero-dependency Cloudflare Workers `env` binding extraction (`R2BlobStore::from_js_env`).
- Dual-mode `BlobBundle` supporting both singleton `&BlobStore` injection and per-request `EnvBuilder::bind(blob_store_key, store)` bindings, with automatic RFC 9457 error mapping (`blob_error_mapper`).
