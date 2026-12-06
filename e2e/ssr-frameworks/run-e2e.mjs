#!/usr/bin/env bun
/**
 * End-to-end real-framework SSR verification for unmbt/ciallo (Phase 7):
 * - Builds real Nuxt 4 (Vue 3.5 + Nitro cloudflare_module + unctx ALS) and
 *   real Vinext (React 19 renderToReadableStream + <Suspense> + next/headers ALS)
 * - Packs both server bundles via `ciallo-qjs-pack --c-out` (rom_data=true C .rodata)
 *   and static assets via `ciallo-qjs-pack --assets-only`, asserting `--check` idempotency
 * - Executes Native QuickJS (`QjsSsrEngine::from_embedded`) AND Bun (`JsNativeModuleEngine`)
 *   against the exact same Ciallo API & SsrBundle contract
 */

import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import { AsyncLocalStorage } from "node:async_hooks";

const ROOT = resolve(import.meta.dir, "../..");
const E2E = resolve(ROOT, "e2e/ssr-frameworks");
const HOST = resolve(E2E, "host");
const NUXT = resolve(E2E, "nuxt4");
const VINEXT = resolve(E2E, "vinext");
const IS_WIN = process.platform === "win32";

function run(cmd, args, cwd = ROOT, capture = false) {
  const pretty = `${cmd} ${args.join(" ")}`;
  console.log(`\n==> [${cwd.replace(ROOT, ".") || "."}] ${pretty}`);
  const res = spawnSync(cmd, args, {
    cwd,
    stdio: capture ? ["inherit", "pipe", "inherit"] : "inherit",
    encoding: "utf8",
    shell: IS_WIN && (cmd === "moon" || cmd === "moonrun" || cmd === "bun"),
  });
  if (res.error) throw res.error;
  if (res.status !== 0) {
    throw new Error(`Command failed (${res.status}): ${pretty}`);
  }
  return res.stdout ?? "";
}

function resolvePackBin() {
  const exe = resolve(
    ROOT,
    "_build/native/release/build/unmbt/ciallo-ssr-qjs/cmd/ciallo-qjs-pack/ciallo-qjs-pack.exe",
  );
  if (existsSync(exe)) return exe;
  const bin = resolve(
    ROOT,
    "_build/native/release/build/unmbt/ciallo-ssr-qjs/cmd/ciallo-qjs-pack/ciallo-qjs-pack",
  );
  if (existsSync(bin)) return bin;
  throw new Error("ciallo-qjs-pack binary not found after build");
}

function parseMetrics(line) {
  const out = {};
  for (const tok of line.trim().split(/\s+/)) {
    const eq = tok.indexOf("=");
    if (eq > 0) out[tok.slice(0, eq)] = tok.slice(eq + 1);
  }
  return out;
}

// 1. Build Ciallo CLIs
run("moon", ["build", "packages/gen/cmd/ciallo-gen", "--target", "wasm"]);
run("moon", ["build", "packages/ssr-qjs/cmd/ciallo-qjs-pack", "--target", "native", "--release"]);

const genWasm = resolve(ROOT, "_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm");
const packBin = resolvePackBin();

// 2. Verify Eden TypeScript SDK matches OpenAPI contract in both frameworks
for (const appDir of [NUXT, VINEXT]) {
  run("moonrun", [
    genWasm,
    "eden",
    "--from",
    resolve(ROOT, "examples/fullstack-ssr/openapi.json"),
    "--target",
    "ts",
    "-o",
    resolve(appDir, "lib/api.client.ts"),
    "--check",
  ]);
}

// 3. Build & pack Nuxt 4
run("bun", ["install"], NUXT);
run("bun", ["run", "build"], NUXT);

const nuxtNativeDir = resolve(HOST, "cmd/nuxt-native");
run(packBin, [
  "--dir",
  resolve(NUXT, ".output/server"),
  "--out",
  resolve(nuxtNativeDir, "qjs_bundle.gen.mbt"),
  "--c-out",
  resolve(nuxtNativeDir, "qjs_bundle.gen.c"),
  "--c-prefix",
  "ciallo_nuxt4",
]);
run(packBin, [
  "--dir",
  resolve(NUXT, ".output/server"),
  "--out",
  resolve(nuxtNativeDir, "qjs_bundle.gen.mbt"),
  "--c-out",
  resolve(nuxtNativeDir, "qjs_bundle.gen.c"),
  "--c-prefix",
  "ciallo_nuxt4",
  "--check",
]);
run(packBin, [
  "--assets-only",
  "--dir",
  resolve(NUXT, ".output/public"),
  "--out",
  resolve(nuxtNativeDir, "assets.gen.mbt"),
]);
run(packBin, [
  "--assets-only",
  "--dir",
  resolve(NUXT, ".output/public"),
  "--out",
  resolve(nuxtNativeDir, "assets.gen.mbt"),
  "--check",
]);

