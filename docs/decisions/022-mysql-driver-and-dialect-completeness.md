# ADR-022: 官方 MySQL 驱动（`unmbt/ciallo-driver-mysql`）与方言/迁移/Outbox 生产闭环

- **状态**：Accepted
- **日期**：2026-12-15
- **关联规划**：[`docs/spec/roadmap-and-acceptance.md`](../spec/roadmap-and-acceptance.md)（v0.5 Round 3 Wave 2：`TASK-04`、`TASK-05`、`TASK-06`）

## 1. 背景

下游企业级全栈项目（如 `unmbt/ciallo-admin`）的持久化验收基线覆盖 **MySQL 5.7.26+** 与 **MySQL 8.0+**，且要求默认同时运行于 **Native** 与 **Node.js / Bun** 双运行时。

虽然 `ciallo-orm/dialect` 已有 `DialectKind::MySql` 雏形，但仍缺少官方驱动与完整的生产闭环：

1. 社区现有 MoonBit MySQL 驱动均存在硬性约束冲突：或依赖本地 C 库（`libmariadb`）阻塞事件循环且不支持 JS/Wasm，或依赖外部 `moonbitlang/async` 违反 `AGENTS.md` 红线；
2. `ciallo-migrate` 元数据表与 `schema_diff` 对 MySQL 仍存在双引号、无前缀长度 `TEXT` 主键、`DROP CONSTRAINT` 等不兼容语法；
3. `ciallo-queue-outbox` 使用的 `UPDATE ... RETURNING` 与自引用子查询在 MySQL 5.7/8.0 上不可执行；
4. `ciallo-orm/query` 缺少操作人审计填充（`created_by`/`updated_by`）、防全表写保护（`BlockAttackHook`）与适配 MySQL 唯一索引的逻辑删除策略（`deleted = 0 / deleted = id`）。

## 2. 决策

### 2.1 新增独立 Tier 2 官方驱动模块 `unmbt/ciallo-driver-mysql`

- 放置于 `packages/driver-mysql/`，拓扑位置与 `packages/driver-pg` 完全平级，仅依赖 Tier 0/1 数据底座（`unmbt/webstd`、`unmbt/ciallo-data`、`unmbt/ciallo-orm`），**零外部 MoonBit 依赖、零 C FFI 依赖**。
- **双包分层**：
  - `unmbt/ciallo-driver-mysql/proto`：全 4 目标（`native` / `js` / `wasm` / `wasm-gc`）纯同步 MySQL Wire 协议核，实现 >16MiB 多包拆组、`HandshakeV10`、`mysql_native_password`（纯 MoonBit FIPS 180-4 SHA-1）、`caching_sha2_password`（复用 `unmbt/webstd/crypto` SHA-256）、`COM_QUERY`、`COM_STMT_PREPARE`/`COM_STMT_EXECUTE`/`COM_STMT_CLOSE`、文本/二进制行解码以及 SQLSTATE/errno 到 `DataError` 精准映射；
  - `unmbt/ciallo-driver-mysql` 根包：封装 `MysqlConfig`（含 `mysql://` URL 解析）、`MysqlConnection`（含每连接 LRU Prepared Statement 缓存）、`MysqlDriver`（复用 `unmbt/ciallo-data/pool`，支持 `Lease::mark_tainted` 取消安全、会话绑定 `GET_LOCK`/`RELEASE_LOCK` 与 `SAVEPOINT` 事务）。
- **多目标双轨传输**：
  - **Native**：基于 `moonbitlang/core/async/socket` 与 `moonbitlang/core/async/tls`；
  - **JS（Node.js / Bun / Edge）**：默认通过动态 `import("node:net")` / `import("node:tls")` 直跑纯 MoonBit Wire 协议（零 npm 依赖，且不污染 Cloudflare Workers 静态打包）；同时提供 `JsMysqlDriver` 桥接成熟 npm `mysql2/promise` Pool/Connection 或 Cloudflare Hyperdrive；
  - **Wasm**：全量编译协议核、`MockMysqlTransport` 与 `MysqlDriver::with_connector` 自定义注入。

### 2.2 补齐 MySQL 方言、迁移与 Outbox 生产闭环

- **`orm/dialect` & `orm/query`**：
  - MySQL `ILike` 降级为 `LOWER(a) LIKE LOWER(b) ESCAPE '\\'`；
  - 仅有 `OFFSET` 无 `LIMIT` 时自动补 `LIMIT 18446744073709551615 OFFSET ?`；
  - `*_returning` 在 MySQL 方言下快速返回 `DataError::QueryRejected` 给出清晰替代指引；
- **`migrate`**：
  - `_ciallo_migrations` / `_ciallo_seeds` 切换反引号、`VARCHAR(191) PRIMARY KEY`、`CHAR(64)`、`BIGINT`、`ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci`；
  - `split_sql_statements` 补齐反引号、MySQL `#` 行注释与单引号内 `\'`/`\\` 转义；
  - `diff_schemas` 补齐 MySQL `ENGINE=InnoDB`、`MODIFY COLUMN`、`DROP FOREIGN KEY`、`DROP INDEX ... ON ...`；
  - 迁移锁经 `SqlDriver::acquire_advisory_lock` 路由至 MySQL `GET_LOCK` / `RELEASE_LOCK`；
- **`kit-queue-outbox`**：
  - `outbox_table_ddl(MySql)` 使用 `VARCHAR(64)` / `VARCHAR(191)` / `LONGTEXT` / `BIGINT` 与兼容索引语法；
  - `poll_and_dispatch` 在 MySQL 下走短事务 `SELECT ... FOR UPDATE` + `UPDATE ... WHERE id IN (...)`，兼容 MySQL 5.7 与 8.0。

### 2.3 `ciallo-orm/query` 企业级 Hook 增强

- `DataError`（`#non_exhaustive`）新增 `ConstraintViolation` 与 `QueryRejected`，并在 `orm/plugin` 映射为 `400 Bad Request`；
- `AuditHook` 向后兼容扩展 `created_by_col?`、`updated_by_col?` 与 `timestamp_unit~ : TimestampUnit = Micros`（支持 `Millis`）；
- 新增 `BlockAttackHook` 拦截无 `WHERE` 或恒真 `WHERE`（如 `1 = 1`）的全表 `UPDATE` / `DELETE`；
- `SoftDeleteHook` 向后兼容扩展 `SoftDeleteStrategy::ZeroOrId(id_col~)`（`SELECT` 追加 `<col> = 0`，`DELETE` 改写为 `SET <col> = <id_col>`）。

## 3. 后果与约束

- `unmbt/ciallo-driver-mysql` 加入根 `moon.work` 与 `moonset` 发版拓扑（公开模块总数更新为 34 个）；
- 默认关闭 `CLIENT_MULTI_STATEMENTS`，防止堆叠注入；
- 实库测试由 `CIALLO_TEST_MYSQL_URL` 环境变量门控，无本地 MySQL 时跳过而不阻塞离线单测。
