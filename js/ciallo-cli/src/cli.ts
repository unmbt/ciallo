#!/usr/bin/env node
import { realpathSync } from "node:fs";
import { createRequire } from "node:module";
import { fileURLToPath, pathToFileURL } from "node:url";
import { loadConfig } from "./config.js";
import type { BuildTarget, RunOptions } from "./commands.js";
import { runBuild, runGen } from "./commands.js";

export type ParsedCliArgs =
  | { kind: "help" }
  | { kind: "version" }
  | {
      kind: "gen";
      check: boolean;
      app?: string;
      configPath?: string;
      cialloRoot?: string;
      cialloGenWasm?: string;
    }
  | {
      kind: "build";
      target: BuildTarget;
      check: boolean;
      skipFrontend: boolean;
      app?: string;
      configPath?: string;
      cialloRoot?: string;
      qjsPackBin?: string;
    };

const require = createRequire(import.meta.url);
const pkgJson = require("../package.json") as { version?: string };
export const CLI_VERSION: string =
  typeof pkgJson.version === "string" && pkgJson.version.length > 0
    ? pkgJson.version
    : "0.0.0";

export const HELP_TEXT = `Usage:
  ciallo gen [--app <name>] [--check] [--config <path>] [--ciallo-root <path>] [--ciallo-gen-wasm <path>]
  ciallo build <native|js|cf> [--app <name>] [--check] [--skip-frontend] [--config <path>] [--ciallo-root <path>] [--qjs-pack-bin <path>]
  ciallo --help | --version
`;

function splitFlagArg(arg: string): { flag: string; inlineValue?: string } {
  if (arg.startsWith("--")) {
    const eqIdx = arg.indexOf("=");
    if (eqIdx > 2) {
      return {
        flag: arg.slice(0, eqIdx),
        inlineValue: arg.slice(eqIdx + 1),
      };
    }
  }
  return { flag: arg };
}

function consumeFlagValue(
  argv: readonly string[],
  i: number,
  flag: string,
  inlineValue: string | undefined,
): { value: string; nextIndex: number } {
  if (inlineValue !== undefined) {
    if (inlineValue.trim().length === 0) {
      throw new Error(`Missing value for flag ${flag}`);
    }
    return { value: inlineValue, nextIndex: i };
  }
  const val = argv[i + 1];
  if (!val || val.startsWith("-")) {
    throw new Error(`Missing value for flag ${flag}`);
  }
  return { value: val, nextIndex: i + 1 };
}

