# Changelog

## 0.3.0

- Initial release of `unmbt/ciallo-queue-redis` with production Redis-backed `JobQueue` featuring RFC 9562 UUIDv7 IDs, Redis Cluster hash-tagged keys, atomic `SET ... EX ... NX` deduplication, delayed ZSET promotion, crash-safe Lua leasing with fencing tokens, and DLQ routing.
