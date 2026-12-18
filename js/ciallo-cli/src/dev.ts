import type { FSWatcher } from "node:fs";
import {
  copyFileSync,
  existsSync,
  mkdirSync,
  readFileSync,
  statSync,
  unlinkSync,
  watch,
} from "node:fs";
import { basename, dirname, extname, isAbsolute, join, relative, resolve } from "node:path";
import type {
  CialloConfig,
  DevConfig,
  DevTarget,
  GenConfig,
  MigrationsGenConfig,
  OrmGenConfig,
  SchemaGenConfig,
  SchemaGenFileConfig,
  WireGenConfig,
} from "./config.js";
import { isSchemaFileConfig } from "./config.js";
import type { RunOptions } from "./commands.js";
import {
  expandSchemaConfigs,
  isExcludedSchemaFile,
  normalizeArray,
  selectNamedApp,
} from "./commands.js";
import {
  globToRegExp,
  isDefaultIgnoredDirName,
  normalizeSlashes,
  splitGlobPrefix,
} from "./glob.js";
import type { ToolInvocation } from "./resolve.js";
import { resolveCialloGen } from "./resolve.js";
import type { ManagedCommandSpec, ManagedProcess } from "./runner.js";
import { spawnManaged } from "./runner.js";

export type WatchFn = (
  dir: string,
  options: { recursive: boolean },
  listener: (eventType: string, filename: string | null) => void,
) => Pick<FSWatcher, "close" | "on">;

export type SpawnManagedFn = (spec: ManagedCommandSpec) => ManagedProcess;

export interface DevOptions
  extends Omit<RunOptions, "check" | "skipFrontend" | "qjsPackBin"> {
  target?: DevTarget;
  noGen?: boolean;
  openapi?: boolean;
  debounceMs?: number;
  clear?: boolean;
  signal?: AbortSignal;
  stdin?: NodeJS.ReadableStream & { isTTY?: boolean; setRawMode?: (mode: boolean) => void; resume?: () => void; pause?: () => void };
  stdout?: NodeJS.WritableStream;
  stderr?: NodeJS.WritableStream;
  watchFn?: WatchFn;
  spawnFn?: SpawnManagedFn;
}

export interface SchemaMatchRule {
  searchRoot: string;
  matcher: RegExp;
  outputSuffix: string;
}

export interface ResolvedGenScope {
  cwd: string;
  gen: GenConfig;
  migrations: Array<{ config: MigrationsGenConfig; absDir: string; absOut: string }>;
  explicitSchemas: Map<string, SchemaGenFileConfig>;
  discoveryRules: SchemaMatchRule[];
  orm: Array<{ config: OrmGenConfig; absInput: string; isFile: boolean }>;
  wire: Array<{ config: WireGenConfig; absPkgDir: string }>;
}

export interface AppDevContext {
  name: string;
  cwd: string;
  rootCwd: string;
  pkg: string;
  target: DevTarget;
  targetDir: string;
  debounceMs: number;
  drainTimeoutMs: number;
  noGen: boolean;
  openapi: boolean;
  clear: boolean;
  dev: DevConfig;
  genScopes: ResolvedGenScope[];
  generatedOutputs: Set<string>;
  extraIgnore: RegExp[];
  platform: NodeJS.Platform;
}

export type ClassifiedChange =
  | { kind: "ignore" }
  | { kind: "env"; path: string }
  | { kind: "code"; path: string }
  | { kind: "schema"; path: string; scopeCwd: string; input: string; output: string }
  | { kind: "migration"; path: string; scopeCwd: string; config: MigrationsGenConfig }
  | { kind: "orm"; path: string; scopeCwd: string; config: OrmGenConfig }
  | { kind: "wire"; path: string; scopeCwd: string; config: WireGenConfig };

export interface DevBatch {
  restartOnly: boolean;
  build: boolean;
  fullGen: boolean;
  openapi: boolean;
  schemas: Map<string, { scopeCwd: string; input: string; output: string }>;
  migrations: Map<string, { scopeCwd: string; config: MigrationsGenConfig }>;
  orm: Map<string, { scopeCwd: string; config: OrmGenConfig }>;
  wire: Map<string, { scopeCwd: string; config: WireGenConfig }>;
  reasons: Set<string>;
}

export function createEmptyBatch(): DevBatch {
  return {
    restartOnly: false,
    build: false,
    fullGen: false,
    openapi: false,
    schemas: new Map(),
    migrations: new Map(),
    orm: new Map(),
    wire: new Map(),
    reasons: new Set(),
  };
}

export function pathKey(absPath: string, platform: NodeJS.Platform = process.platform): string {
  const norm = normalizeSlashes(resolve(absPath)).replace(/\/+$/, "");
  return platform === "win32" ? norm.toLowerCase() : norm;
}

export function isPathInside(
  childPath: string,
  parentDir: string,
  platform: NodeJS.Platform = process.platform,
): boolean {
  const child = pathKey(childPath, platform);
  const parent = pathKey(parentDir, platform);
  if (child === parent) return true;
  return child.startsWith(`${parent}/`);
}

/**
 * Extracts existing directory paths listed in `members = [ ... ]` of `moon.work`.
 */
export function parseMoonWorkMembers(workspaceRoot: string): string[] {
  const workPath = resolve(workspaceRoot, "moon.work");
  if (!existsSync(workPath)) return [];
  let text: string;
  try {
    text = readFileSync(workPath, "utf8");
  } catch {
    return [];
  }
  const stripped = text.replace(/#[^\r\n]*/g, "");
  const match = /\bmembers\s*=\s*\[([\s\S]*?)\]/.exec(stripped);
  if (!match || !match[1]) return [];
  const members: string[] = [];
  const strRe = /"((?:[^"\\]|\\.)*)"/g;
  let m: RegExpExecArray | null;
  while ((m = strRe.exec(match[1])) !== null) {
    const raw = m[1];
    if (!raw) continue;
    const unescaped = raw.replace(/\\"/g, "\"").replace(/\\\\/g, "\\");
    const abs = resolve(workspaceRoot, unescaped);
    if (existsSync(abs)) {
      members.push(abs);
    }
  }
  return members;
}

