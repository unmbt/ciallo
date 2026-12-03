---
"moonbit:unmbt/webstd": patch
"moonbit:unmbt/ciallo": patch
"moonbit:unmbt/ciallo-native": patch
"moonbit:unmbt/ciallo-js": patch
"moonbit:unmbt/ciallo-orm": patch
"moonbit:unmbt/ciallo-driver-pg": patch
"moonbit:unmbt/ciallo-migrate": patch
"moonbit:unmbt/ciallo-redis": patch
"moonbit:unmbt/ciallo-otel": patch
"moonbit:unmbt/ciallo-actuator": patch
---

Harden P0 correctness and security boundaries across the workspace:
- `unmbt/ciallo-redis`: upgrade Native `tls=true` over `@tls.Tls` (explicitly rejecting `tls=true` on Wasm raw sockets), add ACL `username` authentication for RESP3 `HELLO 3 AUTH` and RESP2 `AUTH`, and isolate out-of-band RESP3 `Push` frames in Auto-Pipelining with an optional `on_push` callback.
- `unmbt/ciallo-native` & `unmbt/ciallo-js`: acquire connection semaphore before `server.accept()` to prevent FD leaks at `max_connections`, add `header_timeout_ms` / `keep_alive_timeout_ms` (Slowloris defense) with clean idle task cancellation on shutdown, and harden `trust_proxy` client IP extraction with right-to-left `trusted_proxy_hops` and highest-priority `real_ip_header` (plus `JsServeOptions`).
- `unmbt/ciallo-otel` & `unmbt/ciallo`: propagate Stage 1 `on_request` hooks through `use_bundle` so `OtelBundle` measures full end-to-end durations including 404/400/422 spans; add bounded `max_queue_size` + `dropped_count`, transient failure re-queueing, `Lifecycle::run_background` periodic `flush_interval_ms` timer flushing, and single-backoff retry on `on_stop`.
- `unmbt/ciallo-actuator`: negotiate OpenMetrics 1.0 vs Prometheus Text 0.0.4 via `Accept` header (fixing `# TYPE` naming and `# EOF` handling) and emit per-route low-cardinality `ciallo_http_request_duration_seconds` histograms.
- `unmbt/ciallo-migrate`, `unmbt/ciallo-orm`, & `unmbt/ciallo-driver-pg`: add dedicated-session PostgreSQL advisory locking (`pg_advisory_lock`/`pg_advisory_unlock`) for `apply_migrations` and `rollback_migrations` and upgrade `split_sql_statements` to support named `$tag$...$tag$` dollar-quoted blocks.
- `unmbt/webstd`: enforce RFC 6265bis case-insensitive `__Host-` / `__Secure-` cookie prefix rules and RFC 9110 token name validation in both serialization and `Set-Cookie` parsing.
