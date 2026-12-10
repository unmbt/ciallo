---
"moonbit:unmbt/ciallo-ssr": minor
"moonbit:unmbt/ciallo-ssr-qjs": minor
"moonbit:unmbt/ciallo-orm": minor
"moonbit:unmbt/ciallo-js": minor
"moonbit:unmbt/ciallo-driver-d1": minor
"moonbit:unmbt/ciallo-driver-sqlite": minor
---

v0.5 Wave 1 fullstack DX enhancements (`TASK-01`..`TASK-06`):
- `unmbt/ciallo-ssr` (`TASK-01`, `TASK-05`): add idempotent `AsyncLocalStorage`-scoped `globalThis.fetch` loopback interception to `JsNativeModuleEngine::from_esm_handler(patch_global_fetch~ = true)` with clean outer ALS restoration; add optional `lifecycle` / `health_check` auto-registration and per-request `asset_source_key` support to `SsrBundle`.
- `unmbt/ciallo-ssr-qjs` (`TASK-05`): add `QjsSsrEngine::ssr_bundle(...)` convenience helper wiring `SsrEngine`, `Lifecycle`, and `HealthCheck` in one call.
- `unmbt/ciallo-orm` (`TASK-02`, `TASK-03`, `TASK-06`): add `D1GuardDriver` to `unmbt/ciallo-orm/testing` enforcing Cloudflare D1's 100 bind-parameter cap, buffered-batch transactions, no write/RETURNING queries in tx, no interactive write-then-read, and savepoint watermark rollback; extend `unmbt/ciallo-orm/plugin` with dual-mode `OrmBundle` (`bundle`, `bundle_per_request`, `actor_id_extractor`) supporting both singleton DB and per-request Cloudflare D1 `Env` bindings; add `chunk_by_bind_limit` and `sql_placeholders` to `unmbt/ciallo-orm/query` (re-exported at root).
- `unmbt/ciallo-js` & `unmbt/ciallo-driver-d1` (`TASK-04`): add `JsEnv::{has, get_var, copy_vars, get_fetcher, get_binding_raw}`, `JsFetcher`, and `CfAssetsSource` (`impl @static.AssetSource`) to `unmbt/ciallo-js`; add zero-dependency `D1Database::from_env` and `D1Driver::from_env` to `unmbt/ciallo-driver-d1`.
- `unmbt/ciallo-driver-sqlite` (`TASK-06`): add `SqliteConfig::create_parent_dirs` (default `true`) and `sqlite_parent_dir` to automatically create missing parent directories for file-backed SQLite databases on Native and JS (Node/Bun).
