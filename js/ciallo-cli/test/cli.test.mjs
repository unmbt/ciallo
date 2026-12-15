import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import {
  mkdtempSync,
  mkdirSync,
  readFileSync,
  rmSync,
  symlinkSync,
  utimesSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import {
  CLI_VERSION,
  buildWindowsCmdLine,
  detectPackageManager,
  loadConfig,
  parseCliArgs,
  parseConfig,
  resolveCialloGen,
  resolvePlatformCommand,
  resolveQjsPack,
  runBuild,
  runCli,
  runCommand,
  runGen,
} from "../dist/index.js";

const __dirname = dirname(fileURLToPath(import.meta.url));
const DIST_CLI = resolve(__dirname, "../dist/cli.js");
const PKG_JSON = JSON.parse(
  readFileSync(resolve(__dirname, "../package.json"), "utf8"),
);

function withTempDir(fn) {
  const dir = mkdtempSync(join(tmpdir(), "ciallo-cli-test-"));
  try {
    return fn(dir);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

test("CLI_VERSION stays in sync with package.json and parseCliArgs supports --flag=value and flexible build flag order", () => {
  assert.equal(CLI_VERSION, PKG_JSON.version);
  assert.deepEqual(parseCliArgs([]), { kind: "help" });
  assert.deepEqual(parseCliArgs(["--version"]), { kind: "version" });
  assert.deepEqual(
    parseCliArgs(["gen", "--check", "--config=custom.json", "--ciallo-root=../ciallo"]),
    {
      kind: "gen",
      check: true,
      configPath: "custom.json",
      cialloRoot: "../ciallo",
      cialloGenWasm: undefined,
    },
  );
  // Flags before and after build target
  assert.deepEqual(
    parseCliArgs(["build", "--check", "-c", "alt.json", "native", "--skip-frontend"]),
    {
      kind: "build",
      target: "native",
      check: true,
      skipFrontend: true,
      configPath: "alt.json",
      cialloRoot: undefined,
      qjsPackBin: undefined,
    },
  );
  assert.throws(() => parseCliArgs(["build", "wasm"]), /Invalid build target/);
  assert.throws(() => parseCliArgs(["build"]), /Invalid build target/);
  assert.throws(() => parseCliArgs(["unknown"]), /Unknown command/);
  assert.throws(() => parseCliArgs(["gen", "--config"]), /Missing value/);
  assert.throws(() => parseCliArgs(["gen", "--config="]), /Missing value/);
});

test("dist/cli.js executes cleanly when invoked through a symlink or Windows junction", () => {
  withTempDir((root) => {
    const linkDir = join(root, "linked-pkg");
    const targetDir = resolve(__dirname, "..");
    symlinkSync(targetDir, linkDir, process.platform === "win32" ? "junction" : "dir");
    const linkedCli = join(linkDir, "dist", "cli.js");
    const res = spawnSync(process.execPath, [linkedCli, "--version"], {
      encoding: "utf8",
    });
    assert.equal(res.status, 0, res.stderr);
    assert.equal(res.stdout.trim(), PKG_JSON.version);
  });
});

test("resolvePlatformCommand respects Windows PATH directory precedence, quoted entries, and safe cmd.exe quoting", () => {
  assert.deepEqual(resolvePlatformCommand("moon", "linux", ""), {
    command: "moon",
    useCmdShim: false,
  });
  assert.deepEqual(resolvePlatformCommand("pnpm", "darwin", ""), {
    command: "pnpm",
    useCmdShim: false,
  });
  assert.deepEqual(resolvePlatformCommand("pnpm", "win32", ""), {
    command: "pnpm",
    useCmdShim: true,
  });
  assert.deepEqual(resolvePlatformCommand("moon", "win32", ""), {
    command: "moon",
    useCmdShim: false,
  });

  // Precedence: earlier PATH dir .cmd shim must NOT be shadowed by later PATH dir .exe
  withTempDir((root) => {
    const firstDir = join(root, "first dir");
    const secondDir = join(root, "second");
    mkdirSync(firstDir, { recursive: true });
    mkdirSync(secondDir, { recursive: true });
    const shimPath = join(firstDir, "tool.cmd");
    const exePath = join(secondDir, "tool.exe");
    writeFileSync(shimPath, "@echo off\r\n");
    writeFileSync(exePath, "");
    const winPath = `"${firstDir}";${secondDir}`;
    const resolved = resolvePlatformCommand("tool", "win32", winPath);
    assert.equal(resolved.command, shimPath);
    assert.equal(resolved.useCmdShim, true);
  });

  const cmdLine = buildWindowsCmdLine("C:\\Program Files\\nodejs\\npm.cmd", [
    "run",
    "build with space",
    "50%",
  ]);
  assert.equal(
    cmdLine,
    '"C:\\Program Files\\nodejs\\npm.cmd" run "build with space" "50%"',
  );

  // On Windows, empirically execute a .cmd shim inside a directory containing spaces without DEP0190
  if (process.platform === "win32") {
    withTempDir((root) => {
      const spacedDir = join(root, "dir with spaces");
      mkdirSync(spacedDir, { recursive: true });
      const markerFile = join(spacedDir, "out.txt");
      const cmdFile = join(spacedDir, "echo-arg.cmd");
      writeFileSync(cmdFile, `@echo off\r\necho %~1>"${markerFile}"\r\n`);
      runCommand({
        command: cmdFile,
        args: ["hello spaced arg"],
        cwd: spacedDir,
        silent: true,
      });
      assert.equal(readFileSync(markerFile, "utf8").trim(), "hello spaced arg");
    });
  }
});

test("parseConfig rejects empty optional strings and mbt withRuntime: true", () => {
  assert.throws(
    () => parseConfig({ frontendDir: "   " }),
    /must be a non-empty string/,
  );
  assert.throws(
    () =>
      parseConfig({
        gen: {
          eden: { from: "openapi.json", out: "out.mbt", target: "mbt", withRuntime: true },
        },
      }),
    /only supported when 'gen\.eden\.target' is 'ts'/,
  );
});

test("resolveCialloGen validates cialloRoot, picks newest wasm, forwards env, and falls back to moonx", () => {
  withTempDir((root) => {
    const appDir = join(root, "app");
    const cialloDir = join(root, "ciallo");
    const bogusDir = join(root, "not-ciallo");
    mkdirSync(appDir, { recursive: true });
    mkdirSync(bogusDir, { recursive: true });

    // Invalid explicit cialloRoot rejected
    assert.throws(
      () => resolveCialloGen({ cwd: appDir, cialloRoot: bogusDir, env: {} }),
      /not a valid ciallo workspace/,
    );

    // No local ciallo -> falls back to moonx
    const moonxRes = resolveCialloGen({
      cwd: appDir,
      cialloGenVersion: "0.5.0",
      env: {},
    });
    assert.equal(moonxRes.source, "moonx");
    assert.equal(moonxRes.command, "moonx");
    assert.deepEqual(moonxRes.prefixArgs, [
      "unmbt/ciallo-gen/cmd/ciallo-gen@0.5.0",
    ]);

    // Local ciallo with source but no wasm -> triggers auto-build and forwards env
    mkdirSync(join(cialloDir, "packages/gen/cmd/ciallo-gen"), { recursive: true });
    const builtCalls = [];
    const customEnv = { MOON_HOME: "/custom/moon" };
    const autoBuilt = resolveCialloGen({
      cwd: appDir,
      cialloRoot: cialloDir,
      env: customEnv,
      runner: (spec) => builtCalls.push(spec),
    });
    assert.equal(autoBuilt.source, "workspace");
    assert.equal(autoBuilt.command, "moonrun");
    assert.equal(builtCalls.length, 1);
    assert.equal(builtCalls[0].env, customEnv);

    // When both release and debug exist, picks newer by mtimeMs
    const relWasm = join(
      cialloDir,
      "_build/wasm/release/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm",
    );
    const dbgWasm = join(
      cialloDir,
      "_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm",
    );
    mkdirSync(resolve(relWasm, ".."), { recursive: true });
    mkdirSync(resolve(dbgWasm, ".."), { recursive: true });
    writeFileSync(relWasm, "old");
    writeFileSync(dbgWasm, "new");
    const older = new Date(Date.now() - 60_000);
    const newer = new Date(Date.now());
    utimesSync(relWasm, older, older);
    utimesSync(dbgWasm, newer, newer);
    const newest = resolveCialloGen({
      cwd: appDir,
      cialloRoot: cialloDir,
      env: {},
      runner: () => {
        throw new Error("should not rebuild");
      },
    });
    assert.deepEqual(newest.prefixArgs, [dbgWasm]);
  });
});

test("resolveQjsPack strictly matches target OS binary name and never picks cross-OS binary", () => {
  withTempDir((root) => {
    const appDir = join(root, "app");
    const cialloDir = join(root, "ciallo");
    mkdirSync(appDir, { recursive: true });
    mkdirSync(join(cialloDir, "packages/ssr-qjs/cmd/ciallo-qjs-pack"), {
      recursive: true,
    });

    // Only a Windows .exe exists; resolving on linux MUST trigger autoBuild for linux binary
    const winExe = join(
      cialloDir,
      "_build/native/release/build/unmbt/ciallo-ssr-qjs/cmd/ciallo-qjs-pack/ciallo-qjs-pack.exe",
    );
    mkdirSync(resolve(winExe, ".."), { recursive: true });
    writeFileSync(winExe, "pe");

    const calls = [];
    const linuxRes = resolveQjsPack({
      cwd: appDir,
      cialloRoot: cialloDir,
      platform: "linux",
      env: {},
      runner: (spec) => calls.push(spec),
    });
    assert.equal(calls.length, 1);
    assert.ok(linuxRes.command.endsWith("ciallo-qjs-pack"));
    assert.ok(!linuxRes.command.endsWith(".exe"));
  });
});

test("runGen orchestrates migrate embed, schema, openapi test, and eden with --check and env forwarding", () => {
  withTempDir((root) => {
    const appDir = join(root, "app");
    const wasmFile = join(root, "ciallo-gen.wasm");
    mkdirSync(appDir, { recursive: true });
    writeFileSync(wasmFile, "wasm");
    writeFileSync(
      join(appDir, "ciallo.config.json"),
      JSON.stringify({
        gen: {
          migrations: {
            dir: "migrations",
            out: "packages/repo/migrations.gen.mbt",
            fnName: "app_migrations",
            migrateAlias: "migrate",
          },
          schemas: [
            {
              input: "packages/contract/dto.mbt",
              output: "packages/contract/dto.schema.gen.mbt",
            },
          ],
          openapiTestPkg: "packages/app",
          eden: {
            from: "openapi.json",
            out: "frontend/lib/api.client.ts",
            target: "ts",
            withRuntime: true,
          },
        },
      }),
    );

    const cfg = loadConfig(appDir);
    const customEnv = { CI: "true" };
    const calls = [];
    runGen(cfg, {
      cwd: appDir,
      check: true,
      cialloGenWasm: wasmFile,
      env: customEnv,
      runner: (spec) => calls.push(spec),
    });

    assert.equal(calls.length, 4);
    assert.equal(calls[0].env, customEnv);
    assert.equal(calls[1].env, customEnv);
    assert.deepEqual(calls[2].env, { ...customEnv, CIALLO_CHECK_OPENAPI: "1" });
    assert.equal(calls[3].env, customEnv);
    assert.deepEqual(calls[0].args, [
      wasmFile,
      "migrate",
      "embed",
      "--dir",
      resolve(appDir, "migrations"),
      "-o",
      resolve(appDir, "packages/repo/migrations.gen.mbt"),
      "--fn-name",
      "app_migrations",
      "--migrate-alias",
      "migrate",
      "--check",
    ]);
    assert.deepEqual(calls[3].args, [
      wasmFile,
      "eden",
      "--from",
      resolve(appDir, "openapi.json"),
      "--target",
      "ts",
      "--with-runtime",
      "-o",
      resolve(appDir, "frontend/lib/api.client.ts"),
      "--check",
    ]);
  });
});

test("runBuild handles combined vs single-mode qjsPack, env forwarding, and runCli flag merging", () => {
  withTempDir((root) => {
    const appDir = join(root, "app");
    const feDir = join(appDir, "frontend");
    const packBin = join(root, "ciallo-qjs-pack");
    mkdirSync(feDir, { recursive: true });
    writeFileSync(join(feDir, "bun.lock"), "");
    writeFileSync(packBin, "bin");
    assert.equal(detectPackageManager(feDir, appDir), "bun");

    const customEnv = { CUSTOM_FLAG: "1" };

    // 1. Combined mode (with clientDir)
    const combinedCfg = {
      frontendDir: "frontend",
      build: {
        native: {
          pkg: "cmd/server-native",
          qjsPack: {
            serverDir: "frontend/dist/server",
            clientDir: "frontend/dist/client",
            outDir: "cmd/server-native",
            entry: "/index.js",
            cPrefix: "demo_qjs",
          },
        },
      },
    };
    const combinedCalls = [];
    runBuild("native", combinedCfg, {
      cwd: appDir,
      check: true,
      qjsPackBin: packBin,
      env: customEnv,
      runner: (spec) => combinedCalls.push(spec),
    });
    assert.equal(combinedCalls.length, 3);
    assert.equal(combinedCalls[1].args[0], "--server-dir");
    assert.ok(combinedCalls[1].args.includes("--client-dir"));
    for (const c of combinedCalls) {
      assert.equal(c.env, customEnv);
    }

    // 2. Single ESM mode (no clientDir) uses --dir / --out instead of combined flags
    const singleCfg = {
      frontendDir: "frontend",
      build: {
        native: {
          pkg: "cmd/server-native",
          qjsPack: {
            serverDir: "frontend/dist/server",
            outDir: "cmd/server-native",
            entry: "/index.js",
            cPrefix: "demo_qjs",
          },
        },
        cf: { pkg: "cmd/worker-cf" },
      },
    };
    const singleCalls = [];
    runBuild("native", singleCfg, {
      cwd: appDir,
      skipFrontend: true,
      qjsPackBin: packBin,
      runner: (spec) => singleCalls.push(spec),
    });
    assert.equal(singleCalls.length, 2);
    assert.deepEqual(singleCalls[0].args, [
      "--dir",
      resolve(appDir, "frontend/dist/server"),
      "--out",
      join(resolve(appDir, "cmd/server-native"), "qjs_bundle.gen.mbt"),
      "--c-out",
      join(resolve(appDir, "cmd/server-native"), "qjs_bundle.gen.c"),
      "--entry",
      "/index.js",
      "--c-prefix",
      "demo_qjs",
    ]);

    // 3. runCli preserves programmatic opts.skipFrontend / opts.check when not on argv
    writeFileSync(join(appDir, "ciallo.config.json"), JSON.stringify(singleCfg));
    const cfCalls = [];
    runCli(["build", "cf"], {
      cwd: appDir,
      skipFrontend: true,
      runner: (spec) => cfCalls.push(spec),
    });
    assert.equal(cfCalls.length, 1);
    assert.deepEqual(cfCalls[0].args, [
      "build",
      "cmd/worker-cf",
      "--target",
      "js",
      "--release",
      "--deny-warn",
    ]);
  });
});

// Sanity check DIST_CLI exists
test("built dist/cli.js artifact exists", () => {
  assert.ok(readFileSync(DIST_CLI, "utf8").includes("isMainModule"));
});

test("TASK-03: multi-app Monorepo config supports apps.*, eden arrays, --app filtering, and --check across apps", () => {
  assert.deepEqual(
    parseCliArgs(["gen", "--app", "admin-server", "--check"]),
    {
      kind: "gen",
      check: true,
      app: "admin-server",
      configPath: undefined,
      cialloRoot: undefined,
      cialloGenWasm: undefined,
    },
  );
  assert.deepEqual(
    parseCliArgs(["build", "native", "--app=job-server", "--skip-frontend"]),
    {
      kind: "build",
      target: "native",
      check: false,
      skipFrontend: true,
      app: "job-server",
      configPath: undefined,
      cialloRoot: undefined,
      qjsPackBin: undefined,
    },
  );

  const cfg = parseConfig({
    gen: {
      schemas: [
        {
          input: "packages/server-common/dto.mbt",
          output: "packages/server-common/dto.schema.gen.mbt",
        },
      ],
    },
    apps: {
      "admin-server": {
        gen: {
          openapiTestPkg: "apps/admin-server",
          eden: [
            {
              from: "apps/admin-server/openapi.json",
              out: "packages/api-client/src/generated/admin.client.ts",
              target: "ts",
              withRuntime: true,
            },
            {
              from: "apps/admin-server/openapi.json",
              out: "packages/server-common/admin_eden.gen.mbt",
              target: "mbt",
            },
          ],
        },
        build: {
          native: { pkg: "apps/admin-server/cmd/native", skipFrontend: true },
          js: { pkg: "apps/admin-server/cmd/node", skipFrontend: true },
        },
      },
      "job-server": {
        build: {
          native: { pkg: "apps/job-server/cmd/native", skipFrontend: true },
          js: { pkg: "apps/job-server/cmd/node", skipFrontend: true },
        },
      },
    },
  });

  withTempDir((root) => {
    const fakeWasm = join(root, "ciallo-gen.wasm");
    writeFileSync(fakeWasm, "wasm");

    // 1. Full `runGen --check` runs root shared schemas + all apps with --check
    const allGenCalls = [];
    runGen(cfg, {
      cwd: root,
      check: true,
      cialloGenWasm: fakeWasm,
      runner: (spec) => allGenCalls.push(spec),
    });
    assert.equal(allGenCalls.length, 4);
    assert.ok(allGenCalls[0].args.includes("schema"));
    assert.ok(allGenCalls[0].args.includes("--check"));
    assert.equal(allGenCalls[1].command, "moon");
    assert.deepEqual(allGenCalls[1].args, [
      "test",
      "apps/admin-server",
      "--target",
      "native",
      "--deny-warn",
    ]);
    assert.ok(allGenCalls[2].args.includes("--with-runtime"));
    assert.ok(allGenCalls[2].args.includes("--check"));
    assert.ok(allGenCalls[3].args.includes("mbt"));
    assert.ok(allGenCalls[3].args.includes("--check"));

    // 2. `runGen` with `--app admin-server` runs only that app
    const adminGenCalls = [];
    runGen(cfg, {
      cwd: root,
      app: "admin-server",
      cialloGenWasm: fakeWasm,
      runner: (spec) => adminGenCalls.push(spec),
    });
    assert.equal(adminGenCalls.length, 3);

    // 3. `runBuild native` without --app builds both admin-server and job-server
    const allBuildCalls = [];
    runBuild("native", cfg, {
      cwd: root,
      runner: (spec) => allBuildCalls.push(spec),
    });
    assert.equal(allBuildCalls.length, 2);
    assert.equal(allBuildCalls[0].args[1], "apps/admin-server/cmd/native");
    assert.equal(allBuildCalls[1].args[1], "apps/job-server/cmd/native");

    // 4. `runBuild js --app job-server` builds only job-server
    const jobBuildCalls = [];
    runBuild("js", cfg, {
      cwd: root,
      app: "job-server",
      runner: (spec) => jobBuildCalls.push(spec),
    });
    assert.equal(jobBuildCalls.length, 1);
    assert.equal(jobBuildCalls[0].args[1], "apps/job-server/cmd/node");

    // 5. Unknown --app (including Object.prototype keys) rejected cleanly
    assert.throws(
      () => runBuild("native", cfg, { cwd: root, app: "missing", runner: () => {} }),
      /Unknown app 'missing'/,
    );
    assert.throws(
      () => runBuild("native", cfg, { cwd: root, app: "toString", runner: () => {} }),
      /Unknown app 'toString'/,
    );
    assert.throws(
      () => runGen(cfg, { cwd: root, app: "constructor", cialloGenWasm: fakeWasm, runner: () => {} }),
      /Unknown app 'constructor'/,
    );

    // 6. `runGen --check` detects OpenAPI file drift and restores original content
    const oaPath = join(root, "apps/admin-server/openapi.json");
    mkdirSync(join(root, "apps/admin-server"), { recursive: true });
    writeFileSync(oaPath, '{"openapi":"3.1.0","info":{"version":"1.0"}}\n');
    assert.throws(
      () =>
        runGen(cfg, {
          cwd: root,
          app: "admin-server",
          check: true,
          cialloGenWasm: fakeWasm,
          runner: (spec) => {
            if (spec.command === "moon" && spec.args[0] === "test") {
              writeFileSync(oaPath, '{"openapi":"3.1.0","info":{"version":"2.0"}}\n');
            }
          },
        }),
      /OpenAPI snapshot drift detected/,
    );
    assert.equal(
      readFileSync(oaPath, "utf8"),
      '{"openapi":"3.1.0","info":{"version":"1.0"}}\n',
    );
  });

  // Reserved prototype app keys rejected
  assert.throws(
    () => parseConfig({ apps: { constructor: {} } }),
    /invalid app name 'constructor'/,
  );

  // Empty eden array rejected
  assert.throws(
    () => parseConfig({ gen: { eden: [] } }),
    /'gen\.eden' array must not be empty/,
  );
});
