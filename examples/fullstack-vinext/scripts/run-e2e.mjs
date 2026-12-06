#!/usr/bin/env bun
import { resolve } from "node:path";
import { AsyncLocalStorage } from "node:async_hooks";
import { buildAndPackVinext, run } from "./build-and-pack.mjs";

const DEMO_DIR = resolve(import.meta.dir, "..");
const ROOT = resolve(DEMO_DIR, "../..");

function assert(cond, msg) {
  if (!cond) throw new Error(`VINEXT E2E FAILED: ${msg}`);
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

// 2. Build Vinext + pack bytecode & assets (with --check idempotency)
buildAndPackVinext({ checkIdempotency: true });

// 3. Run Native QuickJS E2E assertions
const nativeOut = run(
  "moon",
  ["-C", DEMO_DIR, "run", "cmd/server-native", "--target", "native", "--release", "--", "--e2e"],
  ROOT,
  true,
);
console.log(nativeOut.trim());
const nativeLine = nativeOut.split(/\r?\n/).find((l) => l.includes("VINEXT_NATIVE_OK"));
assert(Boolean(nativeLine), "Native QuickJS E2E did not emit VINEXT_NATIVE_OK");
const nativeMetrics = parseMetrics(nativeLine);

// 4. Build JS/Bun JsNativeModuleEngine host and run same-source E2E assertions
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

const bunFetch = create_fetch({
  fetch(req, env, ctx) {
    return loopbackAls.run(env.fetch, () => vinextEntry(req, env, ctx));
  },
});

const t0 = performance.now();
const res1 = await bunFetch(new Request("https://ciallo.test/stream?viewer=bun-alice"), {}, { waitUntil() {} });
const bunTtfbColdMs = (performance.now() - t0).toFixed(2);
assert(res1.status === 200, `Vinext Bun status=${res1.status}`);
const reader = res1.body.getReader();
const dec = new TextDecoder();
let chunks = 0;
let html1 = "";
while (true) {
  const { done, value } = await reader.read();
  if (done) break;
  chunks++;
  html1 += dec.decode(value, { stream: true });
}
html1 += dec.decode();
assert(chunks >= 2, `Vinext Bun expected >=2 streamed chunks, got ${chunks}`);
assert(html1.includes("Ciallo + Vinext React 19 (") && html1.includes("posts)</h1>"), "Vinext Bun missing heading");
assert(html1.includes('<template id="B:0">'), 'Vinext Bun missing React 19 Suspense <template id="B:0">');
assert(html1.includes('data-suspense="fallback"'), "Vinext Bun missing Suspense fallback");
assert(html1.includes('data-framework="vinext-react19"'), "Vinext Bun missing data-framework");
assert(html1.includes('data-viewer="bun-alice"'), "Vinext Bun missing data-viewer");
assert(html1.includes('data-slow-count="2"'), "Vinext Bun missing data-slow-count");

const t1 = performance.now();
const resWarm = await bunFetch(new Request("https://ciallo.test/stream?viewer=bun-bob"), {}, { waitUntil() {} });
const bunTtfbWarmMs = (performance.now() - t1).toFixed(2);
const htmlWarm = await resWarm.text();
assert(resWarm.status === 200 && htmlWarm.includes('data-viewer="bun-bob"'), "Vinext Bun warm render failed");

const createRes = await bunFetch(
  new Request("https://ciallo.test/api/posts", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ title: "Bun React 19 Note" }),
  }),
  {},
  { waitUntil() {} },
);
assert(createRes.status === 201, `Expected 201 on POST /api/posts, got ${createRes.status}`);

const resCookie = await bunFetch(
  new Request("https://ciallo.test/?viewer=bun-cookie", { headers: { cookie: "session=ciallo-demo-user" } }),
  {},
  { waitUntil() {} },
);
const htmlCookie = await resCookie.text();
assert(resCookie.headers.get("x-ciallo-ssr-cache") !== "HIT", "Vinext Bun Cookie must bypass SWR");
assert(htmlCookie.includes('data-has-cookie="true"'), "Vinext Bun cookies()/headers() ALS failed");
assert(htmlCookie.includes("Bun React 19 Note"), "Vinext Bun did not reflect newly created post");

const resCancel = await bunFetch(
  new Request("https://ciallo.test/stream?viewer=bun-cancel"),
  {},
  { waitUntil() {} },
);
const cReader = resCancel.body.getReader();
const firstChunk = await cReader.read();
assert(!firstChunk.done, "Vinext Bun cancel expected first chunk");
await cReader.cancel("client disconnected");

console.log(
  `VINEXT_BUN_OK ttfb_cold_ms=${bunTtfbColdMs} ttfb_warm_ms=${bunTtfbWarmMs} stream_chunks=${chunks} html_bytes=${html1.length}`,
);
console.log(
  JSON.stringify(
    {
      vinext_react19: {
        native_qjs: nativeMetrics,
        bun_js_native: {
          ttfb_cold_ms: bunTtfbColdMs,
          ttfb_warm_ms: bunTtfbWarmMs,
          stream_chunks: chunks,
          html_bytes: html1.length,
        },
      },
    },
    null,
    2,
  ),
);
