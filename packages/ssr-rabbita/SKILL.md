---
name: unmbt-ciallo-ssr-rabbita
description: Pure MoonBit cross-target (native/js/wasm) SSR engine for moonbit-community/rabbita (RabbitaPageEngine with typed async loaders, HTML-safe JSON hydration state, Warren dev script injection, and native/wasm RabbitaAppEngine Transcript hydration) on unmbt/ciallo.
---

# unmbt/ciallo-ssr-rabbita

## Quick Usage

- **Three-target page SSR (`native` / `js` / `wasm`, zero QuickJS)**:
  - Build a `RabbitaPageEngine::RabbitaPageEngine(document=...)`, chain `.route(pathname~, loader~, view~)` (or `.route_outcome(...)` for redirects/custom status/headers/cookies), and pass it to `@ssr.SsrBundle::SsrBundle(engine~)`.
  - Inside `loader`, call `(ctx.loopback_fetch)(req)` or direct ORM/Redis queries to load typed `Props : ToJson`. Captured `:param` segments are single-segment percent-decoded (invalid `%` / `%00` returns `400`).
  - Hydration state is escaped via single-pass `escape_html_json` (`<`/`>`/`&`/`U+2028`/`U+2029`) into `<script id="__ciallo_rabbita_state__" type="application/json">`.
  - When `ctx.env()` has `WARREN_MODE=development` (or `DEV`) and a safe `WARREN_CLIENT` (`/...` origin-relative or `http(s)://...`), the dev client `<script src="..." defer></script>` is appended to `<head>`.
- **TEA Transcript SSR (`native` / `wasm`)**:
  - Use `RabbitaAppEngine::from_app(() => my_app, head=...)` or `RabbitaAppEngine::RabbitaAppEngine(factory=async fn(req, ctx) { ... })` to render `@rabbita.App` with `<script id="__rabbita_transcript">` hydration without any compiler warnings in downstream packages.
  - **Precondition**: the `@rabbita.App` root VNode MUST be `@html.html([@html.head([...]), @html.body([...])])` (upstream `rabbita@0.18.0` `SSRHost::render_to_string` asserts this).
  - **Security**: `RabbitaAppEngine` anchors render URL origin to `default_origin` by default (`trust_host=false`, `trust_proxy=false`) to block SSRF via `create_resource` relative URLs and SWR cache poisoning; if enabling `trust_host=true`, configure `allowed_hosts`.
- **Strict Dependency Boundary**:
  - Never import `moonbit-community/rabbita/server` or QuickJS into `unmbt/ciallo-ssr-rabbita`.
