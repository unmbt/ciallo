---
"moonbit:unmbt/ciallo": patch
"moonbit:unmbt/ciallo-redis": patch
"moonbit:unmbt/ciallo-redis-plugin": patch
"moonbit:unmbt/ciallo-resilience": patch
"moonbit:unmbt/ciallo-queue-redis": patch
"moonbit:unmbt/ciallo-actuator": patch
"moonbit:unmbt/ciallo-security": patch
---

Wave C hot-path and high-concurrency performance optimizations (`TASK-12`..`TASK-16`):
- Redis & Redis Plugin (`TASK-12`, `TASK-13`): add dedicated background auto-pipeline flusher (`RedisClient::run_flusher`, `attach_flusher`, `connect_with_group`, and `RedisLifecycle::run_background`) so cancelling a single timed-out caller no longer poisons or closes the shared socket for concurrent pipelined peers; add `RedisClient::evalsha_cached` / `evalsha_cached` and `redis_eval_lua(client)` (`EVALSHA` with `NOSCRIPT` fallback) and upgrade `RedisKvStore::delete_if_equals` to `EVALSHA`.
- Resilience & Redis Queue (`TASK-13`, `TASK-15`): replace `RateLimiter::SlidingWindow` timestamp arrays with an $O(1)$ dual-window weighted counter (< 128 bytes KV payload regardless of limit); upgrade all 4 `RedisJobQueue` Lua scripts (`poll`/`ack`/`nack`/`requeue_processing`) to `EVALSHA` with automatic `NOSCRIPT` fallback; add `IdempotencyBundle::skip_multipart_body_hash` (default `true`) so streaming `multipart/form-data` uploads bypass full `ctx.bytes()` buffering.
- Security (`TASK-15`): add `CsrfOptions::allow_multipart_form_field` (default `false`) and `max_multipart_csrf_bytes` (default `65536`) so `CsrfBundle` does not buffer streaming `multipart/form-data` bodies into memory.
- Actuator (`TASK-14`): replace `MetricsRegistry::phase_durations` map with a 9-slot `FixedArray[HistogramData?]` indexed by `LifecyclePhase`, switch `http_requests`/`http_durations` to structured keys with canonicalized HTTP methods and cached pre-escaped Prometheus labels (privatizing internal `http_requests`/`http_durations`/`phase_durations` storage fields and `HistogramData`), and eliminate per-request closure/string allocations on `record_trace`.
- Core & Router (`TASK-16`): split `Context` into a compact 12-field hot struct with lazily allocated `ColdContext?` and zero-copy route plan lookups; replace `RouteNode.handlers` `Map` with a 9-slot `FixedArray` + `UInt32` method bitmask (with optional `custom_handlers` overflow) for $O(1)$ dispatch and bitmask `allowed_methods`.