/**
 * Parses `moon build --output-json` stdout and returns the absolute artifact path
 * for the requested backend (`native` or `js`), preferring an entry matching `pkgHint`.
 */
export function parseMoonBuildArtifact(
  stdout: string,
  target: DevTarget,
  pkgHint?: string,
): string | null {
  const artifacts: Array<{ pkg: string; backend: string; path: string }> = [];
  for (const rawLine of stdout.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line.startsWith("{")) continue;
    let parsed: unknown;
    try {
      parsed = JSON.parse(line);
    } catch {
      continue;
    }
    if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
      continue;
    }
    const obj = parsed as Record<string, unknown>;
    if (obj["$message_type"] !== "artifact") continue;
    const artifactPath = obj["path"];
    if (typeof artifactPath !== "string" || artifactPath.length === 0) continue;
    const backend = typeof obj["target_backend"] === "string" ? obj["target_backend"] : "";
    const pkg = typeof obj["package"] === "string" ? obj["package"] : "";
    artifacts.push({ pkg, backend, path: artifactPath });
  }

  if (artifacts.length === 0) return null;
  const targetMatches = artifacts.filter(
    (a) => a.backend === "" || a.backend === target,
  );
  const pool = targetMatches.length > 0 ? targetMatches : artifacts;
  if (pool.length === 1) return pool[0]!.path;

  if (pkgHint) {
    const normHint = normalizeSlashes(pkgHint).replace(/^\.\//, "").replace(/\/+$/, "");
    const hintParts = normHint.split("/");
    const tail = hintParts.slice(-2).join("/");
    const byPkg = pool.find(
      (a) =>
        normalizeSlashes(a.pkg).endsWith(normHint) ||
        normalizeSlashes(a.pkg).endsWith(tail) ||
        normalizeSlashes(a.path).includes(`/${normHint}/`),
    );
    if (byPkg) return byPkg.path;
  }
  return pool[pool.length - 1]!.path;
}

/**
 * Formats a line of `moon build --output-json` stdout for human display.
 * Returns `null` for `artifact` JSON messages (consumed internally).
 */
export function formatMoonJsonLine(rawLine: string): string | null {
  const trimmed = rawLine.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith("{")) {
    try {
      const obj = JSON.parse(trimmed) as Record<string, unknown>;
      if (obj["$message_type"] === "artifact") return null;
      if (typeof obj["rendered"] === "string") return obj["rendered"].trimEnd();
      if (typeof obj["message"] === "string") {
        const level = typeof obj["level"] === "string" ? `${obj["level"]}: ` : "";
        return `${level}${obj["message"]}`;
      }
    } catch {
      // Not valid JSON; print as-is.
    }
  }
  return rawLine;
}

/**
 * Copies a built native executable into `_build-dev/.run/<app>-<seq><ext>` so Windows
 * never locks the compiler output while the previous server keeps running, then removes
 * the previous shadow executable (best effort).
 */
export function prepareShadowExecutable(
  artifactPath: string,
  runDir: string,
  appName: string,
  seq: number,
  prevShadow?: string,
): string {
  mkdirSync(runDir, { recursive: true });
  const ext = extname(artifactPath);
  const safeName = appName.replace(/[^a-zA-Z0-9_-]/g, "_") || "app";
  const dest = join(runDir, `${safeName}-${seq}${ext}`);
  copyFileSync(artifactPath, dest);
  if (prevShadow && prevShadow !== dest) {
    try {
      if (existsSync(prevShadow)) {
        unlinkSync(prevShadow);
      }
    } catch {
      // Best-effort cleanup; ignore if already gone or briefly locked.
    }
  }
  return dest;
}

function buildGenScope(
  gen: GenConfig,
  scopeCwd: string,
  platform: NodeJS.Platform,
  generatedOutputs: Set<string>,
): ResolvedGenScope {
  const migrations = normalizeArray(gen.migrations).map((m) => {
    const absDir = resolve(scopeCwd, m.dir);
    const absOut = resolve(scopeCwd, m.out);
    generatedOutputs.add(pathKey(absOut, platform));
    return { config: m, absDir, absOut };
  });

  const explicitSchemas = new Map<string, SchemaGenFileConfig>();
  const discoveryRules: SchemaMatchRule[] = [];
  for (const entry of gen.schemas ?? []) {
    if (isSchemaFileConfig(entry)) {
      const absIn = resolve(scopeCwd, entry.input);
      const absOut = resolve(scopeCwd, entry.output);
      explicitSchemas.set(pathKey(absIn, platform), entry);
      generatedOutputs.add(pathKey(absOut, platform));
    } else {
      const outputSuffix = entry.outputSuffix ?? ".schema.gen.mbt";
      if (entry.dir) {
        discoveryRules.push({
          searchRoot: resolve(scopeCwd, entry.dir),
          matcher: globToRegExp(entry.glob ?? "**/*.mbt"),
          outputSuffix,
        });
      } else if (entry.glob) {
        const { base, rest } = splitGlobPrefix(entry.glob);
        discoveryRules.push({
          searchRoot: resolve(scopeCwd, base),
          matcher: globToRegExp(rest),
          outputSuffix,
        });
      }
    }
  }

  const orm = normalizeArray(gen.orm).map((o) => {
    const absInput = resolve(scopeCwd, o.input);
    const absOut = resolve(scopeCwd, o.output);
    generatedOutputs.add(pathKey(absOut, platform));
    return { config: o, absInput, isFile: o.input.endsWith(".mbt") };
  });

  const wire = normalizeArray(gen.wire).map((w) => {
    const absPkgDir = resolve(scopeCwd, w.pkgDir);
    const absOut = resolve(scopeCwd, w.output);
    generatedOutputs.add(pathKey(absOut, platform));
    return { config: w, absPkgDir };
  });

  for (const eden of normalizeArray(gen.eden)) {
    generatedOutputs.add(pathKey(resolve(scopeCwd, eden.from), platform));
    generatedOutputs.add(pathKey(resolve(scopeCwd, eden.out), platform));
  }

  return {
    cwd: scopeCwd,
    gen,
    migrations,
    explicitSchemas,
    discoveryRules,
    orm,
    wire,
  };
}

