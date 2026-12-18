---
"unmbt/ciallo-gen": minor
---

v0.5 Round 4 Wave 3 (Eden TS `client.raw` and RFC 9457 / `Content-Disposition` helpers; accompanied by `@unmbt/ciallo-cli` updates in `js/ciallo-cli` — ADR-021 §5):
- `unmbt/ciallo-gen` (`eden --target ts --with-runtime`, `generate_eden_ts` signature unchanged):
  - Export `RawRequestInit` (extending `RequestOptions` with `query?`, `body?`, `contentType?`, `credentials?`) and expose `client.raw(method, path, init?) -> Promise<Response>` reusing the full `requestRaw` pipeline (`getAuthToken`, `filterQueryValue`, `timeoutMs`, `maxRetries`, `shouldRetry` including 403 replay, CSRF injection, `onRequest`/`onResponse`/`onError`, and `ReadableStream` non-replay protection with `duplex: "half"`).
  - Reserve `raw` in `used_names` so OpenAPI operations named `raw` disambiguate to `rawOp` without colliding with `client.raw`.
  - Normalize absolute/relative paths and `?`/`&` query string joining, normalize HTTP method casing, and avoid double-JSON-stringifying pre-serialized string bodies when `contentType` or a `content-type` header is supplied.
  - Export `extractProblemDetails(input)`, `extractProblemMessage(input, fallback?)`, and `parseContentDispositionFilename(headerValue)` (supporting RFC 5987 `filename*` and legacy `filename`).
