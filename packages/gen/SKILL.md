---
name: unmbt-ciallo-gen
description: Use when generating @schema.Schema implementations, ORM models/queries, compile-time DI wiring, offline migration diffs/checks, or strongly-typed TypeScript / MoonBit Eden RPC SDKs.
---

# unmbt/ciallo-gen

Compile-time AST code generator (`wasm` + `native` CLI via `moonx` or `dev_build`, powered by `moonbitlang/parser`).

## Commands

- `ciallo-gen schema <input.mbt|dir> -o <output.gen.mbt> [--check]`
  - Supports `struct` (including generic & recursive with cycle guards), newtype `struct`, unit `enum`, and tagged/renamed ADTs (emitting matching `ToJson`/`FromJson` + `Schema`).
  - Enforces canonical `moon fmt` / `moon fix` spelling (`Int32`, `UInt32`, `T?`) and rejects unknown `#ciallo.*` directives or parameters with line-numbered diagnostics.
- `ciallo-gen orm <input.mbt|dir> -o <output.orm_gen.mbt> [--check]`
  - Package-level multi-file symbol resolution supporting composite primary keys (`*_by_pk`), `JsonCol[T]`, `Snowflake`, `version_col`, `default`, `soft_delete`, and cross-file `preload_*` inheriting tenant/soft-delete scopes.
- `ciallo-gen wire <dir> -o <output.wire_gen.mbt> [--check]`
  - Compile-time DI topological sorting with cycle detection, distinct same-type parameters, `raise` constructors, and optional defaults.
- `ciallo-gen eden --from <openapi.json> --target <ts|mbt> [--with-runtime] -o <output> [--check]`
  - Preserves strongly-typed path & query parameters (`Int32`, `Double`, `Bool`, `Array[T]`) in both TypeScript and MoonBit SDKs, supports `allOf` intersections, `multipart/form-data` (`FormData`), `application/x-www-form-urlencoded` (`URLSearchParams`), binary/non-JSON responses (`Promise<Response>`), `Int64String`, `Nullable[T]`, `NoContent`, and streaming SSE / NDJSON (`AsyncGenerator<T>` / `EdenStream[T]`).
  - With `--target ts --with-runtime`, also emits `ApiResult<T>`, `client.safe.<op>(...)` Result-style callers, `csrfEndpoint` concurrent-deduplicated auto-fetch + `setCachedCsrfToken`, RFC 9457 guards, and `createSsrFetch`.
- `ciallo-gen migrate diff|embed|verify-offline ...`
  - Generates deterministic SQL migration diffs, embeds SQL directories (`<ver>_<name>.sql` or `.up.sql`/`.down.sql`) into `moon fmt`-clean MoonBit `Array[@migrate.MigrationFile]` source with `--check` drift detection, and verifies offline checksum ledgers. For live PostgreSQL / SQLite execution (`status|apply|down|verify|seed`), use the native `unmbt/ciallo-migrate/cmd/ciallo-migrate` CLI with `--url`.
