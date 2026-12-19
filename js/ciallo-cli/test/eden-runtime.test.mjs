import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const repoRoot = resolve(here, "../../..");
const jsRoot = resolve(here, "../..");
const tscScript = join(jsRoot, "node_modules", "typescript", "bin", "tsc");

const sampleOpenApi = {
  openapi: "3.1.0",
  info: { title: "Round5EdenTest", version: "1.0.0" },
  paths: {
    "/me": {
      get: {
        operationId: "getMe",
        responses: {
          200: {
            description: "OK",
            content: {
              "application/json": {
                schema: {
                  type: "object",
                  properties: { id: { type: "string" } },
                  required: ["id"],
                },
              },
            },
          },
        },
      },
      delete: {
        operationId: "deleteMe",
        requestBody: {
          required: false,
          content: {
            "application/json": {
              schema: {
                type: "object",
                properties: { reason: { type: "string" } },
              },
            },
          },
        },
        responses: { 204: { description: "No Content" } },
      },
    },
  },
};

test("R5 TASK-12 & TASK-14: generated Eden TS client compiles strictly with tsc and coordinates onUnauthorized, handled, retries, safe.*, and optional DELETE body", async () => {
  const dir = mkdtempSync(join(tmpdir(), "ciallo-eden-r5-"));
  try {
    const specPath = join(dir, "openapi.json");
    const clientTsPath = join(dir, "client.ts");
    const consumerTsPath = join(dir, "consumer.ts");
    const tsconfigPath = join(dir, "tsconfig.json");
    writeFileSync(specPath, JSON.stringify(sampleOpenApi, null, 2), "utf8");

    execFileSync(
      "moon",
      [
        "-C",
        repoRoot,
        "run",
        "packages/gen/cmd/ciallo-gen",
        "--",
        "eden",
        "--from",
        specPath,
        "--target",
        "ts",
        "--with-runtime",
        "-o",
        clientTsPath,
      ],
      { stdio: "pipe" },
    );

    writeFileSync(
      consumerTsPath,
      [
        'import { createClient } from "./client.js";',
        "export async function typeCheckSmoke() {",
        '  const c = createClient({ baseUrl: "http://example.test", onUnauthorized: () => {}, suppressOnErrorWhenUnauthorized: true });',
        "  await c.deleteMe();",
        '  await c.deleteMe({ body: { reason: "cleanup" } });',
        "  const res = await c.safe.getMe();",
        "  return res;",
        "}",
        "",
      ].join("\n"),
      "utf8",
    );

    writeFileSync(
      tsconfigPath,
      JSON.stringify(
        {
          compilerOptions: {
            target: "ES2022",
            module: "NodeNext",
            moduleResolution: "NodeNext",
            strict: true,
            outDir: join(dir, "dist"),
            skipLibCheck: true,
          },
          files: [clientTsPath, consumerTsPath],
        },
        null,
        2,
      ),
      "utf8",
    );

    execFileSync(process.execPath, [tscScript, "-p", tsconfigPath], {
      stdio: "pipe",
    });

    const mod = await import(pathToFileURL(join(dir, "dist", "client.js")).href);
    const { createClient } = mod;

    // 1. 401 invokes onUnauthorized and suppresses onError by default
    let unauthCount = 0;
    let errCount = 0;
    let sawHandled = false;
    const c1 = createClient({
      baseUrl: "http://example.test",
      maxRetries: 0,
      fetch: async () =>
        new Response(JSON.stringify({ title: "Unauthorized", status: 401 }), {
          status: 401,
          headers: { "content-type": "application/problem+json" },
        }),
      onUnauthorized: (ctx) => {
        unauthCount += 1;
        assert.equal(ctx.status, 401);
      },
      onError: () => {
        errCount += 1;
      },
    });
    const safeRes = await c1.safe.getMe();
    assert.equal(safeRes.ok, false);
    assert.equal(safeRes.status, 401);
    assert.equal(unauthCount, 1);
    assert.equal(errCount, 0);

    // 2. suppressOnErrorWhenUnauthorized: false invokes BOTH onUnauthorized and onError
    let unauth2 = 0;
    let err2 = 0;
    const c2 = createClient({
      baseUrl: "http://example.test",
      maxRetries: 0,
      suppressOnErrorWhenUnauthorized: false,
      fetch: async () => new Response("", { status: 401 }),
      onUnauthorized: () => {
        unauth2 += 1;
      },
      onError: (ctx) => {
        err2 += 1;
        sawHandled = Boolean(ctx.handled);
      },
    });
    await assert.rejects(() => c2.getMe());
    assert.equal(unauth2, 1);
    assert.equal(err2, 1);
    assert.equal(sawHandled, false);

    // 3. shouldRetry succeeding after 401 suppresses both onUnauthorized and onError
    let calls = 0;
    let unauth3 = 0;
    let err3 = 0;
    const c3 = createClient({
      baseUrl: "http://example.test",
      maxRetries: 1,
      fetch: async () => {
        calls += 1;
        if (calls === 1) return new Response("", { status: 401 });
        return new Response(JSON.stringify({ id: "u1" }), {
          status: 200,
          headers: { "content-type": "application/json" },
        });
      },
      shouldRetry: (ctx) => ctx.status === 401 && ctx.attempt === 0,
      onUnauthorized: () => {
        unauth3 += 1;
      },
      onError: () => {
        err3 += 1;
      },
    });
    const me = await c3.getMe();
    assert.deepEqual(me, { id: "u1" });
    assert.equal(unauth3, 0);
    assert.equal(err3, 0);

    // 4. Network error respects errCtx.handled set inside shouldRetry
    let netErrCalls = 0;
    const c4 = createClient({
      baseUrl: "http://example.test",
      maxRetries: 1,
      fetch: async () => {
        throw new TypeError("socket closed");
      },
      shouldRetry: (ctx) => {
        ctx.handled = true;
        return false;
      },
      onError: () => {
        netErrCalls += 1;
      },
    });
    await assert.rejects(() => c4.getMe());
    assert.equal(netErrCalls, 0);

    // 5. Optional DELETE body works with and without body
    const seenBodies = [];
    const c5 = createClient({
      baseUrl: "http://example.test",
      fetch: async (_url, init) => {
        seenBodies.push(init?.body ?? null);
        return new Response(null, { status: 204 });
      },
    });
    await c5.deleteMe();
    await c5.deleteMe({ body: { reason: "transfer" } });
    assert.deepEqual(seenBodies, [null, JSON.stringify({ reason: "transfer" })]);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
