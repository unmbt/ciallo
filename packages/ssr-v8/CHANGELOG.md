# unmbt/ciallo-ssr-v8

## 0.5.0

### Minor Changes

- Add Tier 2 native V8 WinterTC SSR engine (`V8SsrEngine`, `V8PoolOptions`) backed by `unmbt/v8@0.1.0` and shared `unmbt/ciallo-ssr-wintertc`, supporting process-local WinterTC Heap Snapshot warm-up, ESM Module Code Cache, native TypeScript execution, embedded ICU `Intl`, `WebAssembly`, virtual `node:async_hooks` (`AsyncLocalStorage`), concurrent `TaskGroup` fetch pump, streaming `Body::stream_with_cleanup`, and dual-layer CPU/wall timeout + OOM self-healing.
