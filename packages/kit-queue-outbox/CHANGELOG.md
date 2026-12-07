# Changelog

## 0.3.0

- Initial release of `unmbt/ciallo-queue-outbox` with ORM Transactional Outbox relay featuring in-transaction `enqueue_in_tx`, dialect-aware DDL, PostgreSQL `FOR UPDATE SKIP LOCKED` / SQLite & D1 `UPDATE ... RETURNING` claiming, exponential retry backoff, and `DEAD_LETTERED` poison-row isolation.
