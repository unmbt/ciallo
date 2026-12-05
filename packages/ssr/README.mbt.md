# unmbt/ciallo-ssr

Cross-target (`native`, `js`, `wasm`) SSR orchestration core for [`unmbt/ciallo`](https://github.com/unmbt/ciallo) (Tier 1, zero third-party dependencies, zero QuickJS coupling).

## Capabilities

- **Three-stage request routing**: Stage 1 static asset short-circuit via `unmbt/ciallo-static` -> contracted API routes (`405`/`204 OPTIONS` preserved) -> `App::fallback` with `api_prefixes` RFC 9457 `404` boundary guard and `Prerender` / `Swr` / `Dynamic` / `Spa` route rules.
- **Privacy-safe SWR + `SingleFlight`**: bypasses shared `KvStore` whenever requests carry unvaried `Cookie`/`Authorization` or responses are non-`200` / carry `Set-Cookie` / `private` / `no-store` / `no-cache`, coalesces misses via `SingleFlight`, and bounds background revalidation with `@async.with_timeout_opt(swr_revalidate_timeout_ms, ...)`.
- **In-process `http://ciallo.internal` loopback fetch**: zero-network API dispatch forwarding `Cookie`, `Authorization`, and W3C child `traceparent` spans with a configurable `max_loopback_depth` circuit breaker (`508 Loop Detected`).
- **Built-in engines**: cross-target `DevProxyEngine` (for Vite/Nuxt/Warren dev servers) and `--target js` `JsNativeModuleEngine` (direct WinterTC ESM `fetch(req, env, ctx)` bridge).
