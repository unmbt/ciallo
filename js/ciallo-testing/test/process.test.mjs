import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pickFreePort, withSpawnedServer } from "../dist/index.js";

test("pickFreePort returns a usable ephemeral TCP port", async () => {
  const port = await pickFreePort();
  assert.ok(Number.isInteger(port) && port > 0 && port <= 65535);
});

test("withSpawnedServer waits for health, executes callback, stops child, and cleans up paths", async () => {
  const port = await pickFreePort();
  const tempDir = mkdtempSync(join(tmpdir(), "ciallo-proc-"));
  const marker = join(tempDir, "state.tmp");
  writeFileSync(marker, "alive");

  const serverScript = `
    import { createServer } from "node:http";
    const port = Number(process.env.TEST_PORT);
    const server = createServer((req, res) => {
      if (req.url === "/healthz") {
        res.writeHead(200, { "content-type": "application/json" });
        res.end(JSON.stringify({ ok: true }));
        return;
      }
      res.writeHead(200, { "content-type": "text/plain" });
      res.end("hello-spawned");
    });
    server.listen(port, "127.0.0.1");
    process.on("SIGTERM", () => server.close(() => process.exit(0)));
  `;

  const result = await withSpawnedServer(
    {
      cmd: process.execPath,
      args: ["--input-type=module", "-e", serverScript],
      env: { TEST_PORT: String(port) },
      port,
      healthPath: "/healthz",
      timeoutMs: 10_000,
      cleanupPaths: [tempDir],
    },
    async ({ baseUrl }) => {
      const resp = await fetch(`${baseUrl}/ping`);
      assert.equal(resp.status, 200);
      return resp.text();
    },
  );

  assert.equal(result, "hello-spawned");
  assert.equal(existsSync(tempDir), false, "cleanupPaths must be removed after server stops");
});

test("withSpawnedServer fails fast with stderr when child exits early", async () => {
  const port = await pickFreePort();
  await assert.rejects(
    () =>
      withSpawnedServer(
        {
          cmd: process.execPath,
          args: ["-e", "console.error('boom-on-startup'); process.exit(2);"],
          port,
          timeoutMs: 5000,
        },
        async () => {},
      ),
    /exited before becoming healthy.*boom-on-startup/s,
  );
});

test("withSpawnedServer propagates callback errors immediately without retrying fn()", async () => {
  const port = await pickFreePort();
  const serverScript = `
    import { createServer } from "node:http";
    const server = createServer((req, res) => {
      res.writeHead(200);
      res.end("ok");
    });
    server.listen(Number(process.env.TEST_PORT), "127.0.0.1");
  `;

  let calls = 0;
  const started = Date.now();
  await assert.rejects(
    () =>
      withSpawnedServer(
        {
          cmd: process.execPath,
          args: ["--input-type=module", "-e", serverScript],
          env: { TEST_PORT: String(port) },
          port,
          timeoutMs: 10_000,
        },
        async () => {
          calls += 1;
          throw new Error("assertion-boom-exact");
        },
      ),
    /assertion-boom-exact/,
  );
  assert.equal(calls, 1, "callback must execute exactly once, never retried");
  assert.ok(Date.now() - started < 5000, "callback error must propagate immediately");
});

test("withSpawnedServer fails fast on ENOENT without hanging shutdownTimeoutMs", async () => {
  const port = await pickFreePort();
  const started = Date.now();
  await assert.rejects(
    () =>
      withSpawnedServer(
        {
          cmd: "__ciallo_nonexistent_binary_xyz__",
          port,
          timeoutMs: 5000,
          shutdownTimeoutMs: 3000,
        },
        async () => {},
      ),
    /Failed to spawn server/,
  );
  assert.ok(Date.now() - started < 2000, "ENOENT must not stall in stopChildProcess");
});