export function isIgnoredDevPath(
  absPath: string,
  rootCwd: string,
  extraIgnore: readonly RegExp[],
  generatedOutputs: ReadonlySet<string>,
  platform: NodeJS.Platform = process.platform,
): boolean {
  const key = pathKey(absPath, platform);
  if (generatedOutputs.has(key)) return true;

  const norm = normalizeSlashes(resolve(absPath));
  const segments = norm.split("/");
  const fileName = segments[segments.length - 1] ?? "";
  // Check directory segments (excluding the final file segment)
  for (let i = 0; i < segments.length - 1; i++) {
    const seg = segments[i]!;
    if (isDefaultIgnoredDirName(seg)) return true;
  }

  const lower = fileName.toLowerCase();
  if (
    lower.endsWith("_test.mbt") ||
    lower.endsWith("_wbtest.mbt") ||
    lower.endsWith(".mbti") ||
    lower.endsWith(".gen.mbt") ||
    lower.endsWith(".orm_gen.mbt") ||
    lower.endsWith(".wire_gen.mbt") ||
    lower === "openapi.json" ||
    lower.endsWith(".tmp") ||
    lower.endsWith(".swp") ||
    lower.endsWith("~")
  ) {
    return true;
  }

  if (extraIgnore.length > 0) {
    const rel = normalizeSlashes(relative(rootCwd, absPath));
    for (const re of extraIgnore) {
      if (re.test(rel) || re.test(norm) || re.test(fileName)) return true;
    }
  }
  return false;
}

/**
 * Classifies a changed filesystem path into its minimal required dev action,
 * ignoring build artifacts, tests, and generator outputs to prevent restart loops.
 */
export function classifyChange(
  absPath: string,
  ctx: AppDevContext,
): ClassifiedChange {
  const resolved = resolve(absPath);
  if (
    isIgnoredDevPath(
      resolved,
      ctx.cwd,
      ctx.extraIgnore,
      ctx.generatedOutputs,
      ctx.platform,
    )
  ) {
    return { kind: "ignore" };
  }

  const fileName = basename(resolved);
  if (fileName === ".env" || fileName.startsWith(".env.")) {
    return { kind: "env", path: resolved };
  }

  const key = pathKey(resolved, ctx.platform);

  if (!ctx.noGen) {
    for (const scope of ctx.genScopes) {
      if (fileName.endsWith(".sql")) {
        for (const mig of scope.migrations) {
          if (isPathInside(resolved, mig.absDir, ctx.platform)) {
            return {
              kind: "migration",
              path: resolved,
              scopeCwd: scope.cwd,
              config: mig.config,
            };
          }
        }
      }

      if (fileName.endsWith(".mbt")) {
        const explicit = scope.explicitSchemas.get(key);
        if (explicit) {
          return {
            kind: "schema",
            path: resolved,
            scopeCwd: scope.cwd,
            input: explicit.input,
            output: explicit.output,
          };
        }
        if (!isExcludedSchemaFile(fileName)) {
          for (const rule of scope.discoveryRules) {
            if (!isPathInside(resolved, rule.searchRoot, ctx.platform)) continue;
            const rel = normalizeSlashes(relative(rule.searchRoot, resolved));
            if (!rule.matcher.test(rel)) continue;
            let content = "";
            try {
              content = readFileSync(resolved, "utf8");
            } catch {
              // File may have been deleted; let build re-evaluate.
            }
            if (content.includes("#ciallo.schema")) {
              const relFromScope = normalizeSlashes(relative(scope.cwd, resolved));
              const output = `${relFromScope.slice(0, -4)}${rule.outputSuffix}`;
              return {
                kind: "schema",
                path: resolved,
                scopeCwd: scope.cwd,
                input: relFromScope,
                output,
              };
            }
          }
        }

        for (const orm of scope.orm) {
          const hit = orm.isFile
            ? pathKey(orm.absInput, ctx.platform) === key
            : isPathInside(resolved, orm.absInput, ctx.platform);
          if (hit) {
            return { kind: "orm", path: resolved, scopeCwd: scope.cwd, config: orm.config };
          }
        }

        for (const wire of scope.wire) {
          if (isPathInside(resolved, wire.absPkgDir, ctx.platform)) {
            return { kind: "wire", path: resolved, scopeCwd: scope.cwd, config: wire.config };
          }
        }
      }
    }
  }

  if (
    fileName.endsWith(".mbt") ||
    fileName === "moon.pkg" ||
    fileName === "moon.mod" ||
    fileName === "moon.work"
  ) {
    return { kind: "code", path: resolved };
  }

  return { kind: "ignore" };
}

export function mergeChangeIntoBatch(
  batch: DevBatch,
  change: ClassifiedChange,
  rootCwd: string,
  openapiEnabled: boolean,
): boolean {
  if (change.kind === "ignore") return false;
  const label = normalizeSlashes(relative(rootCwd, change.path)) || basename(change.path);
  batch.reasons.add(label);

  switch (change.kind) {
    case "env":
      batch.restartOnly = true;
      return true;
    case "code":
      batch.build = true;
      if (openapiEnabled) batch.openapi = true;
      return true;
    case "schema":
      batch.build = true;
      if (openapiEnabled) batch.openapi = true;
      batch.schemas.set(pathKey(resolve(change.scopeCwd, change.input)), {
        scopeCwd: change.scopeCwd,
        input: change.input,
        output: change.output,
      });
      return true;
    case "migration":
      batch.build = true;
      batch.migrations.set(
        `${pathKey(change.scopeCwd)}::${pathKey(resolve(change.scopeCwd, change.config.out))}`,
        { scopeCwd: change.scopeCwd, config: change.config },
      );
      return true;
    case "orm":
      batch.build = true;
      batch.orm.set(
        `${pathKey(change.scopeCwd)}::${pathKey(resolve(change.scopeCwd, change.config.output))}`,
        { scopeCwd: change.scopeCwd, config: change.config },
      );
      return true;
    case "wire":
      batch.build = true;
      batch.wire.set(
        `${pathKey(change.scopeCwd)}::${pathKey(resolve(change.scopeCwd, change.config.output))}`,
        { scopeCwd: change.scopeCwd, config: change.config },
      );
      return true;
  }
}

