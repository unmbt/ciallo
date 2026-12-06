# unmbt/ciallo-queue-outbox

ORM Transactional Outbox relay for [`unmbt/ciallo-queue`](../kit-queue/README.mbt.md).

## Capabilities

- Atomic in-transaction `enqueue_in_tx(tx, queue~, payload~)` so rolled-back business transactions never leak messages
- Dialect-aware DDL via `outbox_table_ddl(dialect)` with composite polling index
- PostgreSQL `FOR UPDATE SKIP LOCKED` and SQLite/D1 atomic `UPDATE ... RETURNING` claiming
- Exponential retry backoff and `DEAD_LETTERED` isolation for poison records
