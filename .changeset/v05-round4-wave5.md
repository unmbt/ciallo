---
"unmbt/ciallo": minor
"unmbt/ciallo-gen": minor
---

v0.5 Round 4 Wave 5 (large file splitting, `schema_gen` bloat reduction, and workspace hygiene):
- `unmbt/ciallo` (`ciallo/schema`, `ciallo/core`):
  - Add compact, zero-reflection codegen runtime helpers in `unmbt/ciallo/schema` (`field_of`, `lazy_schema_ref`, `with_visiting_flag`, `with_visiting_key`, `set_opt_json`, `expect_json_object`, `req_json_field`, `opt_json_field`, `opt_nullable_json_field`) across all four targets (`native`, `js`, `wasm`, `wasm-gc`).
  - Split `packages/ciallo/core/{app,context}.mbt` into cohesive sibling files with zero package boundary or `.mbti` changes.
- `unmbt/ciallo-gen` (`packages/gen`):
  - Update `schema` codegen to emit the new `@schema` runtime helpers, omit redundant default `contains_dynamic_or_sensitive` (`false`) overrides and empty `SchemaMeta::SchemaMeta()` arguments, and recursively recognize known non-dynamic wrapper types (`@schema.Nullable`, `Array`, `FixedArray`, `ReadOnlyArray`, `@schema.Page`, `@schema.CursorPage`, `Map[String, ...]`, `@id.{Uuid,Ulid,Snowflake}`), reducing raw example output by ~20% (869 -> 692 lines across 6 examples) and cutting `#ciallo.serde(rename_all=...)` field boilerplate dramatically.
  - Split `packages/gen/{schema_gen,orm_gen,eden_mbt}.mbt` into cohesive sibling files with zero `.mbti` changes.
- Internal structural splits (zero `.mbti` / package boundary changes):
  - `packages/mcp/server.mbt`, `packages/orm/query/{query,hooks}.mbt`, and `packages/ssr-qjs/bootstrap.mbt`.
- Repository hygiene & tooling:
  - Remove leftover `.mooncakes/` directories under `packages/`, add `_build-dev/` to `.gitignore`, add `scripts/gen-moon-work-members.mbtx` for downstream `moon.work` local dev `members` generation, align `js/` `engines.pnpm` to `>=10.0.0` (compatible with pnpm 10 and `^12`) with root-level ESLint + Prettier (`lint` / `format:check` wired into CI), and sync example counts (8 total: 6 workspace + 2 standalone framework SSR) in `AGENTS.md` and `docs/README.md`.
