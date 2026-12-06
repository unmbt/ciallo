---
"moonbit:unmbt/webstd": patch
"moonbit:unmbt/ciallo": patch
"moonbit:unmbt/ciallo-data": patch
"moonbit:unmbt/ciallo-orm": patch
"moonbit:unmbt/ciallo-driver-pg": patch
"moonbit:unmbt/ciallo-driver-sqlite": patch
"moonbit:unmbt/ciallo-compress": patch
"moonbit:unmbt/ciallo-static": patch
"moonbit:unmbt/ciallo-otel": patch
"moonbit:unmbt/ciallo-ssr-qjs": patch
---

Hot-path zero-allocation optimizations and single-threaded async event-loop decoupling:
- WebStd Crypto & URL: replace `BigInt` Poly1305 with constant-time 5x26-bit `UInt64` streaming `Poly1305State` and streaming AEAD MAC computation; add pure-ASCII fast path in `percent_decode`/`decode_query_component`, direct cursor scan with strict full-query validation parity in `Url::query_first`, and constructor-time segment precompilation in `UrlPattern`.
- Core Pipeline & Schema: precompile `params_schema` and `query_schema` in `CompiledRoutePlan`; add ref-safe bounded `CompiledSchema::compile_cached` for `Context::json_as()`/`query_as()`; optimize `CompiledSchema::normalize` with copy-on-write clean-tree reuse and object-field deduplication; switch `FieldMask` to sorted binary-search `StringView` lookup with depth caps; add ASCII fast path and `^`-anchored early exit in `CompiledPattern::matches`; compute `HEAD` `Content-Length` via zero-allocation `utf8_byte_length`.
- Streaming Compression & Static Filesystem: reuse a persistent 64 KiB LZ77 sliding window and 128 KiB hash table inside `GzipStreamEncoder`/`ZlibStreamEncoder`; add `stat`-first `AssetSource::serve_asset` on `FsAssetSource` with metadata-derived ETags for selected variants, zero-read `304`/`416`/`HEAD`, chunked async streaming on Native (`@fs.open` + `file.at`) and JS (`node:fs/promises` + `Readable.toWeb`), and Windows verbatim/case-insensitive root containment.
- Data Pool, SQLCommenter & SingleFlight: add top-level SQL-aware `strip_sql_commenter_traceparent` used by `PgConnection` and `SqliteConn` to restore 100% prepared-statement cache hits; decouple `Pool` `min_idle` replenishment and LIFO idle expiry sweeping into `Pool::run_background`/`start_background` wired through `SqlDriver::run_background` -> `Db::run_background` -> `OrmLifecycle`, protect full teardown loops against sticky cancellation, and preserve healthy connections on pre-health-check deadline expiration; promote surviving `SingleFlight` followers on leader cancellation.
- OTel & QuickJS SSR Runtime: convert `OtlpBatchExporter` to an O(1) bounded circular ring queue with synchronous non-blocking `record()`, bounded `export_timeout_ms`, single-site background flushing with mandatory failure backoff, non-shielded shutdown draining, and Edge `wait_until` fallback; add periodic `rt.run_gc()` (`gc_interval_requests`) and smooth `max_requests_per_worker` worker rotation to `QjsSsrEngine`, clean up `MessagePort`/`AbortSignal.any` references in QuickJS bootstrap, and exclude `.js.map`/`.mjs.map`/`.cjs.map`/`.css.map` source maps from `ciallo-qjs-pack`.
