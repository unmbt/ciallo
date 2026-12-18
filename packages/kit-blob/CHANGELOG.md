# Changelog

## 0.1.0 - 2026-12-18

### Minor Changes

- [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 3 Wave 3–Wave 5 (ADR-023, ADR-024, ADR-025):
  - `ciallo-security` (ADR-023): add stateful `&@runtime.KvStore`-backed `TokenSessionManager`/`TokenSessionBundle` (SHA-256 token key isolation, sliding TTL, `ConcurrentLoginPolicy`, `revoke_subject`, atomic `grant_safe_token`/`consume_safe_token`), fine-grained guards (`require_authenticated`, `require_permission*`, `require_safe_once` returning 403 `SAFE_AUTH_REQUIRED`), `CorsOptions` (`reject_disallowed_preflight`, `allow_localhost_any_port`), multi-key `AeadKeyRing` with AAD envelope rotation, and Unicode code-point-safe `mask_*` helpers.
  - `ciallo-resilience` & `ciallo-config` (ADR-023): add `default_concurrency_bypass`, `concurrency_limit_guard` (503 + `X-Trace-Id` + CORS preservation), atomic `repeat_submit_guard`, and `parse_dotenv` / `ConfigLoader::with_dotenv`.
  - `ciallo-redis` & `ciallo-redis-plugin` (ADR-024): default `RedisConfig.protocol_version` to RESP2 for Redis 3.0+ compatibility (with RESP3→RESP2 fallback), add `RedisLock`/`RedisLockLease` (`try_acquire`, `acquire`, `with_lock`, atomic Lua `extend_ttl`/`release`), align `RedisKvStore` with full `@runtime.KvStore` semantics, and inject `lock_key`.
  - `ciallo-queue` (ADR-024): add 6-field `CronExpr::parse_with_seconds`, pure-calendar `next_run_ms`/`next_n_runs_ms` with `tz_offset_mins`, and resident `@runtime.Lifecycle` `CronRunner` with dynamic job management, concurrency/reentrancy guards, lock/audit hooks, and bounded graceful drain.
  - `webstd`, `ciallo`, `ciallo-native`, `ciallo-js`, `ciallo-blob`, `ciallo-data`, `ciallo-compress` (ADR-025): add RFC 9110 `ByteRange`/`parse_byte_range` and `filter_hop_by_hop_headers`, `HttpSendOptions`/`HttpClient::send_with_options` with true bidirectional streaming across Native and JS (`ReadableStream` + `duplex: "half"`, `idle_read_timeout_ms`, `max_response_bytes`, `decompress`), `Context::etag_matches`/`stream_file_response` (200/206/304/416), `BlobStore` streaming extensions (`head`/`put_stream`/`get_stream`), pure MoonBit AWS SigV4 `S3BlobStore` and `BlobRegistry`, byte-weighted LRU+`SingleFlight` `WeightedCache[K, V]`, and zip-bomb-protected streaming `InflateStreamDecoder`.
- [`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Wave 2 fullstack DX enhancements (`TASK-07`..`TASK-10`):
  - `unmbt/ciallo-blob` (`TASK-07`): new Tier 2 cross-target writable blob/attachment storage package providing `BlobStore`, `BlobObject`, `BlobError`, strict `validate_blob_key`, `MemoryBlobStore`, symlink/realpath-hardened `FsBlobStore` (Native `@fs` + JS `node:fs/promises` with isolated `data/` + `meta/` sidecar layout), zero-dependency Cloudflare `R2BlobStore` (`--target js`, `JsR2Bucket::from_env` / `R2BlobStore::from_js_env`), and dual-mode `BlobBundle` with RFC 9457 `blob_error_mapper`.
  - `unmbt/ciallo-gen` (`TASK-08`): add `collect_migration_files`, `generate_migrations_embed_source`, and `ciallo-gen migrate embed --dir <dir> -o <out.mbt> [--fn-name ...] [--migrate-alias ...] [--check]` supporting both Wrangler `<ver>_<name>.sql` and `.up.sql`/`.down.sql` conventions with `moon fmt`-clean raw multiline output.
  - `unmbt/ciallo` (`TASK-09`): add `OpenApiDocsOptions` and `OpenApiDocsBundle` (in `unmbt/ciallo/core`, re-exported at root) mounting `hide_from_openapi=true` `GET /openapi.json` (lazily generated and cached on first request regardless of route/mount registration order) and Scalar `GET /docs`.
  - `unmbt/ciallo-ssr-qjs` (`TASK-10`): add combined single-command packaging mode (`--server-dir`, `--client-dir`, `--out-dir`, `--server-fn`, `--assets-fn`, `--check`) to `ciallo-qjs-pack` emitting `qjs_bundle.gen.mbt`, `qjs_bundle.gen.c`, and `assets.gen.mbt` in one invocation while preserving 100% legacy flag compatibility.

### Patch Changes

- Updated dependencies [[`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8), [`b878ab3`](https://github.com/unmbt/ciallo/commit/b878ab398175992b343a9a2a8f9f447dc133115e), [`aa6f4bc`](https://github.com/unmbt/ciallo/commit/aa6f4bc52b0535eef18e20067c3c01d5fce77a56), [`4ec41aa`](https://github.com/unmbt/ciallo/commit/4ec41aaa8c9f61b79d2cb6827b9aadb31d6fa1f5), [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae), [`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb), [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca)]:
  - unmbt/ciallo@0.5.0
  - unmbt/webstd@0.4.0
  - unmbt/ciallo-config@0.4.0

## 0.0.0 - 2026-12-10

### Minor Changes

- Initial Tier 2 cross-target writable blob/attachment storage package (`unmbt/ciallo-blob`) providing `BlobStore`, `BlobObject`, `BlobError`, `validate_blob_key`, `MemoryBlobStore`, `FsBlobStore` (Native `@fs` + JS `node:fs/promises`), Cloudflare `R2BlobStore` (`--target js`), and `BlobBundle` with RFC 9457 `blob_error_mapper`.
