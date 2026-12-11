# Ciallo + Vinext (React 19 Streaming `<Suspense>`) Fullstack Demo

Interactive full-stack demo combining **`unmbt/ciallo`** (MoonBit backend + SWR + OpenAPI 3.1 + Scalar `/docs`) with real **Vinext (`vinext@1.4.7`, React 19.3.1 `renderToReadableStream`, `<Suspense>`, `"use client"` hydration, and `next/headers` `headers()`/`cookies()`)**, running from the **exact same source** on:

1. **Native Single Binary (`unmbt/ciallo-ssr-qjs` + `ciallo-qjs-pack`)** — precompiles all 56+ Vinext RSC & SSR modules into `rom_data=true` C `.rodata` bytecode and embeds precompressed `/_next/static/*` assets directly into the native executable.
2. **Bun / Edge (`unmbt/ciallo-ssr` `JsNativeModuleEngine`)** — runs the exact same `dist/server/index.js` natively on Bun / Cloudflare Workers.

> This example is intentionally **not** registered in the root `moon.work` so the main 3-OS pure-MoonBit CI stays zero-npm; it has its own local `moon.work` pointing directly at `../../packages/*`.

## Quickstart

```bash
# Build JS companion plugins once from repository root
pnpm --dir js install --frozen-lockfile
pnpm --dir js -r build

cd examples/fullstack-vinext
pnpm install

# Option 1: Build, pack C .rodata bytecode & launch Native HTTP server (http://127.0.0.1:8081)
pnpm run serve:native

# Option 2: Run the exact same app on Bun + JsNativeModuleEngine (http://127.0.0.1:8081)
pnpm run serve:bun

# Option 3: Run full automated Native QuickJS + Bun E2E verification
pnpm run e2e
```

## What to Try in Your Browser

- Open `http://127.0.0.1:8081/stream?delay=600` — watch the React 19 `<Suspense>` fallback shell appear **immediately**, followed 600ms later by the streamed `<template id="B:0">` payload from `http://ciallo.internal/api/slow-posts`.
- Submit a new note using the hydrated `"use client"` form (`POST /api/posts`).
- Click **Set Session Cookie** to see `next/headers` `cookies()` read the cookie via `AsyncLocalStorage` and bypass shared SWR caching.
- Visit `http://127.0.0.1:8081/docs` for the interactive Scalar OpenAPI 3.1 UI.
