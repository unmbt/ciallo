import test from "node:test";
import assert from "node:assert/strict";
import {
  cialloWintertcShims,
  cialloBundleSsrReact,
  cialloVinext,
  VIRTUAL_SHIM_PREFIX,
} from "../dist/index.js";

async function importCode(code) {
  const url = `data:text/javascript;base64,${Buffer.from(code, "utf8").toString("base64")}`;
  return import(url);
}

test("cialloWintertcShims resolves Node builtins for ssr/rsc and fails closed for client & missing env", () => {
  const plugin = cialloWintertcShims();
  assert.equal(plugin.name, "ciallo-wintertc-shims");
  assert.equal(plugin.enforce, "pre");

  const ssrCtx = { environment: { name: "ssr" } };
  const clientCtx = { environment: { name: "client" } };

  assert.equal(plugin.resolveId.call(ssrCtx, "node:fs"), `${VIRTUAL_SHIM_PREFIX}node:fs`);
  assert.equal(plugin.resolveId.call(ssrCtx, "path"), `${VIRTUAL_SHIM_PREFIX}node:path`);
  assert.equal(plugin.resolveId.call(ssrCtx, "buffer"), `${VIRTUAL_SHIM_PREFIX}node:buffer`);
  assert.equal(plugin.resolveId.call(ssrCtx, "node:crypto"), `${VIRTUAL_SHIM_PREFIX}node:crypto`);

  // Always keep node:async_hooks and node:module external/unshimmed
  assert.equal(plugin.resolveId.call(ssrCtx, "node:async_hooks"), null);
  assert.equal(plugin.resolveId.call(ssrCtx, "async_hooks"), null);
  assert.equal(plugin.resolveId.call(ssrCtx, "node:module"), null);
  assert.equal(plugin.resolveId.call(ssrCtx, "module"), null);

  // Skip client environment by default
  assert.equal(plugin.resolveId.call(clientCtx, "node:fs"), null);
  assert.equal(plugin.resolveId.call(clientCtx, "node:path"), null);

  // Fail closed when this.environment is absent unless resolveOpts.ssr === true
  assert.equal(plugin.resolveId.call({}, "node:fs"), null);
  assert.equal(plugin.resolveId.call({}, "node:fs", undefined, { ssr: false }), null);
  assert.equal(
    plugin.resolveId.call({}, "node:fs", undefined, { ssr: true }),
    `${VIRTUAL_SHIM_PREFIX}node:fs`,
  );
});

test("cialloWintertcShims supports exclude, extraShims, and ignoreEnvironments", () => {
  const plugin = cialloWintertcShims({
    exclude: ["fs"],
    extraShims: { url: "export const customUrl = true;" },
    ignoreEnvironments: ["custom-browser"],
  });

  const ssrCtx = { environment: { name: "ssr" } };
  const customCtx = { environment: { name: "custom-browser" } };

  assert.equal(plugin.resolveId.call(ssrCtx, "node:fs"), null);
  const urlId = plugin.resolveId.call(ssrCtx, "node:url");
  assert.equal(urlId, `${VIRTUAL_SHIM_PREFIX}node:url`);
  assert.equal(plugin.load(urlId), "export const customUrl = true;");
  assert.equal(plugin.resolveId.call(customCtx, "node:path"), null);
});

