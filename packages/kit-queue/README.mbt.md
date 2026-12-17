# unmbt/ciallo-queue

Cloud-edge isomorphic `JobQueue` core and `Scheduler` for `unmbt/ciallo` (zero Redis/ORM dependencies):
- `JobQueue` trait & `MemoryJobQueue` (delayed jobs, retries, idempotency, DLQ)
- `Scheduler` (`CronExpr` 5-field & 6-field with seconds, `next_run_ms` / `next_n_runs_ms` calendar projection) + Cloudflare Queues & Cron Triggers bridges
- Resident `CronRunner` implementing `@runtime.Lifecycle` (dynamic `upsert_job`/`pause_job`/`resume_job`/`remove_job`/`trigger_now`, `max_concurrent_jobs`, `disallow_concurrent`, `on_acquire_lock`, `on_job_start`/`on_job_finish`, graceful `on_stop` drain)
- Persistent backend micro-packages:
  - `unmbt/ciallo-queue-redis`: `RedisJobQueue` backed by `unmbt/ciallo-redis`
  - `unmbt/ciallo-queue-outbox`: `OutboxQueue` Transactional Outbox over `unmbt/ciallo-orm` `DbTx`
