import {
  existsSync,
  mkdirSync,
  readFileSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import type {
  BuildConfig,
  CialloAppConfig,
  CialloConfig,
  GenConfig,
  PackageManager,
  SchemaGenConfig,
  SchemaGenFileConfig,
} from "./config.js";
import {
  detectPackageManager,
  isSchemaFileConfig,
  loadConfig,
} from "./config.js";
import {
  globToRegExp,
  normalizeSlashes,
  splitGlobPrefix,
  walkFilesSync,
} from "./glob.js";
import type { ToolInvocation } from "./resolve.js";
import { resolveCialloGen, resolveQjsPack } from "./resolve.js";
import type { CaptureResult, RunnerFn } from "./runner.js";
import { runCommand, runCommandCapture } from "./runner.js";

export type BuildTarget = "native" | "js" | "cf";

export interface RunOptions {
  cwd: string;
  app?: string;
  check?: boolean;
  skipFrontend?: boolean;
  cialloRoot?: string;
  cialloGenWasm?: string;
  qjsPackBin?: string;
  env?: NodeJS.ProcessEnv;
  platform?: NodeJS.Platform;
  runner?: RunnerFn;
}

export function normalizeArray<T>(value: T | T[] | undefined): T[] {
  if (value === undefined) return [];
  return Array.isArray(value) ? value : [value];
}

export function isExcludedSchemaFile(fileName: string): boolean {
  const lower = fileName.toLowerCase();
  return (
    !lower.endsWith(".mbt") ||
    lower.endsWith(".gen.mbt") ||
    lower.endsWith(".orm_gen.mbt") ||
    lower.endsWith(".wire_gen.mbt") ||
    lower.endsWith("_test.mbt") ||
    lower.endsWith("_wbtest.mbt")
  );
}

/**
 * Expands mixed explicit `{ input, output }` and discovery `{ dir?, glob?, outputSuffix? }`
 * schema entries into a deduplicated, deterministic list of `{ input, output }` pairs.
 * Discovery entries scan `*.mbt` files containing `#ciallo.schema`, excluding generated and test files.
 * Explicit entries take precedence when both match the same file.
 */
export function expandSchemaConfigs(
  schemas: readonly SchemaGenConfig[] | undefined,
  cwd: string,
): SchemaGenFileConfig[] {
  if (!schemas || schemas.length === 0) return [];
  const result: SchemaGenFileConfig[] = [];
  const seen = new Set<string>();

  const addEntry = (input: string, output: string): void => {
    const abs = resolve(cwd, input);
    const key = process.platform === "win32" ? abs.toLowerCase() : abs;
    if (seen.has(key)) return;
    seen.add(key);
    result.push({ input, output });
  };

  // Explicit entries first so they take precedence over discovery rules
  for (const entry of schemas) {
    if (isSchemaFileConfig(entry)) {
      addEntry(entry.input, entry.output);
    }
  }

  // Discovery entries
  for (const entry of schemas) {
    if (isSchemaFileConfig(entry)) continue;
    const suffix = entry.outputSuffix ?? ".schema.gen.mbt";
    let searchRoot: string;
    let matcher: RegExp;
    if (entry.dir) {
      searchRoot = resolve(cwd, entry.dir);
      if (!existsSync(searchRoot)) {
        throw new Error(`Schema scan directory not found: ${searchRoot}`);
      }
      matcher = globToRegExp(entry.glob ?? "**/*.mbt");
    } else if (entry.glob) {
      const { base, rest } = splitGlobPrefix(entry.glob);
      searchRoot = resolve(cwd, base);
      if (!existsSync(searchRoot)) continue;
      matcher = globToRegExp(rest);
    } else {
      continue;
    }

    const files = walkFilesSync(searchRoot);
    for (const rel of files) {
      const fileName = rel.slice(rel.lastIndexOf("/") + 1);
      if (isExcludedSchemaFile(fileName)) continue;
      if (!matcher.test(rel)) continue;
      const absFile = join(searchRoot, rel);
      let content: string;
      try {
        content = readFileSync(absFile, "utf8");
      } catch {
        continue;
      }
      if (!content.includes("#ciallo.schema")) continue;
      const relFromCwd = normalizeSlashes(relative(cwd, absFile));
      const outPath = `${relFromCwd.slice(0, -4)}${suffix}`;
      addEntry(relFromCwd, outPath);
    }
  }

  return result;
}

function runSingleGen(
  gen: GenConfig,
  genCwd: string,
  genTool: ToolInvocation | null,
  options: RunOptions,
  runner: RunnerFn,
): void {
  const check = options.check === true;

  const migrationsList = normalizeArray(gen.migrations);
  if (migrationsList.length > 0 && genTool) {
    for (const mig of migrationsList) {
      const args = [
        ...genTool.prefixArgs,
        "migrate",
        "embed",
        "--dir",
        resolve(genCwd, mig.dir),
        "-o",
        resolve(genCwd, mig.out),
      ];
      if (mig.fnName) {
        args.push("--fn-name", mig.fnName);
      }
      if (mig.migrateAlias) {
        args.push("--migrate-alias", mig.migrateAlias);
      }
      if (check) {
        args.push("--check");
      }
      runner({ command: genTool.command, args, cwd: genCwd, env: options.env });
    }
  }

  const expandedSchemas = expandSchemaConfigs(gen.schemas, genCwd);
  if (expandedSchemas.length > 0 && genTool) {
    for (const schema of expandedSchemas) {
      const args = [
        ...genTool.prefixArgs,
        "schema",
        resolve(genCwd, schema.input),
        "-o",
        resolve(genCwd, schema.output),
      ];
      if (check) {
        args.push("--check");
      }
      runner({ command: genTool.command, args, cwd: genCwd, env: options.env });
    }
  }

  const ormList = normalizeArray(gen.orm);
  if (ormList.length > 0 && genTool) {
    for (const orm of ormList) {
      const args = [
        ...genTool.prefixArgs,
        "orm",
        resolve(genCwd, orm.input),
        "-o",
        resolve(genCwd, orm.output),
      ];
      if (check) {
        args.push("--check");
      }
      runner({ command: genTool.command, args, cwd: genCwd, env: options.env });
    }
  }

  const wireList = normalizeArray(gen.wire);
  if (wireList.length > 0 && genTool) {
    for (const wire of wireList) {
      const args = [
        ...genTool.prefixArgs,
        "wire",
        resolve(genCwd, wire.pkgDir),
        "-o",
        resolve(genCwd, wire.output),
      ];
      if (check) {
        args.push("--check");
      }
      runner({ command: genTool.command, args, cwd: genCwd, env: options.env });
    }
  }

  const edenList = normalizeArray(gen.eden);
  if (gen.openapiTestPkg) {
    const testTarget = gen.openapiTestTarget ?? "native";
    const trackedOpenApiFiles: Array<{ path: string; before: string | null }> =
      [];
    if (check && edenList.length > 0) {
      const seen = new Set<string>();
      for (const eden of edenList) {
        const abs = resolve(genCwd, eden.from);
        if (!seen.has(abs)) {
          seen.add(abs);
          trackedOpenApiFiles.push({
            path: abs,
            before: existsSync(abs) ? readFileSync(abs, "utf8") : null,
          });
        }
      }
    }
    const testEnv: NodeJS.ProcessEnv | undefined = check
      ? { ...(options.env ?? process.env), CIALLO_CHECK_OPENAPI: "1" }
      : options.env;
    let runnerFailed = false;
    const driftErrors: string[] = [];
    try {
      runner({
        command: "moon",
        args: [
          "test",
          gen.openapiTestPkg,
          "--target",
          testTarget,
          "--deny-warn",
        ],
        cwd: genCwd,
        env: testEnv,
      });
    } catch (err) {
      runnerFailed = true;
      throw err;
    } finally {
      if (check) {
        for (const snap of trackedOpenApiFiles) {
          const after = existsSync(snap.path)
            ? readFileSync(snap.path, "utf8")
            : null;
          if (snap.before !== null && after !== snap.before) {
            // Restore original file so `--check` never silently mutates the workspace
            writeFileSync(snap.path, snap.before, "utf8");
            driftErrors.push(
              `OpenAPI snapshot drift detected at '${snap.path}'. Run 'ciallo gen' to update.`,
            );
          } else if (snap.before === null && after !== null) {
            unlinkSync(snap.path);
            driftErrors.push(
              `OpenAPI snapshot missing before --check and was generated at '${snap.path}'. Run 'ciallo gen' to commit it.`,
            );
          }
        }
      }
    }
    if (!runnerFailed && driftErrors.length > 0) {
      throw new Error(driftErrors[0]);
    }
  }

  if (edenList.length > 0 && genTool) {
    for (const eden of edenList) {
      const edenTarget = eden.target ?? "ts";
      if (edenTarget === "mbt" && eden.withRuntime === true) {
        throw new Error(
          "Invalid eden config: 'withRuntime: true' is only supported when 'target' is 'ts'",
        );
      }
      const withRuntime =
        eden.withRuntime !== undefined
          ? eden.withRuntime
          : edenTarget === "ts";
      const args = [
        ...genTool.prefixArgs,
        "eden",
        "--from",
        resolve(genCwd, eden.from),
        "--target",
        edenTarget,
      ];
      if (withRuntime && edenTarget === "ts") {
        args.push("--with-runtime");
      }
      args.push("-o", resolve(genCwd, eden.out));
      if (check) {
        args.push("--check");
      }
      runner({ command: genTool.command, args, cwd: genCwd, env: options.env });
    }
  }
}

export function selectNamedApp(
  config: CialloConfig,
  appName: string,
): CialloAppConfig {
  const apps = config.apps;
  if (!apps || Object.keys(apps).length === 0) {
    throw new Error(
      `Cannot use --app '${appName}' because 'apps' is not configured in ciallo.config.json`,
    );
  }
  const found = Object.prototype.hasOwnProperty.call(apps, appName)
    ? apps[appName]
    : undefined;
  if (!found) {
    const names = Object.keys(apps).join(", ");
    throw new Error(
      `Unknown app '${appName}' in ciallo.config.json (available: ${names})`,
    );
  }
  return found;
}

/**
 * Executes the fullstack contract generation pipeline across single-app or multi-app Monorepo configs:
 * 1. `ciallo-gen migrate embed` (if configured)
 * 2. `ciallo-gen schema` for each configured schema input
 * 3. `moon test <openapiTestPkg>` (if configured)
 * 4. `ciallo-gen eden` for each configured Eden target
 */
export function runGen(config: CialloConfig, options: RunOptions): void {
  const runner = options.runner ?? runCommand;
  const tasks: Array<{ gen: GenConfig; cwd: string }> = [];

  if (options.app !== undefined) {
    const appCfg = selectNamedApp(config, options.app);
    if (!appCfg.gen) {
      throw new Error(
        `Missing 'apps.${options.app}.gen' section in ciallo.config.json`,
      );
    }
    const appCwd = appCfg.cwd ? resolve(options.cwd, appCfg.cwd) : options.cwd;
    tasks.push({ gen: appCfg.gen, cwd: appCwd });
  } else {
    if (config.gen) {
      tasks.push({ gen: config.gen, cwd: options.cwd });
    }
    if (config.apps) {
      for (const appCfg of Object.values(config.apps)) {
        if (appCfg.gen) {
          const appCwd = appCfg.cwd
            ? resolve(options.cwd, appCfg.cwd)
            : options.cwd;
          tasks.push({ gen: appCfg.gen, cwd: appCwd });
        }
      }
    }
    if (tasks.length === 0) {
      throw new Error("Missing 'gen' section in ciallo.config.json");
    }
  }

  const needsGenTool = tasks.some(
    ({ gen }) =>
      normalizeArray(gen.migrations).length > 0 ||
      Boolean(gen.schemas && gen.schemas.length > 0) ||
      normalizeArray(gen.orm).length > 0 ||
      normalizeArray(gen.wire).length > 0 ||
      normalizeArray(gen.eden).length > 0,
  );
  const genTool = needsGenTool
    ? resolveCialloGen({
        cwd: options.cwd,
        cialloRoot: options.cialloRoot ?? config.cialloRoot,
        cialloGenWasm: options.cialloGenWasm,
        cialloGenVersion: config.cialloGenVersion,
        env: options.env,
        platform: options.platform,
        runner,
      })
    : null;

  for (const task of tasks) {
    runSingleGen(task.gen, task.cwd, genTool, options, runner);
  }
}

function runSingleBuild(
  target: BuildTarget,
  buildCfg: BuildConfig,
  buildCwd: string,
  frontendOpts: {
    frontendDir?: string;
    frontendPackageManager?: PackageManager;
    frontendBuildScript?: string;
  },
  config: CialloConfig,
  options: RunOptions,
  runner: RunnerFn,
  pathPrefix: string,
): void {
  const targetCfg = buildCfg[target];
  if (!targetCfg) {
    throw new Error(
      `Missing '${pathPrefix}.${target}' section in ciallo.config.json`,
    );
  }
  const check = options.check === true;
  const skipFrontend =
    options.skipFrontend === true || targetCfg.skipFrontend === true;

  if (!skipFrontend) {
    const frontendDir = frontendOpts.frontendDir
      ? resolve(buildCwd, frontendOpts.frontendDir)
      : config.frontendDir
        ? resolve(options.cwd, config.frontendDir)
        : resolve(buildCwd, "frontend");
    const pm =
      frontendOpts.frontendPackageManager ??
      config.frontendPackageManager ??
      detectPackageManager(frontendDir, options.cwd);
    const script =
      frontendOpts.frontendBuildScript ??
      config.frontendBuildScript ??
      "build";
    runner({
      command: pm,
      args: ["run", script],
      cwd: frontendDir,
      env: options.env,
    });
  }

  if (target === "native" && buildCfg.native?.qjsPack) {
    const q = buildCfg.native.qjsPack;
    const packTool = resolveQjsPack({
      cwd: options.cwd,
      cialloRoot: options.cialloRoot ?? config.cialloRoot,
      qjsPackBin: options.qjsPackBin,
      env: options.env,
      platform: options.platform,
      runner,
    });
    const absServerDir = resolve(buildCwd, q.serverDir);
    const absOutDir = resolve(buildCwd, q.outDir);
    const args: string[] = [...packTool.prefixArgs];
    if (q.clientDir) {
      // Combined mode: server ESM + client static assets
      args.push(
        "--server-dir",
        absServerDir,
        "--client-dir",
        resolve(buildCwd, q.clientDir),
        "--out-dir",
        absOutDir,
      );
    } else {
      // Single ESM bundle mode (explicit --c-out is required by ciallo-qjs-pack when --c-prefix is used)
      args.push(
        "--dir",
        absServerDir,
        "--out",
        join(absOutDir, "qjs_bundle.gen.mbt"),
        "--c-out",
        join(absOutDir, "qjs_bundle.gen.c"),
      );
    }
    if (q.entry) {
      args.push("--entry", q.entry);
    }
    if (q.cPrefix) {
      args.push("--c-prefix", q.cPrefix);
    }
    if (check) {
      args.push("--check");
    }
    runner({
      command: packTool.command,
      args,
      cwd: buildCwd,
      env: options.env,
    });
  }

  const moonTarget = target === "native" ? "native" : "js";
  const moonArgs = ["build", targetCfg.pkg, "--target", moonTarget];
  if (targetCfg.release !== false) {
    moonArgs.push("--release");
  }
  if (targetCfg.denyWarn !== false) {
    moonArgs.push("--deny-warn");
  }
  runner({
    command: "moon",
    args: moonArgs,
    cwd: buildCwd,
    env: options.env,
  });
}

/**
 * Executes a fullstack target build (`native`, `js`, or `cf`) for single-app or multi-app Monorepo configs:
 * 1. Builds frontend (unless skipped)
 * 2. On `native` with `qjsPack`, runs `ciallo-qjs-pack` (combined mode when `clientDir` is set,
 *    or single ESM bundle mode when `clientDir` is omitted; passes `--check` in check mode)
 * 3. Runs `moon build <pkg> --target <native|js> [--release] [--deny-warn]`
 */
export function runBuild(
  target: BuildTarget,
  config: CialloConfig,
  options: RunOptions,
): void {
  const runner = options.runner ?? runCommand;

  if (options.app !== undefined) {
    const appCfg = selectNamedApp(config, options.app);
    if (!appCfg.build) {
      throw new Error(
        `Missing 'apps.${options.app}.build' section in ciallo.config.json`,
      );
    }
    const appCwd = appCfg.cwd ? resolve(options.cwd, appCfg.cwd) : options.cwd;
    runSingleBuild(
      target,
      appCfg.build,
      appCwd,
      appCfg,
      config,
      options,
      runner,
      `apps.${options.app}.build`,
    );
    return;
  }

  const tasks: Array<{
    buildCfg: BuildConfig;
    cwd: string;
    frontendOpts: {
      frontendDir?: string;
      frontendPackageManager?: PackageManager;
      frontendBuildScript?: string;
    };
    pathPrefix: string;
  }> = [];

  if (config.build?.[target]) {
    tasks.push({
      buildCfg: config.build,
      cwd: options.cwd,
      frontendOpts: config,
      pathPrefix: "build",
    });
  }
  if (config.apps) {
    for (const [appName, appCfg] of Object.entries(config.apps)) {
      if (appCfg.build?.[target]) {
        const appCwd = appCfg.cwd
          ? resolve(options.cwd, appCfg.cwd)
          : options.cwd;
        tasks.push({
          buildCfg: appCfg.build,
          cwd: appCwd,
          frontendOpts: appCfg,
          pathPrefix: `apps.${appName}.build`,
        });
      }
    }
  }

  if (tasks.length === 0) {
    if (!config.build && (!config.apps || Object.keys(config.apps).length === 0)) {
      throw new Error("Missing 'build' section in ciallo.config.json");
    }
    throw new Error(`Missing 'build.${target}' section in ciallo.config.json`);
  }

  for (const task of tasks) {
    runSingleBuild(
      target,
      task.buildCfg,
      task.cwd,
      task.frontendOpts,
      config,
      options,
      runner,
      task.pathPrefix,
    );
  }
}

/**
 * Runs repository quality gates in order:
 * 1. `ciallo gen --check` (when `gen` is configured for the target scope)
 * 2. `moon fmt --check`
 * 3. `moon check --deny-warn`
 */
export function runCheck(config: CialloConfig, options: RunOptions): void {
  const runner = options.runner ?? runCommand;
  const hasGen =
    options.app !== undefined
      ? Boolean(selectNamedApp(config, options.app).gen)
      : Boolean(config.gen) ||
        Boolean(
          config.apps && Object.values(config.apps).some((a) => Boolean(a.gen)),
        );

  if (hasGen) {
    runGen(config, { ...options, check: true, runner });
  }
  runner({
    command: "moon",
    args: ["fmt", "--check"],
    cwd: options.cwd,
    env: options.env,
  });
  runner({
    command: "moon",
    args: ["check", "--deny-warn"],
    cwd: options.cwd,
    env: options.env,
  });
}

export type DoctorStatus = "ok" | "warn" | "fail";

export interface DoctorCheckItem {
  name: string;
  status: DoctorStatus;
  detail: string;
}

export interface DoctorReport {
  ok: boolean;
  checks: DoctorCheckItem[];
}

export interface DoctorOptions {
  cwd: string;
  configPath?: string;
  cialloRoot?: string;
  cialloGenWasm?: string;
  env?: NodeJS.ProcessEnv;
  platform?: NodeJS.Platform;
  nodeVersion?: string;
  silent?: boolean;
  capture?: (spec: { command: string; args: string[]; cwd: string; env?: NodeJS.ProcessEnv }) => CaptureResult;
}

function isNodeVersionSupported(version: string): boolean {
  const m = /^v?(\d+)\.(\d+)/.exec(version.trim());
  if (!m) return false;
  const major = Number(m[1]);
  const minor = Number(m[2]);
  return major > 22 || (major === 22 && minor >= 5);
}

/**
 * Probes local toolchain versions (`node`, `moon`, `pnpm`), `ciallo-gen` resolution,
 * and `ciallo.config.json` validity.
 */
export function runDoctor(options: DoctorOptions): DoctorReport {
  const capture = options.capture ?? runCommandCapture;
  const checks: DoctorCheckItem[] = [];

  const nodeVer = options.nodeVersion ?? process.version;
  checks.push({
    name: "node",
    status: isNodeVersionSupported(nodeVer) ? "ok" : "fail",
    detail: isNodeVersionSupported(nodeVer)
      ? `${nodeVer} (requires >=22.5.0)`
      : `${nodeVer} is unsupported; requires Node.js >=22.5.0`,
  });

  const moonRes = capture({
    command: "moon",
    args: ["version"],
    cwd: options.cwd,
    env: options.env,
  });
  checks.push({
    name: "moon",
    status: moonRes.status === 0 && !moonRes.error ? "ok" : "fail",
    detail:
      moonRes.status === 0 && !moonRes.error
        ? (moonRes.stdout.trim() || "installed")
        : (moonRes.error?.message ?? (moonRes.stderr.trim() || "not found in PATH")),
  });

  const pnpmRes = capture({
    command: "pnpm",
    args: ["--version"],
    cwd: options.cwd,
    env: options.env,
  });
  checks.push({
    name: "pnpm",
    status: pnpmRes.status === 0 && !pnpmRes.error ? "ok" : "warn",
    detail:
      pnpmRes.status === 0 && !pnpmRes.error
        ? pnpmRes.stdout.trim()
        : "not found (optional unless building a frontend workspace)",
  });

  const cfgPath = resolve(options.cwd, options.configPath ?? "ciallo.config.json");
  let loadedCfg: CialloConfig | null = null;
  if (!existsSync(cfgPath)) {
    checks.push({
      name: "config",
      status: "warn",
      detail: `not found at ${cfgPath} (run 'ciallo init' to scaffold)`,
    });
  } else {
    try {
      loadedCfg = loadConfig(options.cwd, options.configPath);
      const appNames = loadedCfg.apps ? Object.keys(loadedCfg.apps) : [];
      checks.push({
        name: "config",
        status: "ok",
        detail:
          appNames.length > 0
            ? `${cfgPath} (apps: ${appNames.join(", ")})`
            : cfgPath,
      });
    } catch (err) {
      checks.push({
        name: "config",
        status: "fail",
        detail: err instanceof Error ? err.message : String(err),
      });
    }
  }

  try {
    const genTool = resolveCialloGen({
      cwd: options.cwd,
      cialloRoot: options.cialloRoot ?? loadedCfg?.cialloRoot,
      cialloGenWasm: options.cialloGenWasm,
      cialloGenVersion: loadedCfg?.cialloGenVersion,
      autoBuild: false,
      env: options.env,
      platform: options.platform,
    });
    checks.push({
      name: "ciallo-gen",
      status: "ok",
      detail: `${genTool.source}: ${genTool.command} ${genTool.prefixArgs.join(" ")}`.trim(),
    });
  } catch (err) {
    checks.push({
      name: "ciallo-gen",
      status: "fail",
      detail: err instanceof Error ? err.message : String(err),
    });
  }

  const ok = checks.every((c) => c.status !== "fail");
  if (!options.silent) {
    for (const c of checks) {
      const tag = c.status === "ok" ? "[OK]  " : c.status === "warn" ? "[WARN]" : "[FAIL]";
      console.log(`${tag} ${c.name}: ${c.detail}`);
    }
  }
  return { ok, checks };
}

export interface InitOptions {
  cwd: string;
  force?: boolean;
  silent?: boolean;
}

export interface InitResult {
  created: string[];
  skipped: string[];
}

const DEFAULT_CONFIG_TEMPLATE = `{
  "build": {
    "native": {
      "pkg": "cmd/server",
      "skipFrontend": true
    }
  },
  "dev": {
    "target": "native",
    "debounceMs": 150,
    "drainTimeoutMs": 3000,
    "targetDir": "_build-dev"
  }
}
`;

const DEFAULT_MOON_PKG_TEMPLATE = `import {
  "moonbitlang/core/async",
  "unmbt/ciallo",
  "unmbt/ciallo-native" @ciallo_native,
}

supported_targets = "-all+native"

pkgtype(kind: "executable")

options(
  "allow-experimental-packages": [ "moonbitlang/core/async" ],
)
`;

const DEFAULT_MAIN_MBT_TEMPLATE = `///|
async fn main {
  @async.pause()
  let app = @ciallo.App::App()
  app.get("/healthz", async fn(_ctx) { @ciallo.Response::text("ok") }) |> ignore
  @ciallo_native.serve(
    app,
    options=@ciallo_native.NativeServerOptions::NativeServerOptions(port=3000),
    on_listen=port => {
      println("Ciallo server listening on http://127.0.0.1:\\{port}")
    },
  )
}
`;

/**
 * Scaffolds a minimal `ciallo.config.json` and `cmd/server` entrypoint.
 * Existing files are preserved unless `force: true` is passed.
 */
export function runInit(options: InitOptions): InitResult {
  const files: Array<{ rel: string; content: string }> = [
    { rel: "ciallo.config.json", content: DEFAULT_CONFIG_TEMPLATE },
    { rel: "cmd/server/moon.pkg", content: DEFAULT_MOON_PKG_TEMPLATE },
    { rel: "cmd/server/main.mbt", content: DEFAULT_MAIN_MBT_TEMPLATE },
  ];
  const created: string[] = [];
  const skipped: string[] = [];

  for (const file of files) {
    const abs = resolve(options.cwd, file.rel);
    if (existsSync(abs) && options.force !== true) {
      skipped.push(file.rel);
      continue;
    }
    mkdirSync(dirname(abs), { recursive: true });
    writeFileSync(abs, file.content, "utf8");
    created.push(file.rel);
  }

  if (!options.silent) {
    for (const rel of created) console.log(`created ${rel}`);
    for (const rel of skipped) console.log(`skipped ${rel} (already exists)`);
  }
  return { created, skipped };
}
