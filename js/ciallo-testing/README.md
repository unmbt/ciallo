# `@unmbt/ciallo-testing`

Zero-dependency JavaScript/TypeScript testing utilities for fullstack **`unmbt/ciallo`** applications:

- **Cloudflare Workers Local Harness**:
  - `createD1Shim` (backed by Node.js 22.5+ built-in `node:sqlite`, enforcing D1's 100 bind-parameter limit and atomic `batch(...)` transactions)
  - `applyMigrationsToD1Shim` (loads Wrangler `<ver>_<name>.sql` and `.up.sql` directories or inline SQL arrays)
  - `createMemoryR2Bucket` (R2 test double compatible with `unmbt/ciallo-blob`)
  - `createStaticAssetsShim` (Node `fs` + Web `Response` `env.ASSETS` fetcher compatible with `unmbt/ciallo-static/cf` `CfAssetsSource`)
- **HTTP Cookie / CSRF Client**:
  - `CookieClient` with RFC 6265 CookieJar, configurable `csrfCookieNames`/`csrfHeaderName`/`csrfEndpoint`, and `sec-fetch-site: same-origin` headers
- **Process Orchestrator**:
  - `pickFreePort`, `withSpawnedServer`, and Windows-safe `removeWithRetry`
