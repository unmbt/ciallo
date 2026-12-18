export interface CookieEntry {
  name: string;
  value: string;
  path: string;
  expiresAt?: number;
  httpOnly?: boolean;
  secure?: boolean;
}

export interface CookieClientOptions {
  /** Base origin/URL for relative request paths (e.g. `"http://127.0.0.1:8080"`). */
  baseUrl: string;
  /** Custom fetch function (e.g. in-process Cloudflare Worker fetch wrapper). */
  fetch?: typeof globalThis.fetch;
  /** Default headers included on every request. */
  headers?: Record<string, string>;
  /**
   * Cookie names checked in priority order when resolving the CSRF token.
   * Default: `["__Host-csrf", "csrf_token"]` (matches `unmbt/ciallo-security`).
   */
  csrfCookieNames?: string[];
  /** Header name carrying the CSRF token on unsafe methods (default: `"x-csrf-token"`). */
  csrfHeaderName?: string;
  /**
   * Optional GET endpoint called automatically when sending a state-changing request
   * and no CSRF cookie is stored yet (e.g. `"/api/v1/auth/csrf"`).
   */
  csrfEndpoint?: string;
  /** Automatically attach CSRF header on POST/PUT/PATCH/DELETE (default: `true`). */
  autoCsrf?: boolean;
  /**
   * Automatically attach `sec-fetch-site: same-origin` and `origin` on unsafe methods
   * (default: `true`).
   */
  sendSameOriginHeaders?: boolean;
}

export interface CookieRequestInit extends Omit<RequestInit, "body"> {
  body?: unknown;
}

export interface JsonResponse<T> {
  status: number;
  ok: boolean;
  headers: Headers;
  data: T;
  response: Response;
}

const DEFAULT_CSRF_COOKIES = ["__Host-csrf", "csrf_token"] as const;
const UNSAFE_METHODS = new Set(["POST", "PUT", "PATCH", "DELETE"]);

function isRawBodyInit(body: unknown): body is BodyInit {
  if (typeof body === "string") return true;
  if (body instanceof Uint8Array || body instanceof ArrayBuffer || ArrayBuffer.isView(body)) {
    return true;
  }
  if (typeof URLSearchParams !== "undefined" && body instanceof URLSearchParams) return true;
  if (typeof FormData !== "undefined" && body instanceof FormData) return true;
  if (typeof Blob !== "undefined" && body instanceof Blob) return true;
  if (typeof ReadableStream !== "undefined" && body instanceof ReadableStream) return true;
  return false;
}

/**
 * Splits a comma-joined `Set-Cookie` header string while preserving commas inside
 * `Expires=Wed, 21 Oct 2015 07:28:00 GMT` attributes (fallback when `headers.getSetCookie` is absent).
 */
function splitCombinedSetCookieHeader(raw: string): string[] {
  const out: string[] = [];
  let start = 0;
  let i = 0;
  const len = raw.length;
  while (i < len) {
    if (raw[i] === ",") {
      // Look ahead for `<token>=` before the next `;` or `,` (which starts a new cookie),
      // while avoiding date commas like `Expires=Wed, 21 Oct ...`.
      let j = i + 1;
      while (j < len && raw[j] === " ") j++;
      let eqPos = -1;
      for (let k = j; k < len; k++) {
        const ch = raw[k]!;
        if (ch === "=" && k > j) {
          eqPos = k;
          break;
        }
        if (ch === ";" || ch === "," || ch === " ") break;
      }
      if (eqPos > 0) {
        const seg = raw.slice(start, i).trim();
        if (seg.length > 0) out.push(seg);
        start = j;
        i = j;
        continue;
      }
    }
    i++;
  }
  const tail = raw.slice(start).trim();
  if (tail.length > 0) out.push(tail);
  return out;
}

function getSetCookieLines(headers: Headers): string[] {
  const maybeGetSetCookie = (headers as unknown as { getSetCookie?: () => string[] }).getSetCookie;
  if (typeof maybeGetSetCookie === "function") {
    return maybeGetSetCookie.call(headers);
  }
  const single = headers.get("set-cookie");
  if (!single) return [];
  return splitCombinedSetCookieHeader(single);
}

function defaultCookiePath(requestPath: string): string {
  if (!requestPath.startsWith("/")) return "/";
  const lastSlash = requestPath.lastIndexOf("/");
  if (lastSlash <= 0) return "/";
  return requestPath.slice(0, lastSlash);
}

function pathMatches(cookiePath: string, requestPath: string): boolean {
  if (cookiePath === "/") return true;
  if (requestPath === cookiePath) return true;
  const normalized = cookiePath.endsWith("/") ? cookiePath : `${cookiePath}/`;
  return requestPath.startsWith(normalized);
}

function isLoopbackHost(hostname: string): boolean {
  const lower = hostname.toLowerCase();
  return lower === "127.0.0.1" || lower === "localhost" || lower === "::1" || lower === "[::1]";
}

/**
 * Stateful HTTP test client with an RFC 6265-style CookieJar, automatic CSRF
 * double-submit token propagation, and same-origin `Sec-Fetch-Site`/`Origin` headers.
 */