export interface ExecutionControl {
  signal: AbortSignal;
  setCancelable(cancelable: boolean): void;
}

/**
 * Debounced single-flight execution queue.
 * - Coalesces incoming items via `merge` while waiting for the debounce timer or while busy.
 * - Immediately aborts the in-flight execution when `cancelable` is true (e.g. during `moon build`)
 *   and waits for completion when `cancelable` is false (e.g. during `ciallo-gen` file writes).
 */
export class SingleFlightQueue<TItem, TBatch> {
  private readonly debounceMs: number;
  private readonly createBatch: () => TBatch;
  private readonly merge: (batch: TBatch, item: TItem) => boolean;
  private readonly execute: (batch: TBatch, ctrl: ExecutionControl) => Promise<void>;

  private pending: TBatch | null = null;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private running = false;
  private cancelable = false;
  private currentAbort: AbortController | null = null;
  private disposed = false;

  constructor(opts: {
    debounceMs: number;
    createBatch: () => TBatch;
    merge: (batch: TBatch, item: TItem) => boolean;
    execute: (batch: TBatch, ctrl: ExecutionControl) => Promise<void>;
  }) {
    this.debounceMs = Math.max(0, opts.debounceMs);
    this.createBatch = opts.createBatch;
    this.merge = opts.merge;
    this.execute = opts.execute;
  }

  enqueue(item: TItem, immediate = false): void {
    if (this.disposed) return;
    if (!this.pending) {
      this.pending = this.createBatch();
    }
    const accepted = this.merge(this.pending, item);
    if (!accepted) {
      return;
    }
    if (this.running && this.cancelable && this.currentAbort && !this.currentAbort.signal.aborted) {
      this.currentAbort.abort();
    }
    if (this.timer !== null) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    if (this.running) {
      // Will flush immediately after the current run finishes (or debounce if new items keep arriving).
      return;
    }
    const delay = immediate ? 0 : this.debounceMs;
    if (delay === 0) {
      void this.flush();
    } else {
      this.timer = setTimeout(() => {
        this.timer = null;
        void this.flush();
      }, delay);
    }
  }

  private async flush(): Promise<void> {
    if (this.disposed || this.running || !this.pending) return;
    const batch = this.pending;
    this.pending = null;
    this.running = true;
    this.cancelable = false;
    const abortCtrl = new AbortController();
    this.currentAbort = abortCtrl;
    try {
      await this.execute(batch, {
        signal: abortCtrl.signal,
        setCancelable: (val: boolean) => {
          if (this.currentAbort === abortCtrl) {
            this.cancelable = val;
          }
        },
      });
    } finally {
      this.running = false;
      this.cancelable = false;
      if (this.currentAbort === abortCtrl) {
        this.currentAbort = null;
      }
      if (!this.disposed && this.pending) {
        if (this.timer !== null) {
          clearTimeout(this.timer);
          this.timer = null;
        }
        if (this.debounceMs === 0) {
          void this.flush();
        } else {
          this.timer = setTimeout(() => {
            this.timer = null;
            void this.flush();
          }, this.debounceMs);
        }
      }
    }
  }

  dispose(): void {
    this.disposed = true;
    this.pending = null;
    if (this.timer !== null) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    if (this.currentAbort && !this.currentAbort.signal.aborted) {
      this.currentAbort.abort();
    }
  }
}

export function collectWatchDirs(
  contexts: readonly AppDevContext[],
  rootCwd: string,
  platform: NodeJS.Platform = process.platform,
): string[] {
  const candidates: string[] = [];
  const addDir = (p: string): void => {
    const abs = resolve(p);
    try {
      if (existsSync(abs) && statSync(abs).isDirectory()) {
        candidates.push(abs);
      }
    } catch {
      // Ignore unreadable paths.
    }
  };

  addDir(rootCwd);
  for (const member of parseMoonWorkMembers(rootCwd)) {
    addDir(member);
  }
  for (const ctx of contexts) {
    addDir(ctx.cwd);
    if (pathKey(ctx.cwd, platform) !== pathKey(rootCwd, platform)) {
      for (const member of parseMoonWorkMembers(ctx.cwd)) {
        addDir(member);
      }
    }
    for (const extra of ctx.dev.watch ?? []) {
      addDir(resolve(ctx.cwd, extra));
    }
    for (const scope of ctx.genScopes) {
      for (const mig of scope.migrations) addDir(mig.absDir);
      for (const exp of scope.explicitSchemas.values()) {
        addDir(dirname(resolve(scope.cwd, exp.input)));
      }
      for (const rule of scope.discoveryRules) addDir(rule.searchRoot);
      for (const orm of scope.orm) {
        addDir(orm.isFile ? dirname(orm.absInput) : orm.absInput);
      }
      for (const wire of scope.wire) addDir(wire.absPkgDir);
    }
  }

  // Deduplicate and prune child directories already covered by a recursive ancestor watch
  candidates.sort((a, b) => a.length - b.length || (a < b ? -1 : a > b ? 1 : 0));
  const pruned: string[] = [];
  for (const dir of candidates) {
    if (pruned.some((parent) => isPathInside(dir, parent, platform))) continue;
    pruned.push(dir);
  }
  return pruned;
}

