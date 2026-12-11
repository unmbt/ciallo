import type { Plugin } from "vite";

export interface CialloWintertcShimsOptions {
  /**
   * Additional or overridden virtual shims keyed by Node builtin specifier
   * (with or without the `node:` prefix, e.g. `"node:url"` or `"url"`).
   */
  extraShims?: Record<string, string>;
  /**
   * Builtin specifiers to exclude from shimming (with or without `node:` prefix).
   * `node:module` and `node:async_hooks` are always kept unshimmed unless explicitly
   * supplied in `extraShims`.
   */
  exclude?: string[];
  /**
   * Vite environment names to skip shimming for (default: `["client"]`).
   */
  ignoreEnvironments?: string[];
}

export const VIRTUAL_SHIM_PREFIX = "virtual:ciallo-shim/";

const BUILTIN_VIRTUAL_SHIMS: Readonly<Record<string, string>> = {
  "node:fs": `
export const existsSync = () => false;
export const readFileSync = () => {
  throw new Error("node:fs unavailable in WinterTC");
};
export const readdirSync = () => [];
export const statSync = () => {
  throw new Error("node:fs unavailable in WinterTC");
};
export default { existsSync, readFileSync, readdirSync, statSync };
`.trimStart(),

  "node:path": `
function stripTrailingSlashes(s) {
  let end = s.length;
  while (end > 1 && s.charCodeAt(end - 1) === 47) end--;
  return s.slice(0, end);
}

export const normalize = (p) => {
  const s = String(p || "");
  if (s.length === 0) return ".";
  const isAbs = s.startsWith("/");
  const trailingSlash = s.length > 1 && s.endsWith("/");
  const parts = s.split("/");
  const stack = [];
  for (const part of parts) {
    if (!part || part === ".") continue;
    if (part === "..") {
      if (stack.length > 0 && stack[stack.length - 1] !== "..") {
        stack.pop();
      } else if (!isAbs) {
        stack.push("..");
      }
    } else {
      stack.push(part);
    }
  }
  let res = stack.join("/");
  if (isAbs) res = "/" + res;
  else if (!res) res = ".";
  if (trailingSlash && !res.endsWith("/")) res += "/";
  return res;
};

export const join = (...parts) => {
  const filtered = parts.filter((p) => typeof p === "string" && p.length > 0);
  if (filtered.length === 0) return ".";
  return normalize(filtered.join("/"));
};

export const resolve = (...parts) => {
  let resolved = "";
  let resolvedAbs = false;
  for (let i = parts.length - 1; i >= 0 && !resolvedAbs; i--) {
    const seg = parts[i];
    if (typeof seg !== "string" || seg.length === 0) continue;
    resolved = resolved ? seg + "/" + resolved : seg;
    if (seg.startsWith("/")) resolvedAbs = true;
  }
  const out = normalize(resolvedAbs ? resolved : "/" + resolved);
  return out.length > 1 && out.endsWith("/") ? out.slice(0, -1) : out;
};

export const relative = (_from, to) => String(to || "");

export const dirname = (p) => {
  const raw = String(p || "");
  if (raw.length === 0) return ".";
  const s = stripTrailingSlashes(raw);
  if (s === "/") return "/";
  const i = s.lastIndexOf("/");
  if (i < 0) return ".";
  if (i === 0) return "/";
  return s.slice(0, i);
};

export const basename = (p, ext) => {
  const raw = String(p || "");
  if (raw.length === 0) return "";
  const s = stripTrailingSlashes(raw);
  if (s === "/") return "";
  const i = s.lastIndexOf("/");
  const base = i < 0 ? s : s.slice(i + 1);
  if (ext && base.endsWith(ext)) return base.slice(0, -ext.length);
  return base;
};

export const extname = (p) => {
  const b = basename(p);
  const i = b.lastIndexOf(".");
  return i > 0 ? b.slice(i) : "";
};

export const isAbsolute = (p) => String(p || "").startsWith("/");

export const format = (o) => {
  if (!o || typeof o !== "object") return "";
  const dir = o.dir || o.root || "";
  const base = o.base || ((o.name || "") + (o.ext || ""));
  if (!dir) return base;
  if (dir === o.root) return dir + base;
  return dir.endsWith("/") ? dir + base : dir + "/" + base;
};

export const parse = (p) => {
  const base = basename(p);
  const ext = extname(p);
  const name = ext ? base.slice(0, -ext.length) : base;
  return { root: isAbsolute(p) ? "/" : "", dir: dirname(p), base, ext, name };
};

export const toNamespacedPath = (p) => p;
export const matchesGlob = () => false;
export const sep = "/";
export const delimiter = ":";
const api = {
  join,
  resolve,
  normalize,
  relative,
  dirname,
  basename,
  extname,
  isAbsolute,
  format,
  parse,
  toNamespacedPath,
  matchesGlob,
  sep,
  delimiter,
};
api.posix = api;
api.win32 = api;
export const posix = api;
export const win32 = api;
export default api;
`.trimStart(),

  "node:buffer": `
const enc = new TextEncoder();
const dec = new TextDecoder();

function decodeBase64(input, urlSafe) {
  let b64 = urlSafe ? input.replace(/-/g, "+").replace(/_/g, "/") : input;
  const pad = b64.length % 4;
  if (pad === 2) b64 += "==";
  else if (pad === 3) b64 += "=";
  const bin = atob(b64);
  const out = new Buffer(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function encodeBase64(bytes, urlSafe) {
  let s = "";
  for (let i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]);
  const b64 = btoa(s);
  return urlSafe ? b64.replace(/\\+/g, "-").replace(/\\//g, "_").replace(/=+$/, "") : b64;
}

function hexVal(cc) {
  if (cc >= 48 && cc <= 57) return cc - 48;
  if (cc >= 65 && cc <= 70) return cc - 55;
  if (cc >= 97 && cc <= 102) return cc - 87;
  return -1;
}

export class Buffer extends Uint8Array {
  static from(input, encodingOrOffset, length) {
    if (typeof input === "string") {
      const encLower = String(encodingOrOffset || "utf8").toLowerCase();
      if (encLower === "base64") return decodeBase64(input, false);
      if (encLower === "base64url") return decodeBase64(input, true);
      if (encLower === "latin1" || encLower === "binary" || encLower === "ascii") {
        const out = new Buffer(input.length);
        for (let i = 0; i < input.length; i++) out[i] = input.charCodeAt(i) & 0xff;
        return out;
      }
      if (encLower === "hex") {
        const maxLen = Math.floor(input.length / 2);
        const out = new Buffer(maxLen);
        let written = 0;
        for (let i = 0; i < maxLen; i++) {
          const hi = hexVal(input.charCodeAt(i * 2));
          const lo = hexVal(input.charCodeAt(i * 2 + 1));
          if (hi < 0 || lo < 0) break;
          out[written++] = (hi << 4) | lo;
        }
        return written === maxLen ? out : new Buffer(out.subarray(0, written));
      }
      const bytes = enc.encode(input);
      const out = new Buffer(bytes.byteLength);
      out.set(bytes);
      return out;
    }
    if (input instanceof ArrayBuffer) {
      const off = typeof encodingOrOffset === "number" ? encodingOrOffset : 0;
      const len = typeof length === "number" ? length : input.byteLength - off;
      return new Buffer(input, off, len);
    }
    if (ArrayBuffer.isView(input)) {
      const out = new Buffer(input.byteLength);
      out.set(new Uint8Array(input.buffer, input.byteOffset, input.byteLength));
      return out;
    }
    return new Buffer(input);
  }
  static alloc(size, fill = 0, encoding = "utf8") {
    const b = new Buffer(size);
    if (size <= 0 || fill === undefined || fill === 0) return b;
    if (typeof fill === "number") {
      b.fill(fill & 0xff);
      return b;
    }
    const pattern = typeof fill === "string"
      ? Buffer.from(fill, encoding)
      : (ArrayBuffer.isView(fill) ? new Uint8Array(fill.buffer, fill.byteOffset, fill.byteLength) : null);
    if (pattern && pattern.byteLength > 0) {
      for (let i = 0; i < b.length; i++) {
        b[i] = pattern[i % pattern.byteLength];
      }
    }
    return b;
  }
  static allocUnsafe(size) {
    return new Buffer(size);
  }
  static allocUnsafeSlow(size) {
    return new Buffer(size);
  }
  static isBuffer(v) {
    return v instanceof Buffer || v instanceof Uint8Array;
  }
  static byteLength(s, encoding = "utf8") {
    if (typeof s !== "string") return s?.byteLength ?? 0;
    const encLower = String(encoding || "utf8").toLowerCase();
    if (encLower === "latin1" || encLower === "binary" || encLower === "ascii") return s.length;
    if (encLower === "hex") return Math.floor(s.length / 2);
    if (encLower === "base64" || encLower === "base64url") return decodeBase64(s, encLower === "base64url").byteLength;
    return enc.encode(s).byteLength;
  }
  static concat(list, totalLength) {
    const len = totalLength ?? list.reduce((a, b) => a + b.byteLength, 0);
    const out = new Buffer(len);
    let off = 0;
    for (const item of list) {
      if (off >= len) break;
      const view = item instanceof Uint8Array ? item : new Uint8Array(item.buffer, item.byteOffset, item.byteLength);
      const remaining = len - off;
      if (view.byteLength <= remaining) {
        out.set(view, off);
        off += view.byteLength;
      } else {
        out.set(view.subarray(0, remaining), off);
        off = len;
      }
    }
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
    if (offset < 0 || offset >= this.length || length <= 0) return 0;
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
  toString(encoding = "utf8", start = 0, end = this.length) {
    const slice = start === 0 && end === this.length ? this : this.subarray(start, end);
    const encLower = String(encoding || "utf8").toLowerCase();
    if (encLower === "base64") return encodeBase64(slice, false);
    if (encLower === "base64url") return encodeBase64(slice, true);
    if (encLower === "latin1" || encLower === "binary" || encLower === "ascii") {
      let s = "";
      for (let i = 0; i < slice.length; i++) s += String.fromCharCode(slice[i]);
      return s;
    }
    if (encLower === "hex") {
      let s = "";
      for (let i = 0; i < slice.length; i++) s += slice[i].toString(16).padStart(2, "0");
      return s;
    }
    return dec.decode(slice);
  }
}

export function isUtf8(input) {
  try {
    new TextDecoder("utf-8", { fatal: true }).decode(input);
    return true;
  } catch {
    return false;
  }
}

export default { Buffer, isUtf8 };
`.trimStart(),

  "node:crypto": `
const enc = new TextEncoder();

export function createHash() {
  let h = 2166136261 >>> 0;
  const feed = (bytes) => {
    for (let i = 0; i < bytes.length; i++) {
      h ^= bytes[i];
      h = Math.imul(h, 16777619) >>> 0;
    }
  };
  return {
    update(data) {
      if (typeof data === "string") {
        feed(enc.encode(data));
      } else if (ArrayBuffer.isView(data)) {
        feed(new Uint8Array(data.buffer, data.byteOffset, data.byteLength));
      } else if (data instanceof ArrayBuffer) {
        feed(new Uint8Array(data));
      } else {
        feed(enc.encode(String(data)));
      }
      return this;
    },
    digest() {
      return h.toString(16).padStart(8, "0");
    },
  };
}

export function randomUUID() {
  return globalThis.crypto.randomUUID();
}

export function getRandomValues(typedArray) {
  return globalThis.crypto.getRandomValues(typedArray);
}

export function randomBytes(size) {
  const bytes = new Uint8Array(size);
  globalThis.crypto.getRandomValues(bytes);
  return bytes;
}

export default { createHash, randomUUID, getRandomValues, randomBytes };
`.trimStart(),
};

