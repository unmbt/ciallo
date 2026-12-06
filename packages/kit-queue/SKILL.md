---
name: ciallo-queue
description: Use when scheduling background jobs with the core JobQueue trait, MemoryJobQueue, Cron schedules, or Cloudflare Queues/Cron Triggers (zero Redis/ORM dependencies).
---

# unmbt/ciallo-queue

## Key APIs
- `JobQueue` trait & `MemoryJobQueue` (delayed jobs, retries, idempotency, dead-letter queue).
- `Scheduler` + `CronExpr` + `dispatch_cf_queue_batch` / `dispatch_cf_cron`.
- For persistent backends, install `unmbt/ciallo-queue-redis` (`RedisJobQueue`) or `unmbt/ciallo-queue-outbox` (`OutboxQueue`).
