---
name: unmbt-ciallo-ssr-v8
description: Native V8 WinterTC SSR engine (exclusive V8Worker lease pool, WinterTC Heap Snapshot, ESM Module Code Cache, native TypeScript & embedded ICU Intl, virtual node:async_hooks AsyncLocalStorage, concurrent TaskGroup fetch pump, streaming Body::stream_with_cleanup, dual-layer CPU/wall timeouts and max_heap_mb OOM self-healing) for unmbt/ciallo.
---

# unmbt/ciallo-ssr-v8

## Quick Usage

- Construct an engine from in-memory ESM sources (`.mjs`/`.js`/`.ts`/`.mts`) or embedded UTF-8 source modules:
  - `V8SsrEngine::from_esm_sources(entry_specifier~, modules~, options~)`
  - `V8SsrEngine::from_embedded_sources(entry_specifier~, modules~, options~)`
- Mount `SsrBundle` LAST after global cross-cutting bundles; prefer `engine.ssr_bundle(assets?, kv?, options~)` so `SsrEngine`, `Lifecycle` (Snapshot/Code Cache warm-up, pool warm-up, background drain, graceful shutdown), and `HealthCheck` (`/readyz`) are registered together automatically:
  - `app.use_bundle(engine.ssr_bundle(assets~, kv~, options~))`
- Inside JS/TS SSR entries (`export default { async fetch(req, env, ctx) { ... } }`), call `fetch("http://ciallo.internal/api/...")` or `fetch("/api/...")` for concurrent in-process API calls; external hosts are blocked unless `allow_external_fetch=true` and `external_http_client` is provided.
- Strictly `--target native` only; never import `unmbt/ciallo-ssr-v8` in cross-target shared packages.
- Before building/testing natively, materialize `.mooncakes/unmbt/v8` via `moon update && moon check --target native`, then configure prebuilt `libv8_monolith` link flags with `moonx .mooncakes/unmbt/v8/scripts/fetch_v8.mbtx --consumer` and never commit machine-local paths into shared `moon.pkg`.
- Standalone workspace governance: `packages/ssr-v8` lives under its own `packages/ssr-v8/moon.work` (outside root `moon.work`). Never list `unmbt/ciallo-ssr-v8` in `.changeset/*.md` (rejected by `scripts/lint-workflows.mbtx`); internal `unmbt/ciallo-*` deps are auto-synced on `moonset` Release PRs via `scripts/sync-standalone-versions.mbtx`, and standalone feature bumps update `packages/ssr-v8/moon.mod` + `packages/ssr-v8/CHANGELOG.md` directly.
