import { join, resolve } from "node:path";
import type { CialloConfig } from "./config.js";
import { detectPackageManager } from "./config.js";
import { resolveCialloGen, resolveQjsPack } from "./resolve.js";
import type { RunnerFn } from "./runner.js";
import { runCommand } from "./runner.js";

export type BuildTarget = "native" | "js" | "cf";

export interface RunOptions {
  cwd: string;
  check?: boolean;
  skipFrontend?: boolean;
  cialloRoot?: string;
  cialloGenWasm?: string;
  qjsPackBin?: string;
  env?: NodeJS.ProcessEnv;
  platform?: NodeJS.Platform;
  runner?: RunnerFn;
}

/**
 * Executes the fullstack contract generation pipeline:
 * 1. `ciallo-gen migrate embed` (if configured)
 * 2. `ciallo-gen schema` for each configured schema input
 * 3. `moon test <openapiTestPkg>` (if configured)
 * 4. `ciallo-gen eden` (if configured)
 */
export function runGen(config: CialloConfig, options: RunOptions): void {
  const gen = config.gen;
  if (!gen) {
    throw new Error("Missing 'gen' section in ciallo.config.json");
  }
  const runner = options.runner ?? runCommand;
  const check = options.check === true;
  const needsGenTool = Boolean(
    gen.migrations || (gen.schemas && gen.schemas.length > 0) || gen.eden,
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

  if (gen.migrations && genTool) {
    const args = [
      ...genTool.prefixArgs,
      "migrate",
      "embed",
      "--dir",
      resolve(options.cwd, gen.migrations.dir),
      "-o",
      resolve(options.cwd, gen.migrations.out),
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
    runner({ command: genTool.command, args, cwd: options.cwd, env: options.env });
  }

  if (gen.schemas && genTool) {
    for (const schema of gen.schemas) {
      const args = [
        ...genTool.prefixArgs,
        "schema",
        resolve(options.cwd, schema.input),
        "-o",
        resolve(options.cwd, schema.output),
      ];
      if (check) {
        args.push("--check");
      }
      runner({ command: genTool.command, args, cwd: options.cwd, env: options.env });
    }
  }

  if (gen.openapiTestPkg) {
    const testTarget = gen.openapiTestTarget ?? "native";
    runner({
      command: "moon",
      args: [
        "test",
        gen.openapiTestPkg,
        "--target",
        testTarget,
        "--deny-warn",
      ],
      cwd: options.cwd,
      env: options.env,
    });
  }

  if (gen.eden && genTool) {
    const edenTarget = gen.eden.target ?? "ts";
    if (edenTarget === "mbt" && gen.eden.withRuntime === true) {
      throw new Error(
        "Invalid eden config: 'withRuntime: true' is only supported when 'target' is 'ts'",
      );
    }
    const withRuntime =
      gen.eden.withRuntime !== undefined
        ? gen.eden.withRuntime
        : edenTarget === "ts";
    const args = [
      ...genTool.prefixArgs,
      "eden",
      "--from",
      resolve(options.cwd, gen.eden.from),
      "--target",
      edenTarget,
    ];
    if (withRuntime && edenTarget === "ts") {
      args.push("--with-runtime");
    }
    args.push("-o", resolve(options.cwd, gen.eden.out));
    if (check) {
      args.push("--check");
    }
    runner({ command: genTool.command, args, cwd: options.cwd, env: options.env });
  }
}

/**
 * Executes a fullstack target build (`native`, `js`, or `cf`):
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
  const buildCfg = config.build;
  if (!buildCfg) {
    throw new Error("Missing 'build' section in ciallo.config.json");
  }
  const targetCfg = buildCfg[target];
  if (!targetCfg) {
    throw new Error(`Missing 'build.${target}' section in ciallo.config.json`);
  }
  const runner = options.runner ?? runCommand;
  const check = options.check === true;
  const skipFrontend =
    options.skipFrontend === true || targetCfg.skipFrontend === true;

  if (!skipFrontend) {
    const frontendDir = resolve(options.cwd, config.frontendDir ?? "frontend");
    const pm =
      config.frontendPackageManager ??
      detectPackageManager(frontendDir, options.cwd);
    const script = config.frontendBuildScript ?? "build";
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
    const absServerDir = resolve(options.cwd, q.serverDir);
    const absOutDir = resolve(options.cwd, q.outDir);
    const args: string[] = [...packTool.prefixArgs];
    if (q.clientDir) {
      // Combined mode: server ESM + client static assets
      args.push(
        "--server-dir",
        absServerDir,
        "--client-dir",
        resolve(options.cwd, q.clientDir),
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
    runner({ command: packTool.command, args, cwd: options.cwd, env: options.env });
  }

  const moonTarget = target === "native" ? "native" : "js";
  const moonArgs = ["build", targetCfg.pkg, "--target", moonTarget];
  if (targetCfg.release !== false) {
    moonArgs.push("--release");
  }
  if (targetCfg.denyWarn !== false) {
    moonArgs.push("--deny-warn");
  }
  runner({ command: "moon", args: moonArgs, cwd: options.cwd, env: options.env });
}
