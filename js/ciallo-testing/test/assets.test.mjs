import test from "node:test";
import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createStaticAssetsShim } from "../dist/index.js";

test("createStaticAssetsShim serves static files, ETag 304, HEAD, 404 fallback, and blocks traversal", async () => {
  const dir = mkdtempSync(join(tmpdir(), "ciallo-assets-"));
  try {
    mkdirSync(join(dir, "_next", "static"), { recursive: true });
    writeFileSync(join(dir, "index.html"), "<h1>Hello Assets</h1>");
    writeFileSync(join(dir, "..config.json"), '{"ok":true}');
    writeFileSync(join(dir, "_next", "static", "app.js"), "console.log('ok');");

    const assets = createStaticAssetsShim(dir);

    // Valid filename starting with ".." must NOT be falsely rejected
    const dotdotFile = await assets.fetch("http://ciallo.internal/..config.json");
    assert.equal(dotdotFile.status, 200);
    assert.equal(await dotdotFile.text(), '{"ok":true}');

    // Request + init override must be honored
    const reqInitHead = await assets.fetch(new Request("http://ciallo.internal/index.html"), {
      method: "HEAD",
    });
    assert.equal(reqInitHead.status, 200);
    assert.equal(await reqInitHead.text(), "");

    // Immutable asset
    const jsRes = await assets.fetch("http://ciallo.internal/_next/static/app.js");
    assert.equal(jsRes.status, 200);
    assert.match(jsRes.headers.get("content-type") ?? "", /text\/javascript/);
    assert.equal(jsRes.headers.get("cache-control"), "public, max-age=31536000, immutable");
    const etag = jsRes.headers.get("etag");
    assert.ok(etag);
    assert.equal(await jsRes.text(), "console.log('ok');");

    // 304 Not Modified
    const notMod = await assets.fetch("http://ciallo.internal/_next/static/app.js", {
      headers: { "if-none-match": etag },
    });
    assert.equal(notMod.status, 304);
    assert.equal(await notMod.text(), "");

    // HEAD returns empty body with headers
    const headRes = await assets.fetch("http://ciallo.internal/", { method: "HEAD" });
    assert.equal(headRes.status, 200);
    assert.match(headRes.headers.get("content-type") ?? "", /text\/html/);
    assert.equal(await headRes.text(), "");

    // Missing file returns 404 (so CfAssetsSource falls through to SSR)
    const missing = await assets.fetch("http://ciallo.internal/does-not-exist");
    assert.equal(missing.status, 404);

    // Traversal attempts must return 404
    const trav1 = await assets.fetch("http://ciallo.internal/%2e%2e/secret.txt");
    assert.equal(trav1.status, 404);
    const trav2 = await assets.fetch("http://ciallo.internal/..%5csecret.txt");
    assert.equal(trav2.status, 404);
    const trav3 = await assets.fetch("http://ciallo.internal/index.html%00.js");
    assert.equal(trav3.status, 404);

    // Non-GET/HEAD returns 405
    const postRes = await assets.fetch("http://ciallo.internal/index.html", { method: "POST" });
    assert.equal(postRes.status, 405);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
