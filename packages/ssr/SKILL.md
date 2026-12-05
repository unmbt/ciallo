---
name: unmbt-ciallo-ssr
description: Cross-target (native/js/wasm) SSR orchestration core (SsrBundle, SsrEngine, privacy-safe SWR + SingleFlight, in-process http://ciallo.internal loopback fetch with recursion breaker, DevProxyEngine, and --target js JsNativeModuleEngine) for unmbt/ciallo.
---

# unmbt/ciallo-ssr

## Quick Usage

- Mount global cross-cutting bundles (`CompressBundle`, `OtelBundle`, `SessionBundle`, `CsrfBundle`) and API plugins FIRST, then mount `SsrBundle` LAST so `App::fallback` snapshots the full lexical hook chain:
  - `app.use_bundle(@ssr.SsrBundle::SsrBundle(engine~, assets?, kv?, options~))`
- Configure per-path rendering modes via `SsrRouteRule::prerender`, `SsrRouteRule::swr`, `SsrRouteRule::dynamic`, and `SsrRouteRule::spa`.
- Implement `SsrEngine` for custom renderers, use `DevProxyEngine` for dev servers (Vite/Nuxt/Warren), or use `JsNativeModuleEngine::from_esm_handler` on `--target js` (Cloudflare Workers / Bun / Node).
- Inside `SsrEngine::render`, call `(ctx.loopback_fetch)(req)` with relative paths or `http://ciallo.internal/*` to invoke local API routes in-process without network overhead.