function normalizeNodeBuiltin(specifier: string): string {
  return specifier.startsWith("node:") ? specifier : `node:${specifier}`;
}

/**
 * Minimal WinterTC virtual shims for build-time Node builtins imported by
 * Vinext / React SSR helpers (`node:fs`, `node:path`, `node:buffer`, `node:crypto`).
 *
 * `node:async_hooks` and `node:module` are kept unshimmed by default so QuickJS-NG,
 * Bun, Node.js, and Cloudflare Workers supply their native runtime implementations.
 */
export function cialloWintertcShims(options: CialloWintertcShimsOptions = {}): Plugin {
  const ignoredEnvs = new Set(options.ignoreEnvironments ?? ["client"]);
  const excluded = new Set(
    (options.exclude ?? []).map((spec) => normalizeNodeBuiltin(spec)),
  );

  const virtualModules = new Map<string, string>();
  for (const [spec, code] of Object.entries(BUILTIN_VIRTUAL_SHIMS)) {
    if (!excluded.has(spec)) {
      virtualModules.set(`${VIRTUAL_SHIM_PREFIX}${spec}`, code);
    }
  }
  if (options.extraShims) {
    for (const [spec, code] of Object.entries(options.extraShims)) {
      const normalized = normalizeNodeBuiltin(spec);
      if (!excluded.has(normalized)) {
        virtualModules.set(`${VIRTUAL_SHIM_PREFIX}${normalized}`, code);
      }
    }
  }

  return {
    name: "ciallo-wintertc-shims",
    enforce: "pre",
    resolveId(id: string, _importer?: string, resolveOpts?: { ssr?: boolean }) {
      const envName = (this as { environment?: { name?: string } }).environment?.name;
      if (envName) {
        if (ignoredEnvs.has(envName)) return null;
      } else if (resolveOpts?.ssr !== true) {
        // Fail closed when Environment API is absent (e.g. legacy client builds)
        return null;
      }
      const normalized = normalizeNodeBuiltin(id);
      const key = `${VIRTUAL_SHIM_PREFIX}${normalized}`;
      if (virtualModules.has(key)) {
        return key;
      }
      return null;
    },
    load(id: string) {
      return virtualModules.get(id) ?? null;
    },
  };
}
