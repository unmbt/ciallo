# Changelog

## 0.5.0 - 2026-12-20

### Minor Changes

- Linked release: aligned to `0.5.0` as part of the workspace-wide Round 6 closeout (ADR-028); no package-specific breaking changes. See `docs/decisions/028-v05-round6-release-closeout.md`.

## 0.4.0 - 2026-12-08

### Minor Changes

- [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f) Thanks [@Wyatex](https://github.com/Wyatex)! - Implement `v0.4` foundation convergence (ADR-017) and dual-track cross-target SSR architecture:
  - `unmbt/webstd`: add 4-target zero-async idempotent stream cleanup primitives (`ByteStream::with_cleanup` and `Body::stream_with_cleanup`).
  - `unmbt/ciallo`: add first-class `App::fallback` (preserving `405 Method Not Allowed` / `204 OPTIONS` and lexical hook snapshots without polluting OpenAPI) and preserve `Context` response headers/cookies on user `ErrorMapper` recovery.
  - `unmbt/ciallo-ssr`: new Tier 1 cross-target (`native`/`js`/`wasm`, zero QuickJS) SSR orchestration core with `SsrBundle`, `SsrEngine`, three-stage request dispatch, privacy-safe SWR + `SingleFlight` + bounded `wait_until` revalidation, `http://ciallo.internal` loopback fetch with recursion circuit breaker, `DevProxyEngine`, and `#cfg(target="js")` `JsNativeModuleEngine`.
  - `unmbt/ciallo-ssr-rabbita`: new Tier 2 cross-target (`native`/`js`/`wasm`, zero QuickJS) pure MoonBit SSR engine for `moonbit-community/rabbita` with `RabbitaPageEngine`, HTML-safe JSON hydration escaping (`</script>` XSS guard), Warren dev HMR injection, and `native`/`wasm` `RabbitaAppEngine` Transcript hydration.
  - `unmbt/ciallo-ssr-qjs`: new Tier 2 native QuickJS-NG WinterTC SSR engine with exclusive `Pool[QjsWorker]`, host-accelerated Web APIs + virtual `node:async_hooks` (`AsyncLocalStorage`), concurrent `TaskGroup` fetch pump, streaming `Body::stream_with_cleanup` + `@aqueue.Queue` lease release, dual-layer CPU/wall timeouts, OOM self-healing, and `unmbt/ciallo-ssr-qjs/pack` + `cmd/ciallo-qjs-pack` (powered by `unmbt/cac`) for deterministic `rom_data=true` bytecode and `--assets-only` precompressed static asset codegen.
  - `unmbt/ciallo-gen`: migrate CLI argument parsing to `unmbt/cac` with dedicated subcommand help and strict validation.

### Patch Changes

- [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15) Thanks [@Wyatex](https://github.com/Wyatex)! - Native database migration CLI, multi-file strict codegen, real WASI Preview 2 Canonical ABI bindings, SSR/MCP/security protocol hardening, and data driver production fixes:
  - Migration CLI & Codegen: split out native `ciallo-migrate` CLI connecting directly to PostgreSQL and SQLite (`status|apply|down|verify|seed`, strictly read-only `--dry-run`, full SQLite/PG URL parsing) and replace mock DB execution in `ciallo-gen` with explicit `migrate verify-offline`; upgrade `ciallo-gen` to multi-file package-directory resolution, strict `#ciallo.*`/`#orm.*`/`#wire.*` directive & parameter diagnostics, OAS 3.1 safe `components.schemas` keys, `NewtypeStruct`/enum payload constraints, `JsonCol`/`Snowflake`/`version_col`/`default` (plus `DEFAULT VALUES` in ORM dialect), `wire_gen` distinct same-type parameters & raising/optional support, and `eden_ts` SSE/NDJSON stream cleanup.
  - WASI Preview 2 & Runtime Clock: implement `--target wasm` `extern "wasm"` `wasi:http@0.2.0` / `wasi:io@0.2.0` / `wasi:clocks/wall-clock@0.2.0` Canonical ABI bindings, `Int64` overflow-checked `cabi_realloc` with per-call scratch reclamation, exact `error-code` discriminants and `u8`/align-8/40B ABI layouts, 4096B write cap + poll loop + resource drop & stream cancellation guards, hop-by-hop header filtering, and pluggable Wasm `SystemClock` without `moonrun`-specific host imports.
  - SSR, MCP, Security & Adapters: harden `RabbitaAppEngine` `__rabbita_transcript` against HTML5 double-escaped script breakout; align SSR SWR `Vary` handling, key-only stable query canonicalization, detached background `Context` cleanups, and `DevProxyEngine` non-auto-redirect (`HttpClient::send_no_redirect`) + `Location` rewrite + `X-Forwarded-*` + bidirectional WS HMR proxy; enforce default fail-closed loopback Origin DNS-rebinding protection and OAuth `401`/`403` `WWW-Authenticate` passthrough in `ciallo-mcp/http`; add stable internal `_sid`, read-only `Session::peek_id()`, `Session::regenerate()`, separate `id_generator`, rightmost proxy hop origin checks in `ciallo-security`, and `Forwarded`/`X-Forwarded-Proto` URL scheme normalization in `ciallo-native`/`ciallo-js`.
  - Data Drivers: add `?statement_cache_size=0`/`pgbouncer=true`/`prepare_statements=false`/`connect_timeout` unnamed statements, `26000`/`0A000` eviction + backend `Close` + bounded single retry, unsigned `read_u16_be`, `CachedStmt.col_index`, and JS `rowMode: "array"` + OID typing in `ciallo-driver-pg`; adopt `stmt.raw({ columnNames: true })`, BLOB decoding, `res.success` checks, savepoint reuse, and read-only `WITH` CTEs in `ciallo-driver-d1`; fix `acquire_tx_lock` monotonic timeout + sticky-cancellation signal handoff, C FFI `sqlite3_stmt_readonly`, lexer-aware `is_read_only_sql`, and JS `busy_timeout = 0` async backoff + positional array row mode + `bun:sqlite` statement finalization in `ciallo-driver-sqlite`.
- [`809d0e8`](https://github.com/unmbt/ciallo/commit/809d0e8de604e8e0aaa3069ca8aa591a0b3f86e0) Thanks [@Wyatex](https://github.com/Wyatex)! - Wave B release governance and CI alignment (TASK-11): add initial CHANGELOG.md files for unmbt/ciallo-ssr, unmbt/ciallo-ssr-rabbita, unmbt/ciallo-ssr-qjs, unmbt/ciallo-queue-redis, and unmbt/ciallo-queue-outbox; align unmbt/ciallo-config supported_targets changeset coverage with its linked kit group.
- Updated dependencies [[`2e22cb6`](https://github.com/unmbt/ciallo/commit/2e22cb6460cf2469796c0a215889fe4ece63592d), [`f025e13`](https://github.com/unmbt/ciallo/commit/f025e132073650144a1b8c86a518c66382aac91f), [`c67e5db`](https://github.com/unmbt/ciallo/commit/c67e5dbf0728bd5083a7c1e5c45a45021323c137), [`870bada`](https://github.com/unmbt/ciallo/commit/870badaea988e0e967a8cbdf08ab62e5717392c1), [`85c9b27`](https://github.com/unmbt/ciallo/commit/85c9b277206a821e30271d8f57703f0945f3076c), [`cd24958`](https://github.com/unmbt/ciallo/commit/cd249584fee19f3b54359cda5fde7d3d2b53d906), [`ad7d73e`](https://github.com/unmbt/ciallo/commit/ad7d73ed5aceac58e96b2508607884eaa6af7dbc), [`25f1023`](https://github.com/unmbt/ciallo/commit/25f102361b4a19803461bc1abfd2612990719a15), [`809d0e8`](https://github.com/unmbt/ciallo/commit/809d0e8de604e8e0aaa3069ca8aa591a0b3f86e0), [`b099f60`](https://github.com/unmbt/ciallo/commit/b099f60b1df2e5d8607564c1b7bc904ac9590815), [`76c24d0`](https://github.com/unmbt/ciallo/commit/76c24d02a05311ad73cc7dfd0126ce140ffb011e)]:
  - unmbt/ciallo@0.4.0
  - unmbt/webstd@0.3.0
  - unmbt/ciallo-ssr@0.4.0

## 0.3.0

- Initial release of `unmbt/ciallo-ssr-rabbita` with pure MoonBit cross-target (`native`/`js`/`wasm`) `RabbitaPageEngine` (typed async loaders, single-pass HTML-safe JSON hydration escaping, Warren dev HMR injection) and `RabbitaAppEngine` (`native`/`wasm` TEA Transcript hydration with origin SSRF guard).
