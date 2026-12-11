---
"moonbit:unmbt/ciallo-gen": minor
"moonbit:unmbt/ciallo-security": minor
"moonbit:unmbt/ciallo": minor
"moonbit:unmbt/ciallo-orm": minor
"moonbit:unmbt/ciallo-ssr": minor
"moonbit:unmbt/ciallo-migrate": minor
---

v0.5 Round 2 fullstack DX enhancements (`TASK-01`..`TASK-05`):
- `unmbt/ciallo-gen` (`TASK-01`): enhance `generate_eden_ts(..., with_runtime=true)` with `ApiResult<T>` & `client.safe.<op>(...)` Result-style callers, `ClientOptions.{csrfEndpoint, csrfTokenField}` concurrent-deduplicated auto-fetch + `setCachedCsrfToken`, and binary/non-JSON (`Promise<Response>`) + `FormData` / binary body support while keeping `with_runtime=false` backwards-compatible.
- `unmbt/ciallo-security` (`TASK-02`): add `CsrfIssuer`, `csrf_issuer_key`, `ensure_csrf`, `rotate_csrf`, and `CsrfOptions.{cookie_secure, cookie_same_site}` wired automatically by `CsrfBundle::install`; add `derive_session_key` and `host_cookie_name` helpers.
- `unmbt/ciallo` (`TASK-03`): add `Context::require_param`, `UploadedFile` + `Context::read_uploaded_file`, `Context::attachment_response`, and `require_key_guard` (exported from `unmbt/ciallo/core` and re-exported at `unmbt/ciallo`).
- `unmbt/ciallo-orm` (`TASK-04`): add `to_sql_values`, `named_in_params`, and `named_in_chunks` to `unmbt/ciallo-orm/query` (re-exported at `unmbt/ciallo-orm`).
- `unmbt/ciallo-ssr` & `unmbt/ciallo-migrate` (`TASK-05`): add cross-target `MockSsrEngine::{from_fn, static_html}` to `unmbt/ciallo-ssr` and Native/JS `with_memory_migrated_db` test fixture helper to `unmbt/ciallo-migrate`.
