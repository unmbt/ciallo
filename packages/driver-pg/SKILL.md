---
name: ciallo-driver-pg
description: PostgreSQL v3 wire driver (SCRAM-SHA-256, LRU prepared statement cache, cancellation propagation, TLS, and JS Serverless bridge) for unmbt/ciallo-orm.
---

# unmbt/ciallo-driver-pg

- `PgConfig::from_url("postgres://user:pass@host:5432/db?sslmode=require")`
- `PgDriver::PgDriver(config)` implements `@driver.SqlDriver` with `@pool.Pool` and LRU prepared statement cache (`statement_cache_size`, default 256).
- `JsPgDriver::JsPgDriver(client)` bridges Node `pg`, `@neondatabase/serverless`, and Cloudflare Hyperdrive on `--target js`.
- `unmbt/ciallo-driver-pg/proto` is a 4-target pure protocol package exposing `ScramClient`, `PgDecoder`, OID codecs, and SQLSTATE error mapping.
