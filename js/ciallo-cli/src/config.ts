import { existsSync, readFileSync } from "node:fs";
import { resolve } from "node:path";

export type PackageManager = "pnpm" | "bun" | "npm";

export interface MigrationsGenConfig {
  dir: string;
  out: string;
  fnName?: string;
  migrateAlias?: string;
}

export interface SchemaGenFileConfig {
  input: string;
  output: string;
}

export interface SchemaGenDiscoveryConfig {
  dir?: string;
  glob?: string;
  outputSuffix?: string;
}

export type SchemaGenConfig = SchemaGenFileConfig | SchemaGenDiscoveryConfig;

export interface OrmGenConfig {
  input: string;
  output: string;
}

export interface WireGenConfig {
  pkgDir: string;
  output: string;
}

export interface EdenGenConfig {
  from: string;
  out: string;
  target?: "ts" | "mbt";
  withRuntime?: boolean;
}

export interface GenConfig {
  migrations?: MigrationsGenConfig | MigrationsGenConfig[];
  schemas?: SchemaGenConfig[];
  orm?: OrmGenConfig | OrmGenConfig[];
  wire?: WireGenConfig | WireGenConfig[];
  openapiTestPkg?: string;
  openapiTestTarget?: string;
  eden?: EdenGenConfig | EdenGenConfig[];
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

export type DevTarget = "native" | "js";

export interface DevConfig {
  target?: DevTarget;
  watch?: string[];
  ignore?: string[];
  debounceMs?: number;
  drainTimeoutMs?: number;
  env?: Record<string, string>;
  args?: string[];
  targetDir?: string;
}

export interface CialloAppConfig {
  cwd?: string;
  frontendDir?: string;
  frontendPackageManager?: PackageManager;
  frontendBuildScript?: string;
  gen?: GenConfig;
  build?: BuildConfig;
  dev?: DevConfig;
}

export interface CialloConfig extends Omit<CialloAppConfig, "cwd"> {
  cialloRoot?: string;
  cialloGenVersion?: string;
  apps?: Record<string, CialloAppConfig>;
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

function assertOptionalNonNegativeInt(
  obj: Record<string, unknown>,
  key: string,
  path: string,
): number | undefined {
  const v = obj[key];
  if (v === undefined) return undefined;
  if (typeof v !== "number" || !Number.isInteger(v) || v < 0) {
    throw new Error(
      `Invalid ciallo config: '${path}.${key}' must be a non-negative integer`,
    );
  }
  return v;
}

function assertOptionalStringArray(
  obj: Record<string, unknown>,
  key: string,
  path: string,
): string[] | undefined {
  const v = obj[key];
  if (v === undefined) return undefined;
  if (!Array.isArray(v)) {
    throw new Error(
      `Invalid ciallo config: '${path}.${key}' must be an array of strings`,
    );
  }
  return v.map((item, idx) => {
    if (typeof item !== "string" || item.trim().length === 0) {
      throw new Error(
        `Invalid ciallo config: '${path}.${key}[${idx}]' must be a non-empty string`,
      );
    }
    return item;
  });
}

function assertOptionalStringRecord(
  obj: Record<string, unknown>,
  key: string,
  path: string,
): Record<string, string> | undefined {
  const v = obj[key];
  if (v === undefined) return undefined;
  if (!isRecord(v)) {
    throw new Error(
      `Invalid ciallo config: '${path}.${key}' must be an object of string values`,
    );
  }
  const out: Record<string, string> = {};
  for (const [k, val] of Object.entries(v)) {
    if (typeof val !== "string") {
      throw new Error(
        `Invalid ciallo config: '${path}.${key}.${k}' must be a string`,
      );
    }
    out[k] = val;
  }
  return out;
}

function parseSingleOrArray<T>(
  raw: unknown,
  path: string,
  parseItem: (item: unknown, itemPath: string) => T,
): T | T[] {
  if (Array.isArray(raw)) {
    if (raw.length === 0) {
      throw new Error(
        `Invalid ciallo config: '${path}' array must not be empty`,
      );
    }
    return raw.map((item, idx) => parseItem(item, `${path}[${idx}]`));
  }
  return parseItem(raw, path);
}

function parseMigrationsEntry(
  raw: unknown,
  path: string,
): MigrationsGenConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  return {
    dir: assertString(raw, "dir", path),
    out: assertString(raw, "out", path),
    fnName: assertOptionalString(raw, "fnName", path),
    migrateAlias: assertOptionalString(raw, "migrateAlias", path),
  };
}

function parseSchemaEntry(raw: unknown, path: string): SchemaGenConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  const hasExplicit = raw["input"] !== undefined || raw["output"] !== undefined;
  const hasDiscovery = raw["dir"] !== undefined || raw["glob"] !== undefined;
  if (hasExplicit && hasDiscovery) {
    throw new Error(
      `Invalid ciallo config: '${path}' cannot mix 'input'/'output' with 'dir'/'glob'`,
    );
  }
  if (hasDiscovery) {
    return {
      dir: assertOptionalString(raw, "dir", path),
      glob: assertOptionalString(raw, "glob", path),
      outputSuffix: assertOptionalString(raw, "outputSuffix", path),
    };
  }
  if (!hasExplicit) {
    throw new Error(
      `Invalid ciallo config: '${path}' must specify either 'input'/'output' or 'dir'/'glob'`,
    );
  }
  return {
    input: assertString(raw, "input", path),
    output: assertString(raw, "output", path),
  };
}

