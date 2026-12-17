---
name: ciallo-resilience
description: Use when adding KvStore rate limiting, Stripe-style Idempotency-Key deduplication, circuit breakers, concurrency limits, timeouts, or jittered retries to ciallo routes or outbound HttpClients.
---

# unmbt/ciallo-resilience

## Key APIs
- `RateLimiter` + `rate_limit_guard` / `RedisRateLimiter` + `redis_rate_limit_guard` (TokenBucket / SlidingWindow over `KvStore` or Redis Lua).
- `app.use_bundle(IdempotencyBundle::IdempotencyBundle(kv~))` for concurrent-safe `Idempotency-Key` replay.
- `concurrency_limit_guard(limiter, bypass?=...)` (`AroundHook`: 503 overload protection with `/healthz`, `/readyz`, `OPTIONS` default bypass and `defer` permit release).
- `repeat_submit_guard(kv~, interval_ms?=3000, key_builder?=...)` (`EarlyHook`: atomic `KvStore::put_if_absent` duplicate submission rejection with 409/429 RFC 9457 `ProblemDetails`).
- `CircuitBreaker`, `ConcurrencyLimiter`, `with_timeout`, `retry_with_jitter`, `ResilientHttpClient`.
