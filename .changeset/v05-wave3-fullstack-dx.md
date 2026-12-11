---
"moonbit:unmbt/ciallo-gen": minor
---

v0.5 Wave 3 fullstack DX enhancements (`TASK-12`):
- `unmbt/ciallo-gen`: extend `generate_eden_ts(openapi_json, with_runtime~ : Bool = false)` and `ciallo-gen eden --target ts --with-runtime` to optionally emit RFC 9457 `ProblemDetails` type guards (`isProblemDetails`, `parseProblemDetails`, `readProblemDetails`, `isCialloHttpError`), SSR-safe `readBrowserCookie`, CSRF/middleware hooks on `ClientOptions` (`csrfCookieNames`, `csrfHeaderName`, `getCsrfToken`, `onRequest`, `onResponse`, `credentials`), `createCialloClient` alias, and `createSsrFetch({ baseUrl, getCookie, defaultHeaders, fetch })` while preserving byte-identical default output when `with_runtime=false`.
