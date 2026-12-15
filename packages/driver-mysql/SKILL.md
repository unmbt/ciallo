---
name: unmbt-ciallo-driver-mysql
description: Official MySQL 5.7/8.0 wire protocol driver for unmbt/ciallo-orm across Native, Node.js/Bun, and Wasm.
---

# unmbt/ciallo-driver-mysql

- **Entry points**:
  - `MysqlConfig::from_url("mysql://user:pass@host:3306/db?sslmode=prefer&charset=utf8mb4")`
  - `MysqlDriver::MysqlDriver(config)` / `MysqlDriver::from_url(dsn)` / `MysqlDriver::with_connector(config, connector)`
  - JS target bridge: `JsMysqlDriver::JsMysqlDriver(mysql2_pool_or_conn)`
  - Pure 4-target wire protocol subpackage: `unmbt/ciallo-driver-mysql/proto`
- **Implements**: `@driver.SqlDriver` (`dialect() -> MySql`, `max_bind_params() -> 65535`, `query_rows`, `execute`, `begin_tx`, `acquire_advisory_lock` via session-bound `GET_LOCK`/`RELEASE_LOCK`, `run_background`).
- **Key guarantees**:
  - Supports MySQL 5.7 (`mysql_native_password`) and MySQL 8.0+ (`caching_sha2_password` fast auth + TLS full auth + `AuthSwitchRequest`).
  - Explicitly disables `CLIENT_MULTI_STATEMENTS`.
  - Parameterized queries use per-connection LRU `COM_STMT_PREPARE` + `COM_STMT_EXECUTE` binary protocol; parameterless DDL/tx statements use `COM_QUERY`.
  - Any mid-query error or cancellation marks the pooled lease tainted (`Lease::mark_tainted()`) so half-consumed wire streams are never returned to the pool.
