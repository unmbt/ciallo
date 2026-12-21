# unmbt/ciallo-static

Static asset serving and embedded virtual filesystem (`AssetSource`, `MemoryAssetSource`, `FsAssetSource`, `StaticBundle`) for `unmbt/ciallo`.

## Features

- Four-target pure-core `vfs` subpackage (`MemoryAssetSource`, `EmbeddedAsset`, path traversal guard, MIME table, RFC 9110 `ETag`/`If-None-Match` `304`, `If-Modified-Since` `304`, `Range`/`If-Range` `206`/`416`, precompressed `.br`/`.gz` negotiation).
- `FsAssetSource` for Native (`moonbitlang/core/async/fs`) and Node/Bun (`node:fs`) with `realpath` symlink containment checks.
- Fingerprinted immutable cache headers for `/_nuxt/*`, `/_next/static/*`, and `/assets/*`.
- For Cloudflare Workers `[assets]` bindings (`--target js`), use the companion package `unmbt/ciallo-static-cf` (`CfAssetsSource::from_js_env(js_env, key="ASSETS")`).
