# Changelog

## 0.5.0 - 2026-12-20

### Minor Changes

- [`64fe86c`](https://github.com/unmbt/ciallo/commit/64fe86c19c7c04e075aa3f138375ac21d69a8b96) - v0.5 Round 3 Wave 1 & Wave 2 (ADR-022):
  - `ciallo-gen`: add struct `#ciallo.serde(rename_all="camelCase"|"snake_case"|"kebab-case"|"PascalCase")` and field-level `#ciallo.rename(...)` generating matching `Schema`, `ToJson`, and `FromJson`; enhance `eden --target ts --with-runtime` with `CialloOperations` / `OpParams` / `OpQuery` / `OpBody` / `OpResponse`, OpenAPI tag-grouped namespaces, `getAuthToken`, `filterQueryValue`, `timeoutMs`, `meta`, `onError`, and `shouldRetry`.
  - `@unmbt/ciallo-cli`: add multi-app Monorepo `apps` configuration, `gen.eden` array targets, and `--app <name>` filtering.
  - `ciallo-driver-mysql`: add official MySQL 5.7/8.0 pure MoonBit wire protocol driver across Native, Node.js/Bun (zero-npm dynamic `node:net`/`node:tls` + optional `JsMysqlDriver` `mysql2` bridge), and Wasm.
  - `ciallo-orm`, `ciallo-migrate`, `ciallo-queue-outbox`, `ciallo-data`: complete MySQL production DDL/diff/advisory-lock/outbox support, add `DataError::{ConstraintViolation, QueryRejected}`, extend `AuditHook` with `created_by_col`/`updated_by_col`/`TimestampUnit`, add `BlockAttackHook`, and extend `SoftDeleteHook` with `SoftDeleteStrategy::ZeroOrId`.
- Linked release: aligned to `0.5.0` as part of the workspace-wide Round 6 closeout (ADR-028); no package-specific breaking changes. See `docs/decisions/028-v05-round6-release-closeout.md`.

## 0.0.0 - 2026-12-16

### Minor Changes

- Initial Tier 2 MySQL 5.7/8.0 wire protocol driver (`unmbt/ciallo-driver-mysql`, ADR-022) for `unmbt/ciallo-orm`, providing 4-target pure MoonBit wire protocol (`proto/`), `mysql_native_password` and `caching_sha2_password` authentication, LRU prepared statement cache, TLS, Native and zero-npm Node.js/Bun TCP transports, optional `JsMysqlDriver` (`mysql2` / Hyperdrive) bridge, `SAVEPOINT` transactions, and session-bound `GET_LOCK`/`RELEASE_LOCK` advisory locks.
