---
"unmbt/ciallo-gen": minor
"unmbt/ciallo-data": minor
"unmbt/ciallo-orm": minor
"unmbt/ciallo-driver-mysql": minor
"unmbt/ciallo-migrate": minor
"unmbt/ciallo-queue-outbox": minor
---

v0.5 Round 3 Wave 1 & Wave 2 (ADR-022):
- `ciallo-gen`: add struct `#ciallo.serde(rename_all="camelCase"|"snake_case"|"kebab-case"|"PascalCase")` and field-level `#ciallo.rename(...)` generating matching `Schema`, `ToJson`, and `FromJson`; enhance `eden --target ts --with-runtime` with `CialloOperations` / `OpParams` / `OpQuery` / `OpBody` / `OpResponse`, OpenAPI tag-grouped namespaces, `getAuthToken`, `filterQueryValue`, `timeoutMs`, `meta`, `onError`, and `shouldRetry`.
- `@unmbt/ciallo-cli`: add multi-app Monorepo `apps` configuration, `gen.eden` array targets, and `--app <name>` filtering.
- `ciallo-driver-mysql`: add official MySQL 5.7/8.0 pure MoonBit wire protocol driver across Native, Node.js/Bun (zero-npm dynamic `node:net`/`node:tls` + optional `JsMysqlDriver` `mysql2` bridge), and Wasm.
- `ciallo-orm`, `ciallo-migrate`, `ciallo-queue-outbox`, `ciallo-data`: complete MySQL production DDL/diff/advisory-lock/outbox support, add `DataError::{ConstraintViolation, QueryRejected}`, extend `AuditHook` with `created_by_col`/`updated_by_col`/`TimestampUnit`, add `BlockAttackHook`, and extend `SoftDeleteHook` with `SoftDeleteStrategy::ZeroOrId`.
