---
name: ciallo-driver-sqlite
description: Production SQLite SqlDriver (Native vendored sqlite3 WAL C FFI + Node node:sqlite / Bun bun:sqlite, 1-Writer + N-Readers pool) for unmbt/ciallo-orm.
---

# unmbt/ciallo-driver-sqlite

- `SqliteDriver::open(SqliteConfig::SqliteConfig(path="app.db", reader_pool_size=4))` opens a WAL-enabled file DB with 1 Writer + N Readers.
- `SqliteDriver::open_memory()` opens an in-memory SQLite DB with `foreign_keys = ON`.
- Implements `@driver.SqlDriver` and `@driver.SqlTx` with `BEGIN IMMEDIATE` and nested `SAVEPOINT` support.
