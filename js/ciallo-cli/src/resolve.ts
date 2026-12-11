import { existsSync, statSync } from "node:fs";
import { resolve } from "node:path";
import type { RunnerFn } from "./runner.js";
import { runCommand } from "./runner.js";

export type ToolSource = "env" | "workspace" | "moonx" | "path";

export interface ToolInvocation {
  command: string;
  prefixArgs: string[];
  source: ToolSource;
}

export interface ResolveToolOptions {
  cwd: string;
  cialloRoot?: string;
  cialloGenWasm?: string;
  cialloGenVersion?: string;
  qjsPackBin?: string;
  autoBuild?: boolean;
  platform?: NodeJS.Platform;
  env?: NodeJS.ProcessEnv;
  runner?: RunnerFn;
}

const GEN_WASM_REL_RELEASE =
  "_build/wasm/release/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm";
const GEN_WASM_REL_DEBUG =
  "_build/wasm/debug/build/unmbt/ciallo-gen/cmd/ciallo-gen/ciallo-gen.wasm";

const QJS_PACK_REL_DIR_RELEASE =
  "_build/native/release/build/unmbt/ciallo-ssr-qjs/cmd/ciallo-qjs-pack";
const QJS_PACK_REL_DIR_DEBUG =
  "_build/native/debug/build/unmbt/ciallo-ssr-qjs/cmd/ciallo-qjs-pack";

function isCialloWorkspaceDir(dir: string): boolean {
  if (!existsSync(dir)) return false;
  try {
    if (!statSync(dir).isDirectory()) return false;
  } catch {
    return false;
  }
  return (
    existsSync(resolve(dir, "packages/gen/cmd/ciallo-gen")) ||
    existsSync(resolve(dir, "packages/ssr-qjs/cmd/ciallo-qjs-pack")) ||
    existsSync(resolve(dir, "_build"))
  );
}

function pickNewestExisting(candidates: readonly string[]): string | null {
  let best: string | null = null;
  let bestMtime = -1;
  for (const candidate of candidates) {
    if (!existsSync(candidate)) continue;
    try {
      const mtime = statSync(candidate).mtimeMs;
      if (best === null || mtime > bestMtime) {
        best = candidate;
        bestMtime = mtime;
      }
    } catch {
      if (best === null) {
        best = candidate;
      }
    }
  }
  return best;
}

/**
 * Discovers a local `unmbt/ciallo` workspace root from explicit option,
 * `CIALLO_ROOT` env var, or conventional sibling directory `../ciallo`.
 */
export function findCialloRoot(
  cwd: string,
  explicitRoot?: string,
  env: NodeJS.ProcessEnv = process.env,
): string | null {
  if (explicitRoot && explicitRoot.trim().length > 0) {
    const abs = resolve(cwd, explicitRoot);
    if (!isCialloWorkspaceDir(abs)) {
      throw new Error(
        `Configured cialloRoot is not a valid ciallo workspace directory: ${abs}`,
      );
    }
    return abs;
  }
  const envRoot = env["CIALLO_ROOT"];
  if (envRoot && envRoot.trim().length > 0) {
    const abs = resolve(cwd, envRoot);
    if (!isCialloWorkspaceDir(abs)) {
      throw new Error(
        `CIALLO_ROOT is not a valid ciallo workspace directory: ${abs}`,
      );
    }
    return abs;
  }
  const sibling = resolve(cwd, "../ciallo");
  if (
    existsSync(resolve(sibling, "packages/gen/cmd/ciallo-gen")) ||
    existsSync(resolve(sibling, "packages/ssr-qjs/cmd/ciallo-qjs-pack"))
  ) {
    return sibling;
  }
  return null;
}

/**
 * Resolves how to invoke `ciallo-gen`:
 * 1. Explicit `cialloGenWasm` or `CIALLO_GEN_WASM` -> `moonrun <wasm>`
 * 2. Local `cialloRoot` (newest of release/debug `ciallo-gen.wasm`, auto-building when source exists)
 * 3. Published `moonx unmbt/ciallo-gen/cmd/ciallo-gen[@version]` fallback
 */
