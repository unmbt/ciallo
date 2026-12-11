import type { EnvironmentOptions, Plugin } from "vite";

export interface CialloBundleSsrReactOptions {
  /**
   * Vite environment names to bundle for WinterTC SSR (default: `["ssr", "rsc"]`).
   */
  environments?: string[];
  /**
   * Additional module specifiers to keep external alongside the default `["node:async_hooks"]`.
   */
  external?: string[];
  /**
   * Replace the default `["node:async_hooks"]` external list completely.
   */
  replaceExternal?: string[];
  /**
   * Additional resolve conditions appended to the default WinterTC conditions.
   */
  conditions?: string[];
  /**
   * Custom resolve conditions per environment name (overrides defaults for listed envs).
   */
  conditionsByEnvironment?: Record<string, string[]>;
  /**
   * Target platform for `rolldownOptions.platform` (default: `"neutral"`).
   */
  platform?: "neutral" | "browser" | "node";
  /**
   * Bundler option target: `"auto"` detects Vite 8 Rolldown vs Vite 6/7 Rollup
   * automatically (default: `"auto"`).
   */
  bundler?: "auto" | "rolldown" | "rollup";
  /**
   * Inject a single-line idempotent `globalThis.fetch` loopback prelude into SSR/RSC
   * chunks referencing `fetch` so frameworks (such as Vinext 1.4.8+ `fetch-cache`)
   * snapshotting `globalThis.fetch` at module-evaluation time still route
   * `http://ciallo.internal` and relative `/` requests through `JsNativeModuleEngine`'s
   * `AsyncLocalStorage` loopback (default: `true`).
   */
  loopbackFetchPrelude?: boolean;
}

const DEFAULT_BASE_CONDITIONS = ["workerd", "worker", "edge-light", "browser"] as const;

// Single-line prelude (zero added newlines) so chunk line numbers and source maps stay aligned.
// Deliberately does NOT set `globalThis.__cialloFetchPatched` (owned by `JsNativeModuleEngine`)
// and remains a pure pass-through whenever `globalThis.__cialloLoopbackAls?.getStore()` is absent
// (including QuickJS-NG and `patch_global_fetch=false`).
const CIALLO_LOOPBACK_FETCH_PRELUDE =
  `;(()=>{if(globalThis.__cialloDisableFetchPrelude||typeof globalThis.fetch!=="function"||globalThis.fetch.__cialloFetchWrapper)return;const orig=globalThis.fetch;const isLb=(input)=>{const raw=typeof input==="string"?input:(typeof URL==="function"&&input instanceof URL?input.href:(typeof Request==="function"&&input instanceof Request?input.url:""));if(!raw)return false;if(raw.startsWith("/"))return !raw.startsWith("//")&&!raw.startsWith("/\\\\");if(/^https?:\\/\\//i.test(raw)){try{return new URL(raw).host.toLowerCase()==="ciallo.internal";}catch{return false;}}return false;};const w=function cialloFetch(input,init){const als=globalThis.__cialloLoopbackAls;const lb=als?als.getStore():undefined;if(lb&&isLb(input))return lb(input,init);return Reflect.apply(orig,globalThis,arguments);};w.__cialloFetchWrapper=true;globalThis.fetch=w;})();`;

const BARE_FETCH_CAPTURE_RE = /\b(?:const|let|var)\s+[^;\n=]*=\s*fetch\b/;

function uniqueStrings(items: readonly string[]): string[] {
  return Array.from(new Set(items));
}

function shouldUseRollup(
  mode: "auto" | "rolldown" | "rollup",
  ctx: { meta?: { rolldownVersion?: string; rollupVersion?: string } },
  buildCfg: Record<string, unknown>,
): boolean {
  if (mode === "rollup") return true;
  if (mode === "rolldown") return false;
  if (ctx?.meta?.rolldownVersion) return false;
  if (ctx?.meta?.rollupVersion) return true;
  if (buildCfg.rollupOptions !== undefined && buildCfg.rolldownOptions === undefined) return true;
  return false;
}

function injectPreludePreservingDirective(code: string): string {
  const directiveMatch = /^(["'])use strict\1;?\s*/.exec(code);
  if (directiveMatch) {
    const prefix = directiveMatch[0];
    return `${prefix}${CIALLO_LOOPBACK_FETCH_PRELUDE}${code.slice(prefix.length)}`;
  }
  return `${CIALLO_LOOPBACK_FETCH_PRELUDE}${code}`;
}

/**
 * Configures Vite `ssr` and `rsc` environments so React / Vinext server bundles are
 * self-contained WinterTC ESM modules (`noExternal: true`, `platform: "neutral"`,
 * `external: ["node:async_hooks"]`) that run identically on QuickJS-NG, Bun, Node.js,
 * and Cloudflare Workers.
 */
export function cialloBundleSsrReact(options: CialloBundleSsrReactOptions = {}): Plugin {
  const targetEnvs = new Set(options.environments ?? ["ssr", "rsc"]);
  const platform = options.platform ?? "neutral";
  const bundlerMode = options.bundler ?? "auto";
  const externals = uniqueStrings(
    options.replaceExternal ?? ["node:async_hooks", ...(options.external ?? [])],
  );
  const extraConditions = options.conditions ?? [];
  const enablePrelude = options.loopbackFetchPrelude ?? true;

  return {
    name: "ciallo-bundle-ssr-react",
    enforce: "post",
    configEnvironment(name: string, config: EnvironmentOptions) {
      if (!targetEnvs.has(name)) return;

      const cfg = config as Record<string, unknown>;
      const resolveCfg = (cfg.resolve ?? {}) as Record<string, unknown>;
      cfg.resolve = resolveCfg;
      resolveCfg.noExternal = true;
      resolveCfg.external = [];

      const customConditions = options.conditionsByEnvironment?.[name];
      if (customConditions) {
        resolveCfg.conditions = uniqueStrings(customConditions);
      } else {
        const base =
          name === "rsc"
            ? ["react-server", ...DEFAULT_BASE_CONDITIONS]
            : [...DEFAULT_BASE_CONDITIONS];
        resolveCfg.conditions = uniqueStrings([...base, ...extraConditions]);
      }

      const buildCfg = (cfg.build ?? {}) as Record<string, unknown>;
      cfg.build = buildCfg;
      const metaCtx = this as { meta?: { rolldownVersion?: string; rollupVersion?: string } };
      if (shouldUseRollup(bundlerMode, metaCtx, buildCfg)) {
        const rollupCfg = (buildCfg.rollupOptions ?? {}) as Record<string, unknown>;
        buildCfg.rollupOptions = rollupCfg;
        rollupCfg.external = [...externals];
      } else {
        const rolldownCfg = (buildCfg.rolldownOptions ?? {}) as Record<string, unknown>;
        buildCfg.rolldownOptions = rolldownCfg;
        rolldownCfg.platform = platform;
        rolldownCfg.external = [...externals];
      }
    },
    renderChunk(code: string) {
      if (!enablePrelude) return null;
      const envName = (this as { environment?: { name?: string } }).environment?.name;
      // Fail closed: only inject into explicitly targeted server environments
      if (!envName || !targetEnvs.has(envName)) return null;
      if (
        !code.includes("globalThis.fetch") &&
        !code.includes("vinext.fetchCache.originalFetch") &&
        !BARE_FETCH_CAPTURE_RE.test(code)
      ) {
        return null;
      }
      return {
        code: injectPreludePreservingDirective(code),
        map: null,
      };
    },
  };
}
