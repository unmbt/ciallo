---
name: unmbt-ciallo
description: Use when building cross-runtime MoonBit web APIs with unmbt/ciallo (Radix router, 9-stage lifecycle, scoped plugins, typed routes, Nullable/Base64Bytes/Int64String Schema, RFC 9457 ProblemDetails, OpenAPI 3.1, Scalar UI, and cancel-safe SSE).
---

# unmbt/ciallo

Cross-runtime MoonBit web framework (`router`, `schema`, `openapi` across all 4 targets; `runtime`, `core`, and root facade across `native`, `js`, `wasm`).

## Key Rules & Patterns
- Use canonical MoonBit `v1.0.0-rc1+` types: `Int32`, `UInt32`, `T?` (never legacy `Int`/`UInt`/`Option[T]`).
- Use `Nullable[T]` for JSON `null | T` (and `field : Nullable[T]?` for PATCH tri-state); never implement `Schema` for `T?` or raw `Bytes` (use `Base64Bytes`).
- `Int64`/`UInt64` encode as JSON strings (`Int64String` schema).
- Prefer typed routes (`get_typed`, `post_typed`, `patch_typed`, `delete_typed`, `delete_typed_opt_body`, `delete_no_content_opt_body`, `get_sse_typed`, `post_sse_typed`, `post_ndjson_typed`), `ctx.json_opt()` / `ctx.json_as_opt()`, and `.with_query((None : QueryDto?))`.
- Use `ContextKey[T]` for request locals (`ctx.set`/`ctx.require`) and app providers (`app.provide`/`ctx.state`); build immutable `Env` via `EnvBuilder`.
- `App` freezes on first `fetch()` or explicit `freeze() raise AppBuildError` (validating routes, topological `Lifecycle::depends_on`, and registered `OpenApiDocsBundle` specs fail-fast); mutations afterward raise `AppBuildError::AlreadyFrozen`.
- `KvDistributedLock` requires a `&KvStore` with `supports_atomic_cas() == true` (`MemoryKv`, `RedisKvStore`); non-atomic backends fail closed with `RuntimeError::Unavailable`.
- Outbound `HttpClient::send_with_options` supports per-hop `on_redirect` returning `RedirectDecision::Follow | Stop | Reject(reason)`.
- Mount `OpenApiDocsBundle` (`OpenApiDocsOptions(info~, enabled~)`) via `app.use_bundle(...)` to expose freeze-cached `GET /openapi.json` and Scalar `GET /docs` regardless of route/mount registration order.
- Use `ctx.require_param("id")`, `ctx.read_uploaded_file(...)` (`UploadedFile`), `ctx.attachment_response(...)` (sanitized filename + `nosniff`), and `require_key_guard(key, cache_control?, local_only?)` for common route boilerplate.
