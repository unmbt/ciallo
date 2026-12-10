---
name: unmbt-ciallo-ssr-qjs
description: Native QuickJS-NG WinterTC SSR engine (exclusive QjsWorker lease pool, host-accelerated Web APIs, virtual node:async_hooks AsyncLocalStorage, concurrent TaskGroup fetch pump, streaming ReadableStream with Body::stream_with_cleanup + @aqueue.Queue release, dual-layer CPU/wall timeouts, and rom_data embedded bytecode) for unmbt/ciallo.
---

# unmbt/ciallo-ssr-qjs

## Quick Usage

- Construct an engine from precompiled bytecode (`rom_data=true` zero-copy across workers) or ESM sources:
  - `QjsSsrEngine::from_embedded(bundle~, options~)` (or `compile_esm_bundle(entry_specifier~, modules~)` -> `from_embedded`)
  - `QjsSsrEngine::from_esm_sources(entry_specifier~, modules~, options~)`
- Mount `SsrBundle` LAST after global cross-cutting bundles; prefer `engine.ssr_bundle(assets?, kv?, options~)` so `SsrEngine`, `Lifecycle` (pool warm-up / background drain / graceful shutdown), and `HealthCheck` (`/readyz`) are registered together automatically:
  - `app.use_bundle(engine.ssr_bundle(assets~, kv~, options~))`
- Inside JS SSR entries (`export default { async fetch(req, env, ctx) { ... } }`), call `fetch("http://ciallo.internal/api/...")` or `fetch("/api/...")` for concurrent in-process API calls; external hosts are denied unless `allow_external_fetch=true` and `external_http_client` is provided.
- Import `{ AsyncLocalStorage } from "node:async_hooks"` for per-request and per-async-branch context isolation across `async/await`, `Promise.all`, `setTimeout`, and `ReadableStream` chunks.
- Strictly `--target native` only; never import `unmbt/ciallo-ssr-qjs` in cross-target shared packages.
- Use `cmd/ciallo-qjs-pack` (or `unmbt/ciallo-ssr-qjs/pack`) to precompile ESM directories into deterministic `EmbeddedQjsBundle` code (`--c-out` for C `.rodata` arrays), run `--assets-only` to generate cross-target `MemoryAssetSource` files with strong `ETag` and `.br`/`.gz` precompression, or pass `--server-dir <dir> --client-dir <dir> --out-dir <dir>` to emit `qjs_bundle.gen.mbt`, `qjs_bundle.gen.c`, and `assets.gen.mbt` in a single command; enforce CI determinism with `--check`.
