# unmbt/ciallo-ssr-v8

Native (`--target native`) V8 WinterTC SSR engine for [`unmbt/ciallo`](https://github.com/unmbt/ciallo) backed by [`unmbt/v8`](https://github.com/unmbt/mbt-v8) (`libv8_monolith` with TurboFan JIT, embedded ICU `Intl`, `WebAssembly`, and built-in TypeScript stripping).

## Key Capabilities

- **Single-request-exclusive `Pool[V8Worker]` + `AsyncLocalStorage`**: reuses `@pool.Pool[V8Worker]` so each V8 `Isolate` strictly serves one HTTP request at a time, supporting virtual `"node:async_hooks"` (`AsyncLocalStorage`) with zero cross-request leakage and per-fetch/timer/stream snapshot propagation.
- **Process-local V8 Heap Snapshot & ESM Module Code Cache**: pre-warms one WinterTC Heap Snapshot (`enable_snapshot=true`) and optional ESM Module Code Cache (`enable_code_cache=true`) in `on_start`, shared across all pooled workers and rotations without platform-locked bytecode artifacts.
- **Native TypeScript, Embedded ICU `Intl` & Unified Static/Dynamic ESM Cache**: executes `.mjs`, `.js`, `.ts`, and `.mts` entries directly with 1:1 stack line alignment, full `Intl.DateTimeFormat`/`Intl.NumberFormat`, `WebAssembly`, and shared static + dynamic `import()` module singletons.
- **Sealed Host-Accelerated WinterTC Runtime**: constructs private host callbacks (`V8Value`) passed directly to one-shot `__ciallo_init_host(rawHost)` without exposing `__ciallo_host` or `__ciallo_runtime` on `globalThis`.
- **Concurrent `fetch()` Microtask Pump & Leak-Free Streaming SSR**: shares `unmbt/ciallo-ssr-wintertc` with `unmbt/ciallo-ssr-qjs`, bridging `ReadableStream` via `Body::stream_with_cleanup` + `@aqueue.Queue` and enforcing dual-layer CPU watchdog (`timeout_ms`) + wall-clock (`max_render_wall_ms`) + heap/ArrayBuffer (`max_heap_mb`) limits with tainted-worker rotation.

## Native Consumer Link Setup

`unmbt/v8` links against prebuilt platform `libv8_monolith` static archives. Before running `moon test --target native` or `moon build --target native` in a consumer package, run:

```bash
moon update
moon check --target native
moonx .mooncakes/unmbt/v8/scripts/fetch_v8.mbtx --consumer
```

Do not commit the machine-specific absolute link paths written by `--consumer` into shared library `moon.pkg` files; run `--consumer` dynamically in CI or local development environments.
