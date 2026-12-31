# Changelog

## 0.5.1 - 2026-12-31

### Patch Changes

- [`5fcf9ac`](https://github.com/unmbt/ciallo/commit/5fcf9ac461fb695d75db29a3e89bc050e09aa5d2) Thanks [@Wyatex](https://github.com/Wyatex)! - Add live MySQL support to `ciallo-migrate` CLI, Cloudflare KV adapter in `ciallo-js`, and non-breaking HTTP/R2/doc improvements:
  - `unmbt/ciallo-migrate`: add `unmbt/ciallo-driver-mysql` integration to the native `ciallo-migrate` CLI (`mysql://` DSN parsing, dialect-aware backtick quoting and MySQL missing-table detection `1146`/`42S02` for read-only `--dry-run`, updated CLI help/error messages, and unit + live MySQL tests).
  - `unmbt/ciallo-js`: add `JsKvNamespace`, `CfKvStore` (implementing `@runtime.KvStore` with Cloudflare KV 60s minimum TTL clamping and non-atomic CAS marker), `CfKvStore::from_env`, and `JsEnv::get_kv`.
  - `unmbt/ciallo-resilience`, `unmbt/ciallo-otel`, `unmbt/ciallo-wasi`: implement `@runtime.HttpClient::send_with_options` and `send_no_redirect` on `ResilientHttpClient`, `TracingHttpClient`, and `WasiHttpClient` so per-request `HttpSendOptions` are forwarded instead of silently dropped; bump `packages/adapter-wasi/wit/world.wit` package version to `0.5.0`.
  - `unmbt/ciallo-blob`: stream `R2BlobStore::get_stream` directly from `R2ObjectBody.body` (`ReadableStream`) with native R2 `range` pushdown and `ByteStream::with_cleanup` reader cancellation (falling back to `arrayBuffer()` when `.body` is absent), and document `put_stream` buffering semantics.
  - `unmbt/ciallo-id`: document clearly in `Ulid` / `UlidGenerator` docstrings that monotonic ULIDs increment the random payload within the same millisecond and must not be used as security/session/invite tokens.
  - `unmbt/ciallo-gen`: include `mysql://...` in the live `ciallo-migrate` CLI hint and fix the stale `#ciallo.schema` unsupported-construct message to include tagged enums.
- Updated dependencies [[`a09cf17`](https://github.com/unmbt/ciallo/commit/a09cf171bbef65bd3b65aec1b4803bad6aa5c58e), [`1c7e6a1`](https://github.com/unmbt/ciallo/commit/1c7e6a1b4e8873282bdc5455ae50a23b43dfa546)]:
  - unmbt/ciallo@0.6.0
  - unmbt/ciallo-config@0.5.1

## 0.5.0 - 2026-12-20

### Minor Changes

- [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae) - v0.5 Round 3 Wave 3–Wave 5 (ADR-023, ADR-024, ADR-025):
  - `ciallo-security` (ADR-023): add stateful `&@runtime.KvStore`-backed `TokenSessionManager`/`TokenSessionBundle` (SHA-256 token key isolation, sliding TTL, `ConcurrentLoginPolicy`, `revoke_subject`, atomic `grant_safe_token`/`consume_safe_token`), fine-grained guards (`require_authenticated`, `require_permission*`, `require_safe_once` returning 403 `SAFE_AUTH_REQUIRED`), `CorsOptions` (`reject_disallowed_preflight`, `allow_localhost_any_port`), multi-key `AeadKeyRing` with AAD envelope rotation, and Unicode code-point-safe `mask_*` helpers.
  - `ciallo-resilience` & `ciallo-config` (ADR-023): add `default_concurrency_bypass`, `concurrency_limit_guard` (503 + `X-Trace-Id` + CORS preservation), atomic `repeat_submit_guard`, and `parse_dotenv` / `ConfigLoader::with_dotenv`.
  - `ciallo-redis` & `ciallo-redis-plugin` (ADR-024): default `RedisConfig.protocol_version` to RESP2 for Redis 3.0+ compatibility (with RESP3→RESP2 fallback), add `RedisLock`/`RedisLockLease` (`try_acquire`, `acquire`, `with_lock`, atomic Lua `extend_ttl`/`release`), align `RedisKvStore` with full `@runtime.KvStore` semantics, and inject `lock_key`.
  - `ciallo-queue` (ADR-024): add 6-field `CronExpr::parse_with_seconds`, pure-calendar `next_run_ms`/`next_n_runs_ms` with `tz_offset_mins`, and resident `@runtime.Lifecycle` `CronRunner` with dynamic job management, concurrency/reentrancy guards, lock/audit hooks, and bounded graceful drain.
  - `webstd`, `ciallo`, `ciallo-native`, `ciallo-js`, `ciallo-blob`, `ciallo-data`, `ciallo-compress` (ADR-025): add RFC 9110 `ByteRange`/`parse_byte_range` and `filter_hop_by_hop_headers`, `HttpSendOptions`/`HttpClient::send_with_options` with true bidirectional streaming across Native and JS (`ReadableStream` + `duplex: "half"`, `idle_read_timeout_ms`, `max_response_bytes`, `decompress`), `Context::etag_matches`/`stream_file_response` (200/206/304/416), `BlobStore` streaming extensions (`head`/`put_stream`/`get_stream`), pure MoonBit AWS SigV4 `S3BlobStore` and `BlobRegistry`, byte-weighted LRU+`SingleFlight` `WeightedCache[K, V]`, and zip-bomb-protected streaming `InflateStreamDecoder`.
- [`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb) - v0.5 Wave 2 fullstack DX enhancements (`TASK-07`..`TASK-10`):
  - `unmbt/ciallo-blob` (`TASK-07`): new Tier 2 cross-target writable blob/attachment storage package providing `BlobStore`, `BlobObject`, `BlobError`, strict `validate_blob_key`, `MemoryBlobStore`, symlink/realpath-hardened `FsBlobStore` (Native `@fs` + JS `node:fs/promises` with isolated `data/` + `meta/` sidecar layout), zero-dependency Cloudflare `R2BlobStore` (`--target js`, `JsR2Bucket::from_env` / `R2BlobStore::from_js_env`), and dual-mode `BlobBundle` with RFC 9457 `blob_error_mapper`.
  - `unmbt/ciallo-gen` (`TASK-08`): add `collect_migration_files`, `generate_migrations_embed_source`, and `ciallo-gen migrate embed --dir <dir> -o <out.mbt> [--fn-name ...] [--migrate-alias ...] [--check]` supporting both Wrangler `<ver>_<name>.sql` and `.up.sql`/`.down.sql` conventions with `moon fmt`-clean raw multiline output.
  - `unmbt/ciallo` (`TASK-09`): add `OpenApiDocsOptions` and `OpenApiDocsBundle` (in `unmbt/ciallo/core`, re-exported at root) mounting `hide_from_openapi=true` `GET /openapi.json` (lazily generated and cached on first request regardless of route/mount registration order) and Scalar `GET /docs`.
  - `unmbt/ciallo-ssr-qjs` (`TASK-10`): add combined single-command packaging mode (`--server-dir`, `--client-dir`, `--out-dir`, `--server-fn`, `--assets-fn`, `--check`) to `ciallo-qjs-pack` emitting `qjs_bundle.gen.mbt`, `qjs_bundle.gen.c`, and `assets.gen.mbt` in one invocation while preserving 100% legacy flag compatibility.
- Linked release: aligned to `0.5.0` as part of the workspace-wide Round 6 closeout (ADR-028); no package-specific breaking changes. See `docs/decisions/028-v05-round6-release-closeout.md`.
- `BlobBundle` now seeds per-request `Env` bindings (e.g. Cloudflare R2) into request locals during Stage 2 `on_parse(scope=Global)` (checked via `Context::get_local`), so route-level `before_handle` hooks and handlers share the same Env override while explicit request-local overrides still win. `on_parse` propagates cleanly through `guard_group` (including prefixless groups), unlike root-only Stage 1 `on_request`.

## 0.0.0 - 2026-12-10

### Minor Changes

- Initial Tier 2 cross-target writable blob/attachment storage package (`unmbt/ciallo-blob`) providing `BlobStore`, `BlobObject`, `BlobError`, `validate_blob_key`, `MemoryBlobStore`, `FsBlobStore` (Native `@fs` + JS `node:fs/promises`), Cloudflare `R2BlobStore` (`--target js`), and `BlobBundle` with RFC 9457 `blob_error_mapper`.
