---
name: ciallo-orm
description: Use when building SQL queries, ASTs, transactions, hooks, or drivers with unmbt/ciallo-orm.
---

# unmbt/ciallo-orm

## Rules
- Never interpolate user values into SQL strings; always use `Col` predicates, `SqlValue` parameters, or `raw_query` `:param` binding.
- Use `Db::transaction` and nested `DbTx::transaction` (automatic `SAVEPOINT`) so rollback is guaranteed via `defer` + `@async.protect_from_cancel`.
- Reuse `@ciallo/schema::{Page, CursorPage}` for paginated responses.
- Keep `schema`, `ast`, and `dialect` 4-target pure (`native`, `js`, `wasm`, `wasm-gc`).
- Use `chunk_by_bind_limit` + `sql_placeholders` or `named_in_params` / `named_in_chunks` / `to_sql_values` (`unmbt/ciallo-orm/query`, re-exported at root) when building batched `IN (...)` queries across SQLite/D1/PostgreSQL parameter limits.
- Use `@orm_plugin.OrmBundle::OrmBundle(db?, actor_id_extractor?)` (or `bundle(db, ...)` / `bundle_per_request(...)`) for dual-mode singleton DB and per-request Cloudflare D1 `Env` injection.
- Wrap local test drivers (e.g. `SqliteDriver::open_memory()`) in `@orm_testing.D1GuardDriver::D1GuardDriver(inner)` to catch Cloudflare D1's 100-param cap, tx `RETURNING` ban, and write-then-read ban during `moon test`.