const nuxtOut = run("moon", ["-C", HOST, "run", "cmd/nuxt-native", "--target", "native", "--release"], ROOT, true);
console.log(nuxtOut.trim());
const nuxtNativeLine = nuxtOut.split(/\r?\n/).find((l) => l.includes("NUXT4_NATIVE_OK"));
if (!nuxtNativeLine) throw new Error("Nuxt 4 Native E2E did not emit NUXT4_NATIVE_OK");
const nuxtNativeMetrics = parseMetrics(nuxtNativeLine);

// 4. Build & pack Vinext (React 19)
run("bun", ["install"], VINEXT);
run("bun", ["run", "build"], VINEXT);

const vinextNativeDir = resolve(HOST, "cmd/vinext-native");
run(packBin, [
  "--dir",
  resolve(VINEXT, "dist/server"),
  "--entry",
  "/index.js",
  "--out",
  resolve(vinextNativeDir, "qjs_bundle.gen.mbt"),
  "--c-out",
  resolve(vinextNativeDir, "qjs_bundle.gen.c"),
  "--c-prefix",
  "ciallo_vinext",
]);
run(packBin, [
  "--dir",
  resolve(VINEXT, "dist/server"),
  "--entry",
  "/index.js",
  "--out",
  resolve(vinextNativeDir, "qjs_bundle.gen.mbt"),
  "--c-out",
  resolve(vinextNativeDir, "qjs_bundle.gen.c"),
  "--c-prefix",
  "ciallo_vinext",
  "--check",
]);
run(packBin, [
  "--assets-only",
  "--dir",
  resolve(VINEXT, "dist/client"),
  "--out",
  resolve(vinextNativeDir, "assets.gen.mbt"),
]);
run(packBin, [
  "--assets-only",
  "--dir",
  resolve(VINEXT, "dist/client"),
  "--out",
  resolve(vinextNativeDir, "assets.gen.mbt"),
  "--check",
]);

const vinextOut = run("moon", ["-C", HOST, "run", "cmd/vinext-native", "--target", "native", "--release"], ROOT, true);
console.log(vinextOut.trim());
const vinextNativeLine = vinextOut.split(/\r?\n/).find((l) => l.includes("VINEXT_NATIVE_OK"));
if (!vinextNativeLine) throw new Error("Vinext Native E2E did not emit VINEXT_NATIVE_OK");
const vinextNativeMetrics = parseMetrics(vinextNativeLine);

// 5. Build JS/Bun JsNativeModuleEngine host and run same-source E2E assertions
run("moon", ["-C", HOST, "build", "cmd/worker-js", "--target", "js", "--release"]);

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

const { create_fetch } = await import(
  resolve(HOST, "_build/js/release/build/unmbt/ciallo-e2e-ssr-host/cmd/worker-js/worker-js.js")
);

function assert(cond, msg) {
  if (!cond) throw new Error(`BUN E2E FAILED: ${msg}`);
}

// 5A. Nuxt 4 under Bun JsNativeModuleEngine
const { default: nuxtEntry } = await import(resolve(NUXT, ".output/server/index.mjs"));
const nuxtBunFetch = create_fetch(nuxtEntry);

const nb0 = performance.now();
const nRes1 = await nuxtBunFetch(new Request("https://ciallo.test/?viewer=bun-alice"), {}, { waitUntil() {} });
const nHtml1 = await nRes1.text();
const nuxtBunColdMs = (performance.now() - nb0).toFixed(2);
assert(nRes1.status === 200, `Nuxt Bun status=${nRes1.status}`);
assert(nRes1.headers.get("x-ciallo-ssr-cache") === "MISS", "Nuxt Bun expected MISS");
assert(nRes1.headers.get("x-nuxt-als-viewer") === "bun-alice", "Nuxt Bun unctx ALS header mismatch");
assert(nHtml1.includes("Ciallo Nuxt 4 SSR (2 posts)"), "Nuxt Bun missing heading");
assert(nHtml1.includes('data-framework="nuxt4"'), "Nuxt Bun missing data-framework");
assert(nHtml1.includes('data-viewer="bun-alice"'), "Nuxt Bun missing data-viewer");
assert(nHtml1.includes("__NUXT_DATA__"), "Nuxt Bun missing __NUXT_DATA__");

const nb1 = performance.now();
const nResWarm = await nuxtBunFetch(new Request("https://ciallo.test/?viewer=bun-bob"), {}, { waitUntil() {} });
const nHtmlWarm = await nResWarm.text();
const nuxtBunWarmMs = (performance.now() - nb1).toFixed(2);
assert(nResWarm.status === 200 && nHtmlWarm.includes('data-viewer="bun-bob"'), "Nuxt Bun warm render failed");

const nResHit = await nuxtBunFetch(new Request("https://ciallo.test/?viewer=bun-alice"), {}, { waitUntil() {} });
assert(nResHit.headers.get("x-ciallo-ssr-cache") === "HIT", "Nuxt Bun expected SWR HIT");

const nResCookie = await nuxtBunFetch(
  new Request("https://ciallo.test/?viewer=bun-alice", { headers: { cookie: "session=ciallo-secret" } }),
  {},
  { waitUntil() {} },
);
const nHtmlCookie = await nResCookie.text();
assert(nResCookie.headers.get("x-ciallo-ssr-cache") !== "HIT", "Nuxt Bun Cookie must bypass SWR");
assert(nHtmlCookie.includes('data-has-cookie="true"'), "Nuxt Bun did not observe Cookie");

