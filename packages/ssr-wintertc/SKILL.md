---
name: unmbt-ciallo-ssr-wintertc
description: Engine-neutral WinterTC shared layer (two-phase V8 Snapshot / QuickJS bytecode bootstrap, OS CSPRNG entropy stub, WHATWG URL utilities, and concurrent sub-fetch HTTP bridge) shared by unmbt/ciallo-ssr-qjs and unmbt/ciallo-ssr-v8.
---

# unmbt/ciallo-ssr-wintertc

## Quick Usage

- Zero QuickJS and zero V8 dependencies (`--target native` only).
- Use `wintertc_snapshot_js` when creating a V8 Heap Snapshot (`@v8.create_snapshot(@utf8.encode(wintertc_snapshot_js))`), then invoke `globalThis.__ciallo_init_host(rawHost)` once per worker context to seal host callbacks and receive the private runtime bridge object.
- Use `wintertc_bootstrap_js` for single-shot initialization when `globalThis.__ciallo_host` is already installed (e.g. QuickJS-NG precompiled bytecode).
- Reuse `host_random_bytes`, `host_random_uuid`, `resolve_url_against_base`, `headers_to_json`, `parse_js_response_headers`, `build_js_request_url`, `is_loopback_target`, `compute_slice_budget`, and `execute_fetches_concurrently` across native JS SSR engines.