test("virtual shim modules execute cleanly with POSIX path, Buffer, and UTF-8 crypto parity", async () => {
  const plugin = cialloWintertcShims();

  // node:fs
  const fsMod = await importCode(plugin.load(`${VIRTUAL_SHIM_PREFIX}node:fs`));
  assert.equal(fsMod.existsSync("/etc/passwd"), false);
  assert.deepEqual(fsMod.readdirSync("/"), []);
  assert.throws(() => fsMod.readFileSync("/x"), /WinterTC/);
  assert.throws(() => fsMod.statSync("/x"), /WinterTC/);

  // node:path
  const pathMod = await importCode(plugin.load(`${VIRTUAL_SHIM_PREFIX}node:path`));
  assert.equal(pathMod.join("a", "b//c", "d.txt"), "a/b/c/d.txt");
  assert.equal(pathMod.join("/a/b", "../c"), "/a/c");
  assert.equal(pathMod.resolve("/a/b", "/c/d"), "/c/d");
  assert.equal(pathMod.resolve("a", "b"), "/a/b");
  assert.equal(pathMod.dirname("/a/b/c.txt"), "/a/b");
  assert.equal(pathMod.dirname("/a/b/"), "/a");
  assert.equal(pathMod.basename("/a/b/c.txt"), "c.txt");
  assert.equal(pathMod.basename("/a/b/"), "b");
  assert.equal(pathMod.basename("/a/b/c.txt", ".txt"), "c");
  assert.equal(pathMod.extname("/a/b/c.txt"), ".txt");
  assert.equal(pathMod.format({ dir: "/a", name: "x", ext: ".js" }), "/a/x.js");
  assert.deepEqual(pathMod.parse("/a/b/c.txt"), {
    root: "/",
    dir: "/a/b",
    base: "c.txt",
    ext: ".txt",
    name: "c",
  });
  assert.equal(pathMod.posix, pathMod.default);

  // node:buffer
  const bufMod = await importCode(plugin.load(`${VIRTUAL_SHIM_PREFIX}node:buffer`));
  const bUtf8 = bufMod.Buffer.from("hello 世界", "utf8");
  assert.equal(bUtf8.toString("utf8"), "hello 世界");
  assert.equal(bUtf8.toString("utf8", 0, 5), "hello");
  assert.equal(
    bufMod.Buffer.from(bUtf8.toString("base64"), "base64").toString("utf8"),
    "hello 世界",
  );
  assert.equal(
    bufMod.Buffer.from(bUtf8.toString("base64url"), "base64url").toString("utf8"),
    "hello 世界",
  );
  assert.equal(bufMod.Buffer.from("6869", "hex").toString("utf8"), "hi");
  assert.deepEqual(Array.from(bufMod.Buffer.from("686g", "hex")), [0x68]);
  assert.equal(bufMod.Buffer.from("hi", "utf8").toString("hex"), "6869");
  assert.equal(bufMod.Buffer.byteLength("世界"), 6);
  const ab = new Uint8Array([10, 20, 30, 40]).buffer;
  assert.deepEqual(Array.from(bufMod.Buffer.from(ab, 1, 2)), [20, 30]);
  assert.equal(bufMod.Buffer.alloc(5, "ab").toString("utf8"), "ababa");
  const srcView = new Uint8Array([1, 2, 3]);
  const copied = bufMod.Buffer.from(srcView);
  srcView[0] = 99;
  assert.equal(copied[0], 1, "Buffer.from(Uint8Array) must copy bytes rather than alias");
  const cat = bufMod.Buffer.concat([bufMod.Buffer.from("abc"), bufMod.Buffer.from("def")], 4);
  assert.equal(cat.toString("utf8"), "abcd");
  const w = bufMod.Buffer.alloc(5);
  assert.equal(w.write("hello!"), 5);
  assert.equal(w.toString("utf8"), "hello");
  assert.equal(bufMod.isUtf8(bufMod.Buffer.from("ok")), true);
  assert.equal(bufMod.isUtf8(new Uint8Array([0xff, 0xfe])), false);

  // node:crypto UTF-8 parity
  const cryptoMod = await importCode(plugin.load(`${VIRTUAL_SHIM_PREFIX}node:crypto`));
  const hStr = cryptoMod.createHash("sha256").update("世界").digest("hex");
  const hBytes = cryptoMod
    .createHash("sha256")
    .update(new TextEncoder().encode("世界"))
    .digest("hex");
  assert.equal(hStr, hBytes);
  assert.match(cryptoMod.randomUUID(), /^[0-9a-f-]{36}$/i);
  assert.equal(cryptoMod.randomBytes(16).byteLength, 16);
});

