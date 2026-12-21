# unmbt/ciallo-static-cf

Cloudflare Workers `[assets]` Fetcher `AssetSource` adapter (`CfAssetsSource`) for `unmbt/ciallo-static` (`--target js` only).

## Usage

- Extract `env.ASSETS` (or a custom binding key) from `JsEnv`: `@cf.CfAssetsSource::from_js_env(js_env, key="ASSETS")`.
- Pass to `@static.StaticBundle::StaticBundle(source=assets)` or bind per-request via `EnvBuilder::bind(@ssr.asset_source_key, assets)` so 404 lookups seamlessly fall through to SSR.
