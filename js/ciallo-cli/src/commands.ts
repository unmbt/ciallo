import { existsSync, readFileSync, unlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import type {
  BuildConfig,
  CialloAppConfig,
  CialloConfig,
  EdenGenConfig,
  GenConfig,
  PackageManager,
} from "./config.js";
import { detectPackageManager } from "./config.js";
import type { ToolInvocation } from "./resolve.js";
import { resolveCialloGen, resolveQjsPack } from "./resolve.js";
import type { RunnerFn } from "./runner.js";
import { runCommand } from "./runner.js";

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

function normalizeEdenConfigs(
  eden: EdenGenConfig | EdenGenConfig[] | undefined,
): EdenGenConfig[] {
  if (!eden) return [];
  return Array.isArray(eden) ? eden : [eden];
}

function runSingleGen(
  gen: GenConfig,
  genCwd: string,
  genTool: ToolInvocation | null,
  options: RunOptions,
  runner: RunnerFn,
): void {
  const check = options.check === true;

  if (gen.migrations && genTool) {
    const args = [
      ...genTool.prefixArgs,
      "migrate",
      "embed",
      "--dir",
      resolve(genCwd, gen.migrations.dir),
      "-o",
      resolve(genCwd, gen.migrations.out),
    ];
    if (gen.migrations.fnName) {
      args.push("--fn-name", gen.migrations.fnName);
    }
    if (gen.migrations.migrateAlias) {
      args.push("--migrate-alias", gen.migrations.migrateAlias);
    }
    if (check) {
      args.push("--check");
    }
    runner({ command: genTool.command, args, cwd: genCwd, env: options.env });
  }

  if (gen.schemas && genTool) {
    for (const schema of gen.schemas) {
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

  const edenList = normalizeEdenConfigs(gen.eden);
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

function selectNamedApp(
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
      Boolean(gen.migrations) ||
      Boolean(gen.schemas && gen.schemas.length > 0) ||
      normalizeEdenConfigs(gen.eden).length > 0,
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
