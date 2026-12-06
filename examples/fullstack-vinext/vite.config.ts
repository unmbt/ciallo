import { defineConfig } from "vite";
import vinext from "vinext";

// Minimal WinterTC virtual shims for build-time Node builtins imported by
// Vinext's optional ISR/seed-cache helpers (never hitting disk at SSR runtime).
// `node:async_hooks` is intentionally kept external so both QuickJS-NG and
// Bun/Cloudflare Workers supply their native `AsyncLocalStorage`.
function cialloWintertcShims() {
  const virtualModules: Record<string, string> = {
    "virtual:ciallo-shim/node:fs": `
      export const existsSync = () => false;
      export const readFileSync = () => { throw new Error("node:fs unavailable in WinterTC"); };
      export const readdirSync = () => [];
      export const statSync = () => { throw new Error("node:fs unavailable in WinterTC"); };
      export default { existsSync, readFileSync, readdirSync, statSync };
    `,
    "virtual:ciallo-shim/node:path": `
      export const join = (...parts) => parts.filter(Boolean).join("/").replace(/\\/+/g, "/");
      export const resolve = (...parts) => "/" + join(...parts).replace(/^\\/+/, "");
      export const normalize = (p) => String(p || ".").replace(/\\/+/g, "/");
      export const relative = (from, to) => String(to || "");
      export const dirname = (p) => { const i = p.lastIndexOf("/"); return i <= 0 ? "/" : p.slice(0, i); };
      export const basename = (p) => { const i = p.lastIndexOf("/"); return i < 0 ? p : p.slice(i + 1); };
      export const extname = (p) => { const b = basename(p); const i = b.lastIndexOf("."); return i > 0 ? b.slice(i) : ""; };
      export const isAbsolute = (p) => String(p || "").startsWith("/");
      export const format = (o) => join(o?.dir || "", o?.base || "");
      export const parse = (p) => ({ root: "/", dir: dirname(p), base: basename(p), ext: extname(p), name: basename(p) });
      export const toNamespacedPath = (p) => p;
      export const matchesGlob = () => false;
      const api = { join, resolve, normalize, relative, dirname, basename, extname, isAbsolute, format, parse, toNamespacedPath, matchesGlob, sep: "/", delimiter: ":" };
      api.posix = api;
      api.win32 = api;
      export const posix = api;
      export const win32 = api;
      export default api;
    `,
    "virtual:ciallo-shim/node:buffer": `
      const enc = new TextEncoder();
      const dec = new TextDecoder();
      export class Buffer extends Uint8Array {
        static from(input, encoding) {
          if (typeof input === "string") {
            const encLower = String(encoding || "utf8").toLowerCase();
            if (encLower === "base64") {
              const bin = atob(input);
              const out = new Buffer(bin.length);
              for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
              return out;
            }
            if (encLower === "latin1" || encLower === "binary" || encLower === "ascii") {
              const out = new Buffer(input.length);
              for (let i = 0; i < input.length; i++) out[i] = input.charCodeAt(i) & 0xff;
              return out;
            }
            if (encLower === "hex") {
              const len = Math.floor(input.length / 2);
              const out = new Buffer(len);
              for (let i = 0; i < len; i++) {
                out[i] = parseInt(input.slice(i * 2, i * 2 + 2), 16) || 0;
              }
              return out;
            }
            const bytes = enc.encode(input);
            const out = new Buffer(bytes.byteLength);
            out.set(bytes);
            return out;
          }
          if (input instanceof ArrayBuffer) return new Buffer(input);
          if (ArrayBuffer.isView(input)) return new Buffer(input.buffer, input.byteOffset, input.byteLength);
          return new Buffer(input);
        }
        static alloc(size, fill = 0) {
          const b = new Buffer(size);
          if (fill) b.fill(fill);
          return b;
        }
        static allocUnsafe(size) { return new Buffer(size); }
        static allocUnsafeSlow(size) { return new Buffer(size); }
        static isBuffer(v) { return v instanceof Buffer || v instanceof Uint8Array; }
        static byteLength(s) { return typeof s === "string" ? enc.encode(s).byteLength : (s?.byteLength ?? 0); }
        static concat(list, totalLength) {
          const len = totalLength ?? list.reduce((a, b) => a + b.byteLength, 0);
          const out = new Buffer(len);
          let off = 0;
          for (const item of list) { out.set(item, off); off += item.byteLength; }
          return out;
        }
        write(str, offset = 0, length = this.length - offset, encoding = "utf8") {
          if (typeof offset === "string") {
            encoding = offset;
            offset = 0;
            length = this.length;
          } else if (typeof length === "string") {
            encoding = length;
            length = this.length - offset;
          }
          const s = String(str);
          const encLower = String(encoding || "utf8").toLowerCase();
          if (encLower === "latin1" || encLower === "binary" || encLower === "ascii") {
            const n = Math.min(s.length, length, this.length - offset);
            for (let i = 0; i < n; i++) this[offset + i] = s.charCodeAt(i) & 0xff;
            return n;
          }
          const bytes = enc.encode(s);
          const n = Math.min(bytes.byteLength, length, this.length - offset);
          this.set(bytes.subarray(0, n), offset);
          return n;
        }
        toString(encoding = "utf8") {
          const encLower = String(encoding || "utf8").toLowerCase();
          if (encLower === "base64") {
            let s = "";
            for (let i = 0; i < this.length; i++) s += String.fromCharCode(this[i]);
            return btoa(s);
          }
          if (encLower === "latin1" || encLower === "binary" || encLower === "ascii") {
            let s = "";
            for (let i = 0; i < this.length; i++) s += String.fromCharCode(this[i]);
            return s;
          }
          if (encLower === "hex") {
            let s = "";
            for (let i = 0; i < this.length; i++) s += this[i].toString(16).padStart(2, "0");
            return s;
          }
          return dec.decode(this);
        }
      }
      export function isUtf8(input) {
        try { new TextDecoder("utf-8", { fatal: true }).decode(input); return true; }
        catch { return false; }
      }
      export default { Buffer, isUtf8 };
    `,
    "virtual:ciallo-shim/node:crypto": `
      export function createHash() {
        const chunks = [];
        return {
          update(data) { chunks.push(String(data)); return this; },
          digest() {
            const str = chunks.join("");
            let h = 2166136261 >>> 0;
            for (let i = 0; i < str.length; i++) {
              h ^= str.charCodeAt(i);
              h = Math.imul(h, 16777619) >>> 0;
            }
            return h.toString(16).padStart(8, "0");
          },
        };
      }
      export function randomUUID() { return globalThis.crypto.randomUUID(); }
      export default { createHash, randomUUID };
    `,
  };

  return {
    name: "ciallo-wintertc-shims",
    enforce: "pre" as const,
    resolveId(id: string) {
      if (this.environment?.name === "client") return null;
      if (id === "node:module" || id === "module") return null;
      const normalized = id.startsWith("node:") ? id : `node:${id}`;
      const key = `virtual:ciallo-shim/${normalized}`;
      if (key in virtualModules) return key;
      return null;
    },
    load(id: string) {
      if (id in virtualModules) return virtualModules[id];
      return null;
    },
  };
}

function cialloBundleSsrReact() {
  return {
    name: "ciallo-bundle-ssr-react",
    enforce: "post" as const,
    configEnvironment(name: string, config: Record<string, any>) {
      if (name === "ssr" || name === "rsc") {
        config.resolve = config.resolve || {};
        config.resolve.noExternal = true;
        config.resolve.external = [];
        config.resolve.conditions =
          name === "rsc"
            ? ["react-server", "workerd", "worker", "edge-light", "browser"]
            : ["workerd", "worker", "edge-light", "browser"];
        config.build = config.build || {};
        config.build.rolldownOptions = config.build.rolldownOptions || {};
        config.build.rolldownOptions.platform = "neutral";
        config.build.rolldownOptions.external = ["node:async_hooks"];
      }
    },
  };
}

export default defineConfig({
  plugins: [cialloWintertcShims(), vinext(), cialloBundleSsrReact()],
});
