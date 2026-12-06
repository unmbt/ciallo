---
"moonbit:unmbt/ciallo-ssr-qjs": patch
"moonbit:unmbt/ciallo-js": patch
---

Harden WinterTC SSR runtime against real Nuxt 4 (Vue 3.5 + Nitro `cloudflare_module`) and Vinext (React 19 Streaming `<Suspense>`) production bundles (Phase 7):
- `unmbt/ciallo-ssr-qjs`:
  - Expose `globalThis.AsyncLocalStorage` with `AsyncLocalStorage.snapshot()`, `AsyncLocalStorage.bind()`, and microtask-armed async-run propagation across QuickJS native `await` / dynamic `import()`, while preserving strict synchronous restore and `als.exit()` isolation.
  - Upgrade `ReadableStream` to WHATWG `pullAgain` semantics, `type: "bytes"` BYOB streams (`getReader({ mode: "byob" })`), `tee()`, `pipeTo`/`pipeThrough` options (`signal`, `preventClose`, `preventAbort`, `preventCancel`), and streaming `Request`/`Response.prototype.clone()`.
  - Add `MessageChannel`/`MessagePort`, `DOMException`, `Event`, `EventTarget`, `Blob`, `AbortSignal.any`/`timeout`, `URL.canParse`, iterable `Headers` init, read-only `process.env` / `process.nextTick`, exact codepoint-boundary `TextEncoder.prototype.encodeInto`, and stateful `{ stream: true }` `TextDecoder`.
  - Prioritize settled promise checks and bounded `0ms` macrotask bursts before slow `fetch()` I/O in `pump_promise_until_settled` so React 19 `<Suspense>` shells flush immediately without starving subfetches, and surface stack traces on entry-module top-level rejections.
- `unmbt/ciallo-js`: catch stream write/read errors cleanly in the `Body::Stream` background pump when a JS client disconnects (`reader.cancel()`), preventing unhandled `WriterError::TransportError` rejections under Bun/Node/Workers.
