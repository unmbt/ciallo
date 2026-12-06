#!/usr/bin/env bun
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import { AsyncLocalStorage } from "node:async_hooks";
import { run } from "./build-and-pack.mjs";

const DEMO_DIR = resolve(import.meta.dir, "..");
const PUBLIC_DIR = resolve(DEMO_DIR, ".output/public");
const port = Number(process.env.PORT || 8080);

run("bun", ["run", "build:frontend"], DEMO_DIR);
run("moon", ["-C", DEMO_DIR, "build", "cmd/worker-js", "--target", "js", "--release"]);

globalThis.AsyncLocalStorage ??= AsyncLocalStorage;
const { default: nuxtEntry } = await import(resolve(DEMO_DIR, ".output/server/index.mjs"));
const { create_fetch } = await import(
  resolve(DEMO_DIR, "_build/js/release/build/unmbt/ciallo-example-fullstack-nuxt/cmd/worker-js/worker-js.js")
);

const cialloFetch = create_fetch(nuxtEntry);

const server = Bun.serve({
  port,
  async fetch(req) {
    const url = new URL(req.url);
    if (url.pathname.startsWith("/_nuxt/")) {
      const filePath = resolve(PUBLIC_DIR, "." + url.pathname);
      if (filePath.startsWith(PUBLIC_DIR) && existsSync(filePath)) {
        return new Response(Bun.file(filePath), {
          headers: { "cache-control": "public, max-age=31536000, immutable" },
        });
      }
    }
    return cialloFetch(req, {}, { waitUntil() {} });
  },
});

console.log("");
console.log("  Ciallo + Nuxt 4 Fullstack Demo (Bun + JsNativeModuleEngine)");
console.log(`  ➜  App:      http://127.0.0.1:${server.port}/`);
console.log(`  ➜  API Docs: http://127.0.0.1:${server.port}/docs`);
console.log(`  ➜  OpenAPI:  http://127.0.0.1:${server.port}/openapi.json`);
console.log("");
