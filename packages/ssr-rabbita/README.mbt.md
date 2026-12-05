# unmbt/ciallo-ssr-rabbita

Pure MoonBit cross-target (`native`, `js`, `wasm`) SSR engine for [`moonbit-community/rabbita`](https://github.com/moonbit-community/rabbita) on [`unmbt/ciallo`](https://github.com/unmbt/ciallo) — zero QuickJS, zero `rabbita/server` coupling.

## Modes

1. **`RabbitaPageEngine` (`native` + `js` + `wasm`)**:
   - Registers normalized URL pathname routes with percent-decoded `:param` captures (rejecting `%00` / malformed percent-encoding with `400 Bad Request`), typed async loaders (`Props : ToJson`, supporting `loopback_fetch`, ORM, or Redis), and shared `@html.Html` views compiled straight to native/JS/Wasm.
   - Single-pass HTML-safe JSON hydration state (`escape_html_json`: escapes `<`, `>`, `&`, `U+2028`, `U+2029`) embedded in `<script id="__ciallo_rabbita_state__" type="application/json">`.
   - Automatic `WARREN_MODE` / `WARREN_CLIENT` development hot-reload script injection at the end of `<head>` (strictly rejecting dangerous URL schemes and control characters).
   - Full response control via `PageOutcome` (`render`, `redirect`, `raw`) and custom `not_found` handler; unhandled loader failures redact internal error details in production (`debug=false`).
2. **`RabbitaAppEngine` (`native` + `wasm`, `#cfg(not(target="js"))`)**:
   - Wraps `@rabbita.App::render(url~, head~, timeout~)` for TEA applications using `create_resource` with native `<script id="__rabbita_transcript">` hydration, isolating Rabbita's `-alert_experimental` warning inside this package so downstream apps stay `--deny-warn` clean.
   - **Precondition**: the `@rabbita.App` rendered by `RabbitaAppEngine` must return a full document root `@html.html([@html.head([...]), @html.body([...])])` (required by upstream `rabbita@0.18.0` `SSRHost::render_to_string`).
   - **SSRF & cache-poisoning defense**: anchors the render URL origin to `default_origin` by default (`trust_host=false`, `trust_proxy=false`). When opting into `trust_host=true`, always provide an explicit `allowed_hosts` allowlist.
