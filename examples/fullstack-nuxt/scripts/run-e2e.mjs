#!/usr/bin/env bun
import { resolve } from "node:path";
import { AsyncLocalStorage } from "node:async_hooks";
import { buildAndPackNuxt, run } from "./build-and-pack.mjs";

const DEMO_DIR = resolve(import.meta.dir, "..");
const ROOT = resolve(DEMO_DIR, "../..");

function assert(cond, msg) {
  if (!cond) throw new Error(`NUXT4 E2E FAILED: ${msg}`);
}

function parseMetrics(line) {
  const out = {};
  for (const tok of line.trim().split(/\s+/)) {
    const eq = tok.indexOf("=");
    if (eq > 0) out[tok.slice(0, eq)] = tok.slice(eq + 1);
  }
  return out;
}

// 1. Verify Schema & Eden TypeScript SDK stay in sync with this example's own OpenAPI contract
run("moon", ["build", "packages/gen/cmd/ciallo-gen", "--target", "wasm"]);
const genWasm = resolve(ROOT, "_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm");
run("moonrun", [
  genWasm,
  "schema",
  resolve(DEMO_DIR, "dto.mbt"),
  "-o",
  resolve(DEMO_DIR, "dto.schema.gen.mbt"),
  "--check",
]);
run("moonrun", [
  genWasm,
  "eden",
  "--from",
  resolve(DEMO_DIR, "openapi.json"),
  "--target",
  "ts",
  "-o",
  resolve(DEMO_DIR, "lib/api.client.ts"),
  "--check",
]);

// 2. Build Nuxt 4 + pack bytecode & assets (with --check idempotency)
buildAndPackNuxt({ checkIdempotency: true });

// 3. Run Native QuickJS E2E assertions
const nativeOut = run(
  "moon",
  ["-C", DEMO_DIR, "run", "cmd/server-native", "--target", "native", "--release", "--", "--e2e"],
  ROOT,
  true,
);
console.log(nativeOut.trim());
const nativeLine = nativeOut.split(/\r?\n/).find((l) => l.includes("NUXT4_NATIVE_OK"));
assert(Boolean(nativeLine), "Native QuickJS E2E did not emit NUXT4_NATIVE_OK");
const nativeMetrics = parseMetrics(nativeLine);

// 4. Build JS/Bun JsNativeModuleEngine host and run same-source E2E assertions
run("moon", ["-C", DEMO_DIR, "build", "cmd/worker-js", "--target", "js", "--release"]);
globalThis.AsyncLocalStorage ??= AsyncLocalStorage;
const { default: nuxtEntry } = await import(resolve(DEMO_DIR, ".output/server/index.mjs"));
const { create_fetch } = await import(
  resolve(DEMO_DIR, "_build/js/release/build/unmbt/ciallo-example-fullstack-nuxt/cmd/worker-js/worker-js.js")
);

const bunFetch = create_fetch(nuxtEntry);

const t0 = performance.now();
const res1 = await bunFetch(new Request("https://ciallo.test/?viewer=bun-alice"), {}, { waitUntil() {} });
const html1 = await res1.text();
const bunColdMs = (performance.now() - t0).toFixed(2);
assert(res1.status === 200, `Nuxt Bun status=${res1.status}`);
assert(res1.headers.get("x-ciallo-ssr-cache") === "MISS", "Nuxt Bun expected MISS");
assert(res1.headers.get("x-nuxt-als-viewer") === "bun-alice", "Nuxt Bun unctx ALS header mismatch");
assert(html1.includes("Ciallo + Nuxt 4 Fullstack"), "Nuxt Bun missing heading");
assert(html1.includes('data-framework="nuxt4"'), "Nuxt Bun missing data-framework");
assert(html1.includes('data-viewer="bun-alice"'), "Nuxt Bun missing data-viewer");
assert(html1.includes("__NUXT_DATA__"), "Nuxt Bun missing __NUXT_DATA__");

const t1 = performance.now();
const resWarm = await bunFetch(new Request("https://ciallo.test/?viewer=bun-bob"), {}, { waitUntil() {} });
const htmlWarm = await resWarm.text();
const bunWarmMs = (performance.now() - t1).toFixed(2);
assert(resWarm.status === 200 && htmlWarm.includes('data-viewer="bun-bob"'), "Nuxt Bun warm render failed");

const resHit = await bunFetch(new Request("https://ciallo.test/?viewer=bun-alice"), {}, { waitUntil() {} });
assert(resHit.headers.get("x-ciallo-ssr-cache") === "HIT", "Nuxt Bun expected SWR HIT");

const createRes = await bunFetch(
  new Request("https://ciallo.test/api/posts", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ title: "Bun Created Note" }),
  }),
  {},
  { waitUntil() {} },
);
assert(createRes.status === 201, `Expected 201 on POST /api/posts, got ${createRes.status}`);

const resCookie = await bunFetch(
  new Request("https://ciallo.test/?viewer=bun-alice", { headers: { cookie: "session=ciallo-demo-user" } }),
  {},
  { waitUntil() {} },
);
const htmlCookie = await resCookie.text();
assert(resCookie.headers.get("x-ciallo-ssr-cache") !== "HIT", "Nuxt Bun Cookie must bypass SWR");
assert(htmlCookie.includes('data-has-cookie="true"'), "Nuxt Bun did not observe Cookie");
assert(htmlCookie.includes("Bun Created Note"), "Nuxt Bun did not reflect newly created post");

const api404 = await bunFetch(new Request("https://ciallo.test/api/missing"), {}, { waitUntil() {} });
assert(api404.status === 404, "Nuxt Bun expected 404 on /api/missing");
assert((api404.headers.get("content-type") || "").includes("application/problem+json"), "Expected RFC 9457");

console.log(`NUXT4_BUN_OK ttfb_cold_ms=${bunColdMs} ttfb_warm_ms=${bunWarmMs} html_bytes=${html1.length}`);
console.log(JSON.stringify({ nuxt4: { native_qjs: nativeMetrics, bun_js_native: { ttfb_cold_ms: bunColdMs, ttfb_warm_ms: bunWarmMs, html_bytes: html1.length } } }, null, 2));
