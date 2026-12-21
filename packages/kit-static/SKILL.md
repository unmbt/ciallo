---
name: unmbt-ciallo-static
description: Static file serving and embedded virtual filesystem (MemoryAssetSource, FsAssetSource, StaticBundle) with RFC 9110 ETag/304, Range/If-Range 206, precompressed .br/.gz, and path traversal protection for unmbt/ciallo.
---

# unmbt/ciallo-static

## Quick Usage

- Use `unmbt/ciallo-static/vfs` (`MemoryAssetSource`, `EmbeddedAsset`) for zero-I/O single-binary embedded assets across all 4 targets (`native`, `js`, `wasm`, `wasm-gc`).
- Use `FsAssetSource::FsAssetSource(root="./public")` for runtime directory serving on Native and Node/Bun with automatic `realpath` symlink escape protection.
- Mount via `app.use_bundle(@ciallo_static.StaticBundle::StaticBundle(source~, options~))`.
- On `--target js`, use companion package `unmbt/ciallo-static-cf` for `CfAssetsSource` (`@cf.CfAssetsSource::from_js_env(js_env, key="ASSETS")`) to serve Cloudflare Workers `[assets]` bindings as an `AssetSource`.
