---
"moonbit:unmbt/webstd": minor
"moonbit:unmbt/ciallo": minor
"moonbit:unmbt/ciallo-gen": patch
"moonbit:unmbt/ciallo-ssr": minor
"moonbit:unmbt/ciallo-ssr-rabbita": minor
"moonbit:unmbt/ciallo-ssr-qjs": minor
---

Implement `v0.4` foundation convergence (ADR-017) and dual-track cross-target SSR architecture:
- `unmbt/webstd`: add 4-target zero-async idempotent stream cleanup primitives (`ByteStream::with_cleanup` and `Body::stream_with_cleanup`).
- `unmbt/ciallo`: add first-class `App::fallback` (preserving `405 Method Not Allowed` / `204 OPTIONS` and lexical hook snapshots without polluting OpenAPI) and preserve `Context` response headers/cookies on user `ErrorMapper` recovery.
- `unmbt/ciallo-ssr`: new Tier 1 cross-target (`native`/`js`/`wasm`, zero QuickJS) SSR orchestration core with `SsrBundle`, `SsrEngine`, three-stage request dispatch, privacy-safe SWR + `SingleFlight` + bounded `wait_until` revalidation, `http://ciallo.internal` loopback fetch with recursion circuit breaker, `DevProxyEngine`, and `#cfg(target="js")` `JsNativeModuleEngine`.
- `unmbt/ciallo-ssr-rabbita`: new Tier 2 cross-target (`native`/`js`/`wasm`, zero QuickJS) pure MoonBit SSR engine for `moonbit-community/rabbita` with `RabbitaPageEngine`, HTML-safe JSON hydration escaping (`</script>` XSS guard), Warren dev HMR injection, and `native`/`wasm` `RabbitaAppEngine` Transcript hydration.
- `unmbt/ciallo-ssr-qjs`: new Tier 2 native QuickJS-NG WinterTC SSR engine with exclusive `Pool[QjsWorker]`, host-accelerated Web APIs + virtual `node:async_hooks` (`AsyncLocalStorage`), concurrent `TaskGroup` fetch pump, streaming `Body::stream_with_cleanup` + `@aqueue.Queue` lease release, dual-layer CPU/wall timeouts, OOM self-healing, and `unmbt/ciallo-ssr-qjs/pack` + `cmd/ciallo-qjs-pack` (powered by `unmbt/cac`) for deterministic `rom_data=true` bytecode and `--assets-only` precompressed static asset codegen.
- `unmbt/ciallo-gen`: migrate CLI argument parsing to `unmbt/cac` with dedicated subcommand help and strict validation.
