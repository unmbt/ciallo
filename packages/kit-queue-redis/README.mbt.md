# unmbt/ciallo-queue-redis

Production Redis-backed `JobQueue` implementation for [`unmbt/ciallo-queue`](../kit-queue/README.mbt.md).

## Capabilities

- Globally unique RFC 9562 UUIDv7 job IDs (`unmbt/ciallo-id`)
- Redis Cluster hash-tagged keys (`{prefix}{queue}:*`) preventing `CROSSSLOT` errors
- Atomic `SET ... EX ... NX` idempotency deduplication with failure rollback
- Delayed ZSET promotion + crash-safe Lua leasing (`attempts` + fencing `_lease` token)
- Atomic Lua `nack` retry/DLQ routing and lease-aware `requeue_processing`
