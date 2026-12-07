---
"moonbit:unmbt/webstd": patch
"moonbit:unmbt/ciallo": patch
"moonbit:unmbt/ciallo-orm": patch
"moonbit:unmbt/ciallo-driver-pg": patch
"moonbit:unmbt/ciallo-resilience": patch
"moonbit:unmbt/ciallo-redis-plugin": patch
"moonbit:unmbt/ciallo-static": patch
"moonbit:unmbt/ciallo-mcp": patch
"moonbit:unmbt/ciallo-js": patch
"moonbit:unmbt/ciallo-native": patch
---

Wave A security, concurrency, and protocol correctness fixes (`TASK-01`..`TASK-10`):
- Schema (`TASK-01`): fix `AllOf + Record` response normalization bypass on both compiled (`CompiledSchema::normalize`) and uncompiled (`normalize_json`) paths so nested sensitive/undeclared fields are stripped, while restoring zero-allocation copy-on-write on clean `AllOf` objects.
- Core (`TASK-02`): add internal `App::fetch_mounted` to share parent `locals`, inherit merged `providers` across single and nested mounts, propagate linked `TraceContext` child spans, defer parent `on_cleanup` across mounted `App::ws` upgrades, and evaluate parent `405 Method Not Allowed` before falling through to mounted sub-apps.
- ORM & PG Driver (`TASK-03`, `TASK-04`, `TASK-07`): lower PostgreSQL `max_bind_params` conservatively to `32767` across `SqlDriver`/`SqlTx`/`SqlExecutor` and enforce upper-bound checks in `encode_parse`, `encode_bind`, and `PgConnection::run_extended`; serialize `with_rollback_db` single-connection access with `@async.Semaphore(1)` and wrap Postgres statements in implicit `SAVEPOINT` to recover from `25P02`; upgrade `expand_named_sql` with UTF-16 surrogate-safe copying, quoted identifiers, PG dollar-quotes (ignoring `$` in identifiers), dialect-accurate block comments, and PG array slice handling.
- Resilience & Static (`TASK-05`, `TASK-06`): add `KvStore::delete_if_equals` (atomic in `MemoryKv` and Lua `EVAL` in `RedisKvStore`) and CSPRNG owner-token fencing + configurable `lock_ttl_secs` across all lock-release paths in `IdempotencyBundle`; restrict `StaticBundle` SPA fallback to explicit positive `text/html`/`application/xhtml+xml` `Accept` headers and let non-traversal special encodings pass through Stage 1 under `prefix="/"` while continuing to reject `/` and `\` `..` traversal with `400`.
- MCP HTTP, WebSocket Adapters & WebStd (`TASK-08`, `TASK-09`, `TASK-10`): add a `defer` cancellation guard around `first_signal.get()` in `mcp/http` to prevent orphan background tool leaks; forward pipeline headers and multi-value `Set-Cookie` on 101 and rejection WS upgrades across Node/Bun/CF Workers and enforce RFC 6455 §8.1 fatal UTF-8 (`1007`) decoding in Node; track `preamble_at_line_start` across `MultipartReader` sliding discards in `webstd/http`.
