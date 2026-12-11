import { createHash } from "node:crypto";
import { realpathSync } from "node:fs";
import { readFile, realpath, stat } from "node:fs/promises";
import { extname, isAbsolute, relative, resolve, sep } from "node:path";

export interface StaticAssetsShim {
  fetch(input: Request | URL | string, init?: RequestInit): Promise<Response>;
}

export interface StaticAssetsShimOptions {
  /** Path prefixes served with `public, max-age=31536000, immutable`. */
  immutablePrefixes?: string[];
  /** Default `Cache-Control` for non-immutable assets (default: `"public, max-age=0, must-revalidate"`). */
  defaultCacheControl?: string;
  /** Serve `index.html` when a directory is requested (default: `true`). */
  indexHtml?: boolean;
  /** Additional or overridden extension -> Content-Type mappings (e.g. `{ ".avif": "image/avif" }`). */
  mimeTypes?: Record<string, string>;
}

const DEFAULT_IMMUTABLE_PREFIXES = ["/_next/static/", "/_nuxt/", "/assets/"] as const;

const DEFAULT_MIME_TYPES: Readonly<Record<string, string>> = {
  ".html": "text/html; charset=utf-8",
  ".htm": "text/html; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".cjs": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".map": "application/json; charset=utf-8",
  ".txt": "text/plain; charset=utf-8",
  ".xml": "application/xml; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".gif": "image/gif",
  ".webp": "image/webp",
  ".ico": "image/x-icon",
  ".woff": "font/woff",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
  ".otf": "font/otf",
  ".wasm": "application/wasm",
};

function isInsideRoot(rootReal: string, candidateReal: string): boolean {
  const isWin = process.platform === "win32";
  const normRoot = isWin ? rootReal.toLowerCase() : rootReal;
  const normCand = isWin ? candidateReal.toLowerCase() : candidateReal;
  if (normCand === normRoot) return true;
  const rel = relative(normRoot, normCand);
  return (
    rel !== "" &&
    rel !== ".." &&
    !rel.startsWith(`..${sep}`) &&
    !isAbsolute(rel)
  );
}

function etagMatches(ifNoneMatch: string | null, etag: string): boolean {
  if (!ifNoneMatch) return false;
  const trimmed = ifNoneMatch.trim();
  if (trimmed === "*") return true;
  return trimmed
    .split(",")
    .map((part) => part.trim().replace(/^W\//, ""))
    .includes(etag);
}

/**
 * Creates a Cloudflare Workers `[assets]` (`env.ASSETS`) fetcher test shim backed by
 * `node:fs` and Web standard `Response` (no `Bun.file` dependency).
 *
 * Compatible with `unmbt/ciallo-js` `CfAssetsSource`: returns HTTP `404` when an asset
 * is missing so `SsrBundle` seamlessly falls through to SSR rendering.
 */
export function createStaticAssetsShim(
  rootDir: string,
  options: StaticAssetsShimOptions = {},
): StaticAssetsShim {
  const rootReal = realpathSync.native(resolve(rootDir));
  const immutablePrefixes = options.immutablePrefixes ?? [...DEFAULT_IMMUTABLE_PREFIXES];
  const defaultCacheControl =
    options.defaultCacheControl ?? "public, max-age=0, must-revalidate";
  const indexHtml = options.indexHtml ?? true;
  const mimeMap: Record<string, string> = {
    ...DEFAULT_MIME_TYPES,
    ...(options.mimeTypes ?? {}),
  };

  return {
    async fetch(input: Request | URL | string, init?: RequestInit): Promise<Response> {
      const req =
        input instanceof Request
          ? init !== undefined
            ? new Request(input, init)
            : input
          : new Request(input, init);
      const method = req.method.toUpperCase();
      if (method !== "GET" && method !== "HEAD") {
        return new Response("Method Not Allowed", {
          status: 405,
          headers: { allow: "GET, HEAD" },
        });
      }

      const url = new URL(req.url);
      let decodedPath: string;
      try {
        decodedPath = decodeURIComponent(url.pathname);
      } catch {
        return new Response("Bad Request", { status: 400 });
      }

      if (decodedPath.includes("\0") || decodedPath.includes("\\")) {
        return new Response("Not Found", { status: 404 });
      }
      const segments = decodedPath.split("/");
      for (const seg of segments) {
        if (seg === "..") {
          return new Response("Not Found", { status: 404 });
        }
      }

      const relPath = decodedPath.replace(/^\/+/, "");
      // Block Windows drive-letter/ADS prefixes before touching the filesystem
      if (process.platform === "win32" && /^[a-zA-Z]:/.test(relPath)) {
        return new Response("Not Found", { status: 404 });
      }
      let candidate = resolve(rootReal, relPath);
      if (!isInsideRoot(rootReal, candidate)) {
        return new Response("Not Found", { status: 404 });
      }

      let fileStat;
      try {
        fileStat = await stat(candidate);
        if (fileStat.isDirectory()) {
          if (!indexHtml) {
            return new Response("Not Found", { status: 404 });
          }
          candidate = resolve(candidate, "index.html");
          if (!isInsideRoot(rootReal, candidate)) {
            return new Response("Not Found", { status: 404 });
          }
          fileStat = await stat(candidate);
        }
        if (!fileStat.isFile()) {
          return new Response("Not Found", { status: 404 });
        }
      } catch {
        return new Response("Not Found", { status: 404 });
      }

      let realCandidate: string;
      try {
        realCandidate = await realpath(candidate);
      } catch {
        return new Response("Not Found", { status: 404 });
      }
      if (!isInsideRoot(rootReal, realCandidate)) {
        return new Response("Not Found", { status: 404 });
      }

      const data = await readFile(realCandidate);
      const etag = `"${createHash("sha256").update(data).digest("hex").slice(0, 24)}"`;
      const ext = extname(realCandidate).toLowerCase();
      const contentType = mimeMap[ext] ?? "application/octet-stream";
      const isImmutable = immutablePrefixes.some((p) => decodedPath.startsWith(p));
      const cacheControl = isImmutable
        ? "public, max-age=31536000, immutable"
        : defaultCacheControl;

      const headers = new Headers({
        "content-type": contentType,
        "content-length": String(data.byteLength),
        etag,
        "cache-control": cacheControl,
      });

      if (etagMatches(req.headers.get("if-none-match"), etag)) {
        headers.delete("content-length");
        return new Response(null, { status: 304, headers });
      }

      if (method === "HEAD") {
        return new Response(null, { status: 200, headers });
      }

      return new Response(new Uint8Array(data), { status: 200, headers });
    },
  };
}
