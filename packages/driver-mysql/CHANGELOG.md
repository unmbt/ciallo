# Changelog

## 0.4.0 - 2026-12-20

### Minor Changes

- [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96) Thanks [@Wyatex](https://github.com/Wyatex)! - v0.5 Round 3 Wave 1 & Wave 2 (ADR-022):
  - `ciallo-gen`: add struct `#ciallo.serde(rename_all="camelCase"|"snake_case"|"kebab-case"|"PascalCase")` and field-level `#ciallo.rename(...)` generating matching `Schema`, `ToJson`, and `FromJson`; enhance `eden --target ts --with-runtime` with `CialloOperations` / `OpParams` / `OpQuery` / `OpBody` / `OpResponse`, OpenAPI tag-grouped namespaces, `getAuthToken`, `filterQueryValue`, `timeoutMs`, `meta`, `onError`, and `shouldRetry`.
  - `@unmbt/ciallo-cli`: add multi-app Monorepo `apps` configuration, `gen.eden` array targets, and `--app <name>` filtering.
  - `ciallo-driver-mysql`: add official MySQL 5.7/8.0 pure MoonBit wire protocol driver across Native, Node.js/Bun (zero-npm dynamic `node:net`/`node:tls` + optional `JsMysqlDriver` `mysql2` bridge), and Wasm.
  - `ciallo-orm`, `ciallo-migrate`, `ciallo-queue-outbox`, `ciallo-data`: complete MySQL production DDL/diff/advisory-lock/outbox support, add `DataError::{ConstraintViolation, QueryRejected}`, extend `AuditHook` with `created_by_col`/`updated_by_col`/`TimestampUnit`, add `BlockAttackHook`, and extend `SoftDeleteHook` with `SoftDeleteStrategy::ZeroOrId`.

### Patch Changes

- Updated dependencies [[`b2058f1`](https://github.com/unmbt/ciallo/commit/b2058f186bcd2e8de4b3d5e9415c07d90e001ab8), [`aa6f4bc`](https://github.com/unmbt/ciallo/commit/aa6f4bc52b0535eef18e20067c3c01d5fce77a56), [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96), [`0a90590`](https://github.com/unmbt/ciallo/commit/0a90590999a00930870e20c00349757cfa5392ae), [`027153a`](https://github.com/unmbt/ciallo/commit/027153aebbab9d936090e312779ad758cc151ddb), [`28774b5`](https://github.com/unmbt/ciallo/commit/28774b5696164633cfc22e3a0708da818dd561ca)]:
  - unmbt/webstd@0.4.0
  - unmbt/ciallo-orm@0.4.0
  - unmbt/ciallo-data@0.4.0

## 0.0.0 - 2026-12-16

### Minor Changes

- Initial Tier 2 MySQL 5.7/8.0 wire protocol driver (`unmbt/ciallo-driver-mysql`, ADR-022) for `unmbt/ciallo-orm`, providing 4-target pure MoonBit wire protocol (`proto/`), `mysql_native_password` and `caching_sha2_password` authentication, LRU prepared statement cache, TLS, Native and zero-npm Node.js/Bun TCP transports, optional `JsMysqlDriver` (`mysql2` / Hyperdrive) bridge, `SAVEPOINT` transactions, and session-bound `GET_LOCK`/`RELEASE_LOCK` advisory locks.
