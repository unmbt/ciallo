# Real-Framework SSR E2E Suite (Phase 7)

This standalone E2E suite validates **`unmbt/ciallo-ssr-qjs`** (Native QuickJS-NG `rom_data=true` C `.rodata` bytecode pool) and **`unmbt/ciallo-ssr`** (`JsNativeModuleEngine` under Bun) against **real production builds** of:

1. **Nuxt 4 (`nuxt@4.7.1`, Vue 3.5, Nitro `cloudflare_module`)** — [`nuxt4/`](./nuxt4/)
   - Uses `ciallo-gen eden --target ts` ([`nuxt4/lib/api.client.ts`](./nuxt4/lib/api.client.ts)) calling `http://ciallo.internal/api/posts` and `/api/stats` via `Promise.all` inside `useAsyncData`.
   - Enables Nitro `experimental.asyncContext: true` and verifies `unctx` `AsyncLocalStorage` (`useEvent()` across `await` in [`nuxt4/server/middleware/als-trace.ts`](./nuxt4/server/middleware/als-trace.ts)).
   - Packs `.output/server` with `ciallo-qjs-pack --c-out` and `.output/public` (`/_nuxt/*` immutable precompressed gzip assets) with `ciallo-qjs-pack --assets-only`.
2. **Vinext (`vinext@1.4.7`, React 19 `renderToReadableStream` + `<Suspense>`)** — [`vinext/`](./vinext/)
   - Streams real React 19 `<Suspense>` boundaries (`<template id="B:0">` + `data-suspense="fallback"`) while concurrently fetching `http://ciallo.internal/api/posts`, `/api/stats`, and delayed `/api/slow-posts?delay=20`.
   - Verifies `next/headers` (`headers()` / `cookies()` backed by `AsyncLocalStorage`), Cookie SWR bypass, and mid-stream client disconnect `cancel` with zero worker lease leak (`pool_stats().in_use == 0`).

## Running Locally

```bash
bun e2e/ssr-frameworks/run-e2e.mjs
```

Generated build outputs (`node_modules/`, `.nuxt/`, `.output/`, `dist/`, `_build/`, `*.gen.mbt`, `*.gen.c`) are gitignored so the main 3-OS MoonBit CI remains completely decoupled and zero-npm.
