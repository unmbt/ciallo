---
"moonbit:unmbt/ciallo-js": patch
---

Fix JS adapter streaming timeout and Node.js keep-alive `headersTimeout`:
- `unmbt/ciallo-js`: decouple per-hop redirect/connect timeout from explicit `HttpSendOptions::total_timeout_ms` in `FetchHttpClient` so default `follow_redirects=true` SSE and streaming responses are not aborted at `timeout_ms` once response headers arrive.
- `unmbt/ciallo-js`: ensure Node.js `server.headersTimeout` is raised above `server.keepAliveTimeout` (`keepAliveTimeout + 1000`) when `keep_alive_timeout_ms` exceeds Node's default 60s `headersTimeout`.
