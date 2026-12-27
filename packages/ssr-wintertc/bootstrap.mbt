///|
/// Virtual ESM module source for `node:async_hooks` (`AsyncLocalStorage` backed by
/// single-request-exclusive worker lease snapshot propagation).
pub let node_async_hooks_esm_source : String =
  #|export const AsyncLocalStorage = globalThis.__ciallo_als_class;
  #|export default { AsyncLocalStorage };
  #|

///|
/// Phase 1 (pure JS, V8 Heap Snapshot safe) WinterTC bootstrap script.
/// Defines all WinterTC classes (`AsyncLocalStorage`, `DOMException`, `Event`,
/// `EventTarget`, `MessageChannel`/`MessagePort`, `URL`/`URLSearchParams`,
/// `Headers`, `AbortSignal`/`AbortController`, `ReadableStream`/`WritableStream`/
/// `TransformStream`, `Blob`, `Request`/`Response`, `crypto`, `TextEncoder`/
/// `TextDecoder`, `btoa`/`atob`, `fetch`) without accessing host callbacks at
/// top-level evaluation time.
///
/// Call `globalThis.__ciallo_init_host(rawHost)` once after instantiating a
/// worker context to freeze host bindings, delete `__ciallo_init_host` and
/// `__ciallo_host`, and obtain the private internal runtime bridge object.
pub let wintertc_snapshot_js : String = WINTERTC_BOOTSTRAP_CORE_JS +
  "\n" +
  WINTERTC_BOOTSTRAP_URL_JS +
  "\n" +
  WINTERTC_BOOTSTRAP_STREAMS_JS +
  "\n" +
  WINTERTC_BOOTSTRAP_FETCH_JS

///|
/// Single-shot WinterTC bootstrap script for engines (such as QuickJS-NG) that
/// pre-populate `globalThis.__ciallo_host` before evaluating the precompiled
/// bootstrap bytecode. Immediately binds and seals `globalThis.__ciallo_host`
/// and exposes `globalThis.__ciallo_runtime` for the host to extract and delete.
pub let wintertc_bootstrap_js : String = wintertc_snapshot_js +
  "\nglobalThis.__ciallo_runtime = globalThis.__ciallo_init_host(globalThis.__ciallo_host);\n"
