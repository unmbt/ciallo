# unmbt/ciallo-js

JavaScript & Edge adapter for `unmbt/ciallo` supporting:

- **Cloudflare Workers / Vercel Edge / Deno Deploy**: `to_fetch_handler(app)` (standard Web Fetch API, multi-value `Set-Cookie`, streaming SSE `ReadableStream`, `ctx.waitUntil`).
- **Node.js 18+ & Bun 1.x**: `serve(app, host~, port~, env_mapper?, on_listen?) -> JsHttpServer` (auto-detects `Bun.serve` on Bun and dynamically imports `node:http` on Node.js with real-time chunked SSE streaming and `Lifecycle` start/stop; zero static `node:*` imports so Workers bundles stay clean).

See [SKILL.md](SKILL.md).
