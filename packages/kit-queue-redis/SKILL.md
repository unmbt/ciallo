---
name: ciallo-queue-redis
description: Redis-backed production JobQueue implementation (UUIDv7, atomic Lua leasing, delayed ZSET, DLQ) for unmbt/ciallo-queue.
---

# unmbt/ciallo-queue-redis

- Construct `RedisJobQueue::RedisJobQueue(client~, clock~, key_prefix~, idempotency_ttl_sec~, lease_timeout_ms~)` backed by `unmbt/ciallo-redis`.
- Implements `@queue.JobQueue` (`enqueue`, `poll`, `ack`, `nack`) plus `requeue_processing(queue~)` for expired-lease reaping.
- Keeps `unmbt/ciallo-queue` free of Redis dependencies unless this backend module is explicitly imported.
