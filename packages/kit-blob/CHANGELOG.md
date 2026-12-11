# Changelog

## 0.1.0 - 2026-12-11

### Minor Changes

- [`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Wave 2 fullstack DX enhancements (`TASK-07`..`TASK-10`):
  - `unmbt/ciallo-blob` (`TASK-07`): new Tier 2 cross-target writable blob/attachment storage package providing `BlobStore`, `BlobObject`, `BlobError`, strict `validate_blob_key`, `MemoryBlobStore`, symlink/realpath-hardened `FsBlobStore` (Native `@fs` + JS `node:fs/promises` with isolated `data/` + `meta/` sidecar layout), zero-dependency Cloudflare `R2BlobStore` (`--target js`, `JsR2Bucket::from_env` / `R2BlobStore::from_js_env`), and dual-mode `BlobBundle` with RFC 9457 `blob_error_mapper`.
  - `unmbt/ciallo-gen` (`TASK-08`): add `collect_migration_files`, `generate_migrations_embed_source`, and `ciallo-gen migrate embed --dir <dir> -o <out.mbt> [--fn-name ...] [--migrate-alias ...] [--check]` supporting both Wrangler `<ver>_<name>.sql` and `.up.sql`/`.down.sql` conventions with `moon fmt`-clean raw multiline output.
  - `unmbt/ciallo` (`TASK-09`): add `OpenApiDocsOptions` and `OpenApiDocsBundle` (in `unmbt/ciallo/core`, re-exported at root) mounting `hide_from_openapi=true` `GET /openapi.json` (lazily generated and cached on first request regardless of route/mount registration order) and Scalar `GET /docs`.
  - `unmbt/ciallo-ssr-qjs` (`TASK-10`): add combined single-command packaging mode (`--server-dir`, `--client-dir`, `--out-dir`, `--server-fn`, `--assets-fn`, `--check`) to `ciallo-qjs-pack` emitting `qjs_bundle.gen.mbt`, `qjs_bundle.gen.c`, and `assets.gen.mbt` in one invocation while preserving 100% legacy flag compatibility.

### Patch Changes

- Updated dependencies [[`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb), [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca)]:
  - unmbt/ciallo@0.5.0

## 0.0.0 - 2026-12-10

### Minor Changes

- Initial Tier 2 cross-target writable blob/attachment storage package (`unmbt/ciallo-blob`) providing `BlobStore`, `BlobObject`, `BlobError`, `validate_blob_key`, `MemoryBlobStore`, `FsBlobStore` (Native `@fs` + JS `node:fs/promises`), Cloudflare `R2BlobStore` (`--target js`), and `BlobBundle` with RFC 9457 `blob_error_mapper`.
