# Changelog

## 0.5.0 - 2026-12-18

### Minor Changes

- [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 3 Wave 1 & Wave 2 (ADR-022):
  - `ciallo-gen`: add struct `#ciallo.serde(rename_all="camelCase"|"snake_case"|"kebab-case"|"PascalCase")` and field-level `#ciallo.rename(...)` generating matching `Schema`, `ToJson`, and `FromJson`; enhance `eden --target ts --with-runtime` with `CialloOperations` / `OpParams` / `OpQuery` / `OpBody` / `OpResponse`, OpenAPI tag-grouped namespaces, `getAuthToken`, `filterQueryValue`, `timeoutMs`, `meta`, `onError`, and `shouldRetry`.
  - `@unmbt/ciallo-cli`: add multi-app Monorepo `apps` configuration, `gen.eden` array targets, and `--app <name>` filtering.
  - `ciallo-driver-mysql`: add official MySQL 5.7/8.0 pure MoonBit wire protocol driver across Native, Node.js/Bun (zero-npm dynamic `node:net`/`node:tls` + optional `JsMysqlDriver` `mysql2` bridge), and Wasm.
  - `ciallo-orm`, `ciallo-migrate`, `ciallo-queue-outbox`, `ciallo-data`: complete MySQL production DDL/diff/advisory-lock/outbox support, add `DataError::{ConstraintViolation, QueryRejected}`, extend `AuditHook` with `created_by_col`/`updated_by_col`/`TimestampUnit`, add `BlockAttackHook`, and extend `SoftDeleteHook` with `SoftDeleteStrategy::ZeroOrId`.

### Patch Changes

- Updated dependencies [[`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8), [`b878ab3`](https://github.com/unmbt/ciallo/commit/b878ab398175992b343a9a2a8f9f447dc133115e), [`aa6f4bc`](https://github.com/unmbt/ciallo/commit/aa6f4bc52b0535eef18e20067c3c01d5fce77a56), [`4ec41aa`](https://github.com/unmbt/ciallo/commit/4ec41aaa8c9f61b79d2cb6827b9aadb31d6fa1f5), [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96), [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae), [`027153a`](https://github.com/unmbt/ciallo/commit/027153aebbab9d936090e312779ad758cc151ddb), [`255d259`](https://github.com/unmbt/ciallo/commit/255d2595b1051de1e5d3ca029ef4c37236963ceb), [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca)]:
  - unmbt/ciallo@0.5.0
  - unmbt/ciallo-orm@0.4.0
  - unmbt/ciallo-data@0.3.0
  - unmbt/ciallo-queue@0.5.0

## 0.4.0 - 2026-12-08

### Minor Changes

- [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e) Thanks [@Wyatex](https://github.com/Wyatex)! - Architecture evolution, streaming multipart, advanced ORM/OpenAPI/Eden capabilities, module dependency decoupling, and live-infrastructure CI gating:

  - `unmbt/ciallo`: deferred root `Scope::Global` hook merging in `App::freeze()`, zero-overhead `AroundHook` (`App::on_around` / `RouteOptions.around`), segment-scoped `guard_group` `on_request`, `App::mount(prefix, child)`, hardened `App::ws` (`hide_from_openapi`, `501` without slot, deferred cleanups), lock-free `ContextKey[T]` with O(1) immutable `Env::with_binding` overlays, unified 3-tier `Context::get_state`, and OpenAPI 3.1 multi-auth (`SecurityScheme`), multi-media (`RequestBodySpec`), and `AllOf`/`OneOf`/`AnyOf` schema composition.
  - `unmbt/webstd`: zero-full-buffering streaming `MultipartReader` / `MultipartPart`, `sanitize_filename`, and quote-aware multipart boundary parsing.
  - `unmbt/ciallo-orm`: `Db`/`DbTx` `insert_returning`/`update_returning`/`delete_returning` decoders, CTE (`WITH`/`WITH RECURSIVE`), `Exists`/`InSubquery`/`ScalarSubquery`, `Window` functions, `LockMode` (`FOR UPDATE SKIP LOCKED`), partial unique index `OnConflict.target_where`, quote-aware `Expr::Raw`, and `unmbt/ciallo-orm/testing` (`with_rollback_tx` + single-connection `SAVEPOINT` proxy `with_rollback_db`).
  - `unmbt/ciallo-testing`: decoupled from ORM dependencies, added in-memory duplex `TestClient::ws`, RFC 6265 Cookie Jar (`Path`/`Domain`/`Secure`/empty values), and ESM `node:fs/promises`.
  - `unmbt/ciallo-id`, `unmbt/ciallo-queue`, `unmbt/ciallo-queue-redis`, `unmbt/ciallo-queue-outbox`: decoupled `ciallo-id` to zero-dependency Tier 0, split Redis and Outbox backends out of `ciallo-queue`, and refined `.changeset/config.json` linked groups into a cycle-free unidirectional DAG.
  - `unmbt/ciallo-gen`: preserved strongly-typed path/query parameters (`Int32`/`Double`/`Bool`/`Array[T]`) in `eden_mbt` and added `allOf`/`FormData`/`URLSearchParams` support in `eden_ts`.

### Patch Changes

- [`809d0e8`](https://github.com/unmbt/ciallo/commit/809d0e8de604e8e0aaa3069ca8aa591a0b3f86e0) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave B release governance and CI alignment (TASK-11): add initial CHANGELOG.md files for unmbt/ciallo-ssr, unmbt/ciallo-ssr-rabbita, unmbt/ciallo-ssr-qjs, unmbt/ciallo-queue-redis, and unmbt/ciallo-queue-outbox; align unmbt/ciallo-config supported_targets changeset coverage with its linked kit group.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/ciallo-id@0.4.0
  - unmbt/ciallo-orm@0.3.0
  - unmbt/ciallo-data@0.2.1
  - unmbt/ciallo-queue@0.4.0

## 0.3.0

- Initial release of `unmbt/ciallo-queue-outbox` with ORM Transactional Outbox relay featuring in-transaction `enqueue_in_tx`, dialect-aware DDL, PostgreSQL `FOR UPDATE SKIP LOCKED` / SQLite & D1 `UPDATE ... RETURNING` claiming, exponential retry backoff, and `DEAD_LETTERED` poison-row isolation.