export function resolveAppDevContexts(
  config: CialloConfig,
  options: DevOptions,
): AppDevContext[] {
  const platform = options.platform ?? process.platform;
  const rootCwd = resolve(options.cwd);
  const rootDev = config.dev ?? {};
  const contexts: AppDevContext[] = [];

  const makeContext = (
    name: string,
    cwd: string,
    build: CialloConfig["build"],
    appDev: DevConfig | undefined,
    appGen: GenConfig | undefined,
    includeRootGen: boolean,
  ): AppDevContext => {
    const mergedDev: DevConfig = {
      ...rootDev,
      ...appDev,
      watch: [...(rootDev.watch ?? []), ...(appDev?.watch ?? [])],
      ignore: [...(rootDev.ignore ?? []), ...(appDev?.ignore ?? [])],
      env: { ...(rootDev.env ?? {}), ...(appDev?.env ?? {}) },
      args: appDev?.args ?? rootDev.args,
    };
    const target: DevTarget = options.target ?? mergedDev.target ?? "native";
    const targetCfg = build?.[target];
    if (!targetCfg) {
      const prefix = name === "app" && !config.apps ? "build" : `apps.${name}.build`;
      throw new Error(
        `Missing '${prefix}.${target}' section in ciallo.config.json for 'ciallo dev'`,
      );
    }
    const generatedOutputs = new Set<string>();
    const genScopes: ResolvedGenScope[] = [];
    if (includeRootGen && config.gen) {
      genScopes.push(buildGenScope(config.gen, rootCwd, platform, generatedOutputs));
    }
    if (appGen && appGen !== config.gen) {
      genScopes.push(buildGenScope(appGen, cwd, platform, generatedOutputs));
    }
    return {
      name,
      cwd,
      rootCwd,
      pkg: targetCfg.pkg,
      target,
      targetDir: mergedDev.targetDir ?? "_build-dev",
      debounceMs: options.debounceMs ?? mergedDev.debounceMs ?? 150,
      drainTimeoutMs: mergedDev.drainTimeoutMs ?? 3000,
      noGen: options.noGen === true,
      openapi: options.openapi === true,
      clear: options.clear === true,
      dev: mergedDev,
      genScopes,
      generatedOutputs,
      extraIgnore: (mergedDev.ignore ?? []).map((p) => globToRegExp(p)),
      platform,
    };
  };

  if (options.app !== undefined) {
    const appCfg = selectNamedApp(config, options.app);
    const appCwd = appCfg.cwd ? resolve(rootCwd, appCfg.cwd) : rootCwd;
    contexts.push(
      makeContext(options.app, appCwd, appCfg.build, appCfg.dev, appCfg.gen, true),
    );
    return contexts;
  }

  const desiredTarget = options.target ?? rootDev.target ?? "native";
  if (config.apps && Object.keys(config.apps).length > 0) {
    if (config.build?.[desiredTarget]) {
      contexts.push(
        makeContext("root", rootCwd, config.build, undefined, undefined, true),
      );
    }
    for (const [appName, appCfg] of Object.entries(config.apps)) {
      const appTarget = options.target ?? appCfg.dev?.target ?? rootDev.target ?? "native";
      if (appCfg.build?.[appTarget]) {
        const appCwd = appCfg.cwd ? resolve(rootCwd, appCfg.cwd) : rootCwd;
        contexts.push(
          makeContext(appName, appCwd, appCfg.build, appCfg.dev, appCfg.gen, true),
        );
      }
    }
    if (contexts.length === 0) {
      throw new Error(
        `No app in ciallo.config.json defines 'build.${desiredTarget}' for 'ciallo dev'`,
      );
    }
    return contexts;
  }

  contexts.push(
    makeContext("app", rootCwd, config.build, undefined, undefined, true),
  );
  return contexts;
}

function writeLines(
  stream: NodeJS.WritableStream,
  prefix: string,
  text: string,
): void {
  for (const line of text.split(/\r?\n/)) {
    if (line.length === 0) continue;
    stream.write(`${prefix}${line}\n`);
  }
}

function pipePrefixed(
  readable: NodeJS.ReadableStream | null,
  dest: NodeJS.WritableStream,
  prefix: string,
): void {
  if (!readable) return;
  let buf = "";
  readable.on("data", (chunk: Buffer | string) => {
    buf += typeof chunk === "string" ? chunk : chunk.toString("utf8");
    const lines = buf.split(/\r?\n/);
    buf = lines.pop() ?? "";
    for (const line of lines) {
      dest.write(`${prefix}${line}\n`);
    }
  });
  readable.on("end", () => {
    if (buf.length > 0) {
      dest.write(`${prefix}${buf}\n`);
      buf = "";
    }
  });
}

async function runSimpleAsync(
  spawnFn: SpawnManagedFn,
  spec: ManagedCommandSpec,
  stdout: NodeJS.WritableStream,
  stderr: NodeJS.WritableStream,
  prefix: string,
  signal?: AbortSignal,
): Promise<{ ok: boolean; aborted: boolean }> {
  const proc = spawnFn({ ...spec, stdio: "pipe" });
  pipePrefixed(proc.child.stdout, stdout, prefix);
  pipePrefixed(proc.child.stderr, stderr, prefix);
  let aborted = false;
  const onAbort = (): void => {
    aborted = true;
    void proc.stop(500);
  };
  if (signal) {
    if (signal.aborted) {
      onAbort();
    } else {
      signal.addEventListener("abort", onAbort, { once: true });
    }
  }
  const exit = await proc.exited;
  if (signal) {
    signal.removeEventListener("abort", onAbort);
  }
  if (exit.error) {
    stderr.write(`${prefix}failed to spawn ${spec.command}: ${exit.error.message}\n`);
    return { ok: false, aborted };
  }
  return { ok: exit.code === 0, aborted };
}

type QueueItem =
  | { type: "change"; change: ClassifiedChange }
  | { type: "initial" }
  | { type: "restart" }
  | { type: "fullGen" };

/**
 * Starts the zero-dependency `ciallo dev` watch/build/restart orchestrator.
 * Resolves when stopped via `SIGINT`, `SIGTERM`, TTY `q`, or `options.signal`.
 */