export class CookieClient {
  readonly baseUrl: string;
  private readonly baseOrigin: string;
  private readonly fetchImpl: typeof globalThis.fetch;
  private readonly defaultHeaders: Record<string, string>;
  private readonly csrfCookieNames: string[];
  private readonly csrfHeaderName: string;
  private readonly csrfEndpoint?: string;
  private readonly autoCsrf: boolean;
  private readonly sendSameOriginHeaders: boolean;
  private readonly jar = new Map<string, CookieEntry>();

  constructor(options: CookieClientOptions) {
    this.baseUrl = options.baseUrl.replace(/\/+$/, "");
    this.baseOrigin = new URL(this.baseUrl).origin;
    this.fetchImpl = options.fetch ?? globalThis.fetch;
    this.defaultHeaders = { ...(options.headers ?? {}) };
    this.csrfCookieNames = options.csrfCookieNames
      ? [...options.csrfCookieNames]
      : [...DEFAULT_CSRF_COOKIES];
    this.csrfHeaderName = options.csrfHeaderName ?? "x-csrf-token";
    this.csrfEndpoint = options.csrfEndpoint;
    this.autoCsrf = options.autoCsrf ?? true;
    this.sendSameOriginHeaders = options.sendSameOriginHeaders ?? true;
  }

  getCookie(name: string, requestPath?: string): string | undefined {
    const now = Date.now();
    let best: CookieEntry | undefined;
    for (const [key, entry] of this.jar) {
      if (entry.expiresAt !== undefined && entry.expiresAt <= now) {
        this.jar.delete(key);
        continue;
      }
      if (entry.name !== name) continue;
      if (requestPath !== undefined && !pathMatches(entry.path, requestPath)) continue;
      if (!best || entry.path.length > best.path.length) {
        best = entry;
      }
    }
    return best?.value;
  }

  setCookie(
    name: string,
    value: string,
    options: { path?: string; expiresAt?: number } = {},
  ): void {
    const path = options.path ?? "/";
    this.jar.set(`${name}\0${path}`, {
      name,
      value,
      path,
      expiresAt: options.expiresAt,
    });
  }

  deleteCookie(name: string): void {
    for (const [key, entry] of this.jar) {
      if (entry.name === name) {
        this.jar.delete(key);
      }
    }
  }

  clearCookies(): void {
    this.jar.clear();
  }

  getCookies(): CookieEntry[] {
    const now = Date.now();
    const out: CookieEntry[] = [];
    for (const [key, entry] of this.jar) {
      if (entry.expiresAt !== undefined && entry.expiresAt <= now) {
        this.jar.delete(key);
        continue;
      }
      out.push({ ...entry });
    }
    return out;
  }

  private resolveUrl(pathOrUrl: string): URL {
    if (/^https?:\/\//i.test(pathOrUrl)) {
      return new URL(pathOrUrl);
    }
    const normalizedPath = pathOrUrl.startsWith("/") ? pathOrUrl : `/${pathOrUrl}`;
    return new URL(`${this.baseUrl}${normalizedPath}`);
  }

  private serializeCookiesFor(url: URL): string {
    const now = Date.now();
    const matched: CookieEntry[] = [];
    for (const [key, entry] of this.jar) {
      if (entry.expiresAt !== undefined && entry.expiresAt <= now) {
        this.jar.delete(key);
        continue;
      }
      if (entry.secure && url.protocol !== "https:" && !isLoopbackHost(url.hostname)) {
        continue;
      }
      if (pathMatches(entry.path, url.pathname)) {
        matched.push(entry);
      }
    }
    // RFC 6265: longer cookie paths come first
    matched.sort((a, b) => b.path.length - a.path.length);
    return matched.map((c) => `${c.name}=${c.value}`).join("; ");
  }

  private storeResponseCookies(resp: Response, requestUrl: URL): void {
    for (const line of getSetCookieLines(resp.headers)) {
      const parts = line.split(";").map((p) => p.trim());
      const first = parts[0];
      if (!first) continue;
      const eq = first.indexOf("=");
      if (eq <= 0) continue;

      const name = first.slice(0, eq).trim();
      const value = first.slice(eq + 1).trim();
      let path = defaultCookiePath(requestUrl.pathname);
      let maxAgeSecs: number | undefined;
      let expiresTs: number | undefined;
      let httpOnly = false;
      let secure = false;

      for (let i = 1; i < parts.length; i++) {
        const attr = parts[i];
        if (!attr) continue;
        const aEq = attr.indexOf("=");
        const attrName = (aEq < 0 ? attr : attr.slice(0, aEq)).trim().toLowerCase();
        const attrVal = aEq < 0 ? "" : attr.slice(aEq + 1).trim();
        if (attrName === "path" && attrVal.startsWith("/")) {
          path = attrVal;
        } else if (attrName === "max-age") {
          const secs = Number.parseInt(attrVal, 10);
          if (Number.isFinite(secs)) {
            maxAgeSecs = secs;
          }
        } else if (attrName === "expires") {
          const ts = Date.parse(attrVal);
          if (Number.isFinite(ts)) {
            expiresTs = ts;
          }
        } else if (attrName === "httponly") {
          httpOnly = true;
        } else if (attrName === "secure") {
          secure = true;
        }
      }

      // RFC 6265 §5.3: Max-Age strictly takes precedence over Expires
      let expiresAt: number | undefined;
      let deleteNow = false;
      if (maxAgeSecs !== undefined) {
        if (maxAgeSecs <= 0) {
          deleteNow = true;
        } else {
          expiresAt = Date.now() + maxAgeSecs * 1000;
        }
      } else if (expiresTs !== undefined) {
        if (expiresTs <= Date.now()) {
          deleteNow = true;
        } else {
          expiresAt = expiresTs;
        }
      }

      const mapKey = `${name}\0${path}`;
      if (deleteNow) {
        this.jar.delete(mapKey);
      } else {
        this.jar.set(mapKey, { name, value, path, expiresAt, httpOnly, secure });
      }
    }
  }

