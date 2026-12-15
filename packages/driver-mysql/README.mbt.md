# unmbt/ciallo-driver-mysql

Official MySQL 5.7 / 8.0 wire protocol driver for [`unmbt/ciallo-orm`](../orm).

## Features

- **Pure MoonBit Wire Protocol (`proto/`)**: 4-target (`native` / `js` / `wasm` / `wasm-gc`) zero-dependency implementation of MySQL packet framing (>16MiB multi-packet split/reassembly), `HandshakeV10`, `mysql_native_password` (FIPS 180-4 SHA-1), `caching_sha2_password` (SHA-256), `COM_QUERY`, `COM_STMT_PREPARE`/`COM_STMT_EXECUTE`/`COM_STMT_CLOSE`, text & binary resultset decoders, and canonical `DataError` mapping (`1062` -> `UniqueViolation`, `1451`/`1452` -> `ForeignKeyViolation`, `1213`/`1205` -> `SerializationFailure`, `1048`/`1406`/`1264` -> `ConstraintViolation`).
- **Dual-runtime Production Support**:
  - **Native**: `moonbitlang/core/async/socket` + `moonbitlang/core/async/tls` STARTTLS.
  - **Node.js / Bun (Zero-npm default)**: dynamic `import("node:net")` / `import("node:tls")` running the pure MoonBit wire protocol without polluting Cloudflare Workers static bundles.
  - **JS Bridge (`JsMysqlDriver`)**: optional bridge for npm `mysql2/promise` Pool/Connection or Cloudflare Hyperdrive.
- **Enterprise Pool & Safety**: built on `unmbt/ciallo-data/pool` with `Lease::mark_tainted` on cancellation/errors, per-connection LRU prepared statement cache, `SAVEPOINT` transactions, `CLIENT_MULTI_STATEMENTS` disabled by default, and session-bound `GET_LOCK` / `RELEASE_LOCK` advisory locks.

## Quick Start

```moonbit no-check
let drv = @mysql.MysqlDriver::from_url(
  "mysql://root:123456@127.0.0.1:3306/demo?sslmode=prefer&charset=utf8mb4",
)
defer drv.close()
let db = @orm.Db::Db(drv)
```
