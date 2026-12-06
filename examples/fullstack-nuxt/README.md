# Ciallo + Nuxt 4 Fullstack Demo

Interactive full-stack demo combining **`unmbt/ciallo`** (MoonBit backend + SWR + OpenAPI 3.1 + Scalar `/docs`) with real **Nuxt 4 (`nuxt@4.7.1`, Vue 3.5, Nitro `cloudflare_module` + `unctx` `AsyncLocalStorage`)**, running from the **exact same source** on:

1. **Native Single Binary (`unmbt/ciallo-ssr-qjs` + `ciallo-qjs-pack`)** — precompiles Nuxt 4's Nitro server bundle into `rom_data=true` C `.rodata` bytecode and embeds precompressed `/_nuxt/*` static assets directly into the native executable.
2. **Bun / Edge (`unmbt/ciallo-ssr` `JsNativeModuleEngine`)** — invokes the exact same `.output/server/index.mjs` natively on Bun / Cloudflare Workers with zero QuickJS overhead.

> This example is intentionally **not** registered in the root `moon.work` so the main 3-OS pure-MoonBit CI stays zero-npm; it has its own local `moon.work` pointing directly at `../../packages/*`.

## Quickstart

```bash
cd examples/fullstack-nuxt
bun install

# Option 1: Build, pack C .rodata bytecode & launch Native HTTP server (http://127.0.0.1:8080)
bun run serve:native

# Option 2: Run the exact same app on Bun + JsNativeModuleEngine (http://127.0.0.1:8080)
bun run serve:bun

# Option 3: Run full automated Native QuickJS + Bun E2E verification
bun run e2e
```

## What to Try in Your Browser

- Open `http://127.0.0.1:8080/` — inspect `x-ciallo-ssr-cache: MISS` → refresh to see `HIT` and `x-nuxt-als-viewer: guest` (from Nitro `unctx` `useEvent()`).
- Submit a new note in the form (calls `POST /api/posts` from hydrated Vue 3.5).
- Click **Set Session Cookie** to trigger `POST /api/session` and see `SsrBundle` automatically bypass shared SWR caching (`anti-cache-poisoning`) and reflect live updates immediately.
- Visit `http://127.0.0.1:8080/docs` for the interactive Scalar OpenAPI 3.1 UI.
