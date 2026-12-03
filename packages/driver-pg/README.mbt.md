# unmbt/ciallo-driver-pg

PostgreSQL v3 wire driver for `unmbt/ciallo-orm` featuring:

- Four-target pure wire protocol & SCRAM-SHA-256 package (`unmbt/ciallo-driver-pg/proto`)
- Native/Wasm pooled TCP driver with optional TLS (`moonbitlang/core/async/tls`), per-connection LRU prepared statement cache (default 256), and out-of-band `CancelRequest` propagation on cancellation
- JavaScript bridge (`JsPgDriver`) for `pg`, `@neondatabase/serverless`, and Cloudflare Hyperdrive
