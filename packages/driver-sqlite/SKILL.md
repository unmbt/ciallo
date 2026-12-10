---
name: ciallo-driver-sqlite
description: Production SQLite SqlDriver (Native vendored sqlite3 WAL C FFI + Node node:sqlite / Bun bun:sqlite, 1-Writer + N-Readers pool) for unmbt/ciallo-orm.
---

# unmbt/ciallo-driver-sqlite

- `SqliteDriver::open(SqliteConfig::SqliteConfig(path="data/app.db", reader_pool_size=4, create_parent_dirs=true))` auto-creates missing parent directories for non-memory writable file DBs (Native & Node/Bun) and opens a WAL-enabled 1-Writer + N-Readers pool.
- `SqliteDriver::open_memory()` opens an in-memory SQLite DB with `foreign_keys = ON`.
- Implements `@driver.SqlDriver` and `@driver.SqlTx` with `BEGIN IMMEDIATE` and nested `SAVEPOINT` support.
