///|
/// Virtual ESM module source for `node:async_hooks` (`AsyncLocalStorage` backed by
/// single-request-exclusive `Lease[QjsWorker]` snapshot propagation).
let node_async_hooks_esm_source : String =
  #|export const AsyncLocalStorage = globalThis.__ciallo_als_class;
  #|export default { AsyncLocalStorage };
  #|

///|
/// Host-accelerated WinterTC bootstrap script evaluated once per `QjsWorker` initialization
/// (precompiled once to QuickJS bytecode and mounted with `rom_data=true`).
/// Snapshots and freezes all host callbacks into a private closure and deletes
/// `globalThis.__ciallo_host` immediately so user scripts cannot tamper with host functions.
let wintertc_bootstrap_js : String = WINTERTC_BOOTSTRAP_CORE_JS +
  "\n" +
  WINTERTC_BOOTSTRAP_URL_JS +
  "\n" +
  WINTERTC_BOOTSTRAP_STREAMS_JS +
  "\n" +
  WINTERTC_BOOTSTRAP_FETCH_JS
