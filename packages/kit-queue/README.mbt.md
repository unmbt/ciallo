# unmbt/ciallo-queue

Cloud-edge isomorphic `JobQueue` core and `Scheduler` for `unmbt/ciallo` (zero Redis/ORM dependencies):
- `JobQueue` trait & `MemoryJobQueue` (delayed jobs, retries, idempotency, DLQ)
- `Scheduler` (`CronExpr`) + Cloudflare Queues & Cron Triggers bridges
- Persistent backend micro-packages:
  - `unmbt/ciallo-queue-redis`: `RedisJobQueue` backed by `unmbt/ciallo-redis`
  - `unmbt/ciallo-queue-outbox`: `OutboxQueue` Transactional Outbox over `unmbt/ciallo-orm` `DbTx`