  private resolveCsrfToken(requestPath?: string): string | undefined {
    for (const name of this.csrfCookieNames) {
      const val = this.getCookie(name, requestPath);
      if (val) return val;
    }
    return undefined;
  }

  async ensureCsrfToken(requestPath?: string): Promise<string | undefined> {
    const existing = this.resolveCsrfToken(requestPath);
    if (existing) return existing;
    if (!this.csrfEndpoint) return undefined;
    const resp = await this.request(this.csrfEndpoint, { method: "GET" });
    await resp.body?.cancel().catch(() => {});
    return this.resolveCsrfToken(requestPath);
  }

  async request(pathOrUrl: string, init: CookieRequestInit = {}): Promise<Response> {
    const method = (init.method ?? "GET").toUpperCase();
    const url = this.resolveUrl(pathOrUrl);
    const headers = new Headers(this.defaultHeaders);

    if (init.headers) {
      const extra = new Headers(init.headers);
      extra.forEach((v, k) => headers.set(k, v));
    }

    if (UNSAFE_METHODS.has(method)) {
      if (this.sendSameOriginHeaders) {
        if (!headers.has("sec-fetch-site")) {
          headers.set("sec-fetch-site", "same-origin");
        }
        if (!headers.has("origin")) {
          headers.set("origin", this.baseOrigin);
        }
      }
      if (this.autoCsrf && !headers.has(this.csrfHeaderName)) {
        const token = await this.ensureCsrfToken(url.pathname);
        if (token) {
          headers.set(this.csrfHeaderName, token);
        }
      }
    }

    if (!headers.has("cookie")) {
      const cookieHeader = this.serializeCookiesFor(url);
      if (cookieHeader.length > 0) {
        headers.set("cookie", cookieHeader);
      }
    }

    let body: BodyInit | undefined;
    if (init.body !== undefined && init.body !== null) {
      if (typeof FormData !== "undefined" && init.body instanceof FormData) {
        // Strip any default content-type so Fetch supplies the multipart boundary
        headers.delete("content-type");
        body = init.body;
      } else if (isRawBodyInit(init.body)) {
        body = init.body;
      } else {
        if (!headers.has("content-type")) {
          headers.set("content-type", "application/json");
        }
        body = JSON.stringify(init.body);
      }
    }

    const reqInit: RequestInit = {
      ...init,
      method,
      headers,
      body,
    };

    const resp = await this.fetchImpl(url.toString(), reqInit);
    this.storeResponseCookies(resp, url);
    return resp;
  }

  get(pathOrUrl: string, init: Omit<CookieRequestInit, "method" | "body"> = {}): Promise<Response> {
    return this.request(pathOrUrl, { ...init, method: "GET" });
  }

  post(
    pathOrUrl: string,
    body?: unknown,
    init: Omit<CookieRequestInit, "method" | "body"> = {},
  ): Promise<Response> {
    return this.request(pathOrUrl, { ...init, method: "POST", body });
  }

  put(
    pathOrUrl: string,
    body?: unknown,
    init: Omit<CookieRequestInit, "method" | "body"> = {},
  ): Promise<Response> {
    return this.request(pathOrUrl, { ...init, method: "PUT", body });
  }

  patch(
    pathOrUrl: string,
    body?: unknown,
    init: Omit<CookieRequestInit, "method" | "body"> = {},
  ): Promise<Response> {
    return this.request(pathOrUrl, { ...init, method: "PATCH", body });
  }

  delete(
    pathOrUrl: string,
    body?: unknown,
    init: Omit<CookieRequestInit, "method" | "body"> = {},
  ): Promise<Response> {
    return this.request(pathOrUrl, { ...init, method: "DELETE", body });
  }

  async requestJson<T = unknown>(
    pathOrUrl: string,
    init: CookieRequestInit = {},
  ): Promise<JsonResponse<T>> {
    const response = await this.request(pathOrUrl, init);
    const data = (await response.json()) as T;
    return {
      status: response.status,
      ok: response.ok,
      headers: response.headers,
      data,
      response,
    };
  }
}