function parseOrmEntry(raw: unknown, path: string): OrmGenConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  return {
    input: assertString(raw, "input", path),
    output: assertString(raw, "output", path),
  };
}

function parseWireEntry(raw: unknown, path: string): WireGenConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  return {
    pkgDir: assertString(raw, "pkgDir", path),
    output: assertString(raw, "output", path),
  };
}

export function isSchemaFileConfig(
  cfg: SchemaGenConfig,
): cfg is SchemaGenFileConfig {
  return "input" in cfg && typeof cfg.input === "string";
}

function parseDevConfig(raw: unknown, path: string): DevConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  const targetRaw = assertOptionalString(raw, "target", path);
  if (targetRaw !== undefined && targetRaw !== "native" && targetRaw !== "js") {
    throw new Error(
      `Invalid ciallo config: '${path}.target' must be 'native' or 'js'`,
    );
  }
  return {
    target: targetRaw,
    watch: assertOptionalStringArray(raw, "watch", path),
    ignore: assertOptionalStringArray(raw, "ignore", path),
    debounceMs: assertOptionalNonNegativeInt(raw, "debounceMs", path),
    drainTimeoutMs: assertOptionalNonNegativeInt(raw, "drainTimeoutMs", path),
    env: assertOptionalStringRecord(raw, "env", path),
    args: assertOptionalStringArray(raw, "args", path),
    targetDir: assertOptionalString(raw, "targetDir", path),
  };
}

function parseEdenEntry(raw: unknown, path: string): EdenGenConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  const targetRaw = assertOptionalString(raw, "target", path);
  if (targetRaw !== undefined && targetRaw !== "ts" && targetRaw !== "mbt") {
    throw new Error(
      `Invalid ciallo config: '${path}.target' must be 'ts' or 'mbt'`,
    );
  }
  const withRuntime = assertOptionalBoolean(raw, "withRuntime", path);
  if (targetRaw === "mbt" && withRuntime === true) {
    throw new Error(
      `Invalid ciallo config: '${path}.withRuntime' is only supported when '${path}.target' is 'ts'`,
    );
  }
  return {
    from: assertString(raw, "from", path),
    out: assertString(raw, "out", path),
    target: targetRaw,
    withRuntime,
  };
}

function parseGenConfig(raw: unknown, path: string): GenConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  const gen: GenConfig = {};
  if (raw["migrations"] !== undefined) {
    gen.migrations = parseSingleOrArray(
      raw["migrations"],
      `${path}.migrations`,
      parseMigrationsEntry,
    );
  }
  if (raw["schemas"] !== undefined) {
    if (!Array.isArray(raw["schemas"])) {
      throw new Error(
        `Invalid ciallo config: '${path}.schemas' must be an array`,
      );
    }
    gen.schemas = raw["schemas"].map((item, idx) =>
      parseSchemaEntry(item, `${path}.schemas[${idx}]`),
    );
  }
  if (raw["orm"] !== undefined) {
    gen.orm = parseSingleOrArray(raw["orm"], `${path}.orm`, parseOrmEntry);
  }
  if (raw["wire"] !== undefined) {
    gen.wire = parseSingleOrArray(raw["wire"], `${path}.wire`, parseWireEntry);
  }
  gen.openapiTestPkg = assertOptionalString(raw, "openapiTestPkg", path);
  gen.openapiTestTarget = assertOptionalString(raw, "openapiTestTarget", path);
  if (raw["eden"] !== undefined) {
    gen.eden = parseSingleOrArray(raw["eden"], `${path}.eden`, parseEdenEntry);
  }
  return gen;
}

