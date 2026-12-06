---
"unmbt/webstd": minor
"unmbt/ciallo-id": minor
"unmbt/ciallo": minor
"unmbt/ciallo-testing": minor
"unmbt/ciallo-orm": minor
"unmbt/ciallo-driver-pg": patch
"unmbt/ciallo-redis": patch
"unmbt/ciallo-gen": minor
"unmbt/ciallo-queue": minor
"unmbt/ciallo-queue-redis": minor
"unmbt/ciallo-queue-outbox": minor
---

Architecture evolution, streaming multipart, advanced ORM/OpenAPI/Eden capabilities, module dependency decoupling, and live-infrastructure CI gating:

- `unmbt/ciallo`: deferred root `Scope::Global` hook merging in `App::freeze()`, zero-overhead `AroundHook` (`App::on_around` / `RouteOptions.around`), segment-scoped `guard_group` `on_request`, `App::mount(prefix, child)`, hardened `App::ws` (`hide_from_openapi`, `501` without slot, deferred cleanups), lock-free `ContextKey[T]` with O(1) immutable `Env::with_binding` overlays, unified 3-tier `Context::get_state`, and OpenAPI 3.1 multi-auth (`SecurityScheme`), multi-media (`RequestBodySpec`), and `AllOf`/`OneOf`/`AnyOf` schema composition.
- `unmbt/webstd`: zero-full-buffering streaming `MultipartReader` / `MultipartPart`, `sanitize_filename`, and quote-aware multipart boundary parsing.
- `unmbt/ciallo-orm`: `Db`/`DbTx` `insert_returning`/`update_returning`/`delete_returning` decoders, CTE (`WITH`/`WITH RECURSIVE`), `Exists`/`InSubquery`/`ScalarSubquery`, `Window` functions, `LockMode` (`FOR UPDATE SKIP LOCKED`), partial unique index `OnConflict.target_where`, quote-aware `Expr::Raw`, and `unmbt/ciallo-orm/testing` (`with_rollback_tx` + single-connection `SAVEPOINT` proxy `with_rollback_db`).
- `unmbt/ciallo-testing`: decoupled from ORM dependencies, added in-memory duplex `TestClient::ws`, RFC 6265 Cookie Jar (`Path`/`Domain`/`Secure`/empty values), and ESM `node:fs/promises`.
- `unmbt/ciallo-id`, `unmbt/ciallo-queue`, `unmbt/ciallo-queue-redis`, `unmbt/ciallo-queue-outbox`: decoupled `ciallo-id` to zero-dependency Tier 0, split Redis and Outbox backends out of `ciallo-queue`, and refined `.changeset/config.json` linked groups into a cycle-free unidirectional DAG.
- `unmbt/ciallo-gen`: preserved strongly-typed path/query parameters (`Int32`/`Double`/`Bool`/`Array[T]`) in `eden_mbt` and added `allOf`/`FormData`/`URLSearchParams` support in `eden_ts`.
