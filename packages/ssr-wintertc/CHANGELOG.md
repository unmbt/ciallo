# unmbt/ciallo-ssr-wintertc

## 0.6.0 - 2026-12-31

### Minor Changes

- [`504878b`](https://github.com/unmbt/ciallo/commit/504878b7eb7fa5d2024e682e0b00211fd3456ddc) Thanks [@Wyatex](https://github.com/Wyatex)! - Extract shared WinterTC SSR runtime layer (`unmbt/ciallo-ssr-wintertc`) and introduce native V8 SSR engine (`packages/ssr-v8` / `unmbt/ciallo-ssr-v8`, ADR-029):
  - `unmbt/ciallo-ssr-wintertc` (new package): engine-neutral WinterTC two-phase JS bootstrap (V8 Heap Snapshot & QuickJS bytecode compatible), unified OS CSPRNG entropy stub (`ciallo_wintertc_random_fill`), WHATWG URL resolution utilities, and concurrent sub-fetch HTTP bridge.
  - `unmbt/ciallo-ssr-qjs`: refactor to depend on `unmbt/ciallo-ssr-wintertc` with zero public API changes, align `unmbt/cac` to `0.1.2`, and add SSR render latency benchmarks (`light_html` & `tree_500_nodes`).
  - `packages/ssr-v8` (`unmbt/ciallo-ssr-v8`, standalone `moon.work` + dedicated 3-OS CI): native V8 15.9 WinterTC SSR engine backed by `unmbt/v8@0.1.0` with process-local WinterTC Heap Snapshot warm-up, ESM Module Code Cache, native TypeScript execution with 1:1 stack lines, embedded ICU `Intl`, `WebAssembly`, virtual `node:async_hooks` (`AsyncLocalStorage`), concurrent `TaskGroup` fetch pump, streaming `Body::stream_with_cleanup`, and dual-layer CPU/wall timeout + OOM self-healing. (Release note: when `moonset version` opens the Release PR and bumps `unmbt/ciallo-ssr-wintertc`, `scripts/lint-workflows.mbtx` automatically enforces syncing `packages/ssr-v8/moon.mod` + `packages/ssr-v8/CHANGELOG.md` before merge, and `unmbt/ciallo-ssr-v8` is published immediately after `unmbt/ciallo-ssr-wintertc` lands on mooncakes.io.)
  - `unmbt/ciallo-gen` & `unmbt/ciallo-migrate`: align `unmbt/cac` dependency to `0.1.2`.

### Patch Changes

- Updated dependencies [[`1c7e6a1`](https://github.com/unmbt/ciallo/commit/1c7e6a1b4e8873282bdc5455ae50a23b43dfa546)]:
  - unmbt/ciallo@0.6.0

## 0.5.0

### Minor Changes

- Extract engine-neutral WinterTC bootstrap (two-phase V8 Heap Snapshot and QuickJS bytecode compatible), unified OS CSPRNG entropy stub (`ciallo_wintertc_random_fill`), WHATWG URL resolution utilities, and concurrent sub-fetch HTTP bridge from `unmbt/ciallo-ssr-qjs` for sharing with `unmbt/ciallo-ssr-v8`.
