import test from "node:test";
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { PassThrough } from "node:stream";
import { existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

import {
  SingleFlightQueue,
  classifyChange,
  collectWatchDirs,
  createEmptyBatch,
  expandSchemaConfigs,
  formatMoonJsonLine,
  globToRegExp,
  mergeChangeIntoBatch,
  parseCliArgs,
  parseConfig,
  parseMoonBuildArtifact,
  parseMoonWorkMembers,
  prepareShadowExecutable,
  resolveAppDevContexts,
  runCheck,
  runDev,
  runDoctor,
  runGen,
  runInit,
  spawnManaged,
} from "../dist/index.js";

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), "ciallo-cli-w3-"));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

async function withTempDirAsync(fn) {
  const dir = mkdtempSync(join(tmpdir(), "ciallo-cli-w3-"));
  try {
    return await fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function wait(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function makeFakeProcess(onStop) {
  const child = new EventEmitter();
  child.stdout = new PassThrough();
  child.stderr = new PassThrough();
  child.pid = Math.floor(Math.random() * 100000) + 1000;
  let resolveExit;
  let settled = false;
  const exited = new Promise((r) => {
    resolveExit = r;
  });
  const finish = (code, signal = null) => {
    if (settled) return;
    settled = true;
    child.stdout.end();
    child.stderr.end();
    resolveExit({ code, signal });
  };
  return {
    child,
    get pid() {
      return child.pid;
    },
    exited,
    finish,
    stopped: false,
    async stop() {
      this.stopped = true;
      if (onStop) onStop();
      finish(0, "SIGTERM");
      return exited;
    },
  };
}

test("TASK-09: gen.migrations array, schemas dir/glob discovery, orm & wire with --check", () => {
  withTempDir((root) => {
    const fakeWasm = join(root, "ciallo-gen.wasm");
    writeFileSync(fakeWasm, "wasm");

    // Create schema files
    const pkgDir = join(root, "packages/common");
    const subDir = join(pkgDir, "sub");
    const buildDir = join(pkgDir, "_build/debug");
    mkdirSync(subDir, { recursive: true });
    mkdirSync(buildDir, { recursive: true });

    writeFileSync(join(pkgDir, "dto_explicit.mbt"), "#ciallo.schema\npub struct A { x : Int32 }\n");
    writeFileSync(join(pkgDir, "dto_auto.mbt"), "#ciallo.schema\npub struct B { y : String }\n");
    writeFileSync(join(subDir, "dto_nested.mbt"), "#ciallo.schema\npub struct C { z : Bool }\n");
    writeFileSync(join(pkgDir, "plain.mbt"), "pub struct NoAttr { x : Int32 }\n");
    writeFileSync(join(pkgDir, "dto_auto.schema.gen.mbt"), "#ciallo.schema\n// generated\n");
    writeFileSync(join(pkgDir, "dto_auto_test.mbt"), "#ciallo.schema\n// test\n");
    writeFileSync(join(pkgDir, "dto_auto_wbtest.mbt"), "#ciallo.schema\n// wbtest\n");
    writeFileSync(join(buildDir, "ignored.mbt"), "#ciallo.schema\n");

    const cfg = parseConfig({
      gen: {
        migrations: [
          { dir: "mig/mysql", out: "packages/common/mig_mysql.gen.mbt", fnName: "mysql_migs" },
          {
            dir: "mig/sqlite",
            out: "packages/common/mig_sqlite.gen.mbt",
            fnName: "sqlite_migs",
            migrateAlias: "m",
          },
        ],
        schemas: [
          {
            input: "packages/common/dto_explicit.mbt",
            output: "packages/common/custom_explicit.gen.mbt",
          },
          { dir: "packages/common", glob: "**/*.mbt" },
        ],
        orm: { input: "packages/common/models.mbt", output: "packages/common/models.orm_gen.mbt" },
        wire: [{ pkgDir: "packages/common", output: "packages/common/providers.wire_gen.mbt" }],
      },
    });

    const expanded = expandSchemaConfigs(cfg.gen.schemas, root);
    assert.deepEqual(expanded, [
      {
        input: "packages/common/dto_explicit.mbt",
        output: "packages/common/custom_explicit.gen.mbt",
      },
      { input: "packages/common/dto_auto.mbt", output: "packages/common/dto_auto.schema.gen.mbt" },
      {
        input: "packages/common/sub/dto_nested.mbt",
        output: "packages/common/sub/dto_nested.schema.gen.mbt",
      },
    ]);

    // Single-level glob without ** does not descend into sub/
    const shallow = expandSchemaConfigs(
      [{ glob: "packages/common/*.mbt", outputSuffix: ".s.gen.mbt" }],
      root,
    );
    assert.deepEqual(shallow, [
      { input: "packages/common/dto_auto.mbt", output: "packages/common/dto_auto.s.gen.mbt" },
      {
        input: "packages/common/dto_explicit.mbt",
        output: "packages/common/dto_explicit.s.gen.mbt",
      },
    ]);

    // Missing dir throws informative error
    assert.throws(
      () => expandSchemaConfigs([{ dir: "packages/does-not-exist" }], root),
      /Schema scan directory not found/,
    );

    const calls = [];
    runGen(cfg, {
      cwd: root,
      check: true,
      cialloGenWasm: fakeWasm,
      runner: (spec) => calls.push(spec),
    });

    // 2 migrations + 3 schemas + 1 orm + 1 wire = 7
    assert.equal(calls.length, 7);
    assert.deepEqual(calls[0].args.slice(1, 3), ["migrate", "embed"]);
    assert.ok(calls[0].args.includes("--check"));
    assert.deepEqual(calls[1].args.slice(1, 3), ["migrate", "embed"]);
    assert.ok(calls[1].args.includes("sqlite_migs"));
    assert.equal(calls[2].args[1], "schema");
    assert.equal(calls[2].args[4], resolve(root, "packages/common/custom_explicit.gen.mbt"));
    assert.equal(calls[3].args[1], "schema");
    assert.equal(calls[4].args[1], "schema");
    assert.deepEqual(calls[5].args, [
      fakeWasm,
      "orm",
      resolve(root, "packages/common/models.mbt"),
      "-o",
      resolve(root, "packages/common/models.orm_gen.mbt"),
      "--check",
    ]);
    assert.deepEqual(calls[6].args, [
      fakeWasm,
      "wire",
      resolve(root, "packages/common"),
      "-o",
      resolve(root, "packages/common/providers.wire_gen.mbt"),
      "--check",
    ]);
  });

  // Config validation
  assert.throws(() => parseConfig({ gen: { migrations: [] } }), /array must not be empty/);
  assert.throws(() => parseConfig({ gen: { orm: [] } }), /array must not be empty/);
  assert.throws(() => parseConfig({ gen: { wire: [] } }), /array must not be empty/);
  assert.throws(
    () => parseConfig({ gen: { schemas: [{ input: "a.mbt", dir: "pkg" }] } }),
    /cannot mix 'input'\/'output' with 'dir'\/'glob'/,
  );
  assert.throws(
    () => parseConfig({ gen: { schemas: [{}] } }),
    /must specify either 'input'\/'output' or 'dir'\/'glob'/,
  );
});

test("TASK-11: parseCliArgs and parseConfig dev validation", () => {
  assert.deepEqual(
    parseCliArgs([
      "dev",
      "--app=admin",
      "--target",
      "js",
      "--no-gen",
      "--openapi",
      "--debounce=250",
      "--clear",
      "-c",
      "alt.json",
    ]),
    {
      kind: "dev",
      app: "admin",
      target: "js",
      noGen: true,
      openapi: true,
      debounceMs: 250,
      clear: true,
      configPath: "alt.json",
      cialloRoot: undefined,
      cialloGenWasm: undefined,
    },
  );
  assert.throws(() => parseCliArgs(["dev", "--target", "cf"]), /Invalid dev target/);
  assert.throws(() => parseCliArgs(["dev", "--debounce", "-1"]), /Missing value|Invalid value/);
  assert.throws(() => parseCliArgs(["dev", "--debounce=abc"]), /Invalid value/);
  assert.throws(() => parseCliArgs(["dev", "--bogus"]), /Unknown flag/);

  assert.deepEqual(parseCliArgs(["check", "--app", "api"]), {
    kind: "check",
    app: "api",
    configPath: undefined,
    cialloRoot: undefined,
    cialloGenWasm: undefined,
  });
  assert.deepEqual(parseCliArgs(["doctor", "--config=c.json"]), {
    kind: "doctor",
    configPath: "c.json",
    cialloRoot: undefined,
    cialloGenWasm: undefined,
  });
  assert.deepEqual(parseCliArgs(["init", "--force"]), { kind: "init", force: true });

  const devCfg = parseConfig({
    build: { native: { pkg: "cmd/srv" } },
    dev: {
      target: "native",
      watch: ["shared"],
      ignore: ["**/*.snap"],
      debounceMs: 100,
      drainTimeoutMs: 2000,
      env: { PORT: "8081" },
      args: ["--verbose"],
      targetDir: "_build-dev",
    },
  });
  assert.equal(devCfg.dev.debounceMs, 100);
  assert.throws(() => parseConfig({ dev: { target: "wasm" } }), /must be 'native' or 'js'/);
  assert.throws(() => parseConfig({ dev: { debounceMs: -5 } }), /non-negative integer/);
  assert.throws(() => parseConfig({ dev: { env: { PORT: 8080 } } }), /must be a string/);
  assert.throws(() => parseConfig({ dev: { watch: [""] } }), /non-empty string/);
});

test("TASK-11: glob, moon.work members, artifact JSON parser, and shadow executable", () => {
  assert.ok(globToRegExp("**/*.mbt").test("a.mbt"));
  assert.ok(globToRegExp("**/*.mbt").test("a/b/c.mbt"));
  assert.ok(!globToRegExp("*.mbt").test("a/b.mbt"));
  assert.ok(globToRegExp("dto_?.mbt").test("dto_1.mbt"));

  withTempDir((root) => {
    const appDir = join(root, "app");
    const siblingPkg = join(root, "ciallo/packages/core");
    const localPkg = join(appDir, "packages/common");
    mkdirSync(siblingPkg, { recursive: true });
    mkdirSync(localPkg, { recursive: true });
    writeFileSync(
      join(appDir, "moon.work"),
      `# comment\nmembers = [\n  "./packages/common",\n  "../ciallo/packages/core",\n  "./missing",\n]\n`,
    );
    const members = parseMoonWorkMembers(appDir);
    assert.deepEqual(members, [localPkg, siblingPkg]);

    // Shadow executable rotation
    const buildOut = join(appDir, "_build-dev/srv.exe");
    const runDir = join(appDir, "_build-dev/.run");
    mkdirSync(join(appDir, "_build-dev"), { recursive: true });
    writeFileSync(buildOut, "binary-v1");
    const s1 = prepareShadowExecutable(buildOut, runDir, "admin-server", 1);
    assert.ok(s1.endsWith("admin-server-1.exe"));
    assert.equal(readFileSync(s1, "utf8"), "binary-v1");
    writeFileSync(buildOut, "binary-v2");
    const s2 = prepareShadowExecutable(buildOut, runDir, "admin-server", 2, s1);
    assert.ok(s2.endsWith("admin-server-2.exe"));
    assert.equal(readFileSync(s2, "utf8"), "binary-v2");
    assert.equal(existsSync(s1), false);
    assert.equal(readFileSync(buildOut, "utf8"), "binary-v2");
  });

  const sampleStdout = [
    "Finished. moon: no work to do",
    JSON.stringify({
      $message_type: "artifact",
      package: "unmbt/app/cmd/native",
      target_backend: "native",
      path: "D:\\app\\_build-dev\\native\\debug\\build\\unmbt\\app\\cmd\\native\\native.exe",
    }),
    JSON.stringify({
      $message_type: "artifact",
      package: "unmbt/app/cmd/node",
      target_backend: "js",
      path: "D:\\app\\_build-dev\\js\\debug\\build\\unmbt\\app\\cmd\\node\\node.js",
    }),
  ].join("\n");
  assert.equal(
    parseMoonBuildArtifact(sampleStdout, "native", "cmd/native"),
    "D:\\app\\_build-dev\\native\\debug\\build\\unmbt\\app\\cmd\\native\\native.exe",
  );
  assert.equal(
    parseMoonBuildArtifact(sampleStdout, "js"),
    "D:\\app\\_build-dev\\js\\debug\\build\\unmbt\\app\\cmd\\node\\node.js",
  );
  assert.equal(parseMoonBuildArtifact("no json here", "native"), null);
  assert.equal(formatMoonJsonLine('{"$message_type":"artifact","path":"x"}'), null);
  assert.equal(formatMoonJsonLine('{"rendered":"Error: boom\\n"}'), "Error: boom");
  assert.equal(formatMoonJsonLine('{"level":"error","message":"bad"}'), "error: bad");
});

test("TASK-11: classifyChange, ignore rules, and collectWatchDirs pruning", () => {
  withTempDir((root) => {
    const appDir = join(root, "app");
    const siblingDir = join(root, "ciallo/packages/core");
    mkdirSync(join(appDir, "packages/common/mig"), { recursive: true });
    mkdirSync(join(appDir, "packages/repo"), { recursive: true });
    mkdirSync(siblingDir, { recursive: true });
    writeFileSync(join(appDir, "moon.work"), `members = ["../ciallo/packages/core"]\n`);
    const dtoPath = join(appDir, "packages/common/user_dto.mbt");
    writeFileSync(dtoPath, "#ciallo.schema\npub struct UserDto { id : Int32 }\n");
    const plainPath = join(appDir, "packages/common/util.mbt");
    writeFileSync(plainPath, "pub fn hi() -> Unit {}\n");

    const cfg = parseConfig({
      gen: {
        migrations: { dir: "packages/common/mig", out: "packages/common/mig.gen.mbt" },
        schemas: [{ dir: "packages/common", glob: "*.mbt" }],
        orm: { input: "packages/repo/models.mbt", output: "packages/repo/models.orm_gen.mbt" },
        wire: { pkgDir: "packages/repo", output: "packages/repo/providers.wire_gen.mbt" },
        eden: { from: "openapi.json", out: "web/custom-client.ts", target: "ts" },
      },
      build: { native: { pkg: "cmd/srv" } },
      dev: { ignore: ["**/*.snap"] },
    });

    const [ctx] = resolveAppDevContexts(cfg, { cwd: appDir });
    // Ignored paths
    assert.equal(classifyChange(join(appDir, "_build-dev/native/a.mbt"), ctx).kind, "ignore");
    assert.equal(classifyChange(join(appDir, ".mooncakes/x/y.mbt"), ctx).kind, "ignore");
    assert.equal(classifyChange(join(appDir, "node_modules/a/b.mbt"), ctx).kind, "ignore");
    assert.equal(classifyChange(join(appDir, "packages/common/foo_test.mbt"), ctx).kind, "ignore");
    assert.equal(
      classifyChange(join(appDir, "packages/common/pkg.generated.mbti"), ctx).kind,
      "ignore",
    );
    assert.equal(
      classifyChange(join(appDir, "packages/common/user_dto.schema.gen.mbt"), ctx).kind,
      "ignore",
    );
    assert.equal(classifyChange(join(appDir, "openapi.json"), ctx).kind, "ignore");
    assert.equal(classifyChange(join(appDir, "web/custom-client.ts"), ctx).kind, "ignore");
    assert.equal(classifyChange(join(appDir, "packages/common/a.snap"), ctx).kind, "ignore");
    assert.equal(classifyChange(join(appDir, "README.md"), ctx).kind, "ignore");

    // Active classifications
    assert.equal(classifyChange(join(appDir, ".env"), ctx).kind, "env");
    assert.equal(classifyChange(join(appDir, ".env.local"), ctx).kind, "env");
    assert.equal(
      classifyChange(join(appDir, "packages/common/mig/001.sql"), ctx).kind,
      "migration",
    );
    assert.equal(classifyChange(dtoPath, ctx).kind, "schema");
    assert.equal(classifyChange(join(appDir, "packages/repo/models.mbt"), ctx).kind, "orm");
    assert.equal(classifyChange(join(appDir, "packages/repo/di.mbt"), ctx).kind, "wire");
    assert.equal(classifyChange(plainPath, ctx).kind, "code");
    assert.equal(classifyChange(join(appDir, "packages/common/moon.pkg"), ctx).kind, "code");

    // noGen downgrades schema/orm/wire to code and ignores sql
    const [noGenCtx] = resolveAppDevContexts(cfg, { cwd: appDir, noGen: true });
    assert.equal(classifyChange(dtoPath, noGenCtx).kind, "code");
    assert.equal(
      classifyChange(join(appDir, "packages/common/mig/001.sql"), noGenCtx).kind,
      "ignore",
    );

    // collectWatchDirs prunes nested subdirectories of appDir but preserves sibling moon.work member
    const dirs = collectWatchDirs([ctx], appDir);
    assert.deepEqual(dirs, [appDir, siblingDir]);

    // Batch merging upgrades env -> build + schema
    const batch = createEmptyBatch();
    mergeChangeIntoBatch(batch, classifyChange(join(appDir, ".env"), ctx), appDir, false);
    assert.equal(batch.restartOnly, true);
    assert.equal(batch.build, false);
    mergeChangeIntoBatch(batch, classifyChange(dtoPath, ctx), appDir, false);
    assert.equal(batch.build, true);
    assert.equal(batch.schemas.size, 1);
  });
});

test("TASK-11: SingleFlightQueue coalesces, aborts cancelable build, and protects non-cancelable gen", async () => {
  const runs = [];
  let releaseFirst;
  const q = new SingleFlightQueue({
    debounceMs: 25,
    createBatch: () => [],
    merge: (batch, item) => {
      batch.push(item);
      return true;
    },
    execute: async (batch, ctrl) => {
      const entry = { batch: [...batch], aborted: false };
      runs.push(entry);
      if (runs.length === 1) {
        // Phase 1: non-cancelable (gen)
        ctrl.setCancelable(false);
        await new Promise((r) => {
          releaseFirst = r;
        });
        // Phase 2: cancelable (build)
        ctrl.setCancelable(true);
        await new Promise((r) => {
          if (ctrl.signal.aborted) {
            entry.aborted = true;
            r();
            return;
          }
          ctrl.signal.addEventListener(
            "abort",
            () => {
              entry.aborted = true;
              r();
            },
            { once: true },
          );
        });
      }
    },
  });

  q.enqueue("a");
  q.enqueue("b");
  await wait(50);
  assert.equal(runs.length, 1);
  assert.deepEqual(runs[0].batch, ["a", "b"]);

  // Enqueue during non-cancelable phase -> must NOT abort
  q.enqueue("c");
  await wait(10);
  assert.equal(runs[0].aborted, false);

  // Move to cancelable phase and enqueue -> MUST abort immediately
  releaseFirst();
  await wait(10);
  q.enqueue("d");
  await wait(60);
  assert.equal(runs[0].aborted, true);
  assert.equal(runs.length, 2);
  assert.deepEqual(runs[1].batch, ["c", "d"]);
  q.dispose();
});

test("TASK-11: spawnManaged spawns child with env and awaits close on stop()", async () => {
  const proc = spawnManaged({
    command: process.execPath,
    args: ["-e", "console.log(process.env.CIALLO_DEV); setInterval(() => {}, 1000);"],
    cwd: process.cwd(),
    env: { CIALLO_DEV: "1" },
    stdio: "pipe",
  });
  try {
    const out = await new Promise((resolveOut, rejectOut) => {
      let buf = "";
      const timer = setTimeout(
        () => rejectOut(new Error(`timed out waiting for stdout (got: ${JSON.stringify(buf)})`)),
        5000,
      );
      timer.unref?.();
      proc.child.stdout.on("data", (c) => {
        buf += c.toString("utf8");
        if (buf.includes("\n")) {
          clearTimeout(timer);
          resolveOut(buf);
        }
      });
      proc.exited.then((exit) => {
        clearTimeout(timer);
        rejectOut(new Error(`child exited early: ${JSON.stringify(exit)}`));
      });
    });
    assert.equal(out.trim(), "1");
  } finally {
    const exit = await proc.stop(1000);
    assert.ok(exit !== null);
  }
});

test("TASK-11: runDev orchestrates initial failure recovery, .env restart, schema gen, and failure preservation", async () => {
  await withTempDirAsync(async (root) => {
    const fakeWasm = join(root, "ciallo-gen.wasm");
    writeFileSync(fakeWasm, "wasm");
    const dtoPath = join(root, "dto.mbt");
    writeFileSync(dtoPath, "#ciallo.schema\npub struct X { id : Int32 }\n");
    const builtJs = join(root, "_build-dev/app.js");

    const listeners = [];
    const watchFn = (_dir, _opts, cb) => {
      listeners.push(cb);
      return { close() {}, on() {} };
    };

    const spawned = [];
    let buildAttempt = 0;
    const serverProcs = [];
    const spawnFn = (spec) => {
      spawned.push(spec);
      const proc = makeFakeProcess();
      if (spec.command === "moon" && spec.args[0] === "build") {
        buildAttempt += 1;
        const attempt = buildAttempt;
        setTimeout(() => {
          if (attempt === 1 || attempt === 3) {
            proc.child.stdout.write('{"level":"error","message":"compile error"}\n');
            proc.finish(1);
          } else {
            proc.child.stdout.write(
              JSON.stringify({
                $message_type: "artifact",
                package: "unmbt/demo",
                target_backend: "js",
                path: builtJs,
              }) + "\n",
            );
            proc.finish(0);
          }
        }, 15);
      } else if (spec.command === "moonrun") {
        setTimeout(() => proc.finish(0), 10);
      } else if (spec.command === process.execPath) {
        serverProcs.push(proc);
      }
      return proc;
    };

    const stdin = new PassThrough();
    const stdout = new PassThrough();
    const stderr = new PassThrough();
    let errText = "";
    stderr.on("data", (c) => {
      errText += c.toString("utf8");
    });

    const cfg = parseConfig({
      gen: { schemas: [{ input: "dto.mbt", output: "dto.schema.gen.mbt" }] },
      build: { js: { pkg: "cmd/node" } },
      dev: { target: "js", debounceMs: 20, drainTimeoutMs: 200 },
    });

    const devPromise = runDev(cfg, {
      cwd: root,
      cialloGenWasm: fakeWasm,
      watchFn,
      spawnFn,
      stdin,
      stdout,
      stderr,
    });

    // 1. Initial build fails -> CLI stays alive, no server started
    await wait(60);
    assert.equal(buildAttempt, 1);
    assert.equal(serverProcs.length, 0);
    assert.ok(errText.includes("waiting for changes"));

    // 2. Edit dto.mbt -> runs single-file schema gen, then build #2 succeeds, starts server #1 with CIALLO_DEV=1
    listeners[0]("change", "dto.mbt");
    await wait(100);
    assert.ok(spawned.some((s) => s.command === "moonrun" && s.args.includes("schema")));
    assert.equal(buildAttempt, 2);
    assert.equal(serverProcs.length, 1);
    const firstServerSpec = spawned.find((s) => s.command === process.execPath);
    assert.equal(firstServerSpec.env.CIALLO_DEV, "1");

    // 3. Edit .env -> restarts server #2 WITHOUT rebuilding
    listeners[0]("change", ".env");
    await wait(80);
    assert.equal(buildAttempt, 2);
    assert.equal(serverProcs.length, 2);
    assert.equal(serverProcs[0].stopped, true);

    // 4. Edit code -> build #3 fails -> keeps server #2 running!
    listeners[0]("change", "main.mbt");
    await wait(100);
    assert.equal(buildAttempt, 3);
    assert.equal(serverProcs.length, 2);
    assert.equal(serverProcs[1].stopped, false);

    // 5. Press 'q' -> graceful shutdown stops server #2
    stdin.write("q");
    await devPromise;
    assert.equal(serverProcs[1].stopped, true);
  });
});

test("TASK-11: runCheck, runDoctor, and runInit", () => {
  withTempDir((root) => {
    // runInit creates 3 files, then skips them without --force, overwrites with --force
    const r1 = runInit({ cwd: root, silent: true });
    assert.deepEqual(r1.created, [
      "ciallo.config.json",
      "cmd/server/moon.pkg",
      "cmd/server/main.mbt",
    ]);
    assert.deepEqual(r1.skipped, []);
    writeFileSync(join(root, "ciallo.config.json"), '{"build":{"native":{"pkg":"x"}}}\n');
    const r2 = runInit({ cwd: root, silent: true });
    assert.deepEqual(r2.created, []);
    assert.equal(r2.skipped.length, 3);
    const r3 = runInit({ cwd: root, force: true, silent: true });
    assert.equal(r3.created.length, 3);
    assert.ok(readFileSync(join(root, "ciallo.config.json"), "utf8").includes("_build-dev"));
    assert.ok(
      readFileSync(join(root, "cmd/server/moon.pkg"), "utf8").includes(
        'pkgtype(kind: "executable")',
      ),
    );

    // runCheck with gen runs gen --check + moon fmt --check + moon check --deny-warn
    const fakeWasm = join(root, "ciallo-gen.wasm");
    writeFileSync(fakeWasm, "wasm");
    const cfg = parseConfig({
      gen: { orm: { input: "m.mbt", output: "m.orm_gen.mbt" } },
      build: { native: { pkg: "cmd/server" } },
    });
    const calls = [];
    runCheck(cfg, { cwd: root, cialloGenWasm: fakeWasm, runner: (s) => calls.push(s) });
    assert.equal(calls.length, 3);
    assert.ok(calls[0].args.includes("--check"));
    assert.deepEqual(calls[1].args, ["fmt", "--check"]);
    assert.deepEqual(calls[2].args, ["check", "--deny-warn"]);

    // runDoctor ok & fail
    const okReport = runDoctor({
      cwd: root,
      cialloGenWasm: fakeWasm,
      nodeVersion: "v22.5.0",
      silent: true,
      capture: (spec) => ({
        status: 0,
        stdout: spec.command === "moon" ? "moon 0.1.20261126" : "12.0.0",
        stderr: "",
      }),
    });
    assert.equal(okReport.ok, true);

    const failReport = runDoctor({
      cwd: root,
      nodeVersion: "v20.11.0",
      silent: true,
      env: {},
      capture: () => ({ status: 1, stdout: "", stderr: "missing" }),
    });
    assert.equal(failReport.ok, false);
    assert.equal(failReport.checks.find((c) => c.name === "node").status, "fail");
    assert.equal(failReport.checks.find((c) => c.name === "moon").status, "fail");
    assert.equal(failReport.checks.find((c) => c.name === "pnpm").status, "warn");
  });
});
