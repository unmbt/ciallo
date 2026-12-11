import type { Plugin, PluginOption } from "vite";
import { cialloWintertcShims, type CialloWintertcShimsOptions } from "./shims.js";
import { cialloBundleSsrReact, type CialloBundleSsrReactOptions } from "./ssr.js";

export {
  cialloWintertcShims,
  VIRTUAL_SHIM_PREFIX,
  type CialloWintertcShimsOptions,
} from "./shims.js";
export {
  cialloBundleSsrReact,
  type CialloBundleSsrReactOptions,
} from "./ssr.js";

export interface CialloVinextOptions {
  /**
   * Optional Vinext plugin instance (for example `vinext()`), placed between
   * `cialloWintertcShims()` (`pre`) and `cialloBundleSsrReact()` (`post`).
   */
  vinext?: PluginOption;
  /**
   * Options forwarded to `cialloWintertcShims()`.
   */
  shims?: CialloWintertcShimsOptions;
  /**
   * Options forwarded to `cialloBundleSsrReact()`.
   */
  ssr?: CialloBundleSsrReactOptions;
  /**
   * Optional backend origin to proxy during `vite dev` (for example `"http://127.0.0.1:8080"`).
   */
  apiProxyTarget?: string;
  /**
   * Path prefixes forwarded to `apiProxyTarget` during `vite dev`
   * (default: `["/api", "/openapi.json", "/docs"]`).
   */
  apiProxyPaths?: string[];
  /**
   * Enable WebSocket proxying for `apiProxyPaths` (default: `true`).
   */
  apiProxyWs?: boolean;
  /**
   * Set `changeOrigin` on dev proxy rules (default: `false` so local `Origin`/`Host`
   * remain aligned for Ciallo CSRF protection).
   */
  apiProxyChangeOrigin?: boolean;
}

const DEFAULT_API_PROXY_PATHS = ["/api", "/openapi.json", "/docs"] as const;

function cialloDevProxy(options: {
  target: string;
  paths: readonly string[];
  ws: boolean;
  changeOrigin: boolean;
}): Plugin {
  return {
    name: "ciallo-dev-proxy",
    config() {
      const proxy: Record<string, { target: string; changeOrigin: boolean; ws: boolean }> = {};
      for (const prefix of options.paths) {
        proxy[prefix] = {
          target: options.target,
          changeOrigin: options.changeOrigin,
          ws: options.ws,
        };
      }
      return {
        server: {
          proxy,
        },
      };
    },
  };
}

/**
 * One-stop Vite plugin preset for `unmbt/ciallo` + Vinext (React 19) fullstack apps.
 *
 * Combines `cialloWintertcShims()` (`enforce: "pre"`), an optional `vinext` plugin,
 * `cialloBundleSsrReact()` (`enforce: "post"`), and optional dev-server API proxying.
 */
export function cialloVinext(options: CialloVinextOptions = {}): PluginOption[] {
  const plugins: PluginOption[] = [cialloWintertcShims(options.shims)];
  if (options.vinext !== undefined && options.vinext !== null && options.vinext !== false) {
    plugins.push(options.vinext);
  }
  plugins.push(cialloBundleSsrReact(options.ssr));
  if (options.apiProxyTarget) {
    plugins.push(
      cialloDevProxy({
        target: options.apiProxyTarget,
        paths: options.apiProxyPaths ?? DEFAULT_API_PROXY_PATHS,
        ws: options.apiProxyWs ?? true,
        changeOrigin: options.apiProxyChangeOrigin ?? false,
      }),
    );
  }
  return plugins;
}
