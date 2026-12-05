---
name: unmbt-ciallo-ssr-qjs
description: Native QuickJS-NG WinterTC SSR engine (exclusive QjsWorker lease pool, host-accelerated Web APIs, virtual node:async_hooks AsyncLocalStorage, concurrent TaskGroup fetch pump, streaming ReadableStream with Body::stream_with_cleanup + @aqueue.Queue release, dual-layer CPU/wall timeouts, and rom_data embedded bytecode) for unmbt/ciallo.
---

# unmbt/ciallo-ssr-qjs

## Quick Usage

- Construct an engine from precompiled bytecode (`rom_data=true` zero-copy across workers) or ESM sources:
  - `QjsSsrEngine::from_embedded(bundle~, options~)` (or `compile_esm_bundle(entry_specifier~, modules~)` -> `from_embedded`)
  - `QjsSsrEngine::from_esm_sources(entry_specifier~, modules~, options~)`
- Mount `SsrBundle` LAST after global cross-cutting bundles and **always register `engine` via `app.register_lifecycle(engine)`** in production servers so `on_start` warms workers, `run_background` immediately reclaims sync-cancelled streaming leases, and `on_stop` cleanly destroys all workers:
  - `app.use_bundle(@ssr.SsrBundle::SsrBundle(engine~, ...)).register_lifecycle(engine)`
- Inside JS SSR entries (`export default { async fetch(req, env, ctx) { ... } }`), call `fetch("http://ciallo.internal/api/...")` or `fetch("/api/...")` for concurrent in-process API calls; external hosts are denied unless `allow_external_fetch=true` and `external_http_client` is provided.
- Import `{ AsyncLocalStorage } from "node:async_hooks"` for per-request and per-async-branch context isolation across `async/await`, `Promise.all`, `setTimeout`, and `ReadableStream` chunks.
- Strictly `--target native` only; never import `unmbt/ciallo-ssr-qjs` in cross-target shared packages.
- Use `cmd/ciallo-qjs-pack` (or `unmbt/ciallo-ssr-qjs/pack`) to precompile ESM directories into deterministic `EmbeddedQjsBundle` code (`--c-out` for C `.rodata` arrays) or run `--assets-only` to generate cross-target `MemoryAssetSource` files with strong `ETag` and `.br`/`.gz` precompression; enforce CI determinism with `--check`.
