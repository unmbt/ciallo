# unmbt/ciallo-ssr-wintertc

Engine-neutral WinterTC shared runtime layer for native SSR engines (`unmbt/ciallo-ssr-qjs`, `unmbt/ciallo-ssr-v8`) in [`unmbt/ciallo`](https://github.com/unmbt/ciallo).

## Key Capabilities

- **Two-phase WinterTC JS Bootstrap**:
  - `wintertc_snapshot_js`: pure JS phase compatible with V8 `create_snapshot()`, defining `AsyncLocalStorage`, `DOMException`, `Event`/`EventTarget`, `MessageChannel`/`MessagePort`, `URL`/`URLSearchParams`, `Headers`, `AbortController`/`AbortSignal`, `ReadableStream`/`WritableStream`/`TransformStream`, `Blob`, `Request`/`Response`, `crypto`, `TextEncoder`/`TextDecoder`, `btoa`/`atob`, and `fetch` without requiring host callbacks at top-level evaluation time. Exposes a one-shot `globalThis.__ciallo_init_host(rawHost)` that freezes host bindings, deletes `__ciallo_init_host` and `__ciallo_host`, and returns the private runtime bridge object.
  - `wintertc_bootstrap_js`: single-shot script for engines (such as QuickJS-NG) that populate `globalThis.__ciallo_host` prior to evaluating precompiled bootstrap bytecode.
  - `node_async_hooks_esm_source`: virtual `"node:async_hooks"` ESM module exporting `AsyncLocalStorage`.
- **Native OS CSPRNG & WHATWG URL Utilities**: `host_random_bytes` (64 KiB Web Crypto quota), `host_random_uuid` (RFC 4122 v4), `resolve_url_against_base`, `collapse_dot_segments`, and `has_url_scheme_prefix`, backed by a unified `ciallo_wintertc_random_fill` C stub so multiple SSR engines can coexist in one binary with zero symbol collisions.
- **HTTP & Concurrent Sub-Fetch Bridge**: `headers_to_json`, `parse_js_response_headers` (filters hop-by-hop headers and preserves multiple `Set-Cookie`), `parse_js_request_headers`, `build_js_request_url`, `is_loopback_target`, `compute_slice_budget`, `execute_single_subfetch`, and `execute_fetches_concurrently` (`@async.with_task_group` fan-out with per-render count & byte budgets).
