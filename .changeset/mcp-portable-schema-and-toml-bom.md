---
"moonbit:unmbt/ciallo-mcp": minor
"moonbit:unmbt/ciallo-config": patch
"moonbit:unmbt/ciallo-driver-sqlite": patch
---

Add portable MCP tool schema flattening, Windows UTF-8 BOM TOML support, and SQLite FTS5/JSON1/BLOB regression tests:
- `unmbt/ciallo-mcp`: add 4-target `flatten_portable_schema(schema : Json) -> Json` (in `unmbt/ciallo-mcp/protocol` and re-exported from `unmbt/ciallo-mcp`) and `portable_schema~ : Bool = false` on `McpServer::register_tool` to inline `$defs`/`$ref` and simplify `anyOf`/`oneOf` into Draft-07 flat schemas compatible with strict LLM clients.
- `unmbt/ciallo-config`: strip a leading UTF-8 BOM (`\u{FEFF}`) in `parse_toml` so TOML files generated on Windows (e.g. PowerShell 5.1) parse without syntax errors.
- `unmbt/ciallo-driver-sqlite`: add regression test coverage for vendored SQLite FTS5 (`bm25()`), JSON1 (`json_extract()`), and `SqlValue::Bytes` BLOB round-trips.