export function resolveCialloGen(options: ResolveToolOptions): ToolInvocation {
  const env = options.env ?? process.env;
  const runner = options.runner ?? runCommand;
  const explicitWasm = options.cialloGenWasm ?? env["CIALLO_GEN_WASM"];
  if (explicitWasm && explicitWasm.trim().length > 0) {
    const absWasm = resolve(options.cwd, explicitWasm);
    if (!existsSync(absWasm)) {
      throw new Error(`ciallo-gen Wasm binary not found: ${absWasm}`);
    }
    return { command: "moonrun", prefixArgs: [absWasm], source: "env" };
  }

  const root = findCialloRoot(options.cwd, options.cialloRoot, env);
  if (root) {
    const existing = pickNewestExisting([
      resolve(root, GEN_WASM_REL_DEBUG),
      resolve(root, GEN_WASM_REL_RELEASE),
    ]);
    if (existing) {
      return { command: "moonrun", prefixArgs: [existing], source: "workspace" };
    }
    if (
      options.autoBuild !== false &&
      existsSync(resolve(root, "packages/gen/cmd/ciallo-gen"))
    ) {
      runner({
        command: "moon",
        args: ["build", "packages/gen/cmd/ciallo-gen", "--target", "wasm"],
        cwd: root,
        env: options.env,
      });
      const builtDebug = resolve(root, GEN_WASM_REL_DEBUG);
      return { command: "moonrun", prefixArgs: [builtDebug], source: "workspace" };
    }
  }

  const pkgSpec =
    options.cialloGenVersion && options.cialloGenVersion.trim().length > 0
      ? `unmbt/ciallo-gen/cmd/ciallo-gen@${options.cialloGenVersion.trim()}`
      : "unmbt/ciallo-gen/cmd/ciallo-gen";
  return { command: "moonx", prefixArgs: [pkgSpec], source: "moonx" };
}

/**
 * Resolves the native `ciallo-qjs-pack` executable:
 * 1. Explicit `qjsPackBin` or `CIALLO_QJS_PACK`
 * 2. Local `cialloRoot` OS-matching release/debug native build (auto-building release binary if missing)
 * 3. `ciallo-qjs-pack` on `PATH`
 */
export function resolveQjsPack(options: ResolveToolOptions): ToolInvocation {
  const env = options.env ?? process.env;
  const runner = options.runner ?? runCommand;
  const platform = options.platform ?? process.platform;
  const explicitBin = options.qjsPackBin ?? env["CIALLO_QJS_PACK"];
  if (explicitBin && explicitBin.trim().length > 0) {
    const absBin = resolve(options.cwd, explicitBin);
    if (!existsSync(absBin)) {
      throw new Error(`ciallo-qjs-pack binary not found: ${absBin}`);
    }
    return { command: absBin, prefixArgs: [], source: "env" };
  }

  const binName = platform === "win32" ? "ciallo-qjs-pack.exe" : "ciallo-qjs-pack";
  const root = findCialloRoot(options.cwd, options.cialloRoot, env);
  if (root) {
    const existing = pickNewestExisting([
      resolve(root, QJS_PACK_REL_DIR_RELEASE, binName),
      resolve(root, QJS_PACK_REL_DIR_DEBUG, binName),
    ]);
    if (existing) {
      return { command: existing, prefixArgs: [], source: "workspace" };
    }
    if (
      options.autoBuild !== false &&
      existsSync(resolve(root, "packages/ssr-qjs/cmd/ciallo-qjs-pack"))
    ) {
      runner({
        command: "moon",
        args: [
          "build",
          "packages/ssr-qjs/cmd/ciallo-qjs-pack",
          "--target",
          "native",
          "--release",
        ],
        cwd: root,
        env: options.env,
      });
      const expectedBin = resolve(root, QJS_PACK_REL_DIR_RELEASE, binName);
      return { command: expectedBin, prefixArgs: [], source: "workspace" };
    }
  }

  return { command: "ciallo-qjs-pack", prefixArgs: [], source: "path" };
}
