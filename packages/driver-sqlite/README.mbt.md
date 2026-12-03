# unmbt/ciallo-driver-sqlite

Production SQLite `SqlDriver` for `unmbt/ciallo-orm`:

- **Native target**: C FFI over vendored public-domain SQLite3 amalgamation (`sqlite3.c`), enabling `PRAGMA journal_mode = WAL`, `synchronous = NORMAL`, `foreign_keys = ON`, and `busy_timeout = 5000`
- **JavaScript target**: Zero-dependency runtime auto-detection (`bun:sqlite` on Bun, `node:sqlite` `DatabaseSync` on Node.js 22.5+)
- **1-Writer + N-Readers pool**: Serializes write statements and transactions while serving concurrent read queries through a dedicated read-only pool
- **Extended error code mapping**: Maps `SQLITE_CONSTRAINT_UNIQUE` (2067) / `PRIMARYKEY` (1555) to `DataError::UniqueViolation` and `SQLITE_CONSTRAINT_FOREIGNKEY` (787) to `DataError::ForeignKeyViolation`