function parseBuildConfig(raw: unknown, path: string): BuildConfig {
  if (!isRecord(raw)) {
    throw new Error(`Invalid ciallo config: '${path}' must be an object`);
  }
  const build: BuildConfig = {};
  const parseTarget = (obj: unknown, name: string): TargetBuildConfig => {
    if (!isRecord(obj)) {
      throw new Error(
        `Invalid ciallo config: '${path}.${name}' must be an object`,
      );
    }
    return {
      pkg: assertString(obj, "pkg", `${path}.${name}`),
      release: assertOptionalBoolean(obj, "release", `${path}.${name}`),
      denyWarn: assertOptionalBoolean(obj, "denyWarn", `${path}.${name}`),
      skipFrontend: assertOptionalBoolean(
        obj,
        "skipFrontend",
        `${path}.${name}`,
      ),
    };
  };
  if (raw["native"] !== undefined) {
    const base = parseTarget(raw["native"], "native");
    const nativeRaw = raw["native"] as Record<string, unknown>;
    const nativeCfg: NativeBuildConfig = { ...base };
    if (nativeRaw["qjsPack"] !== undefined) {
      if (!isRecord(nativeRaw["qjsPack"])) {
        throw new Error(
          `Invalid ciallo config: '${path}.native.qjsPack' must be an object`,
        );
      }
      const q = nativeRaw["qjsPack"];
      nativeCfg.qjsPack = {
        serverDir: assertString(q, "serverDir", `${path}.native.qjsPack`),
        clientDir: assertOptionalString(
          q,
          "clientDir",
          `${path}.native.qjsPack`,
        ),
        outDir: assertString(q, "outDir", `${path}.native.qjsPack`),
        entry: assertOptionalString(q, "entry", `${path}.native.qjsPack`),
        cPrefix: assertOptionalString(q, "cPrefix", `${path}.native.qjsPack`),
      };
    }
    build.native = nativeCfg;
  }
  if (raw["js"] !== undefined) {
    build.js = parseTarget(raw["js"], "js");
  }
  if (raw["cf"] !== undefined) {
    build.cf = parseTarget(raw["cf"], "cf");
  }
  return build;
}

function parsePackageManager(
  obj: Record<string, unknown>,
  path: string,
): PackageManager | undefined {
  const pm = assertOptionalString(obj, "frontendPackageManager", path);
  if (pm !== undefined) {
    if (pm !== "pnpm" && pm !== "bun" && pm !== "npm") {
      throw new Error(
        `Invalid ciallo config: '${path}.frontendPackageManager' must be 'pnpm', 'bun', or 'npm'`,
      );
    }
    return pm;
  }
  return undefined;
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
  cfg.frontendPackageManager = parsePackageManager(raw, "config");

  if (raw["gen"] !== undefined) {
    cfg.gen = parseGenConfig(raw["gen"], "gen");
  }

  if (raw["build"] !== undefined) {
    cfg.build = parseBuildConfig(raw["build"], "build");
  }

  if (raw["dev"] !== undefined) {
    cfg.dev = parseDevConfig(raw["dev"], "dev");
  }

  if (raw["apps"] !== undefined) {
    if (!isRecord(raw["apps"])) {
      throw new Error("Invalid ciallo config: 'apps' must be an object");
    }
    const apps: Record<string, CialloAppConfig> = Object.create(null);
    for (const [appName, appRaw] of Object.entries(raw["apps"])) {
      if (
        appName.trim().length === 0 ||
        appName === "__proto__" ||
        appName === "prototype" ||
        appName === "constructor"
      ) {
        throw new Error(
          `Invalid ciallo config: invalid app name '${appName}' in 'apps'`,
        );
      }
      if (!isRecord(appRaw)) {
        throw new Error(
          `Invalid ciallo config: 'apps.${appName}' must be an object`,
        );
      }
      const appPath = `apps.${appName}`;
      const appCfg: CialloAppConfig = {};
      appCfg.cwd = assertOptionalString(appRaw, "cwd", appPath);
      appCfg.frontendDir = assertOptionalString(appRaw, "frontendDir", appPath);
      appCfg.frontendBuildScript = assertOptionalString(
        appRaw,
        "frontendBuildScript",
        appPath,
      );
      appCfg.frontendPackageManager = parsePackageManager(appRaw, appPath);
      if (appRaw["gen"] !== undefined) {
        appCfg.gen = parseGenConfig(appRaw["gen"], `${appPath}.gen`);
      }
      if (appRaw["build"] !== undefined) {
        appCfg.build = parseBuildConfig(appRaw["build"], `${appPath}.build`);
      }
      if (appRaw["dev"] !== undefined) {
        appCfg.dev = parseDevConfig(appRaw["dev"], `${appPath}.dev`);
      }
      apps[appName] = appCfg;
    }
    cfg.apps = apps;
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
