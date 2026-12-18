# Changelog

## 0.0.0 - 2026-12-16

### Minor Changes

- Initial Tier 2 MySQL 5.7/8.0 wire protocol driver (`unmbt/ciallo-driver-mysql`, ADR-022) for `unmbt/ciallo-orm`, providing 4-target pure MoonBit wire protocol (`proto/`), `mysql_native_password` and `caching_sha2_password` authentication, LRU prepared statement cache, TLS, Native and zero-npm Node.js/Bun TCP transports, optional `JsMysqlDriver` (`mysql2` / Hyperdrive) bridge, `SAVEPOINT` transactions, and session-bound `GET_LOCK`/`RELEASE_LOCK` advisory locks.
