import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

export type PackageManager = "pnpm" | "bun" | "npm";

export interface MigrationsGenConfig {
  dir: string;
  out: string;
  fnName?: string;
  migrateAlias?: string;
}

export interface SchemaGenConfig {
  input: string;
  output: string;
}

export interface EdenGenConfig {
  from: string;
  out: string;
  target?: "ts" | "mbt";
  withRuntime?: boolean;
}

export interface GenConfig {
  migrations?: MigrationsGenConfig;
  schemas?: SchemaGenConfig[];
  openapiTestPkg?: string;
  openapiTestTarget?: string;
  eden?: EdenGenConfig;
}

export interface QjsPackConfig {
  serverDir: string;
  clientDir?: string;
  outDir: string;
  entry?: string;
  cPrefix?: string;
}

export interface TargetBuildConfig {
  pkg: string;
  release?: boolean;
  denyWarn?: boolean;
  skipFrontend?: boolean;
}

export interface NativeBuildConfig extends TargetBuildConfig {
  qjsPack?: QjsPackConfig;
}

export interface BuildConfig {
  native?: NativeBuildConfig;
  js?: TargetBuildConfig;
  cf?: TargetBuildConfig;
}

export interface CialloConfig {
  cialloRoot?: string;
  cialloGenVersion?: string;
  frontendDir?: string;
  frontendPackageManager?: PackageManager;
  frontendBuildScript?: string;
  gen?: GenConfig;
  build?: BuildConfig;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function assertString(
  obj: Record<string, unknown>,
  key: string,
  path: string,
): string {
  const v = obj[key];
  if (typeof v !== "string" || v.trim().length === 0) {
    throw new Error(`Invalid ciallo config: '${path}.${key}' must be a non-empty string`);
  }
  return v;
}

function assertOptionalString(
  obj: Record<string, unknown>,
  key: string,
  path: string,
): string | undefined {
  const v = obj[key];
  if (v === undefined) return undefined;
  if (typeof v !== "string" || v.trim().length === 0) {
    throw new Error(
      `Invalid ciallo config: '${path}.${key}' must be a non-empty string`,
    );
  }
  return v;
}

function assertOptionalBoolean(
  obj: Record<string, unknown>,
  key: string,
  path: string,
): boolean | undefined {
  const v = obj[key];
  if (v === undefined) return undefined;
  if (typeof v !== "boolean") {
    throw new Error(`Invalid ciallo config: '${path}.${key}' must be a boolean`);
  }
  return v;
}

export function parseConfig(raw: unknown): CialloConfig {
  if (!isRecord(raw)) {
    throw new Error("Invalid ciallo config: root must be a JSON object");
  }
  const cfg: CialloConfig = {};
  cfg.cialloRoot = assertOptionalString(raw, "cialloRoot", "config");
  cfg.cialloGenVersion = assertOptionalString(raw, "cialloGenVersion", "config");
  cfg.frontendDir = assertOptionalString(raw, "frontendDir", "config");
  cfg.frontendBuildScript = assertOptionalString(
    raw,
    "frontendBuildScript",
    "config",
  );
  const pm = assertOptionalString(raw, "frontendPackageManager", "config");
  if (pm !== undefined) {
    if (pm !== "pnpm" && pm !== "bun" && pm !== "npm") {
      throw new Error(
        "Invalid ciallo config: 'config.frontendPackageManager' must be 'pnpm', 'bun', or 'npm'",
      );
    }
    cfg.frontendPackageManager = pm;
  }

  if (raw["gen"] !== undefined) {
    if (!isRecord(raw["gen"])) {
      throw new Error("Invalid ciallo config: 'gen' must be an object");
    }
    const g = raw["gen"];
    const gen: GenConfig = {};
    if (g["migrations"] !== undefined) {
      if (!isRecord(g["migrations"])) {
        throw new Error("Invalid ciallo config: 'gen.migrations' must be an object");
      }
      const m = g["migrations"];
      gen.migrations = {
        dir: assertString(m, "dir", "gen.migrations"),
        out: assertString(m, "out", "gen.migrations"),
        fnName: assertOptionalString(m, "fnName", "gen.migrations"),
        migrateAlias: assertOptionalString(m, "migrateAlias", "gen.migrations"),
      };
    }
    if (g["schemas"] !== undefined) {
      if (!Array.isArray(g["schemas"])) {
        throw new Error("Invalid ciallo config: 'gen.schemas' must be an array");
      }
      gen.schemas = g["schemas"].map((item, idx) => {
        if (!isRecord(item)) {
          throw new Error(
            `Invalid ciallo config: 'gen.schemas[${idx}]' must be an object`,
          );
        }
        return {
          input: assertString(item, "input", `gen.schemas[${idx}]`),
          output: assertString(item, "output", `gen.schemas[${idx}]`),
        };
      });
    }
    gen.openapiTestPkg = assertOptionalString(g, "openapiTestPkg", "gen");
    gen.openapiTestTarget = assertOptionalString(g, "openapiTestTarget", "gen");
    if (g["eden"] !== undefined) {
      if (!isRecord(g["eden"])) {
        throw new Error("Invalid ciallo config: 'gen.eden' must be an object");
      }
      const e = g["eden"];
      const targetRaw = assertOptionalString(e, "target", "gen.eden");
      if (targetRaw !== undefined && targetRaw !== "ts" && targetRaw !== "mbt") {
        throw new Error(
          "Invalid ciallo config: 'gen.eden.target' must be 'ts' or 'mbt'",
        );
      }
      const withRuntime = assertOptionalBoolean(e, "withRuntime", "gen.eden");
      if (targetRaw === "mbt" && withRuntime === true) {
        throw new Error(
          "Invalid ciallo config: 'gen.eden.withRuntime' is only supported when 'gen.eden.target' is 'ts'",
        );
      }
      gen.eden = {
        from: assertString(e, "from", "gen.eden"),
        out: assertString(e, "out", "gen.eden"),
        target: targetRaw,
        withRuntime,
      };
    }
    cfg.gen = gen;
  }

  if (raw["build"] !== undefined) {
    if (!isRecord(raw["build"])) {
      throw new Error("Invalid ciallo config: 'build' must be an object");
    }
    const b = raw["build"];
    const build: BuildConfig = {};
    const parseTarget = (
      obj: unknown,
      name: string,
    ): TargetBuildConfig => {
      if (!isRecord(obj)) {
        throw new Error(`Invalid ciallo config: 'build.${name}' must be an object`);
      }
      return {
        pkg: assertString(obj, "pkg", `build.${name}`),
        release: assertOptionalBoolean(obj, "release", `build.${name}`),
        denyWarn: assertOptionalBoolean(obj, "denyWarn", `build.${name}`),
        skipFrontend: assertOptionalBoolean(obj, "skipFrontend", `build.${name}`),
      };
    };
    if (b["native"] !== undefined) {
      const base = parseTarget(b["native"], "native");
      const nativeRaw = b["native"] as Record<string, unknown>;
      const nativeCfg: NativeBuildConfig = { ...base };
      if (nativeRaw["qjsPack"] !== undefined) {
        if (!isRecord(nativeRaw["qjsPack"])) {
          throw new Error(
            "Invalid ciallo config: 'build.native.qjsPack' must be an object",
          );
        }
        const q = nativeRaw["qjsPack"];
        nativeCfg.qjsPack = {
          serverDir: assertString(q, "serverDir", "build.native.qjsPack"),
          clientDir: assertOptionalString(q, "clientDir", "build.native.qjsPack"),
          outDir: assertString(q, "outDir", "build.native.qjsPack"),
          entry: assertOptionalString(q, "entry", "build.native.qjsPack"),
          cPrefix: assertOptionalString(q, "cPrefix", "build.native.qjsPack"),
        };
      }
      build.native = nativeCfg;
    }
    if (b["js"] !== undefined) {
      build.js = parseTarget(b["js"], "js");
    }
    if (b["cf"] !== undefined) {
      build.cf = parseTarget(b["cf"], "cf");
    }
    cfg.build = build;
  }

  return cfg;
}

export function loadConfig(cwd: string, configPath?: string): CialloConfig {
  const fullPath = resolve(cwd, configPath ?? "ciallo.config.json");
  if (!existsSync(fullPath)) {
    throw new Error(`Ciallo config file not found: ${fullPath}`);
  }
  const text = readFileSync(fullPath, "utf8");
  let parsed: unknown;
  try {
    parsed = JSON.parse(text);
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    throw new Error(`Failed to parse ${fullPath}: ${msg}`);
  }
  return parseConfig(parsed);
}

/**
 * Auto-detects frontend package manager from lockfiles in `frontendDir` (falling back to `rootDir`).
 */
export function detectPackageManager(
  frontendDir: string,
  rootDir?: string,
): PackageManager {
  const dirs = rootDir && rootDir !== frontendDir ? [frontendDir, rootDir] : [frontendDir];
  for (const dir of dirs) {
    if (existsSync(resolve(dir, "pnpm-lock.yaml"))) return "pnpm";
    if (
      existsSync(resolve(dir, "bun.lock")) ||
      existsSync(resolve(dir, "bun.lockb"))
    ) {
      return "bun";
    }
    if (existsSync(resolve(dir, "package-lock.json"))) return "npm";
  }
  return "pnpm";
}
