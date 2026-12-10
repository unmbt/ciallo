# unmbt/ciallo-gen

Compile-time AST code generator for `unmbt/ciallo` (built on `moonbitlang/parser`):

- `schema`: `#ciallo.schema` → `impl @schema.Schema` (plus custom tagged/renamed `ToJson`/`FromJson`)
- `orm`: `#orm.table` / `#orm.sql` → typed `Col`, `FromRow`, composite-PK CRUD, and cross-file `preload_*`
- `wire`: `#ciallo.provider` → compile-time DI wiring with topological ordering
- `eden`: OpenAPI 3.1 → strongly-typed TypeScript & MoonBit RPC SDKs (typed path/query params, `allOf`, `FormData`, SSE/NDJSON)
- `migrate`: offline `diff`, `embed` (SQL single-source-of-truth `.mbt` generator with `--check`), and `verify-offline` (use native `ciallo-migrate` CLI for live DB execution)

See [SKILL.md](SKILL.md).
