#!/usr/bin/env bun
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import { run } from "./build-and-pack.mjs";

const DEMO_DIR = resolve(import.meta.dir, "..");
const ROOT = resolve(DEMO_DIR, "../..");
const CLIENT_DIR = resolve(DEMO_DIR, "dist/client");
const port = Number(process.env.PORT || 8081);

if (!existsSync(resolve(ROOT, "js/vite-plugin-ciallo/dist/index.js"))) {
  run("pnpm", ["--dir", resolve(ROOT, "js"), "--filter", "@unmbt/vite-plugin-ciallo", "build"], ROOT);
}
run("pnpm", ["run", "build:frontend"], DEMO_DIR);
run("moon", ["-C", DEMO_DIR, "build", "cmd/worker-js", "--target", "js", "--release"]);

const { default: vinextEntry } = await import(resolve(DEMO_DIR, "dist/server/index.js"));
const { create_fetch } = await import(
  resolve(DEMO_DIR, "_build/js/release/build/unmbt/ciallo-example-fullstack-vinext/cmd/worker-js/worker-js.js")
);

const cialloFetch = create_fetch(vinextEntry);

const server = Bun.serve({
  port,
  async fetch(req) {
    const url = new URL(req.url);
    if (url.pathname.startsWith("/_next/static/")) {
      const filePath = resolve(CLIENT_DIR, "." + url.pathname);
      if (filePath.startsWith(CLIENT_DIR) && existsSync(filePath)) {
        return new Response(Bun.file(filePath), {
          headers: { "cache-control": "public, max-age=31536000, immutable" },
        });
      }
    }
    return cialloFetch(req, {}, { waitUntil() {} });
  },
});

console.log("");
console.log("  Ciallo + Vinext React 19 Fullstack Demo (Bun + JsNativeModuleEngine)");
console.log(`  ➜  App:            http://127.0.0.1:${server.port}/`);
console.log(`  ➜  Streaming Demo: http://127.0.0.1:${server.port}/stream?delay=600`);
console.log(`  ➜  API Docs:       http://127.0.0.1:${server.port}/docs`);
console.log(`  ➜  OpenAPI:        http://127.0.0.1:${server.port}/openapi.json`);
console.log("");
