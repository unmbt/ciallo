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

export interface CialloAppConfig {
  cwd?: string;
  frontendDir?: string;
  frontendPackageManager?: PackageManager;
  frontendBuildScript?: string;
  gen?: GenConfig;
  build?: BuildConfig;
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
    if (!isRecord(raw["migrations"])) {
      throw new Error(
        `Invalid ciallo config: '${path}.migrations' must be an object`,
      );
    }
    const m = raw["migrations"];
    gen.migrations = {
      dir: assertString(m, "dir", `${path}.migrations`),
      out: assertString(m, "out", `${path}.migrations`),
      fnName: assertOptionalString(m, "fnName", `${path}.migrations`),
      migrateAlias: assertOptionalString(
        m,
        "migrateAlias",
        `${path}.migrations`,
      ),
    };
  }
  if (raw["schemas"] !== undefined) {
    if (!Array.isArray(raw["schemas"])) {
      throw new Error(
        `Invalid ciallo config: '${path}.schemas' must be an array`,
      );
    }
    gen.schemas = raw["schemas"].map((item, idx) => {
      if (!isRecord(item)) {
        throw new Error(
          `Invalid ciallo config: '${path}.schemas[${idx}]' must be an object`,
        );
      }
      return {
        input: assertString(item, "input", `${path}.schemas[${idx}]`),
        output: assertString(item, "output", `${path}.schemas[${idx}]`),
      };
    });
  }
  gen.openapiTestPkg = assertOptionalString(raw, "openapiTestPkg", path);
  gen.openapiTestTarget = assertOptionalString(raw, "openapiTestTarget", path);
  if (raw["eden"] !== undefined) {
    if (Array.isArray(raw["eden"])) {
      if (raw["eden"].length === 0) {
        throw new Error(
          `Invalid ciallo config: '${path}.eden' array must not be empty`,
        );
      }
      gen.eden = raw["eden"].map((item, idx) =>
        parseEdenEntry(item, `${path}.eden[${idx}]`),
      );
    } else {
      gen.eden = parseEdenEntry(raw["eden"], `${path}.eden`);
    }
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