export function parseCliArgs(argv: readonly string[]): ParsedCliArgs {
  if (argv.length === 0) {
    return { kind: "help" };
  }
  const first = argv[0];
  if (first === "-h" || first === "--help" || first === "help") {
    return { kind: "help" };
  }
  if (first === "-v" || first === "--version") {
    return { kind: "version" };
  }
  if (first === "gen") {
    let check = false;
    let app: string | undefined;
    let configPath: string | undefined;
    let cialloRoot: string | undefined;
    let cialloGenWasm: string | undefined;
    for (let i = 1; i < argv.length; i++) {
      const rawArg = argv[i]!;
      const { flag, inlineValue } = splitFlagArg(rawArg);
      if (flag === "--check" && inlineValue === undefined) {
        check = true;
      } else if (flag === "--app") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        app = res.value;
        i = res.nextIndex;
      } else if (flag === "--config" || flag === "-c") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        configPath = res.value;
        i = res.nextIndex;
      } else if (flag === "--ciallo-root") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        cialloRoot = res.value;
        i = res.nextIndex;
      } else if (flag === "--ciallo-gen-wasm") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        cialloGenWasm = res.value;
        i = res.nextIndex;
      } else if ((flag === "-h" || flag === "--help") && inlineValue === undefined) {
        return { kind: "help" };
      } else {
        throw new Error(`Unknown flag for 'ciallo gen': ${rawArg}`);
      }
    }
    return {
      kind: "gen",
      check,
      ...(app !== undefined ? { app } : {}),
      configPath,
      cialloRoot,
      cialloGenWasm,
    };
  }
  if (first === "build") {
    let target: BuildTarget | undefined;
    let check = false;
    let skipFrontend = false;
    let app: string | undefined;
    let configPath: string | undefined;
    let cialloRoot: string | undefined;
    let qjsPackBin: string | undefined;
    for (let i = 1; i < argv.length; i++) {
      const rawArg = argv[i]!;
      if (!rawArg.startsWith("-")) {
        if (target !== undefined) {
          throw new Error(`Unexpected extra positional argument for 'ciallo build': ${rawArg}`);
        }
        if (rawArg !== "native" && rawArg !== "js" && rawArg !== "cf") {
          throw new Error(
            `Invalid build target '${rawArg}'. Expected one of: native, js, cf`,
          );
        }
        target = rawArg;
        continue;
      }
      const { flag, inlineValue } = splitFlagArg(rawArg);
      if (flag === "--check" && inlineValue === undefined) {
        check = true;
      } else if (flag === "--skip-frontend" && inlineValue === undefined) {
        skipFrontend = true;
      } else if (flag === "--app") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        app = res.value;
        i = res.nextIndex;
      } else if (flag === "--config" || flag === "-c") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        configPath = res.value;
        i = res.nextIndex;
      } else if (flag === "--ciallo-root") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        cialloRoot = res.value;
        i = res.nextIndex;
      } else if (flag === "--qjs-pack-bin") {
        const res = consumeFlagValue(argv, i, flag, inlineValue);
        qjsPackBin = res.value;
        i = res.nextIndex;
      } else if ((flag === "-h" || flag === "--help") && inlineValue === undefined) {
        return { kind: "help" };
      } else {
        throw new Error(`Unknown flag for 'ciallo build': ${rawArg}`);
      }
    }
    if (target === undefined) {
      throw new Error(
        "Invalid build target ''. Expected one of: native, js, cf",
      );
    }
    return {
      kind: "build",
      target,
      check,
      skipFrontend,
      ...(app !== undefined ? { app } : {}),
      configPath,
      cialloRoot,
      qjsPackBin,
    };
  }
  throw new Error(`Unknown command '${first}'. Run 'ciallo --help' for usage.`);
}

export function runCli(
  argv: readonly string[],
  opts: Partial<RunOptions> = {},
): void {
  const parsed = parseCliArgs(argv);
  if (parsed.kind === "help") {
    console.log(HELP_TEXT);
    return;
  }
  if (parsed.kind === "version") {
    console.log(CLI_VERSION);
    return;
  }
  const cwd = opts.cwd ?? process.cwd();
  const config = loadConfig(cwd, parsed.configPath);
  if (parsed.kind === "gen") {
    runGen(config, {
      ...opts,
      cwd,
      app: parsed.app ?? opts.app,
      check: parsed.check || opts.check === true,
      cialloRoot: parsed.cialloRoot ?? opts.cialloRoot,
      cialloGenWasm: parsed.cialloGenWasm ?? opts.cialloGenWasm,
    });
    return;
  }
  runBuild(parsed.target, config, {
    ...opts,
    cwd,
    app: parsed.app ?? opts.app,
    check: parsed.check || opts.check === true,
    skipFrontend: parsed.skipFrontend || opts.skipFrontend === true,
    cialloRoot: parsed.cialloRoot ?? opts.cialloRoot,
    qjsPackBin: parsed.qjsPackBin ?? opts.qjsPackBin,
  });
}

function isMainModule(): boolean {
  const entry = process.argv[1];
  if (!entry) return false;
  try {
    return (
      pathToFileURL(realpathSync(entry)).href ===
      pathToFileURL(realpathSync(fileURLToPath(import.meta.url))).href
    );
  } catch {
    return false;
  }
}

if (isMainModule()) {
  try {
    runCli(process.argv.slice(2));
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    console.error(`ciallo: ${message}`);
    process.exit(1);
  }
}
