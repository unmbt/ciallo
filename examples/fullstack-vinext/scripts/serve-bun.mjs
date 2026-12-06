#!/usr/bin/env bun
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import { AsyncLocalStorage } from "node:async_hooks";
import { run } from "./build-and-pack.mjs";

const DEMO_DIR = resolve(import.meta.dir, "..");
const CLIENT_DIR = resolve(DEMO_DIR, "dist/client");
const port = Number(process.env.PORT || 8081);

run("bun", ["run", "build:frontend"], DEMO_DIR);
run("moon", ["-C", DEMO_DIR, "build", "cmd/worker-js", "--target", "js", "--release"]);

globalThis.AsyncLocalStorage ??= AsyncLocalStorage;
const loopbackAls = new AsyncLocalStorage();
const origFetch = globalThis.fetch;
globalThis.fetch = (input, init) => {
  const url = typeof input === "string" ? input : input instanceof URL ? input.href : input.url;
  const lb = loopbackAls.getStore();
  if (lb && (url.startsWith("http://ciallo.internal") || url.startsWith("/"))) {
    return lb(input, init);
  }
  return origFetch(input, init);
};

const { default: vinextEntry } = await import(resolve(DEMO_DIR, "dist/server/index.js"));
const { create_fetch } = await import(
  resolve(DEMO_DIR, "_build/js/release/build/unmbt/ciallo-example-fullstack-vinext/cmd/worker-js/worker-js.js")
);

const cialloFetch = create_fetch({
  fetch(req, env, ctx) {
    return loopbackAls.run(env.fetch, () => vinextEntry(req, env, ctx));
  },
});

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