export async function runDev(
  config: CialloConfig,
  options: DevOptions,
): Promise<void> {
  const contexts = resolveAppDevContexts(config, options);
  const showPrefix = contexts.length > 1;
  const stdout = options.stdout ?? process.stdout;
  const stderr = options.stderr ?? process.stderr;
  const stdin = options.stdin ?? (process.stdin as DevOptions["stdin"]);
  const watchFn: WatchFn = options.watchFn ?? ((dir, opts, cb) => watch(dir, opts, cb));
  const spawnFn: SpawnManagedFn = options.spawnFn ?? spawnManaged;
  const platform = options.platform ?? process.platform;
  const useCustomStreams = options.stdout !== undefined || options.stderr !== undefined;

  let cachedGenTool: ToolInvocation | null = null;
  const getGenTool = (): ToolInvocation => {
    if (!cachedGenTool) {
      cachedGenTool = resolveCialloGen({
        cwd: options.cwd,
        cialloRoot: options.cialloRoot ?? config.cialloRoot,
        cialloGenWasm: options.cialloGenWasm,
        cialloGenVersion: config.cialloGenVersion,
        env: options.env,
        platform,
        runner: options.runner,
      });
    }
    return cachedGenTool;
  };

  interface AppRuntime {
    ctx: AppDevContext;
    prefix: string;
    currentProc: ManagedProcess | null;
    lastArtifact: string | null;
    shadowSeq: number;
    lastShadow: string | undefined;
    queue: SingleFlightQueue<QueueItem, DevBatch>;
  }

  const runtimes: AppRuntime[] = [];
  let shuttingDown = false;

  const stopApp = async (rt: AppRuntime): Promise<void> => {
    const proc = rt.currentProc;
    if (!proc) return;
    rt.currentProc = null;
    await proc.stop(rt.ctx.drainTimeoutMs);
  };

  const startApp = async (rt: AppRuntime, artifact: string): Promise<void> => {
    await stopApp(rt);
    if (shuttingDown) return;

    let cmd: string;
    let args: string[];
    if (rt.ctx.target === "native") {
      rt.shadowSeq += 1;
      const runDir = resolve(rt.ctx.cwd, rt.ctx.targetDir, ".run");
      const shadow = prepareShadowExecutable(
        artifact,
        runDir,
        rt.ctx.name,
        rt.shadowSeq,
        rt.lastShadow,
      );
      rt.lastShadow = shadow;
      cmd = shadow;
      args = [...(rt.ctx.dev.args ?? [])];
    } else {
      cmd = process.execPath;
      args = [artifact, ...(rt.ctx.dev.args ?? [])];
    }

    const env: NodeJS.ProcessEnv = {
      ...process.env,
      ...options.env,
      ...rt.ctx.dev.env,
      CIALLO_DEV: "1",
    };

    stdout.write(`${rt.prefix}starting (${rt.ctx.target}): ${cmd}\n`);
    const shouldPipe = showPrefix || useCustomStreams;
    const proc = spawnFn({
      command: cmd,
      args,
      cwd: rt.ctx.cwd,
      env,
      stdio: shouldPipe ? "pipe" : "inherit",
      platform,
    });
    if (shouldPipe) {
      pipePrefixed(proc.child.stdout, stdout, rt.prefix);
      pipePrefixed(proc.child.stderr, stderr, rt.prefix);
    }
    rt.currentProc = proc;
    void proc.exited.then((exit) => {
      if (rt.currentProc === proc) {
        rt.currentProc = null;
        if (!shuttingDown) {
          if (exit.error) {
            stderr.write(`${rt.prefix}process error: ${exit.error.message}\n`);
          } else {
            stdout.write(
              `${rt.prefix}process exited (code=${exit.code ?? "null"}, signal=${exit.signal ?? "null"})\n`,
            );
          }
        }
      }
    });
  };

  const runGenStep = async (
    rt: AppRuntime,
    batch: DevBatch,
  ): Promise<boolean> => {
    const runTool = async (args: string[], cwd: string): Promise<boolean> => {
      const tool = getGenTool();
      const res = await runSimpleAsync(
        spawnFn,
        { command: tool.command, args: [...tool.prefixArgs, ...args], cwd, env: options.env },
        stdout,
        stderr,
        rt.prefix,
      );
      return res.ok;
    };

    if (batch.fullGen) {
      for (const scope of rt.ctx.genScopes) {
        for (const mig of scope.migrations) {
          const args = ["migrate", "embed", "--dir", mig.absDir, "-o", mig.absOut];
          if (mig.config.fnName) args.push("--fn-name", mig.config.fnName);
          if (mig.config.migrateAlias) args.push("--migrate-alias", mig.config.migrateAlias);
          if (!(await runTool(args, scope.cwd))) return false;
        }
        const schemas: SchemaGenFileConfig[] = expandSchemaConfigs(
          scope.gen.schemas as SchemaGenConfig[] | undefined,
          scope.cwd,
        );
        for (const s of schemas) {
          if (
            !(await runTool(
              ["schema", resolve(scope.cwd, s.input), "-o", resolve(scope.cwd, s.output)],
              scope.cwd,
            ))
          ) {
            return false;
          }
        }
        for (const o of scope.orm) {
          if (
            !(await runTool(
              ["orm", o.absInput, "-o", resolve(scope.cwd, o.config.output)],
              scope.cwd,
            ))
          ) {
            return false;
          }
        }
        for (const w of scope.wire) {
          if (
            !(await runTool(
              ["wire", w.absPkgDir, "-o", resolve(scope.cwd, w.config.output)],
              scope.cwd,
            ))
          ) {
            return false;
          }
        }
      }
      return true;
    }

    for (const mig of batch.migrations.values()) {
      stdout.write(`${rt.prefix}gen migrate embed: ${mig.config.dir}\n`);
      const args = [
        "migrate",
        "embed",
        "--dir",
        resolve(mig.scopeCwd, mig.config.dir),
        "-o",
        resolve(mig.scopeCwd, mig.config.out),
      ];
      if (mig.config.fnName) args.push("--fn-name", mig.config.fnName);
      if (mig.config.migrateAlias) args.push("--migrate-alias", mig.config.migrateAlias);
      if (!(await runTool(args, mig.scopeCwd))) return false;
    }
    for (const s of batch.schemas.values()) {
      stdout.write(`${rt.prefix}gen schema: ${s.input}\n`);
      if (
        !(await runTool(
          ["schema", resolve(s.scopeCwd, s.input), "-o", resolve(s.scopeCwd, s.output)],
          s.scopeCwd,
        ))
      ) {
        return false;
      }
    }
    for (const o of batch.orm.values()) {
      stdout.write(`${rt.prefix}gen orm: ${o.config.input}\n`);
      if (
        !(await runTool(
          ["orm", resolve(o.scopeCwd, o.config.input), "-o", resolve(o.scopeCwd, o.config.output)],
          o.scopeCwd,
        ))
      ) {
        return false;
      }
    }
    for (const w of batch.wire.values()) {
      stdout.write(`${rt.prefix}gen wire: ${w.config.pkgDir}\n`);
      if (
        !(await runTool(
          ["wire", resolve(w.scopeCwd, w.config.pkgDir), "-o", resolve(w.scopeCwd, w.config.output)],
          w.scopeCwd,
        ))
      ) {
        return false;
      }
    }
    return true;
  };

  const runOpenApiAndEden = async (rt: AppRuntime): Promise<void> => {
    for (const scope of rt.ctx.genScopes) {
      if (scope.gen.openapiTestPkg) {
        const testTarget = scope.gen.openapiTestTarget ?? "native";
        stdout.write(`${rt.prefix}openapi: moon test ${scope.gen.openapiTestPkg}\n`);
        const res = await runSimpleAsync(
          spawnFn,
          {
            command: "moon",
            args: ["test", scope.gen.openapiTestPkg, "--target", testTarget],
            cwd: scope.cwd,
            env: options.env,
          },
          stdout,
          stderr,
          rt.prefix,
        );
        if (!res.ok) {
          stderr.write(`${rt.prefix}openapi test failed (continuing)\n`);
          return;
        }
      }
      const edenList = normalizeArray(scope.gen.eden);
      for (const eden of edenList) {
        const edenTarget = eden.target ?? "ts";
        const withRuntime =
          eden.withRuntime !== undefined ? eden.withRuntime : edenTarget === "ts";
        const tool = getGenTool();
        const args = [
          ...tool.prefixArgs,
          "eden",
          "--from",
          resolve(scope.cwd, eden.from),
          "--target",
          edenTarget,
        ];
        if (withRuntime && edenTarget === "ts") {
          args.push("--with-runtime");
        }
        args.push("-o", resolve(scope.cwd, eden.out));
        stdout.write(`${rt.prefix}gen eden: ${eden.out}\n`);
        const res = await runSimpleAsync(
          spawnFn,
          { command: tool.command, args, cwd: scope.cwd, env: options.env },
          stdout,
          stderr,
          rt.prefix,
        );
        if (!res.ok) {
          stderr.write(`${rt.prefix}eden generation failed (continuing)\n`);
        }
      }
    }
  };

  const runBuildStep = async (
    rt: AppRuntime,
    signal: AbortSignal,
  ): Promise<{ artifact: string | null; aborted: boolean; failed: boolean }> => {
    const absTargetDir = isAbsolute(rt.ctx.targetDir)
      ? rt.ctx.targetDir
      : resolve(rt.ctx.rootCwd, rt.ctx.targetDir);
    const args = [
      "build",
      rt.ctx.pkg,
      "--target",
      rt.ctx.target,
      "--output-json",
      "--target-dir",
      absTargetDir,
    ];
    stdout.write(`${rt.prefix}building ${rt.ctx.pkg} (${rt.ctx.target})...\n`);
    const proc = spawnFn({
      command: "moon",
      args,
      cwd: rt.ctx.cwd,
      env: options.env,
      stdio: "pipe",
      platform,
    });

    let fullStdout = "";
    let lineBuf = "";
    proc.child.stdout?.on("data", (chunk: Buffer | string) => {
      const str = typeof chunk === "string" ? chunk : chunk.toString("utf8");
      fullStdout += str;
      lineBuf += str;
      const lines = lineBuf.split(/\r?\n/);
      lineBuf = lines.pop() ?? "";
      for (const line of lines) {
        const formatted = formatMoonJsonLine(line);
        if (formatted !== null) {
          writeLines(stdout, rt.prefix, formatted);
        }
      }
    });
    pipePrefixed(proc.child.stderr, stderr, rt.prefix);

    let aborted = false;
    const onAbort = (): void => {
      aborted = true;
      void proc.stop(500);
    };
    if (signal.aborted) {
      onAbort();
    } else {
      signal.addEventListener("abort", onAbort, { once: true });
    }

    const exit = await proc.exited;
    signal.removeEventListener("abort", onAbort);
    if (lineBuf.length > 0) {
      const formatted = formatMoonJsonLine(lineBuf);
      if (formatted !== null) {
        writeLines(stdout, rt.prefix, formatted);
      }
    }

    if (aborted) {
      stdout.write(`${rt.prefix}build cancelled (new changes detected)\n`);
      return { artifact: null, aborted: true, failed: false };
    }
    if (exit.error) {
      stderr.write(`${rt.prefix}failed to spawn moon: ${exit.error.message}\n`);
      return { artifact: null, aborted: false, failed: true };
    }
    if (exit.code !== 0) {
      return { artifact: null, aborted: false, failed: true };
    }
    const artifact = parseMoonBuildArtifact(fullStdout, rt.ctx.target, rt.ctx.pkg);
    return { artifact, aborted: false, failed: artifact === null };
  };

  for (const ctx of contexts) {
    const prefix = showPrefix ? `[${ctx.name}] ` : "";
    const rt: AppRuntime = {
      ctx,
      prefix,
      currentProc: null,
      lastArtifact: null,
      shadowSeq: 0,
      lastShadow: undefined,
      queue: null as unknown as SingleFlightQueue<QueueItem, DevBatch>,
    };
    rt.queue = new SingleFlightQueue<QueueItem, DevBatch>({
      debounceMs: ctx.debounceMs,
      createBatch: createEmptyBatch,
      merge: (batch, item) => {
        if (item.type === "initial") {
          batch.build = true;
          batch.reasons.add("initial");
          return true;
        }
        if (item.type === "restart") {
          batch.restartOnly = true;
          batch.reasons.add("manual restart");
          return true;
        }
        if (item.type === "fullGen") {
          batch.fullGen = true;
          batch.build = true;
          batch.openapi = true;
          batch.reasons.add("manual gen");
          return true;
        }
        return mergeChangeIntoBatch(batch, item.change, ctx.rootCwd, ctx.openapi);
      },
      execute: async (batch, ctrl) => {
        if (shuttingDown) return;
        if (ctx.clear && !batch.reasons.has("initial")) {
          stdout.write("\x1Bc");
        }
        const reasonText = Array.from(batch.reasons).slice(0, 4).join(", ");
        if (!batch.reasons.has("initial")) {
          stdout.write(`${prefix}change detected: ${reasonText}\n`);
        }

        const hasGenWork =
          batch.fullGen ||
          batch.schemas.size > 0 ||
          batch.migrations.size > 0 ||
          batch.orm.size > 0 ||
          batch.wire.size > 0;

        if (hasGenWork && !ctx.noGen) {
          // Do not abort codegen mid-write to avoid truncated generated files.
          ctrl.setCancelable(false);
          const genOk = await runGenStep(rt, batch);
          if (!genOk) {
            stderr.write(
              `${prefix}codegen failed${rt.currentProc ? " (keeping previous process running)" : " (waiting for changes...)"}\n`,
            );
            return;
          }
        }

        if (batch.build || !rt.lastArtifact) {
          ctrl.setCancelable(true);
          const buildRes = await runBuildStep(rt, ctrl.signal);
          ctrl.setCancelable(false);
          if (buildRes.aborted || shuttingDown) return;
          if (buildRes.failed || !buildRes.artifact) {
            stderr.write(
              `${prefix}build failed${rt.currentProc ? " (keeping previous process running)" : " (waiting for changes...)"}\n`,
            );
            return;
          }
          rt.lastArtifact = buildRes.artifact;
          await startApp(rt, buildRes.artifact);
        } else if (batch.restartOnly && rt.lastArtifact) {
          await startApp(rt, rt.lastArtifact);
        }

        if (batch.openapi && !ctx.noGen && !shuttingDown) {
          await runOpenApiAndEden(rt);
        }
      },
    });
    runtimes.push(rt);
  }

  const watchDirs = collectWatchDirs(contexts, options.cwd, platform);
  const watchers: Array<Pick<FSWatcher, "close" | "on">> = [];
  for (const dir of watchDirs) {
    try {
      const watcher = watchFn(dir, { recursive: true }, (_eventType, filename) => {
        if (!filename || shuttingDown) return;
        const abs = resolve(dir, filename);
        for (const rt of runtimes) {
          const change = classifyChange(abs, rt.ctx);
          if (change.kind !== "ignore") {
            rt.queue.enqueue({ type: "change", change });
          }
        }
      });
      watcher.on("error", (err: unknown) => {
        const msg = err instanceof Error ? err.message : String(err);
        stderr.write(`ciallo dev: watcher error on ${dir}: ${msg}\n`);
      });
      watchers.push(watcher);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      stderr.write(`ciallo dev: unable to watch ${dir}: ${msg}\n`);
    }
  }

  stdout.write(
    `ciallo dev: watching ${watchDirs.length} dir(s) for ${runtimes.map((r) => r.ctx.name).join(", ")} (shortcuts: r=restart, g=gen, c=clear, q=quit)\n`,
  );

  // Trigger initial build for every configured app
  for (const rt of runtimes) {
    rt.queue.enqueue({ type: "initial" }, true);
  }

  let resolveDone!: () => void;
  const done = new Promise<void>((resolve) => {
    resolveDone = resolve;
  });

  let shutdownStarted = false;
  const shutdown = async (): Promise<void> => {
    if (shutdownStarted) return;
    shutdownStarted = true;
    shuttingDown = true;
    for (const w of watchers) {
      try {
        w.close();
      } catch {
        // Ignore close errors.
      }
    }
    for (const rt of runtimes) {
      rt.queue.dispose();
    }
    await Promise.all(runtimes.map((rt) => stopApp(rt)));
    for (const rt of runtimes) {
      if (rt.lastShadow) {
        try {
          if (existsSync(rt.lastShadow)) unlinkSync(rt.lastShadow);
        } catch {
          // Best-effort cleanup.
        }
      }
    }
    resolveDone();
  };

  const onSignal = (): void => {
    void shutdown();
  };
  process.once("SIGINT", onSignal);
  process.once("SIGTERM", onSignal);
  if (options.signal) {
    if (options.signal.aborted) {
      void shutdown();
    } else {
      options.signal.addEventListener("abort", onSignal, { once: true });
    }
  }

  let hadRawMode = false;
  const onKey = (chunk: Buffer | string): void => {
    const key = typeof chunk === "string" ? chunk : chunk.toString("utf8");
    if (key === "\x03" || key === "q" || key === "Q") {
      void shutdown();
    } else if (key === "r" || key === "R") {
      for (const rt of runtimes) rt.queue.enqueue({ type: "restart" }, true);
    } else if (key === "g" || key === "G") {
      for (const rt of runtimes) rt.queue.enqueue({ type: "fullGen" }, true);
    } else if (key === "c" || key === "C") {
      stdout.write("\x1Bc");
    }
  };
  if (stdin && (stdin.isTTY || options.stdin !== undefined)) {
    if (stdin.isTTY && typeof stdin.setRawMode === "function") {
      try {
        stdin.setRawMode(true);
        hadRawMode = true;
      } catch {
        hadRawMode = false;
      }
    }
    stdin.resume?.();
    stdin.on("data", onKey);
  }

  try {
    await done;
  } finally {
    process.removeListener("SIGINT", onSignal);
    process.removeListener("SIGTERM", onSignal);
    if (options.signal) {
      options.signal.removeEventListener("abort", onSignal);
    }
    if (stdin) {
      stdin.removeListener("data", onKey);
      if (hadRawMode && typeof stdin.setRawMode === "function") {
        try {
          stdin.setRawMode(false);
        } catch {
          // Ignore restore errors.
        }
      }
      if (options.stdin === undefined) {
        stdin.pause?.();
      }
    }
  }
}