test("cialloBundleSsrReact supports Vite 8 rolldown and Vite 6/7 rollup, and fails closed on renderChunk", () => {
  const plugin = cialloBundleSsrReact({
    external: ["cloudflare:sockets"],
    conditions: ["custom-edge"],
  });
  assert.equal(plugin.name, "ciallo-bundle-ssr-react");
  assert.equal(plugin.enforce, "post");

  // Vite 8 Rolldown path
  const ssrCfg = {};
  plugin.configEnvironment.call({ meta: { rolldownVersion: "1.0.0" } }, "ssr", ssrCfg);
  assert.equal(ssrCfg.resolve.noExternal, true);
  assert.deepEqual(ssrCfg.resolve.external, []);
  assert.deepEqual(ssrCfg.resolve.conditions, [
    "workerd",
    "worker",
    "edge-light",
    "browser",
    "custom-edge",
  ]);
  assert.equal(ssrCfg.build.rolldownOptions.platform, "neutral");
  assert.deepEqual(ssrCfg.build.rolldownOptions.external, [
    "node:async_hooks",
    "cloudflare:sockets",
  ]);

  // Vite 6/7 Rollup path
  const rollupSsrCfg = {};
  plugin.configEnvironment.call({ meta: { rollupVersion: "4.0.0" } }, "ssr", rollupSsrCfg);
  assert.deepEqual(rollupSsrCfg.build.rollupOptions.external, [
    "node:async_hooks",
    "cloudflare:sockets",
  ]);
  assert.equal(rollupSsrCfg.build.rolldownOptions, undefined);

  const rscCfg = {};
  plugin.configEnvironment.call({}, "rsc", rscCfg);
  assert.equal(rscCfg.resolve.conditions[0], "react-server");
  assert.ok(rscCfg.resolve.conditions.includes("workerd"));

  const clientCfg = { resolve: { conditions: ["browser"] } };
  plugin.configEnvironment.call({}, "client", clientCfg);
  assert.deepEqual(clientCfg, { resolve: { conditions: ["browser"] } });

  // renderChunk injects single-line prelude for SSR/RSC chunks referencing globalThis.fetch or bare fetch capture
  const ssrRender = plugin.renderChunk.call(
    { environment: { name: "ssr" } },
    '"use strict";const orig = globalThis.fetch;\nexport default orig;',
  );
  assert.ok(ssrRender && ssrRender.code.startsWith('"use strict";;(()=>{'));
  assert.ok(ssrRender.code.includes("__cialloFetchWrapper"));
  assert.ok(!ssrRender.code.includes("__cialloFetchPatched"));
  assert.equal(ssrRender.code.split("\n").length, 2, "must not shift line numbers");

  const bareCapture = plugin.renderChunk.call(
    { environment: { name: "rsc" } },
    "const origFetch = fetch;",
  );
  assert.ok(bareCapture && bareCapture.code.includes("__cialloFetchWrapper"));

  // Fail closed when environment is client or missing
  assert.equal(
    plugin.renderChunk.call({ environment: { name: "client" } }, "const orig = globalThis.fetch;"),
    null,
  );
  assert.equal(plugin.renderChunk.call({}, "const orig = globalThis.fetch;"), null);
  assert.equal(
    plugin.renderChunk.call({ environment: { name: "ssr" } }, "export const x = 1;"),
    null,
  );
});

test("cialloVinext composes shims, optional vinext plugin, ssr bundler, and dev proxy", () => {
  const fakeVinext = { name: "vinext-stub" };
  const plugins = cialloVinext({
    vinext: fakeVinext,
    apiProxyTarget: "http://127.0.0.1:8080",
    apiProxyPaths: ["/api", "/docs"],
  });

  assert.equal(plugins.length, 4);
  assert.equal(plugins[0].name, "ciallo-wintertc-shims");
  assert.equal(plugins[1].name, "vinext-stub");
  assert.equal(plugins[2].name, "ciallo-bundle-ssr-react");
  assert.equal(plugins[3].name, "ciallo-dev-proxy");

  const devCfg = plugins[3].config();
  assert.deepEqual(devCfg.server.proxy, {
    "/api": { target: "http://127.0.0.1:8080", changeOrigin: false, ws: true },
    "/docs": { target: "http://127.0.0.1:8080", changeOrigin: false, ws: true },
  });
});
