import test from "node:test";
import assert from "node:assert/strict";
import { createMemoryR2Bucket } from "../dist/index.js";

test("createMemoryR2Bucket supports put/get/head/delete/list with defensive copies and metadata", async () => {
  const bucket = createMemoryR2Bucket();

  const input = new Uint8Array([10, 20, 30, 40]);
  const putMeta = await bucket.put("avatars/u1.bin", input, {
    httpMetadata: { contentType: "application/octet-stream" },
    customMetadata: { owner: "u1" },
  });
  assert.equal(putMeta.key, "avatars/u1.bin");
  assert.equal(putMeta.size, 4);
  assert.equal(putMeta.httpMetadata.contentType, "application/octet-stream");
  assert.equal(putMeta.customMetadata.owner, "u1");

  // Mutating input after put must not affect stored blob
  input[0] = 255;

  const obj = await bucket.get("avatars/u1.bin");
  assert.ok(obj);
  const ab = await obj.arrayBuffer();
  assert.deepEqual(new Uint8Array(ab), new Uint8Array([10, 20, 30, 40]));

  // Stream & text helpers
  const streamInput = new ReadableStream({
    start(controller) {
      controller.enqueue(new TextEncoder().encode("hello "));
      controller.enqueue(new TextEncoder().encode("r2"));
      controller.close();
    },
  });
  await bucket.put("docs/readme.txt", streamInput, {
    httpMetadata: { contentType: "text/plain; charset=utf-8" },
  });
  const doc = await bucket.get("docs/readme.txt");
  assert.ok(doc);
  assert.equal(await doc.text(), "hello r2");
  assert.equal(doc.httpMetadata.contentType, "text/plain; charset=utf-8");

  // List pagination & prefix
  await bucket.put("docs/a.txt", "a");
  await bucket.put("docs/b.txt", "b");
  const page1 = await bucket.list({ prefix: "docs/", limit: 2 });
  assert.equal(page1.objects.length, 2);
  assert.equal(page1.truncated, true);
  assert.ok(page1.cursor);
  const page2 = await bucket.list({ prefix: "docs/", limit: 2, cursor: page1.cursor });
  assert.equal(page2.objects.length, 1);
  assert.equal(page2.truncated, false);
  const zeroPage = await bucket.list({ prefix: "docs/", limit: 0 });
  assert.deepEqual(zeroPage, { objects: [], truncated: false });
  const negPage = await bucket.list({ prefix: "docs/", limit: -5 });
  assert.deepEqual(negPage, { objects: [], truncated: false });

  // Head & delete (single and array)
  assert.ok(await bucket.head("avatars/u1.bin"));
  await bucket.delete(["avatars/u1.bin", "docs/a.txt"]);
  assert.equal(await bucket.get("avatars/u1.bin"), null);
  assert.equal(await bucket.head("docs/a.txt"), null);
  assert.equal(bucket.size, 2);
});
