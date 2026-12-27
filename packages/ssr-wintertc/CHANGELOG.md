# unmbt/ciallo-ssr-wintertc

## 0.5.0

### Minor Changes

- Extract engine-neutral WinterTC bootstrap (two-phase V8 Heap Snapshot and QuickJS bytecode compatible), unified OS CSPRNG entropy stub (`ciallo_wintertc_random_fill`), WHATWG URL resolution utilities, and concurrent sub-fetch HTTP bridge from `unmbt/ciallo-ssr-qjs` for sharing with `unmbt/ciallo-ssr-v8`.
