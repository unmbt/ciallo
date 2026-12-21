---
name: unmbt-ciallo-ssr
description: Cross-target (native/js/wasm) SSR orchestration core (SsrBundle, SsrEngine, privacy-safe SWR + SingleFlight, in-process http://ciallo.internal loopback fetch with recursion breaker, DevProxyEngine, and --target js JsNativeModuleEngine) for unmbt/ciallo.
---

# unmbt/ciallo-ssr

## Quick Usage

- Mount global cross-cutting bundles (`CompressBundle`, `OtelBundle`, `SessionBundle`, `CsrfBundle`) and API plugins FIRST, then mount `SsrBundle` LAST so `App::fallback` snapshots the full lexical hook chain:
  - `app.use_bundle(@ssr.SsrBundle::SsrBundle(engine~, assets?, kv?, lifecycle?, health_check?, options~))`
  - When `assets` is omitted (e.g. Cloudflare Workers), bind per-request `&@static.AssetSource` (such as `@cf.CfAssetsSource` from `unmbt/ciallo-static-cf`) via `EnvBuilder::bind(@ssr.asset_source_key, src)`.
- Configure per-path rendering modes via `SsrRouteRule::prerender`, `SsrRouteRule::swr`, `SsrRouteRule::dynamic`, and `SsrRouteRule::spa`.
- Implement `SsrEngine` for custom renderers, use `DevProxyEngine` for dev servers (Vite/Nuxt/Warren), or use `JsNativeModuleEngine::from_esm_handler(handler, patch_global_fetch~=true)` on `--target js` (Cloudflare Workers / Bun / Node) which automatically proxies `globalThis.fetch` for `http(s)://ciallo.internal/*` and relative `/...` URLs via `AsyncLocalStorage` (including lazy streaming bodies).
- Inside `SsrEngine::render`, call `(ctx.loopback_fetch)(req)` with relative paths or `http://ciallo.internal/*` to invoke local API routes in-process without network overhead.
- Use `MockSsrEngine::from_fn(...)` or `MockSsrEngine::static_html(...)` in unit/integration tests without spinning up QuickJS-NG or Node/Bun SSR runtimes.
