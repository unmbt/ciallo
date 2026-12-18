---
"unmbt/ciallo": minor
"unmbt/ciallo-security": minor
"unmbt/ciallo-native": minor
"unmbt/ciallo-js": minor
---

v0.5 Round 4 Wave 2 (core routing DX, security primitives, cross-target env/file I/O, and unified adapter options — ADR-026):
- `unmbt/ciallo` (`ciallo/core` & root facade): add `204 No Content` typed routes (`App::post_no_content`, `put_no_content`, `patch_no_content`, `post_no_content_unit`, `delete_no_content`) emitting `ResponseKind::Empty` and exporting `Req` OpenAPI schemas; add `tags? : Array[String]` to `App::guard_group` with order-preserving deduplication; add `Context::client_ip()` reading `remote_addr_key`; add `App::configure((App) -> Unit raise AppBuildError) -> App`; define and re-export shared `ProxyHeaderStrategy` and `TrustProxyOptions`.
- `unmbt/ciallo-security`: add default `PasswordHasher::hash_password_auto` generating a 16-byte CSPRNG salt (extended onto `Argon2idHasher` and `Pbkdf2Hasher`); add configurable Unicode-code-point-safe `JsonSanitizer`, `sanitize_json_value`, `sanitize_json_text`, `sanitize_query_string`, and `truncate_codepoints`.
- `unmbt/ciallo-native` & `unmbt/ciallo-js`: add symmetric `read_process_env()` and `async read_optional_text_file(path) -> String? raise @runtime.RuntimeError` (using dynamic `import("node:fs/promises")` on JS to keep Cloudflare Workers bundles free of static `node:*` imports); consolidate the five flat `trust_proxy*` fields into `proxy : TrustProxyOptions` across `NativeServerOptions`, `JsServeOptions`, `to_fetch_handler`, and `to_fetch_handler_with_ws` (re-exporting `ProxyHeaderStrategy` and `TrustProxyOptions`); unify `@ciallo_js.serve(app, options~, env_mapper?, on_listen?) -> JsHttpServer` to match `@ciallo_native.serve`'s options-first signature (pre-v0.5.0 breaking cleanup).
