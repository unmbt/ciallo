---
"moonbit:unmbt/ciallo": minor
"moonbit:unmbt/ciallo-gen": minor
"moonbit:unmbt/ciallo-ssr": minor
"moonbit:unmbt/ciallo-wasi": minor
"moonbit:unmbt/ciallo-security": minor
"moonbit:unmbt/ciallo-compress": minor
---

Wave D ecosystem completeness features (`TASK-17`..`TASK-20`):
- Codegen (`TASK-17`): extend `eden_mbt` to emit strongly-typed DTOs/enums for `allOf`, untagged `oneOf`, multi-branch `anyOf`, inline object schemas, and `multipart/form-data` / `application/x-www-form-urlencoded` `@http.FormData` request bodies; extend `wire_gen` to preserve external optional parameters (`param? : Type` forwarded via `param?=param`), detect normalized `WiredContainer` field name collisions with file/line diagnostics, and generate `WiredContainer::lifecycles()` / `WiredContainer::health_checks()` collection helpers.
- SSR (`TASK-18`): add On-Demand ISR to `SsrBundle` (`revalidate_path` and `revalidate_tag`) with bounded `path -> cache_keys` and `X-Ciallo-Cache-Tag` reverse indexes, optional `KvStore` index persistence (`SsrOptions::persist_isr_index`), and epoch-based invalidation guards preventing stale in-flight `SingleFlight` writebacks.
- WASI Preview 2 (`TASK-19`): import `wasi:random/random@0.2.0` and `wasi:http/outgoing-handler@0.2.0` in `world.wit`; add `wasi_get_random_bytes` and `install_wasi_random()` wiring `@ciallo_id` and `@security` Wasm CSPRNG hooks (`ciallo-security::set_wasm_entropy_source`); add `WasiOutgoingHost` and streaming `WasiHttpClient` implementing `@runtime.HttpClient` with WASI `request-options` timeouts and `wasi:io/poll` polling.
- Core WebSocket & Compression (`TASK-20`): add `App::ws_typed` / `TypedWsPeer[InMsg, OutMsg]` with compiled schema inbound validation and outbound `CompiledSchema::normalize` redaction, plus bounded-queue room/topic `WsHub` / `WsHubConn` with slow-consumer overflow and send-timeout eviction; add `max_ratio` and `CompressError::OutputLimitExceeded` zip-bomb guards to `inflate_raw` / `gzip_decompress` / `zlib_decompress`, `Context::replace_request_body`, and Stage 1 `RequestDecompressBundle` / `RequestDecompressOptions`.
