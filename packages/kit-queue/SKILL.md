---
name: ciallo-queue
description: Use when scheduling background jobs with the core JobQueue trait, MemoryJobQueue, Cron schedules, or Cloudflare Queues/Cron Triggers (zero Redis/ORM dependencies).
---

# unmbt/ciallo-queue

## Key APIs
- `JobQueue` trait & `MemoryJobQueue` (delayed jobs, retries, idempotency, dead-letter queue).
- `Scheduler` + `CronExpr` (`parse`, `parse_with_seconds`, `next_run_ms`, `next_n_runs_ms`) + `dispatch_cf_queue_batch` / `dispatch_cf_cron`.
- `CronRunner` (`@runtime.Lifecycle` resident background scheduler with dynamic job management, `max_concurrent_jobs`, `disallow_concurrent`, `on_acquire_lock`, `on_job_start`/`on_job_finish`, and bounded `shutdown_drain_ms`).
- For persistent backends, install `unmbt/ciallo-queue-redis` (`RedisJobQueue`) or `unmbt/ciallo-queue-outbox` (`OutboxQueue`).
