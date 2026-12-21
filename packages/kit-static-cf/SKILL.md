---
name: unmbt-ciallo-static-cf
description: Cloudflare Workers [assets] Fetcher AssetSource adapter (CfAssetsSource) for unmbt/ciallo-static on --target js.
---

# unmbt/ciallo-static-cf

## Quick Usage

- Use `@cf.CfAssetsSource::from_js_env(js_env, key="ASSETS")` on `--target js` to wrap a Cloudflare Workers `[assets]` `JsFetcher` as `&@static.AssetSource`.
- Mount with `@static.StaticBundle::StaticBundle(source=assets)` or bind per-request via `EnvBuilder::bind(@ssr.asset_source_key, assets)` for SSR fallback on `404`.