const nApi404 = await nuxtBunFetch(new Request("https://ciallo.test/api/missing"), {}, { waitUntil() {} });
assert(nApi404.status === 404, "Nuxt Bun expected 404 on /api/missing");
assert((nApi404.headers.get("content-type") || "").includes("application/problem+json"), "Expected RFC 9457");
console.log(`NUXT4_BUN_OK ttfb_cold_ms=${nuxtBunColdMs} ttfb_warm_ms=${nuxtBunWarmMs} html_bytes=${nHtml1.length}`);

// 5B. Vinext (React 19 Streaming Suspense) under Bun JsNativeModuleEngine
const { default: vinextEntry } = await import(resolve(VINEXT, "dist/server/index.js"));
const vinextWrapped = {
  fetch(req, env, ctx) {
    return loopbackAls.run(env.fetch, () => vinextEntry(req, env, ctx));
  },
};
const vinextBunFetch = create_fetch(vinextWrapped);

const vb0 = performance.now();
const vRes1 = await vinextBunFetch(new Request("https://ciallo.test/stream?viewer=bun-alice"), {}, { waitUntil() {} });
const vinextBunTtfbColdMs = (performance.now() - vb0).toFixed(2);
assert(vRes1.status === 200, `Vinext Bun status=${vRes1.status}`);
const vReader = vRes1.body.getReader();
const vDec = new TextDecoder();
let vChunks = 0;
let vHtml1 = "";
while (true) {
  const { done, value } = await vReader.read();
  if (done) break;
  vChunks++;
  vHtml1 += vDec.decode(value, { stream: true });
}
vHtml1 += vDec.decode();
assert(vChunks >= 2, `Vinext Bun expected >=2 streamed chunks, got ${vChunks}`);
assert(vHtml1.includes("Ciallo Vinext React 19 SSR (") && vHtml1.includes("posts)</h1>"), "Vinext Bun missing heading");
assert(vHtml1.includes('<template id="B:0">'), "Vinext Bun missing React 19 Suspense <template id=\"B:0\">");
assert(vHtml1.includes('data-suspense="fallback"'), "Vinext Bun missing Suspense fallback");
assert(vHtml1.includes('data-framework="vinext-react19"'), "Vinext Bun missing data-framework");
assert(vHtml1.includes('data-viewer="bun-alice"'), "Vinext Bun missing data-viewer");
assert(vHtml1.includes('data-slow-count="2"'), "Vinext Bun missing data-slow-count");

const vb1 = performance.now();
const vResWarm = await vinextBunFetch(new Request("https://ciallo.test/stream?viewer=bun-bob"), {}, { waitUntil() {} });
const vinextBunTtfbWarmMs = (performance.now() - vb1).toFixed(2);
const vHtmlWarm = await vResWarm.text();
assert(vResWarm.status === 200 && vHtmlWarm.includes('data-viewer="bun-bob"'), "Vinext Bun warm render failed");

const vResCookie = await vinextBunFetch(
  new Request("https://ciallo.test/?viewer=bun-cookie", { headers: { cookie: "session=ciallo-secret" } }),
  {},
  { waitUntil() {} },
);
const vHtmlCookie = await vResCookie.text();
assert(vResCookie.headers.get("x-ciallo-ssr-cache") !== "HIT", "Vinext Bun Cookie must bypass SWR");
assert(vHtmlCookie.includes('data-has-cookie="true"'), "Vinext Bun cookies()/headers() ALS failed");

const vResCancel = await vinextBunFetch(
  new Request("https://ciallo.test/stream?viewer=bun-cancel"),
  {},
  { waitUntil() {} },
);
const cReader = vResCancel.body.getReader();
const firstChunk = await cReader.read();
assert(!firstChunk.done, "Vinext Bun cancel expected first chunk");
await cReader.cancel("client disconnected");
console.log(
  `VINEXT_BUN_OK ttfb_cold_ms=${vinextBunTtfbColdMs} ttfb_warm_ms=${vinextBunTtfbWarmMs} stream_chunks=${vChunks} html_bytes=${vHtml1.length}`,
);

console.log("\n=== Phase 7 Real-Framework SSR E2E Summary ===");
console.log(
  JSON.stringify(
    {
      nuxt4: {
        native_qjs: nuxtNativeMetrics,
        bun_js_native: { ttfb_cold_ms: nuxtBunColdMs, ttfb_warm_ms: nuxtBunWarmMs, html_bytes: nHtml1.length },
      },
      vinext_react19: {
        native_qjs: vinextNativeMetrics,
        bun_js_native: {
          ttfb_cold_ms: vinextBunTtfbColdMs,
          ttfb_warm_ms: vinextBunTtfbWarmMs,
          stream_chunks: vChunks,
          html_bytes: vHtml1.length,
        },
      },
    },
    null,
    2,
  ),
);
